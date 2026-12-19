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

#if canImport(Darwin) || ((os(Linux) || os(Android) || os(FreeBSD) || os(OpenBSD) || os(Windows)) && canImport(Dispatch))

@_spi(ExperimentalScheduling) @_spi(ConcurrencyExecutors) @_spi(ExperimentalCustomExecutors) import _Concurrency
import Dispatch

@available(macOS 9999, iOS 9999, watchOS 9999, tvOS 9999, visionOS 9999, *)
package class DispatchMainExecutor: MainExecutor, @unchecked Sendable {
  var threaded = false

  package init() {}

  package func run() throws {
    if self.threaded {
      fatalError("DispatchMainExecutor does not support recursion")
    }

    self.threaded = true
    _dispatchMain()
  }

  package func stop() {
    fatalError("DispatchMainExecutor cannot be stopped")
  }

  package func enqueue(_ job: consuming ExecutorJob) {
    _dispatchEnqueueMain(_Concurrency.UnownedJob(job))
  }

  package func checkIsolated() {
    _dispatchAssertMainQueue()
  }
}

@available(macOS 9999, iOS 9999, watchOS 9999, tvOS 9999, visionOS 9999, *)
extension DispatchMainExecutor: SchedulingExecutor {
  package var asSchedulingExecutor: (any SchedulingExecutor)? {
    return self
  }

  /// Runs the job on the main queue at the instant.
  package func enqueue<C: Clock>(
    _ job: consuming ExecutorJob,
    at instant: C.Instant,
    tolerance: C.Duration?,
    clock: C
  ) {
    _dispatchEnqueue(UnownedJob(job), at: instant, tolerance: tolerance, clock: clock, target: .main)
  }
}

#endif
