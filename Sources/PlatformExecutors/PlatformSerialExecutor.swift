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

#if !os(WASI) || _runtime(_multithreaded)
/// A platform-native task executor.
@available(macOS 9999, iOS 9999, watchOS 9999, tvOS 9999, visionOS 9999, *)
public final class PlatformSerialExecutor: SerialExecutor {
  #if os(Linux) || os(Android) || os(FreeBSD) || os(WASI)
  typealias Executor = PThreadSerialExecutor
  #elseif canImport(Darwin) || os(OpenBSD)
  typealias Executor = DispatchSerialExecutor
  #elseif os(Windows)
  typealias Executor = Win32ThreadPoolExecutor
  #endif

  // This is implicitly unwrapped and nonisolated(unsafe) since we need create
  // the platform executor first to pass itself as the unowned task executor.
  internal nonisolated(unsafe) var executor: Executor!

  public func enqueue(_ job: consuming ExecutorJob) {
    unsafe self.executor.enqueue(job)
  }
}
#endif
