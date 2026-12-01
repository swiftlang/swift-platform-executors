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

#if ExperimentalIO && !os(WASI)
#if os(Linux) || os(Android) || os(FreeBSD) || canImport(Darwin)
import PlatformExecutors
@_spi(ExperimentalScheduling) @_spi(ConcurrencyExecutors) @_spi(ExperimentalCustomExecutors) import _Concurrency
import _AsyncIOCore
@_spi(SplitContinuation) import _Concurrency

#if canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#elseif canImport(Darwin)
import Darwin
#endif

@available(anyAppleOS 27.0, *)
extension PThreadExecutor {
  /// The event loop that performs this executor's I/O.
  ///
  /// If no event loop is installed yet, for example because the executor was created without
  /// a mechanism, one with the platform's default mechanism is installed. This works from any
  /// thread: the first event loop wins and the executor's thread takes it over on its next tick.
  internal var ioEventLoop: PThreadIOEventLoop {
    // Only the I/O layer installs drivers.
    if let installedDriver = self.installedDriver {
      return unsafe unsafeDowncast(installedDriver, to: PThreadIOEventLoop.self)
    }
    self.installIOEventLoopIfNeeded(.platformDefault)
    return unsafe unsafeDowncast(self.installedDriver!, to: PThreadIOEventLoop.self)
  }
}

@available(anyAppleOS 27.0, *)
extension PThreadExecutor {
  /// What an in-flight operation resumes when its result arrives.
  internal enum Resumption: ~Copyable {
    /// Resumes with a connected socket.
    case connection(Continuation<TCPConnection, IOError>, socket: CInt)

    /// Resumes with the connection that an accept produced.
    case acceptedConnection(Continuation<TCPConnection, IOError>)

    /// Resumes with the number of bytes that a read or a write transferred.
    case byteCount(Continuation<Int, IOError>)

    /// Resumes with void, so the result only reports whether the operation succeeded.
    case void(Continuation<Void, IOError>)

    /// Resumes the continuation with the result that the backend reported
    ///
    /// - Parameters:
    ///   - result: The result that the backend reported.
    ///   - resumer: The resumer that offers the current thread to the resumed task.
    internal consuming func resume(
      with result: Result<Int, IOError>,
      using resumer: ContinuationResumer
    ) {
      switch consume self {
      case .connection(let continuation, let socket):
        switch result {
        case .success:
          resumer.resumeConnection(
            continuation,
            .success(TCPConnection(fileDescriptor: socket))
          )
        case .failure(let error):
          try? SocketSyscall.close(socket)
          resumer.resumeConnection(continuation, .failure(error))
        }

      case .acceptedConnection(let continuation):
        switch result {
        case .success(let fileDescriptor):
          resumer.resumeConnection(
            continuation,
            .success(TCPConnection(fileDescriptor: CInt(fileDescriptor)))
          )
        case .failure(let error):
          resumer.resumeConnection(continuation, .failure(error))
        }

      case .byteCount(let continuation):
        resumer.resumeByteCount(continuation, result)

      case .void(let continuation):
        resumer.resumeVoid(continuation, result.map { _ in () })
      }
    }

    /// Resumes the continuation with the result that the backend reported.
    internal consuming func resume(with result: Result<Int, IOError>) {
      switch consume self {
      case .connection(let continuation, let socket):
        switch result {
        case .success:
          continuation.resume(returning: TCPConnection(fileDescriptor: socket))
        case .failure(let error):
          // We created the socket so we have to close it
          // TODO: In the future with io_uring we need to go through the backend
          // since io_uring should create the socket with `IORING_OP_SOCKET`.
          try? SocketSyscall.close(socket)
          continuation.resume(throwing: error)
        }

      case .acceptedConnection(let continuation):
        switch result {
        case .success(let fileDescriptor):
          continuation.resume(
            returning: TCPConnection(fileDescriptor: CInt(fileDescriptor))
          )
        case .failure(let error):
          continuation.resume(throwing: error)
        }

      case .byteCount(let continuation):
        continuation.resume(with: result)

      case .void(let continuation):
        switch result {
        case .success:
          continuation.resume()
        case .failure(let error):
          continuation.resume(throwing: error)
        }
      }
    }
  }
}

