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

#if canImport(Darwin) || ((os(Linux) || os(Android) || os(FreeBSD) || os(OpenBSD) || os(Windows)) && canImport(Dispatch))

import Dispatch
import Synchronization
import Testing
@_spi(ExperimentalScheduling) @_spi(ConcurrencyExecutors) @_spi(ExperimentalCustomExecutors) import _Concurrency
@_spi(ExperimentalScheduling) @_spi(ConcurrencyExecutors) @_spi(ExperimentalCustomExecutors) import PlatformExecutors

@Suite
struct DispatchExecutorTests {
  @Test
  @available(macOS 9999, iOS 9999, watchOS 9999, tvOS 9999, visionOS 9999, *)
  func globalTaskExecutor() async {
    #expect(await ExecutorFixture.test(executor: DispatchGlobalTaskExecutor()))
  }

  @Test(arguments: [ScheduledClock.continuous, .suspending])
  @available(macOS 9999, iOS 9999, watchOS 9999, tvOS 9999, visionOS 9999, *)
  func globalTaskExecutorRunsJobsWithToleranceNotBeforeTheDeadline(clock: ScheduledClock) async {
    let executor = DispatchGlobalTaskExecutor()
    let delay = Duration.milliseconds(50)
    let actualDelay = await clock.measure { job in
      clock.enqueue(job, on: executor, after: delay, tolerance: .milliseconds(10))
    }
    #expect(actualDelay >= delay)
    #expect(actualDelay < delay + .seconds(1))
  }

  @Test(arguments: [ScheduledClock.continuous, .suspending], [nil, Duration.milliseconds(10)])
  @available(macOS 9999, iOS 9999, watchOS 9999, tvOS 9999, visionOS 9999, *)
  func globalTaskExecutorRunsJobsWhoseDeadlinePassedNow(clock: ScheduledClock, tolerance: Duration?) async {
    let executor = DispatchGlobalTaskExecutor()
    let actualDelay = await clock.measure { job in
      clock.enqueue(job, on: executor, after: .seconds(-10), tolerance: tolerance)
    }
    #expect(actualDelay < .seconds(1))
  }

  @Test(arguments: [ScheduledClock.continuous, .suspending], [nil, Duration.milliseconds(10)])
  @available(macOS 9999, iOS 9999, watchOS 9999, tvOS 9999, visionOS 9999, *)
  func mainExecutorRunsScheduledJobsOnTheMainQueue(clock: ScheduledClock, tolerance: Duration?) async {
    let executor = DispatchMainExecutor()
    let delay = Duration.milliseconds(50)
    let ranOnMainQueue = Mutex(false)
    let actualDelay = await clock.measure(
      { job in clock.enqueue(job, on: executor, after: delay, tolerance: tolerance) },
      body: { ranOnMainQueue.withLock { $0 = DispatchQueue.getSpecific(key: mainQueueKey) == true } }
    )
    #expect(ranOnMainQueue.withLock { $0 })
    #expect(actualDelay >= delay)
  }
}

/// Marks the main queue, so that a job can find out if it runs on it.
private let mainQueueKey: DispatchSpecificKey<Bool> = {
  let key = DispatchSpecificKey<Bool>()
  DispatchQueue.main.setSpecific(key: key, value: true)
  return key
}()

/// A clock that the tests schedule jobs with.
enum ScheduledClock: Sendable, CustomStringConvertible {
  case continuous
  case suspending

  var description: String {
    switch self {
    case .continuous: "continuous"
    case .suspending: "suspending"
    }
  }

  @available(macOS 9999, iOS 9999, watchOS 9999, tvOS 9999, visionOS 9999, *)
  func enqueue(
    _ job: consuming ExecutorJob,
    on executor: some SchedulingExecutor,
    after delay: Duration,
    tolerance: Duration?
  ) {
    switch self {
    case .continuous:
      executor.enqueue(job, after: delay, tolerance: tolerance, clock: ContinuousClock())
    case .suspending:
      executor.enqueue(job, after: delay, tolerance: tolerance, clock: SuspendingClock())
    }
  }

  /// Returns the time from the call of `schedule` until the scheduled job ran `body`.
  @available(macOS 9999, iOS 9999, watchOS 9999, tvOS 9999, visionOS 9999, *)
  func measure(
    _ schedule: (consuming ExecutorJob) -> Void,
    body: @escaping @Sendable () -> Void = {}
  ) async -> Duration {
    let clock = ContinuousClock()
    let start = clock.now
    let end = await withCheckedContinuation { continuation in
      schedule(
        createJob(priority: .medium) {
          body()
          continuation.resume(returning: clock.now)
        }
      )
    }
    return start.duration(to: end)
  }
}

#endif
