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

#if os(Linux) || os(Android) || os(FreeBSD) || canImport(Darwin) || (os(WASI) && _runtime(_multithreaded))
@_spi(ExperimentalScheduling) @_spi(ConcurrencyExecutors) @_spi(ExperimentalCustomExecutors) import _Concurrency
/// A serial executor that provides serial execution by spawning a new thread.
///
/// ## Usage
///
/// ```swift
/// // Create main executor on current thread
/// let mainExecutor = PThreadMainExecutor()
///
/// // Run the executor loop
/// try mainExecutor.run()
///
/// // Stop the executor from another context
/// mainExecutor.stop()
/// ```
#if ExperimentalIO
@available(anyAppleOS 27.0, *)
#else
@available(macOS 15.0, iOS 18.0, watchOS 11.0, tvOS 18.0, visionOS 2.0, *)
#endif
public final class PThreadSerialExecutor: SerialExecutor, @unchecked Sendable {
  /// This is implicity unwrapped since we need to pass self as the serial executor.
  private var pThreadExecutor: PThreadExecutor!

  /// Default initializer for internal use.
  internal init() {
    // pThreadExecutor will be set by the caller
  }

  /// Creates a new `PThreadSerialExecutor` with a named background thread.
  ///
  /// This initializer creates a new executor with a dedicated background thread. The executor immediately
  /// begins processing jobs after initialization completes. The background thread continues running until
  /// the executor is deallocated.
  ///
  /// - Parameters:
  ///   - name: The name assigned to the executor's background thread. This name appears in debugging
  ///     tools and crash reports for easier identification.
  ///   - stackSize: The stack size in bytes of the executor's background thread, or `nil` to use the
  ///     platform's default thread stack size. Must be greater than 0. The value is rounded up to a multiple
  ///     of the page size and to at least 128 KiB, or the platform's minimum thread stack size if larger.
  public init(name: String, stackSize: Int? = nil) {
    self.pThreadExecutor = unsafe PThreadExecutor(
      name: name,
      stackSize: stackSize,
      serialExecutor: self.asUnownedSerialExecutor(),
      taskExecutor: nil
    )
  }

  /// Creates a new platform-native serial executor.
  ///
  /// This method creates a serial executor backed by a dedicated pthread and ensures proper
  /// thread lifecycle management. The executor's thread will be automatically stopped and
  /// joined when the body closure completes, ensuring no thread leaks.
  ///
  /// - Parameters:
  ///   - name: The name assigned to the executor's background thread.
  ///   - stackSize: The stack size in bytes of the executor's background thread, or `nil` to use the
  ///     platform's default thread stack size. Must be greater than 0. The value is rounded up to a multiple
  ///     of the page size and to at least 128 KiB, or the platform's minimum thread stack size if larger.
  ///   - ioBackend: The mechanism that the executor's thread waits for events and performs its I/O with.
  ///   - body: A closure that gets access to the serial executor for the duration of execution.
  /// - Returns: The value returned by the body closure.
  public nonisolated(nonsending) static func withExecutor<Return, Failure: Error>(
    name: String,
    stackSize: Int? = nil,
    ioBackend: PThreadIOBackend = .platformDefault,
    body: (PThreadSerialExecutor) async throws(Failure) -> Return
  ) async throws(Failure) -> Return {
    do {
      return try await unsafe self._withExecutor(
        name: name,
        stackSize: stackSize,
        serialExecutor: nil,
        ioBackend: ioBackend,
        body: body
      )
    } catch {
      throw error as! Failure
    }
  }

  // For some reason using typed throws here trips over the compiler
  // and it is not able to reason that the thrown error inside asyncDo is a Failure
  internal nonisolated(nonsending) static func _withExecutor<Return>(
    name: String,
    stackSize: Int? = nil,
    serialExecutor: UnownedSerialExecutor?,
    ioBackend: PThreadIOBackend = .platformDefault,
    body: (PThreadSerialExecutor) async throws -> Return
  ) async rethrows -> Return {
    let executor = PThreadSerialExecutor()
    executor.pThreadExecutor = unsafe PThreadExecutor(
      name: name,
      stackSize: stackSize,
      serialExecutor: serialExecutor ?? executor.asUnownedSerialExecutor(),
      taskExecutor: nil,
      ioBackend: ioBackend
    )

    return try await asyncDo {
      try await body(executor)
    } finally: {
      executor.pThreadExecutor.shutdown()
    }
  }

  public func enqueue(_ job: consuming ExecutorJob) {
    self.pThreadExecutor.enqueue(job)
  }
}

#if !canImport(Darwin)
@_spi(ExperimentalScheduling) extension PThreadSerialExecutor: SchedulingExecutor {
  @_spi(ExperimentalScheduling) public var asSchedulingExecutor: (any SchedulingExecutor)? {
    return self
  }

  public func enqueue<C: Clock>(
    _ job: consuming ExecutorJob,
    at instant: C.Instant,
    tolerance: C.Duration?,
    clock: C
  ) {
    self.pThreadExecutor.enqueue(job, at: instant, tolerance: tolerance, clock: clock)
  }
}
#endif

#if ExperimentalIO
@available(anyAppleOS 27.0, *)
#else
@available(macOS 15.0, iOS 18.0, watchOS 11.0, tvOS 18.0, visionOS 2.0, *)
#endif
extension PThreadSerialExecutor: CustomStringConvertible {
  public var description: String {
    "PThreadSerialExecutor(\(self.pThreadExecutor.threadDescription))"
  }
}
#endif