@available(anyAppleOS 27.0, *)
extension PThreadExecutor {
  /// Resumes continuations, offering the current thread to the resumed tasks.
  internal struct ContinuationResumer {
    /// Resumes a continuation that produces a connection.
    let resumeConnection: (consuming Continuation<TCPConnection, IOError>, Result<TCPConnection, IOError>) -> Void

    /// Resumes a continuation that produces a number of bytes.
    let resumeByteCount: (consuming Continuation<Int, IOError>, Result<Int, IOError>) -> Void

    /// Resumes a continuation that only reports whether its operation succeeded.
    let resumeVoid: (consuming Continuation<Void, IOError>, Result<Void, IOError>) -> Void

    /// Creates a resumer whose resumed tasks run inline if they run on the given task executor.
    init(taskExecutor: UnownedTaskExecutor) {
      self.resumeConnection = { continuation, result in
        unsafe continuation.resumeSynchronously(with: result, on: taskExecutor)
      }
      self.resumeByteCount = { continuation, result in
        unsafe continuation.resumeSynchronously(with: result, on: taskExecutor)
      }
      self.resumeVoid = { continuation, result in
        unsafe continuation.resumeSynchronously(with: result, on: taskExecutor)
      }
    }

    /// Creates a resumer whose resumed tasks run inline if they are isolated to the given serial executor.
    init(serialExecutor: UnownedSerialExecutor) {
      self.resumeConnection = { continuation, result in
        unsafe continuation.resumeSynchronously(with: result, isolatedTo: serialExecutor)
      }
      self.resumeByteCount = { continuation, result in
        unsafe continuation.resumeSynchronously(with: result, isolatedTo: serialExecutor)
      }
      self.resumeVoid = { continuation, result in
        unsafe continuation.resumeSynchronously(with: result, isolatedTo: serialExecutor)
      }
    }
  }

  /// Returns a resumer that offers the current thread to resumed tasks that run on ``executionContext``.
  internal func makeContinuationResumer() -> ContinuationResumer {
    switch self.executionContext {
    case .thisExecutor:
      return unsafe ContinuationResumer(taskExecutor: self.asUnownedTaskExecutor())
    case .task(let taskExecutor):
      return unsafe ContinuationResumer(taskExecutor: taskExecutor)
    case .serial(let serialExecutor):
      return unsafe ContinuationResumer(serialExecutor: serialExecutor)
    }
  }
}

// ==== -----------------------------------------------------------------------
// MARK: Performing operations

@available(anyAppleOS 27.0, *)
extension PThreadExecutor {
  /// Performs the operation and awaits its result.
  ///
  /// - Important: Every pointer in the operation has to stay valid until this method returns.
  ///
  /// - Parameters:
  ///   - operation: The operation to perform.
  ///   - resumption: Returns what to resume with the given continuation once the operation completes.
  /// - Returns: The result of the operation.
  internal nonisolated(nonsending) func perform<Success: ~Copyable>(
    _ operation: IOOperation,
    resumption: (consuming Continuation<Success, IOError>) -> Resumption
  ) async throws(IOError) -> Success {
    try await withContinuation(
      of: Success.self,
      throwing: IOError.self
    ) { (continuation, waiter) async throws(IOError) -> Success in
      let eventLoop = self.ioEventLoop
      let priority = Task.currentPriority
      guard let id = unsafe eventLoop.submit(operation, resuming: resumption(continuation)) else {
        // The operation completed synchronously, so there is nothing
        // to cancel and no reason to install the handlers.
        return try await waiter.wait()
      }
      let escalate: @Sendable (TaskPriority, TaskPriority) -> Void = { _, newPriority in
        // The handler also runs once when the wait starts, with the priority that the task has then.
        guard newPriority > priority else { return }
        eventLoop.escalatePriority(of: id, to: newPriority)
      }
      if unsafe operation.ignoresCancellation {
        // The operation runs to completion, so it needs no cancellation handler.
        return try await waiter.wait(onPriorityEscalated: escalate)
      }
      return try await waiter.wait(onCancel: { _ in eventLoop.cancel(id) }, onPriorityEscalated: escalate)
    }
  }
}
#endif
#endif
