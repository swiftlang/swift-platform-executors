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

#if os(Linux) || os(FreeBSD) || canImport(Darwin) || os(Windows)

import Testing
@_spi(ExperimentalScheduling) @_spi(ConcurrencyExecutors) @_spi(ExperimentalCustomExecutors) import _Concurrency
@_spi(ExperimentalScheduling) @_spi(ConcurrencyExecutors) @_spi(ExperimentalCustomExecutors) import PlatformExecutors
import PlatformExecutorsTestSupport

@Suite
struct PlatformExecutorTests {
  @Test()
  @available(SwiftStdlib 6.5, *)
  func test() async throws {
    await PlatformExecutorFactory.withTaskExecutor(name: "Test") { executor in
      #expect(await ExecutorFixture.test(executor: executor))
    }
    await PlatformExecutorFactory.withSerialExecutor(name: "Test") { executor in
      #expect(await ExecutorFixture.test(executor: executor))
    }
  }
}

#endif
