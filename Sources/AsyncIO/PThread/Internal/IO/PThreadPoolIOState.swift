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

#if ExperimentalIO
#if os(Linux) || os(Android) || os(FreeBSD) || canImport(Darwin)
import PlatformExecutors
@_spi(ExperimentalScheduling) @_spi(ConcurrencyExecutors) @_spi(ExperimentalCustomExecutors) import _Concurrency
internal import Synchronization

#if canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#elseif canImport(Darwin)
import Darwin
#endif

/// The value of the environment variable `name` as an `Int`, or `nil` if it isn't set or isn't a number.
///
/// This reads the environment with `getenv` and not with Foundation's `ProcessInfo`, because the module is also built
/// as part of the Swift toolchain, before Foundation.
private func environmentInt(_ name: String) -> Int? {
  guard let value = unsafe getenv(name) else {
    return nil
  }
  return Int(unsafe String(cString: value))
}

/// The I/O state of a ``PThreadTaskExecutor`` pool.
///
/// This is the pool's extension state: whether the mechanism of the pool's executors performs file
/// operations, and the queue of the threads that run blocking file operations for the mechanisms
/// that cannot wait for files.
@available(anyAppleOS 27.0, *)
final class PThreadPoolIOState: PThreadTaskExecutorExtension, @unchecked Sendable {
  /// Whether the I/O mechanism of the pool's executors performs file operations.
  let performsFileOperations: Bool

  /// The number of threads that perform the file operations of mechanisms that cannot wait for files.
  let blockingPoolSize: Int

  /// The name of the pool, used to name the threads that run blocking file operations.
  let name: String

  /// The queue of the threads that run blocking file operations as an unmanaged reference, or zero while it
  /// doesn't exist. It is created the first time an operation needs it.
  ///
  /// We are using an atomic here with a pointer to the queue to avoid swift_once overhead.
  private let _blockingQueue = Atomic<UInt>(0)

  /// Serializes the creation of the queue that runs blocking file operations.
  private let _blockingQueueCreation = Mutex<Void>(())

  init(performsFileOperations: Bool, blockingPoolSize: Int, name: String) {
    self.performsFileOperations = performsFileOperations
    self.blockingPoolSize = blockingPoolSize
    self.name = name
  }

  /// Shuts the queue of the threads that run blocking file operations down, if it was created.
  func shutdown() {
    let blockingQueue = self._blockingQueue.exchange(0, ordering: .acquiring)
    if let pointer = unsafe UnsafeRawPointer(bitPattern: blockingQueue) {
      unsafe Unmanaged<BlockingWorkQueue>.fromOpaque(pointer).takeRetainedValue().shutdown()
    }
  }

  /// Returns the queue of the threads that run blocking file operations, creating it if it does not exist yet.
  func blockingQueue() -> BlockingWorkQueue {
    if let queue = self.existingBlockingQueue() {
      return queue
    }
    return self._blockingQueueCreation.withLock { _ in
      if let queue = self.existingBlockingQueue() {
        return queue
      }
      let queue = BlockingWorkQueue(
        name: "\(self.name)-blocking",
        threadCount: self.blockingPoolSize
      )
      // The atomic owns one reference to the queue until the pool's threads are shut down.
      let pointer = unsafe Unmanaged.passRetained(queue).toOpaque()
      self._blockingQueue.store(UInt(bitPattern: pointer), ordering: .releasing)
      return queue
    }
  }

  private func existingBlockingQueue() -> BlockingWorkQueue? {
    let queue = self._blockingQueue.load(ordering: .acquiring)
    guard let pointer = unsafe UnsafeRawPointer(bitPattern: queue) else {
      return nil
    }
    return unsafe Unmanaged<BlockingWorkQueue>.fromOpaque(pointer).takeUnretainedValue()
  }
}

@available(anyAppleOS 27.0, *)
extension PThreadTaskExecutor {
  /// The pool's I/O state, created when the first operation needs it.
  ///
  /// The pool's executors install their drivers with the platform's default mechanism when no
  /// mechanism was configured, so the state defaults to what that mechanism performs. The blocking
  /// pool is sized with `SWIFT_PLATFORM_DEFAULT_EXECUTOR_BLOCKING_POOL_SIZE` for the platform's
  /// default executor, and to the pool's size otherwise.
  internal var ioState: PThreadPoolIOState {
    self.extensionState {
      PThreadPoolIOState(
        performsFileOperations: PThreadIOBackend.resolvedPlatformDefault.performsFileOperations,
        blockingPoolSize: self.defaultBlockingPoolSize,
        name: self.name
      )
    }
  }

  /// Installs the drivers of the pool's executors and the pool's I/O state with the given mechanism.
  ///
  /// - Parameters:
  ///   - ioBackend: The mechanism that the pool's executors perform their I/O with.
  ///   - blockingPoolSize: The number of threads that perform file operations with blocking syscalls,
  ///     or `nil` to use the pool's size.
  internal func configureIO(ioBackend: PThreadIOBackend, blockingPoolSize: Int?) {
    // The default is resolved once per process, so that all the executors use the same mechanism.
    let resolved = ioBackend.resolvingPlatformDefault()
    for executor in self.executors {
      executor.installIOEventLoopIfNeeded(resolved)
    }
    _ = self.extensionState {
      PThreadPoolIOState(
        performsFileOperations: resolved.performsFileOperations,
        blockingPoolSize: blockingPoolSize ?? self.defaultBlockingPoolSize,
        name: self.name
      )
    }
  }

  /// The number of threads that run blocking file operations when none was configured.
  private var defaultBlockingPoolSize: Int {
    if self.isPlatformDefault,
      let configured = environmentInt("SWIFT_PLATFORM_DEFAULT_EXECUTOR_BLOCKING_POOL_SIZE"),
      configured > 0
    {
      return configured
    }
    return self.executors.count
  }
}
#endif
#endif
