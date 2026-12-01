//===----------------------------------------------------------------------===//
//
// This source file is part of the Swift.org open source project
//
// Copyright (c) 2026 Apple Inc. and the Swift project authors
// Licensed under Apache License v2.0 with Runtime Library Exception
//
// See https://swift.org/LICENSE.txt for license information
// See https://swift.org/CONTRIBUTORS.txt for the list of Swift project authors
//
//===----------------------------------------------------------------------===//

#if !os(Windows)
@_spi(ExperimentalScheduling) @_spi(ConcurrencyExecutors) @_spi(ExperimentalCustomExecutors) import _Concurrency
import CPlatformExecutors
internal import Synchronization

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#elseif canImport(Android)
import Android
#elseif os(WASI)
import WASILibc
#endif

/// A cooperative executor that runs its jobs on the thread that calls ``run()``.
@available(macOS 9999, iOS 9999, watchOS 9999, tvOS 9999, visionOS 9999, *)
package final class CooperativeExecutor: @unchecked Sendable {
  private struct State: ~Copyable {
    /// The jobs that are ready, by priority and then in the order of their enqueue.
    var runQueue = JobQueue()
    var continuousWaitQueue = PriorityQueue<(ContinuousClock.Instant, UnownedJob)>(
      compare: compareJobsByContinuousClockInstantAndPriorityAndSequenceNumber(lhs:rhs:)
    )
    var suspendingWaitQueue = PriorityQueue<(SuspendingClock.Instant, UnownedJob)>(
      compare: compareJobsBySuspendingClockInstantAndPriorityAndSequenceNumber(lhs:rhs:)
    )
    var shouldStop = false

    /// Moves the scheduled jobs whose deadline passed to the run queue.
    mutating func moveReadyJobs() {
      let continuousNow = ContinuousClock.now
      while let (_, job) = self.continuousWaitQueue.pop(when: { $0.0 <= continuousNow }) {
        self.runQueue.push(ExecutorJob(job))
      }
      let suspendingNow = SuspendingClock.now
      while let (_, job) = self.suspendingWaitQueue.pop(when: { $0.0 <= suspendingNow }) {
        self.runQueue.push(ExecutorJob(job))
      }
    }

    /// The time until the next deadline of a scheduled job, or `nil` if there is no scheduled job.
    var timeToNextJob: Duration? {
      let continuous = self.continuousWaitQueue.peek().map { ContinuousClock.now.duration(to: $0.0) }
      let suspending = self.suspendingWaitQueue.peek().map { SuspendingClock.now.duration(to: $0.0) }
      switch (continuous, suspending) {
      case (.some(let continuous), .some(let suspending)): return min(continuous, suspending)
      case (.some(let duration), .none), (.none, .some(let duration)): return duration
      case (.none, .none): return nil
      }
    }
  }

  private let state = Mutex(State())

  /// Orders the scheduled jobs that have the same deadline and priority.
  private let sequenceNumber = Atomic<UInt64>(0)

  package init() {}

  package func enqueue(_ job: consuming ExecutorJob) {
    let unownedJob = UnownedJob(job)
    self.state.withLock { $0.runQueue.push(ExecutorJob(unownedJob)) }
  }

  package var isMainExecutor: Bool { true }
}

@available(macOS 9999, iOS 9999, watchOS 9999, tvOS 9999, visionOS 9999, *)
extension CooperativeExecutor: SchedulingExecutor {
  package var asSchedulingExecutor: (any SchedulingExecutor)? {
    return self
  }

  package func enqueue<C: Clock>(
    _ job: consuming ExecutorJob,
    at instant: C.Instant,
    tolerance: C.Duration?,
    clock: C
  ) {
    job.sequenceNumber = self.sequenceNumber.wrappingAdd(1, ordering: .relaxed).newValue
    let unownedJob = UnownedJob(job)
    if let instant = instant as? ContinuousClock.Instant {
      self.state.withLock { $0.continuousWaitQueue.push((instant, unownedJob)) }
    } else if let instant = instant as? SuspendingClock.Instant {
      self.state.withLock { $0.suspendingWaitQueue.push((instant, unownedJob)) }
    } else {
      fatalError("Sorry, cannot schedule on an unknown clock")
    }
  }
}

@available(macOS 9999, iOS 9999, watchOS 9999, tvOS 9999, visionOS 9999, *)
extension CooperativeExecutor: RunLoopExecutor {
  package func run() throws {
    try self.runUntil { false }
  }

  /// Runs the run loop until `condition` returns `true`, ``stop()`` is called, or no job is left.
  ///
  /// The run loop checks `condition` before each iteration.
  package func runUntil(_ condition: () -> Bool) throws {
    self.state.withLock { $0.shouldStop = false }
    while !condition() {
      // Each iteration runs the jobs that are ready when it starts. The jobs that they enqueue run in the next one.
      let readyJobs: Int? = self.state.withLock { state in
        guard !state.shouldStop else {
          return nil
        }
        state.moveReadyJobs()
        return state.runQueue.count
      }
      guard let readyJobs else {
        break
      }
      for _ in 0..<readyJobs {
        guard let job = self.state.withLock({ $0.runQueue.pop() }) else {
          break
        }
        unsafe job.runSynchronously(on: self.asUnownedSerialExecutor())
      }

      // A stop does not wait for the next scheduled job.
      let timeToNextJob: Duration?? = self.state.withLock { state in
        guard !state.shouldStop else {
          return .some(.none)
        }
        return state.runQueue.isEmpty ? .some(state.timeToNextJob) : .none
      }
      switch timeToNextJob {
      case .none:
        // There are more jobs to run, so don't wait for a timer.
        continue
      case .some(.none):
        // Stop if no more jobs are available or after a stop.
        return
      case .some(.some(let duration)):
        if duration > .zero {
          var request = timespec(duration: duration)
          _ = unsafe nanosleep(&request, nil)
        }
      }
    }
  }

  /// Makes the run loop return before its next iteration. Call it from a job of this executor.
  package func stop() {
    self.state.withLock { $0.shouldStop = true }
  }
}

@available(macOS 9999, iOS 9999, watchOS 9999, tvOS 9999, visionOS 9999, *)
extension CooperativeExecutor: SerialExecutor {}

@available(macOS 9999, iOS 9999, watchOS 9999, tvOS 9999, visionOS 9999, *)
extension CooperativeExecutor: TaskExecutor {}

@available(macOS 9999, iOS 9999, watchOS 9999, tvOS 9999, visionOS 9999, *)
extension CooperativeExecutor: MainExecutor {}

@available(macOS 9999, iOS 9999, watchOS 9999, tvOS 9999, visionOS 9999, *)
extension CooperativeExecutor: CustomStringConvertible {
  package var description: String {
    "CooperativeExecutor"
  }
}
#endif
