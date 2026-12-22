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
@_spi(ExperimentalScheduling) @_spi(ConcurrencyExecutors) @_spi(ExperimentalCustomExecutors) import _Concurrency
import Dispatch

import CPlatformExecutors

#if canImport(Darwin)
import Darwin
#elseif os(Windows)
import WinSDK
#endif
#if canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#elseif canImport(Android)
import Android
#endif

/// The bit of a raw Dispatch time that selects the monotonic clock.
private let dispatchMonotonicTimeMask: UInt64 = 1 << 63

/// The raw Dispatch times from this value up are wall clock times or `DISPATCH_TIME_FOREVER`.
private let dispatchTimeMaxValue: UInt64 = (1 << 62) - 1

#if canImport(Darwin)
/// The timebase that converts nanoseconds to the ticks of the Mach clocks.
private let machTimebase: mach_timebase_info_data_t = {
  var timebase = mach_timebase_info_data_t()
  unsafe mach_timebase_info(&timebase)
  return timebase
}()
#endif

extension Duration {
  /// The duration in nanoseconds. A negative duration gives zero and a duration that does not fit gives `UInt64.max`.
  fileprivate var saturatedNanoseconds: UInt64 {
    let (seconds, attoseconds) = self.components
    guard seconds >= 0, attoseconds >= 0 else {
      return 0
    }
    let (secondsInNanoseconds, overflow) = UInt64(seconds).multipliedReportingOverflow(by: 1_000_000_000)
    let (nanoseconds, overflow2) = secondsInNanoseconds.addingReportingOverflow(
      UInt64(attoseconds / 1_000_000_000)
    )
    return overflow || overflow2 ? UInt64.max : nanoseconds
  }
}

/// Returns the raw Dispatch time of the monotonic clock that is a number of nanoseconds after now.
private func monotonicDispatchTime(afterNanoseconds delay: UInt64) -> DispatchTime {
  #if canImport(Darwin)
  // On Apple platforms the raw value counts the ticks of `mach_continuous_time`.
  let now = mach_continuous_time()
  let (product, overflow) = delay.multipliedReportingOverflow(by: UInt64(machTimebase.denom))
  let delayTicks = overflow ? UInt64.max : product / UInt64(machTimebase.numer)
  #elseif os(Windows)
  // On Windows the raw value counts nanoseconds of the interrupt time, which has a unit of 100 ns.
  var interruptTime: ULONGLONG = 0
  unsafe QueryInterruptTimePrecise(&interruptTime)
  let now = UInt64(interruptTime) &* 100
  let delayTicks = delay
  #else
  // On the other platforms the raw value counts nanoseconds of the clock that `ContinuousClock` reads.
  #if os(Linux) || os(Android)
  let clock = CLOCK_BOOTTIME
  #else
  let clock = CLOCK_MONOTONIC
  #endif
  var timespec = timespec()
  unsafe clock_gettime(clock, &timespec)
  let now = UInt64(timespec.tv_sec) &* 1_000_000_000 &+ UInt64(timespec.tv_nsec)
  let delayTicks = delay
  #endif
  let (deadline, overflow2) = now.addingReportingOverflow(delayTicks)
  guard !overflow2, deadline < dispatchTimeMaxValue else {
    return .distantFuture
  }
  // `DispatchTime` has no public initializer for a raw value. Its only stored property is the raw value.
  return unsafe unsafeBitCast(deadline | dispatchMonotonicTimeMask, to: DispatchTime.self)
}

/// Returns the Dispatch time of the uptime clock that is a number of nanoseconds after now.
///
/// The uptime clock of Dispatch is the clock of `SuspendingClock`.
private func uptimeDispatchTime(afterNanoseconds delay: UInt64) -> DispatchTime {
  let (deadline, overflow) = DispatchTime.now().uptimeNanoseconds.addingReportingOverflow(delay)
  guard !overflow, deadline < dispatchTimeMaxValue else {
    return .distantFuture
  }
  return DispatchTime(uptimeNanoseconds: deadline)
}

/// Returns the raw Dispatch time of an instant of the continuous or the suspending clock: now plus the time until
/// the instant.
@available(macOS 9999, iOS 9999, watchOS 9999, tvOS 9999, visionOS 9999, *)
private func dispatchTime<C: Clock>(for instant: C.Instant, clock: C) -> UInt64 {
  if let instant = instant as? ContinuousClock.Instant {
    return monotonicDispatchTime(afterNanoseconds: ContinuousClock.now.duration(to: instant).saturatedNanoseconds)
      .rawValue
  } else if let instant = instant as? SuspendingClock.Instant {
    return uptimeDispatchTime(afterNanoseconds: SuspendingClock.now.duration(to: instant).saturatedNanoseconds)
      .rawValue
  }
  fatalError("Sorry, cannot schedule on an unknown clock")
}

/// Enqueues a job at an instant of the continuous or the suspending clock, as `swift_dispatchEnqueueWithDeadline`.
///
/// - Parameters:
///   - tolerance: The leeway of a timer source, or `nil` to use `dispatch_after_f` and the default leeway of Dispatch.
@available(macOS 9999, iOS 9999, watchOS 9999, tvOS 9999, visionOS 9999, *)
internal func _dispatchEnqueue<C: Clock>(
  _ job: UnownedJob,
  at instant: C.Instant,
  tolerance: C.Duration?,
  clock: C,
  target: DispatchJobTarget
) {
  let deadline = dispatchTime(for: instant, clock: clock)
  guard let tolerance else {
    _dispatchEnqueue(job, after: deadline, target: target)
    return
  }
  guard let tolerance = tolerance as? Duration else {
    fatalError("Sorry, cannot schedule on an unknown clock")
  }
  _dispatchEnqueue(job, after: deadline, leeway: tolerance.saturatedNanoseconds, target: target)
}
#endif
