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

#if os(Linux) || canImport(Darwin)

import Testing
@_spi(ExperimentalScheduling) @_spi(ConcurrencyExecutors) @_spi(ExperimentalCustomExecutors) import _Concurrency
@_spi(ExperimentalScheduling) @_spi(ConcurrencyExecutors) @_spi(ExperimentalCustomExecutors) import PlatformExecutors

@Suite
struct UnimplementedExecutorTests {
  enum Operation: CaseIterable, Codable, Sendable {
    case mainEnqueue
    case mainRun
    case mainStop
    case taskEnqueue
  }

  @Test(arguments: Operation.allCases)
  @available(macOS 9999, iOS 9999, watchOS 9999, tvOS 9999, visionOS 9999, *)
  func operationsTrap(operation: Operation) async {
    await #expect(processExitsWith: .failure) { [operation] in
      switch operation {
      case .mainEnqueue:
        UnimplementedMainExecutor().enqueue(createJob(priority: .medium) {})
      case .mainRun:
        try UnimplementedMainExecutor().run()
      case .mainStop:
        UnimplementedMainExecutor().stop()
      case .taskEnqueue:
        UnimplementedTaskExecutor().enqueue(createJob(priority: .medium) {})
      }
    }
  }

  @Test
  @available(macOS 9999, iOS 9999, watchOS 9999, tvOS 9999, visionOS 9999, *)
  func mainExecutorIsTheMainExecutorAndAcceptsEachIsolationCheck() {
    let executor = UnimplementedMainExecutor()
    executor.checkIsolated()
    #expect(executor.isMainExecutor)
    #expect(!UnimplementedTaskExecutor().isMainExecutor)
  }
}

#endif
