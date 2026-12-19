//===----------------------------------------------------------------------===//
//
// This source file is part of the Swift.org open source project
//
// Copyright (c) 2025 Apple Inc. and the Swift project authors
// Licensed under Apache License v2.0 with Runtime Library Exception
//
// See https://swift.org/LICENSE.txt for license information
// See https://swift.org/CONTRIBUTORS.txt for the list of Swift project authors
//
//===----------------------------------------------------------------------===//

#if canImport(Darwin) || ((os(Linux) || os(Android) || os(FreeBSD) || os(OpenBSD) || os(Windows)) && canImport(Dispatch))
@_spi(ExperimentalScheduling) @_spi(ConcurrencyExecutors) @_spi(ExperimentalCustomExecutors) import _Concurrency
import CPlatformExecutors
import Dispatch

#if canImport(Darwin)
import Darwin
#endif

/// A `dispatch_queue_t` as a plain pointer.
internal typealias RawDispatchQueue = UnsafeMutableRawPointer

// MARK: - Queues

/// The main queue.
internal nonisolated(unsafe) let mainDispatchQueue: RawDispatchQueue =
  unsafe CPlatformExecutors_dispatch_get_main_queue()

/// Returns the global queue of a QoS class.
///
/// On Apple platforms this is the cooperative queue unless
/// `SWIFT_DEBUG_ENABLE_COOPERATIVE_QUEUES` disables it or Dispatch does not
/// have it.
private func globalDispatchQueue(_ qos: DispatchQoS.QoSClass) -> RawDispatchQueue {
  #if canImport(Darwin)
  let identifier = Int(qos.rawValue.rawValue)
  let cooperativeFlag: UInt = 4
  if cooperativeQueuesEnabled,
    let queue = unsafe CPlatformExecutors_dispatch_get_global_queue(identifier, cooperativeFlag)
  {
    return unsafe queue
  }
  #else
  let identifier: Int
  switch qos {
  case .userInteractive: identifier = 0x21
  case .userInitiated: identifier = 0x19
  case .utility: identifier = 0x11
  case .background: identifier = 0x09
  default: identifier = 0x15
  }
  #endif
  return unsafe CPlatformExecutors_dispatch_get_global_queue(identifier, 0)!
}

#if canImport(Darwin)
/// Whether the global queues are the cooperative queues of Dispatch. It is
/// `true` unless the environment variable
/// `SWIFT_DEBUG_ENABLE_COOPERATIVE_QUEUES` is false, as in the runtime.
private let cooperativeQueuesEnabled: Bool = {
  guard let value = unsafe getenv("SWIFT_DEBUG_ENABLE_COOPERATIVE_QUEUES").map({ unsafe String(cString: $0) }) else {
    return true
  }
  return !["0", "false", "no", "n", "off"].contains(value.lowercased())
}()
#endif

// Cached global dispatch queues for performance using tuple for O(1) access
private nonisolated(unsafe) let globalQueues:
  (
    userInteractive: RawDispatchQueue,
    userInitiated: RawDispatchQueue,
    default: RawDispatchQueue,
    utility: RawDispatchQueue,
    background: RawDispatchQueue
  ) = unsafe (
    userInteractive: globalDispatchQueue(.userInteractive),
    userInitiated: globalDispatchQueue(.userInitiated),
    default: globalDispatchQueue(.default),
    utility: globalDispatchQueue(.utility),
    background: globalDispatchQueue(.background)
  )

/// Returns the Dispatch QoS class of a job priority.
///
/// The raw value of a job priority is the value of a QoS class. Other values
/// get the default QoS class.
@available(macOS 9999, iOS 9999, watchOS 9999, tvOS 9999, visionOS 9999, *)
internal func qosClassForPriority(_ priority: JobPriority) -> DispatchQoS.QoSClass {
  switch priority.rawValue {
  case 0x21: return .userInteractive
  case 0x19: return .userInitiated
  case 0x15: return .default
  case 0x11: return .utility
  case 0x09: return .background
  case 0x00: return .unspecified
  default: return .default
  }
}

/// Returns the cached global queue of the QoS class of a job priority.
@available(macOS 9999, iOS 9999, watchOS 9999, tvOS 9999, visionOS 9999, *)
internal func getGlobalQueue(for priority: JobPriority) -> RawDispatchQueue {
  switch qosClassForPriority(priority) {
  case .userInteractive:
    return unsafe globalQueues.userInteractive
  case .userInitiated:
    return unsafe globalQueues.userInitiated
  case .utility:
    return unsafe globalQueues.utility
  case .background:
    return unsafe globalQueues.background
  default:
    return unsafe globalQueues.default
  }
}

