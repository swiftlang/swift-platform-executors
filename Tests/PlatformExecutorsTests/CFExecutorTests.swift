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

#if canImport(Darwin)

import CoreFoundation
import Darwin
import Testing
@_spi(ExperimentalScheduling) @_spi(ConcurrencyExecutors) @_spi(ExperimentalCustomExecutors) import _Concurrency
@_spi(ExperimentalScheduling) @_spi(ConcurrencyExecutors) @_spi(ExperimentalCustomExecutors) import PlatformExecutors

@Suite
struct CFExecutorTests {
  @Test
  @available(macOS 9999, iOS 9999, watchOS 9999, tvOS 9999, visionOS 9999, *)
  func factoryUsesTheCFExecutorsIfTheProcessLoadedCoreFoundation() throws {
    let path = "/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation"
    try #require(unsafe dlopen(path, RTLD_NOLOAD) != nil)

    #expect(PlatformExecutorFactory.mainExecutor is CFMainExecutor)
    #expect(PlatformExecutorFactory.defaultExecutor is CFTaskExecutor)
  }

  @Test
  @MainActor
  @available(macOS 9999, iOS 9999, watchOS 9999, tvOS 9999, visionOS 9999, *)
  func mainExecutorRunsTheMainRunLoopUntilItStops() throws {
    let executor = CFMainExecutor()
    // Run twice, to make sure that the executor can run again after it stopped.
    for _ in 0..<2 {
      var fired = false
      let timer = CFRunLoopTimerCreateWithHandler(nil, CFAbsoluteTimeGetCurrent() + 0.05, 0, 0, 0) { _ in
        fired = true
        executor.stop()
      }
      CFRunLoopAddTimer(CFRunLoopGetMain(), timer, .defaultMode)

      try executor.run()

      #expect(fired)
    }
  }
}

#endif
