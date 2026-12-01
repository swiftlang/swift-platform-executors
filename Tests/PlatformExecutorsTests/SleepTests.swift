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

import Testing
@_spi(ExperimentalScheduling) @_spi(ConcurrencyExecutors) @_spi(ExperimentalCustomExecutors) import _Concurrency
@_spi(ExperimentalScheduling) @_spi(ConcurrencyExecutors) @_spi(ExperimentalCustomExecutors) import PlatformExecutors

/// Sleeps on the executors of the package must not end before the requested time.
@Suite
struct SleepTests {
  enum ExecutorKind: String, CaseIterable, Sendable {
    case defaultExecutor
    case platformTaskExecutor
    case platformSerialExecutor
    case dispatchGlobalTaskExecutor
    case dispatchMainExecutor
    #if canImport(Darwin)
    case cfTaskExecutor
    case cfMainExecutor
    #endif
  }

  enum SleepKind: String, CaseIterable, Sendable {
    /// `Task.sleep(for:tolerance:clock:)`.
    case taskSleepForDuration
    /// `Clock.sleep(until:tolerance:)`.
    case clockSleepUntilDeadline
  }

  enum ClockKind: String, CaseIterable, Sendable {
    case continuous
    case suspending
  }

  static let durations: [Duration] = [.microseconds(10), .milliseconds(1), .milliseconds(100)]

  @Test(arguments: ExecutorKind.allCases, SleepKind.allCases)
  @available(macOS 9999, iOS 9999, watchOS 9999, tvOS 9999, visionOS 9999, *)
  func sleepLastsAtLeastTheRequestedTime(executor: ExecutorKind, sleep: SleepKind) async {
    for clock in ClockKind.allCases {
      for tolerance in [nil, Duration.milliseconds(1)] {
        for duration in Self.durations {
          let elapsed = await executor.run {
            await Self.measureSleep(sleep, clock: clock, duration: duration, tolerance: tolerance)
          }
          #expect(
            elapsed >= duration,
            "\(executor) \(sleep) \(clock) tolerance \(String(describing: tolerance)): \(elapsed) < \(duration)"
          )
        }
      }
    }
  }

  /// Sleeps once and returns the time that passed on the clock of the sleep.
  @available(macOS 9999, iOS 9999, watchOS 9999, tvOS 9999, visionOS 9999, *)
  static func measureSleep(
    _ sleep: SleepKind,
    clock: ClockKind,
    duration: Duration,
    tolerance: Duration?
  ) async -> Duration {
    switch clock {
    case .continuous:
      return await Self.measureSleep(sleep, clock: ContinuousClock(), duration: duration, tolerance: tolerance)
    case .suspending:
      return await Self.measureSleep(sleep, clock: SuspendingClock(), duration: duration, tolerance: tolerance)
    }
  }

  @available(macOS 9999, iOS 9999, watchOS 9999, tvOS 9999, visionOS 9999, *)
  static func measureSleep<C: Clock>(
    _ sleep: SleepKind,
    clock: C,
    duration: Duration,
    tolerance: Duration?
  ) async -> Duration where C.Duration == Duration {
    let start = clock.now
    switch sleep {
    case .taskSleepForDuration:
      try? await Task.sleep(for: duration, tolerance: tolerance, clock: clock)
    case .clockSleepUntilDeadline:
      try? await clock.sleep(until: start.advanced(by: duration), tolerance: tolerance)
    }
    return start.duration(to: clock.now)
  }
}

/// An actor that runs a body on a serial executor.
@available(macOS 9999, iOS 9999, watchOS 9999, tvOS 9999, visionOS 9999, *)
private actor SerialExecutorActor {
  let executor: any SerialExecutor

  init(executor: any SerialExecutor) {
    self.executor = executor
  }

  nonisolated var unownedExecutor: UnownedSerialExecutor {
    unsafe self.executor.asUnownedSerialExecutor()
  }

  func run(_ body: @Sendable () async -> Duration) async -> Duration {
    await body()
  }
}

@available(macOS 9999, iOS 9999, watchOS 9999, tvOS 9999, visionOS 9999, *)
extension SleepTests.ExecutorKind {
  /// Runs a body on the executor: with a preference for a task executor, or isolated to an actor of a serial executor.
  func run(_ body: @escaping @Sendable () async -> Duration) async -> Duration {
    switch self {
    case .defaultExecutor:
      return await withTaskExecutorPreference(PlatformExecutorFactory.defaultExecutor) { await body() }
    case .platformTaskExecutor:
      return await PlatformExecutorFactory.withTaskExecutor(name: "SleepTests") { executor in
        await withTaskExecutorPreference(executor) { await body() }
      }
    case .platformSerialExecutor:
      return await PlatformExecutorFactory.withSerialExecutor(name: "SleepTests") { executor in
        await SerialExecutorActor(executor: executor).run(body)
      }
    case .dispatchGlobalTaskExecutor:
      return await withTaskExecutorPreference(DispatchGlobalTaskExecutor()) { await body() }
    case .dispatchMainExecutor:
      return await SerialExecutorActor(executor: DispatchMainExecutor()).run(body)
    #if canImport(Darwin)
    case .cfTaskExecutor:
      return await withTaskExecutorPreference(CFTaskExecutor()) { await body() }
    case .cfMainExecutor:
      return await SerialExecutorActor(executor: CFMainExecutor()).run(body)
    #endif
    }
  }
}

#endif
