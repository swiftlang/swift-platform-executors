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

/// This wrapper primarly exists since we need to call the `runSynchronously`
/// with the ``PlatformSerialExecutor`` for the tracking to work correctly.
@available(macOS 9999, iOS 9999, watchOS 9999, tvOS 9999, visionOS 9999, *)
@safe
package final class DispatchSerialExecutor: SerialExecutor, @unchecked Sendable {
  private let queue: OwnedDispatchQueue
  private let serialExecutor: UnownedSerialExecutor

  package init(name: String, serialExecutor: UnownedSerialExecutor) {
    self.queue = OwnedDispatchQueue(label: name, concurrent: false)
    unsafe self.serialExecutor = unsafe serialExecutor
  }

  /// Passes the job to `dispatch_async_f`. The job runs isolated to the serial executor of the initializer.
  package func enqueue(_ job: consuming ExecutorJob) {
    unsafe _dispatchEnqueue(UnownedJob(job), on: self.queue.queue, runningOn: self.serialExecutor)
  }
}

#endif
