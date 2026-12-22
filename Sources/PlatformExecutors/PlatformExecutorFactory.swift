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

@_spi(ExperimentalScheduling) @_spi(ConcurrencyExecutors) @_spi(ExperimentalCustomExecutors) import _Concurrency

#if os(Windows)
/// Provides a reasonable default executor factory for your platform.
@available(macOS 9999, iOS 9999, watchOS 9999, tvOS 9999, visionOS 9999, *)
@_spi(ExperimentalCustomExecutors) public struct PlatformExecutorFactory: ExecutorFactory {
  @_spi(ExperimentalCustomExecutors) public static let mainExecutor: any MainExecutor = Win32EventLoopExecutor(
    isMainExecutor: true
  )
  public static let defaultExecutor: any TaskExecutor = Win32ThreadPoolExecutor()

  /// Creates a new platform-native task executor.
  ///
  /// - Parameters:
  ///   - name: The base name for the executor.
  ///   - poolSize: The suggested number internal executors in the pool. Must be greater than 0.
  ///   Defaults to `nil` which uses a reasonable platform default.
  ///   - body: A closure that gets access to the task executor for the duration of the closure.
  public nonisolated(nonsending) static func withTaskExecutor<Return, Failure: Error>(
    name: String,
    poolSize: Int? = nil,
    body: (PlatformTaskExecutor) async throws(Failure) -> Return
  ) async throws(Failure) -> Return {
    let platformExecutor = PlatformTaskExecutor()
    if let poolSize {
      unsafe platformExecutor.executor = Win32ThreadPoolExecutor(poolSize: poolSize)
    } else {
      unsafe platformExecutor.executor = Win32ThreadPoolExecutor()
    }
    return try await body(platformExecutor)
  }

  /// Creates a new platform-native serial executor .
  ///
  /// - Parameters:
  ///   - name: The base name for the executor.
  ///   - body: A closure that gets access to the serial executor for the duration of the closure.
  public nonisolated(nonsending) static func withSerialExecutor<Return, Failure: Error>(
    name: String,
    body: (PlatformSerialExecutor) async throws(Failure) -> Return
  ) async throws(Failure) -> Return {
    let platformExecutor = PlatformSerialExecutor()
    unsafe platformExecutor.executor = Win32ThreadPoolExecutor(poolSize: 1)
    return try await body(platformExecutor)
  }
}
#elseif canImport(Darwin)
/// Provides a reasonable default executor factory for your platform.
///
/// The executors run the main run loop of CoreFoundation if the process loaded
/// CoreFoundation. Otherwise they run the main queue of Dispatch.
@available(macOS 9999, iOS 9999, watchOS 9999, tvOS 9999, visionOS 9999, *)
@_spi(ExperimentalCustomExecutors) public struct PlatformExecutorFactory: ExecutorFactory {
  @_spi(ExperimentalCustomExecutors) public static let mainExecutor: any MainExecutor =
    CoreFoundation.isPresent ? CFMainExecutor() : DispatchMainExecutor()
  public static let defaultExecutor: any TaskExecutor =
    CoreFoundation.isPresent ? CFTaskExecutor() : DispatchGlobalTaskExecutor()

  /// Creates a new platform-native task executor.
  ///
  /// - Parameters:
  ///   - name: The base name for the executor.
  ///   - poolSize: The suggested number internal executors in the pool. Must be greater than 0.
  ///   Defaults to `nil` which uses a reasonable platform default.
  ///   - body: A closure that gets access to the task executor for the duration of the closure.
  public nonisolated(nonsending) static func withTaskExecutor<Return, Failure: Error>(
    name: String,
    poolSize: Int? = nil,
    body: (PlatformTaskExecutor) async throws(Failure) -> Return
  ) async throws(Failure) -> Return {
    let platformExecutor = PlatformTaskExecutor()
    unsafe platformExecutor.executor = unsafe DispatchTaskExecutor(
      name: name,
      taskExecutor: platformExecutor.asUnownedTaskExecutor()
    )
    return try await body(platformExecutor)
  }

  /// Creates a new platform-native serial executor .
  ///
  /// - Parameters:
  ///   - name: The base name for the executor.
  ///   - body: A closure that gets access to the serial executor for the duration of the closure.
  public nonisolated(nonsending) static func withSerialExecutor<Return, Failure: Error>(
    name: String,
    body: (PlatformSerialExecutor) async throws(Failure) -> Return
  ) async throws(Failure) -> Return {
    let platformExecutor = PlatformSerialExecutor()
    unsafe platformExecutor.executor = unsafe DispatchSerialExecutor(
      name: name,
      serialExecutor: platformExecutor.asUnownedSerialExecutor()
    )
    return try await body(platformExecutor)
  }
}