// MARK: - Jobs

/// The value of the queue word of a job that runs on the global executor, `DISPATCH_QUEUE_GLOBAL_EXECUTOR`.
private let globalExecutorQueueWord: UInt = 1

/// The index of the queue word in the private data of a job, `Job::DispatchQueueIndex` in include/swift/ABI/Task.h.
///
/// Dispatch uses the other word, `DispatchLinkageIndex`, when it enqueues a job with `dispatch_async_swift_job`. Only
/// the runtime writes the queue word, in `dispatchEnqueue` in stdlib/public/Concurrency/DispatchGlobalExecutor.cpp.
/// As `DispatchHasLongObjectHeader` in Task.h, the indices swap where a pointer has the size of an `int`, so the
/// package never writes the word that Dispatch uses.
private let queueWordIndex = MemoryLayout<UInt>.size == MemoryLayout<CInt>.size ? 0 : 1

@available(macOS 9999, iOS 9999, watchOS 9999, tvOS 9999, visionOS 9999, *)
extension UnownedJob {
  /// The queue that the runtime selects the executor of the job with: the global executor, the main executor, or the
  /// queue as a serial executor. `queueWordIndex` cites where Dispatch and the runtime use the words.
  fileprivate var dispatchQueueWord: UInt {
    get {
      ExecutorJob(self).withUnsafeExecutorPrivateData {
        unsafe $0.load(fromByteOffset: queueWordIndex * MemoryLayout<UInt>.stride, as: UInt.self)
      }
    }
    nonmutating set {
      ExecutorJob(self).withUnsafeExecutorPrivateData {
        unsafe $0.storeBytes(of: newValue, toByteOffset: queueWordIndex * MemoryLayout<UInt>.stride, as: UInt.self)
      }
    }
  }
}

/// Enqueues a job on a queue, as `dispatchEnqueue` in the runtime.
///
/// - Parameters:
///   - executorQueue: The queue word of the job, `globalExecutorQueueWord` or the address of a queue.
@available(macOS 9999, iOS 9999, watchOS 9999, tvOS 9999, visionOS 9999, *)
private func dispatchEnqueue(_ job: UnownedJob, on queue: RawDispatchQueue, executorQueue: UInt) {
  job.dispatchQueueWord = executorQueue
  // Dispatch keeps the pointer until the job runs, so a scoped with-style method does not fit here.
  let pointer = unsafe unsafeBitCast(job, to: UnsafeMutableRawPointer.self)
  unsafe CPlatformExecutors_dispatch_enqueue_job(queue, pointer, dispatchQoSRawValue(for: job.priority))
}

/// The raw value of the QoS class of a job priority, which `dispatch_async_swift_job` takes.
@available(macOS 9999, iOS 9999, watchOS 9999, tvOS 9999, visionOS 9999, *)
private func dispatchQoSRawValue(for priority: JobPriority) -> UInt32 {
  #if canImport(Darwin)
  return qosClassForPriority(priority).rawValue.rawValue
  #else
  return UInt32(priority.rawValue)
  #endif
}

/// Where a job runs: on the global executor or on the main executor.
internal enum DispatchJobTarget {
  case global
  case main

  /// The queue that the job runs on.
  @available(macOS 9999, iOS 9999, watchOS 9999, tvOS 9999, visionOS 9999, *)
  func queue(for job: UnownedJob) -> RawDispatchQueue {
    switch self {
    case .global: return unsafe getGlobalQueue(for: job.priority)
    case .main: return unsafe mainDispatchQueue
    }
  }

  fileprivate var queueWord: UInt {
    switch self {
    case .global: return globalExecutorQueueWord
    case .main: return UInt(bitPattern: unsafe mainDispatchQueue)
    }
  }
}

// MARK: - Runtime methods

@available(macOS 9999, iOS 9999, watchOS 9999, tvOS 9999, visionOS 9999, *)
internal func _dispatchMain() -> Never {
  dispatchMain()
}

/// Enqueues a job on the main queue, as `swift_dispatchEnqueueMain`. The job runs on the main executor of the runtime.
@available(macOS 9999, iOS 9999, watchOS 9999, tvOS 9999, visionOS 9999, *)
internal func _dispatchEnqueueMain(_ job: UnownedJob) {
  unsafe dispatchEnqueue(job, on: mainDispatchQueue, executorQueue: DispatchJobTarget.main.queueWord)
}

