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
public import PlatformExecutors

@available(macOS 15.0, iOS 18.0, watchOS 11.0, tvOS 18.0, visionOS 2.0, *)
extension PThreadExecutor {
  /// Creates a new platform-native task executor that performs its I/O with the given mechanism.
  ///
  /// This method creates a task executor backed by a dedicated pthread and ensures proper
  /// thread lifecycle management. The executor's thread will be automatically stopped and
  /// joined when the body closure completes, ensuring no thread leaks.
  ///
  /// - Parameters:
  ///   - name: The name assigned to the executor's background thread.
  ///   - stackSize: The stack size in bytes of the executor's background thread, or `nil` to use the
  ///     platform's default thread stack size. Must be greater than 0. The value is rounded up to a multiple
  ///     of the page size and to at least 128 KiB, or the platform's minimum thread stack size if larger.
  ///   - ioBackend: The mechanism that the executor's thread waits for events and performs its I/O with.
  ///   - body: A closure that gets access to the task executor for the duration of execution.
  /// - Returns: The value returned by the body closure.
  @available(anyAppleOS 27.0, *)
  package nonisolated(nonsending) static func withExecutor<Return, Failure: Error>(
    name: String,
    stackSize: Int? = nil,
    ioBackend: PThreadIOBackend = .platformDefault,
    body: (PThreadExecutor) async throws(Failure) -> Return
  ) async throws(Failure) -> Return {
    do {
      return try await unsafe self._withExecutor(
        name: name,
        stackSize: stackSize,
        taskExecutor: nil,
        serialExecutor: nil,
        configure: { executor in
          // The driver is installed before the body runs, so a mechanism that is
          // not available traps here and not on the first operation.
          executor.installIOEventLoopIfNeeded(ioBackend)
        },
        body: body
      )
    } catch {
      throw error as! Failure
    }
  }
}

@available(macOS 15.0, iOS 18.0, watchOS 11.0, tvOS 18.0, visionOS 2.0, *)
extension PThreadTaskExecutor {
  /// Creates a new platform-native pooled task executor that performs its I/O with the given mechanism.
  ///
  /// This method creates a pool of executors backed by dedicated pthreads and ensures proper
  /// thread lifecycle management. All executor threads will be automatically stopped and
  /// joined when the body closure completes, ensuring no thread leaks.
  ///
  /// - Parameters:
  ///   - name: The base name for the executor pool. Each thread will be named `"<name>-<index>"`.
  ///   - poolSize: The number of executors in the pool. Must be greater than 0.
  ///     If `nil` is passed then the systems available core count will be used. Defaults to `nil`.
  ///   - stackSize: The stack size in bytes of each thread in the pool, or `nil` to use the platform's default
  ///     thread stack size. Must be greater than 0. The value is rounded up to a multiple of the page size and
  ///     to at least 128 KiB, or the platform's minimum thread stack size if larger.
  ///   - ioBackend: The mechanism that the threads of the pool wait for events and perform their I/O with.
  ///   - blockingPoolSize: The number of threads that perform file operations with blocking syscalls.
  ///     If `nil` is passed then the pool size will be used.
  ///   - body: A closure that gets access to the pooled task executor for the duration of execution.
  /// - Returns: The value returned by the body closure.
  @available(anyAppleOS 27.0, *)
  public nonisolated(nonsending) static func withExecutor<Return, Failure: Error>(
    name: String,
    poolSize: Int? = nil,
    stackSize: Int? = nil,
    ioBackend: PThreadIOBackend = .platformDefault,
    blockingPoolSize: Int? = nil,
    body: (PThreadTaskExecutor) async throws(Failure) -> Return
  ) async throws(Failure) -> Return {
    do {
      return try await unsafe self._withExecutor(
        name: name,
        poolSize: poolSize,
        stackSize: stackSize,
        taskExecutor: nil,
        configure: { executor in
          // The drivers are installed before the body runs, so a mechanism that is
          // not available traps here and not on the first operation.
          executor.configureIO(ioBackend: ioBackend, blockingPoolSize: blockingPoolSize)
        },
        body: body
      )
    } catch {
      throw error as! Failure
    }
  }
}

@available(macOS 15.0, iOS 18.0, watchOS 11.0, tvOS 18.0, visionOS 2.0, *)
extension PThreadSerialExecutor {
  /// Creates a new platform-native serial executor that performs its I/O with the given mechanism.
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
  @available(anyAppleOS 27.0, *)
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
        configure: { executor in
          // The driver is installed before the body runs, so a mechanism that is
          // not available traps here and not on the first operation.
          executor.pThreadExecutor.installIOEventLoopIfNeeded(ioBackend)
        },
        body: body
      )
    } catch {
      throw error as! Failure
    }
  }
}
#endif
#endif
