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

#if os(Linux) || canImport(Darwin) || os(WASI)

import Synchronization
import Testing
@_spi(ExperimentalScheduling) @_spi(ConcurrencyExecutors) @_spi(ExperimentalCustomExecutors) import _Concurrency
@_spi(ExperimentalScheduling) @_spi(ConcurrencyExecutors) @_spi(ExperimentalCustomExecutors) import PlatformExecutors

@Suite
struct CooperativeExecutorTests {
  @Test
  @available(macOS 9999, iOS 9999, watchOS 9999, tvOS 9999, visionOS 9999, *)
  func fixture() async {
    #expect(await ExecutorFixture.test(executor: CooperativeExecutor()))
  }

  @Test
  @available(macOS 9999, iOS 9999, watchOS 9999, tvOS 9999, visionOS 9999, *)
  func runReturnsWhenNoJobIsLeft() throws {
    let executor = CooperativeExecutor()
    let ran = Mutex(0)
    executor.enqueue(createJob(priority: .medium) { ran.withLock { $0 += 1 } })

    try executor.run()
    try executor.run()

    #expect(ran.withLock { $0 } == 1)
  }

  @Test
  @available(macOS 9999, iOS 9999, watchOS 9999, tvOS 9999, visionOS 9999, *)
  func stopReturnsBeforeAScheduledJobRuns() throws {
    let executor = CooperativeExecutor()
    let ranScheduledJob = Mutex(false)
    executor.enqueue(
      createJob(priority: .medium) { ranScheduledJob.withLock { $0 = true } },
      after: .milliseconds(100),
      clock: .continuous
    )
    executor.enqueue(createJob(priority: .medium) { executor.stop() })

    try executor.run()

    #expect(!ranScheduledJob.withLock { $0 })
  }

  @Test
  @available(macOS 9999, iOS 9999, watchOS 9999, tvOS 9999, visionOS 9999, *)
  func runUntilReturnsWhenTheConditionHolds() throws {
    let executor = CooperativeExecutor()
    let ran = Mutex(0)
    // Each job enqueues the next one, so the run loop always has a job.
    func enqueueNext() {
      executor.enqueue(
        createJob(priority: .medium) {
          ran.withLock { $0 += 1 }
          enqueueNext()
        }
      )
    }
    enqueueNext()

    try executor.runUntil { ran.withLock { $0 } >= 3 }

    #expect(ran.withLock { $0 } == 3)
  }

  @Test
  @available(macOS 9999, iOS 9999, watchOS 9999, tvOS 9999, visionOS 9999, *)
  func scheduledJobsOfBothClocksRunByDeadline() throws {
    let executor = CooperativeExecutor()
    let order = Mutex<[Int]>([])
    executor.enqueue(
      createJob(priority: .medium) { order.withLock { $0.append(3) } },
      after: .milliseconds(60),
      clock: .suspending
    )
    executor.enqueue(
      createJob(priority: .medium) { order.withLock { $0.append(2) } },
      after: .milliseconds(40),
      clock: .continuous
    )
    executor.enqueue(
      createJob(priority: .medium) { order.withLock { $0.append(1) } },
      after: .milliseconds(20),
      clock: .suspending
    )

    try executor.run()

    #expect(order.withLock { $0 } == [1, 2, 3])
  }
}

#endif