#elseif os(OpenBSD)
/// Provides a reasonable default executor factory for your platform.
///
/// As in the runtime, the main and the default executor are the Dispatch executors.
@available(macOS 9999, iOS 9999, watchOS 9999, tvOS 9999, visionOS 9999, *)
@_spi(ExperimentalCustomExecutors) public struct PlatformExecutorFactory: ExecutorFactory {
  @_spi(ExperimentalCustomExecutors) public static let mainExecutor: any MainExecutor = DispatchMainExecutor()
  public static let defaultExecutor: any TaskExecutor = DispatchGlobalTaskExecutor()

  /// Creates a new platform-native task executor.
  ///
  /// - Parameters:
  ///   - name: The base name for the executor.
  ///   - poolSize: The suggested number internal executors in the pool. Must be greater than 0.
  ///   Defaults to `nil` which uses a reasonable platform default.
  ///   - body: A closure that gets access to the task executor for the duration of the closure.
  public nonisolated(nonsending) static func withTaskExecutor<Return, Failure: Error>(
    name: String,
    poolSize: Int? = nil,
    body: (PlatformTaskExecutor) async throws(Failure) -> Return
  ) async throws(Failure) -> Return {
    let platformExecutor = PlatformTaskExecutor()
    unsafe platformExecutor.executor = unsafe DispatchTaskExecutor(
      name: name,
      taskExecutor: platformExecutor.asUnownedTaskExecutor()
    )
    return try await body(platformExecutor)
  }

  /// Creates a new platform-native serial executor .
  ///
  /// - Parameters:
  ///   - name: The base name for the executor.
  ///   - body: A closure that gets access to the serial executor for the duration of the closure.
  public nonisolated(nonsending) static func withSerialExecutor<Return, Failure: Error>(
    name: String,
    body: (PlatformSerialExecutor) async throws(Failure) -> Return
  ) async throws(Failure) -> Return {
    let platformExecutor = PlatformSerialExecutor()
    unsafe platformExecutor.executor = unsafe DispatchSerialExecutor(
      name: name,
      serialExecutor: platformExecutor.asUnownedSerialExecutor()
    )
    return try await body(platformExecutor)
  }
}

#elseif os(Linux) || os(Android) || os(FreeBSD)
#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif

/// Provides a reasonable default executor factory for your platform.
///
/// By default the size of the ``defaultExecutor`` is determined by the systems available core count.
/// On Linux this takes into account C1 and C2 group restrictions. Additionally, the size can be customized
/// by setting the `SWIFT_PLATFORM_DEFAULT_EXECUTOR_POOL_SIZE` environment variable.
///
/// The threads that perform blocking file operations for the I/O mechanisms that cannot wait for files are sized
/// to the same number of threads as ``defaultExecutor``. This can be customized by setting the
/// `SWIFT_PLATFORM_DEFAULT_EXECUTOR_BLOCKING_POOL_SIZE` environment variable.
@available(macOS 9999, iOS 9999, watchOS 9999, tvOS 9999, visionOS 9999, *)
@_spi(ExperimentalCustomExecutors) public struct PlatformExecutorFactory: ExecutorFactory {
  @_spi(ExperimentalCustomExecutors) public static let mainExecutor: any MainExecutor = PThreadMainExecutor()
  public static let defaultExecutor: any TaskExecutor = {
    let environment = ProcessInfo.processInfo.environment
    let coreCount =
      environment["SWIFT_PLATFORM_DEFAULT_EXECUTOR_POOL_SIZE"].flatMap { Int($0) } ?? SystemCoreCount.coreCount
    let blockingPoolSize = environment["SWIFT_PLATFORM_DEFAULT_EXECUTOR_BLOCKING_POOL_SIZE"]
      .flatMap { Int($0) }
      .flatMap { $0 > 0 ? $0 : nil }
    return unsafe PThreadTaskExecutor(
      name: "global",
      poolSize: coreCount,
      taskExecutor: nil,
      blockingPoolSize: blockingPoolSize
    )
  }()

  /// Creates a new platform-native task executor.
  ///
  /// - Parameters:
  ///   - name: The base name for the executor.
  ///   - poolSize: The suggested number internal executors in the pool. Must be greater than 0.
  ///   Defaults to `nil` which uses a reasonable platform default.
  ///   - body: A closure that gets access to the task executor for the duration of the closure.
  public nonisolated(nonsending) static func withTaskExecutor<Return, Failure: Error>(
    name: String,
    poolSize: Int? = nil,
    body: (PlatformTaskExecutor) async throws(Failure) -> Return
  ) async throws(Failure) -> Return {
    do {
      do {
        let platformExecutor = PlatformTaskExecutor()
        return try await unsafe PThreadTaskExecutor._withExecutor(
          name: name,
          poolSize: poolSize,
          taskExecutor: platformExecutor.asUnownedTaskExecutor()
        ) { executor in
          unsafe platformExecutor.executor = executor
          return try await body(platformExecutor)
        }
      } catch {
        // This is the only possible error thrown but somehow the compiler trips up
        throw error as! Failure
      }
    }
  }