@available(macOS 9999, iOS 9999, watchOS 9999, tvOS 9999, visionOS 9999, *)
internal func _dispatchAssertMainQueue() {
  dispatchPrecondition(condition: .onQueue(.main))
}

/// Enqueues a job on the global queue of its priority, as
/// `swift_dispatchEnqueueGlobal`. The job runs on the global executor of the
/// runtime.
@available(macOS 9999, iOS 9999, watchOS 9999, tvOS 9999, visionOS 9999, *)
internal func _dispatchEnqueueGlobal(_ job: UnownedJob) {
  unsafe dispatchEnqueue(job, on: getGlobalQueue(for: job.priority), executorQueue: globalExecutorQueueWord)
}

/// Enqueues a job at a Dispatch time, as `dispatch_after_f` in `swift_dispatchEnqueueWithDeadline`.
@available(macOS 9999, iOS 9999, watchOS 9999, tvOS 9999, visionOS 9999, *)
internal func _dispatchEnqueue(_ job: UnownedJob, after deadline: UInt64, target: DispatchJobTarget) {
  job.dispatchQueueWord = target.queueWord
  let pointer = unsafe unsafeBitCast(job, to: UnsafeMutableRawPointer.self)
  unsafe CPlatformExecutors_dispatch_after_job(deadline, target.queue(for: job), pointer)
}

/// Enqueues a job at a Dispatch time with a timer source of a leeway in nanoseconds, as
/// `swift_dispatchEnqueueWithDeadline` with a tolerance.
@available(macOS 9999, iOS 9999, watchOS 9999, tvOS 9999, visionOS 9999, *)
internal func _dispatchEnqueue(_ job: UnownedJob, after deadline: UInt64, leeway: UInt64, target: DispatchJobTarget) {
  job.dispatchQueueWord = target.queueWord
  let pointer = unsafe unsafeBitCast(job, to: UnsafeMutableRawPointer.self)
  unsafe CPlatformExecutors_dispatch_after_job_with_leeway(deadline, leeway, target.queue(for: job), pointer)
}

// MARK: - Queues of the serial and task executors

/// A queue that a `DispatchSerialExecutor` or a `DispatchTaskExecutor` owns.
@safe
internal struct OwnedDispatchQueue: ~Copyable {
  internal let queue: RawDispatchQueue

  internal init(label: String, concurrent: Bool) {
    unsafe self.queue = label.withCString { unsafe CPlatformExecutors_dispatch_queue_create($0, concurrent)! }
  }

  deinit {
    unsafe CPlatformExecutors_dispatch_release(self.queue)
  }
}

/// The jobs of a `DispatchSerialExecutor` or a `DispatchTaskExecutor` keep the executor that they run on in both words
/// of their private data. `dispatch_async_f` gets the job only as its context, so Dispatch does not use the words.
@available(macOS 9999, iOS 9999, watchOS 9999, tvOS 9999, visionOS 9999, *)
internal func _dispatchEnqueue(_ job: UnownedJob, on queue: RawDispatchQueue, runningOn executor: UnownedSerialExecutor)
{
  ExecutorJob(job).withUnsafeExecutorPrivateData { unsafe $0.storeBytes(of: executor, as: UnownedSerialExecutor.self) }
  let pointer = unsafe unsafeBitCast(job, to: UnsafeMutableRawPointer.self)
  unsafe CPlatformExecutors_dispatch_async_f(queue, pointer) { job in
    let job = unsafe unsafeBitCast(job!, to: UnownedJob.self)
    let executor = ExecutorJob(job).withUnsafeExecutorPrivateData {
      unsafe $0.load(as: UnownedSerialExecutor.self)
    }
    unsafe job.runSynchronously(on: executor)
  }
}

@available(macOS 9999, iOS 9999, watchOS 9999, tvOS 9999, visionOS 9999, *)
internal func _dispatchEnqueue(_ job: UnownedJob, on queue: RawDispatchQueue, runningOn executor: UnownedTaskExecutor) {
  ExecutorJob(job).withUnsafeExecutorPrivateData { unsafe $0.storeBytes(of: executor, as: UnownedTaskExecutor.self) }
  let pointer = unsafe unsafeBitCast(job, to: UnsafeMutableRawPointer.self)
  unsafe CPlatformExecutors_dispatch_async_f(queue, pointer) { job in
    let job = unsafe unsafeBitCast(job!, to: UnownedJob.self)
    let executor = ExecutorJob(job).withUnsafeExecutorPrivateData {
      unsafe $0.load(as: UnownedTaskExecutor.self)
    }
    unsafe job.runSynchronously(on: executor)
  }
}
#endif
