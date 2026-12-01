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

@_spi(ExperimentalScheduling) @_spi(ConcurrencyExecutors) @_spi(ExperimentalCustomExecutors) import _Concurrency

/// A main executor for a platform without an executor implementation.
@available(macOS 9999, iOS 9999, watchOS 9999, tvOS 9999, visionOS 9999, *)
@_spi(ExperimentalCustomExecutors)
public final class UnimplementedMainExecutor: MainExecutor, @unchecked Sendable {
  public init() {}

  public func run() throws {
    fatalError("There is no executor implementation active")
  }

  public func stop() {
    fatalError("There is no executor implementation active")
  }

  public func enqueue(_ job: consuming ExecutorJob) {
    fatalError("There is no executor implementation active")
  }

  public var isMainExecutor: Bool { true }

  public func checkIsolated() {}
}

/// A task executor for a platform without an executor implementation.
@available(macOS 9999, iOS 9999, watchOS 9999, tvOS 9999, visionOS 9999, *)
@_spi(ExperimentalCustomExecutors)
public final class UnimplementedTaskExecutor: TaskExecutor, @unchecked Sendable {
  public init() {}

  public func enqueue(_ job: consuming ExecutorJob) {
    fatalError("There is no executor implementation active")
  }

  public var isMainExecutor: Bool { false }
}