  /// Creates a new platform-native serial executor .
  ///
  /// - Parameters:
  ///   - name: The base name for the executor.
  ///   - body: A closure that gets access to the serial executor for the duration of the closure.
  public nonisolated(nonsending) static func withSerialExecutor<Return, Failure: Error>(
    name: String,
    body: (PlatformSerialExecutor) async throws(Failure) -> Return
  ) async throws(Failure) -> Return {
    do {
      let platformExecutor = PlatformSerialExecutor()
      return try await unsafe PThreadSerialExecutor._withExecutor(
        name: name,
        serialExecutor: platformExecutor.asUnownedSerialExecutor()
      ) { executor in
        unsafe platformExecutor.executor = executor
        return try await body(platformExecutor)
      }
    } catch {
      // This is the only possible error thrown but somehow the compiler trips up
      throw error as! Failure
    }
  }
}
#elseif os(WASI) && _runtime(_multithreaded)
import WASILibc

/// Provides a reasonable default executor factory for `wasm32-unknown-wasip1-threads`.
///
/// By default the ``defaultExecutor`` uses four threads and the size can be customized by
/// setting the `SWIFT_PLATFORM_DEFAULT_EXECUTOR_POOL_SIZE` environment
/// variable (in the host's WASI environment).
@available(macOS 9999, iOS 9999, watchOS 9999, tvOS 9999, visionOS 9999, *)
@_spi(ExperimentalCustomExecutors) public struct PlatformExecutorFactory: ExecutorFactory {
  @_spi(ExperimentalCustomExecutors) public static let mainExecutor: any MainExecutor = PThreadMainExecutor()
  public static let defaultExecutor: any TaskExecutor = {
    let coreCountEnvironment = unsafe getenv("SWIFT_PLATFORM_DEFAULT_EXECUTOR_POOL_SIZE")
      .map { unsafe String(cString: $0) }
    let coreCount = coreCountEnvironment.flatMap { Int($0) } ?? SystemCoreCount.coreCount
    return unsafe PThreadTaskExecutor(
      name: "global",
      poolSize: coreCount,
      taskExecutor: nil
    )
  }()

  /// Creates a new platform-native task executor.
  ///
  /// - Parameters:
  ///   - name: The base name for the executor.
  ///   - poolSize: The suggested number internal executors in the pool. Must be greater than 0.
  ///   Defaults to `nil` which uses a reasonable platform default.
  ///   - body: A closure that gets access to the task executor for the duration of the closure.
  public nonisolated(nonsending) static func withTaskExecutor<Return, Failure: Error>(
    name: String,
    poolSize: Int? = nil,
    body: (PlatformTaskExecutor) async throws(Failure) -> Return
  ) async throws(Failure) -> Return {
    do {
      let platformExecutor = PlatformTaskExecutor()
      return try await unsafe PThreadTaskExecutor._withExecutor(
        name: name,
        poolSize: poolSize,
        taskExecutor: platformExecutor.asUnownedTaskExecutor()
      ) { executor in
        unsafe platformExecutor.executor = executor
        return try await body(platformExecutor)
      }
    } catch {
      // This is the only possible error thrown but somehow the compiler trips up
      throw error as! Failure
    }
  }

  /// Creates a new platform-native serial executor .
  ///
  /// - Parameters:
  ///   - name: The base name for the executor.
  ///   - body: A closure that gets access to the serial executor for the duration of the closure.
  public nonisolated(nonsending) static func withSerialExecutor<Return, Failure: Error>(
    name: String,
    body: (PlatformSerialExecutor) async throws(Failure) -> Return
  ) async throws(Failure) -> Return {
    do {
      let platformExecutor = PlatformSerialExecutor()
      return try await unsafe PThreadSerialExecutor._withExecutor(
        name: name,
        serialExecutor: platformExecutor.asUnownedSerialExecutor()
      ) { executor in
        unsafe platformExecutor.executor = executor
        return try await body(platformExecutor)
      }
    } catch {
      // This is the only possible error thrown but somehow the compiler trips up
      throw error as! Failure
    }
  }
}
#elseif !_runtime(_multithreaded)
/// Provides the executor factory of a runtime without threads.
@available(macOS 9999, iOS 9999, watchOS 9999, tvOS 9999, visionOS 9999, *)
@_spi(ExperimentalCustomExecutors) public struct PlatformExecutorFactory: ExecutorFactory {
  static let executor = CooperativeExecutor()
  @_spi(ExperimentalCustomExecutors) public static var mainExecutor: any MainExecutor { executor }
  public static var defaultExecutor: any TaskExecutor { executor }
}
#else
/// Provides the executor factory of a platform that has no executor implementation in this package.
///
/// The executors trap when a job is enqueued or the main executor runs.
@available(macOS 9999, iOS 9999, watchOS 9999, tvOS 9999, visionOS 9999, *)
@_spi(ExperimentalCustomExecutors) public struct PlatformExecutorFactory: ExecutorFactory {
  @_spi(ExperimentalCustomExecutors) public static let mainExecutor: any MainExecutor = UnimplementedMainExecutor()
  public static let defaultExecutor: any TaskExecutor = UnimplementedTaskExecutor()
}
#endif
