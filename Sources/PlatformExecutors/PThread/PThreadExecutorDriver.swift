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

#if os(Linux) || os(Android) || os(FreeBSD) || canImport(Darwin) || os(WASI)

/// A driver that performs the I/O of a ``PThreadExecutor``.
///
/// A driver is installed on an executor with ``PThreadExecutor/installDriver(_:)`` and runs on the
/// executor's thread. When a driver is installed, the executor's run loop waits through the driver
/// instead of waiting on the executor's selector directly, and hands it the work that other threads
/// submitted.
///
/// ## Threading
///
/// Every requirement is only ever called on the executor's thread. A driver must not call back into
/// the executor from ``wait(strategy:selector:)``.
@available(macOS 15.0, iOS 18.0, watchOS 11.0, tvOS 18.0, visionOS 2.0, *)
package protocol PThreadExecutorDriver: AnyObject, Sendable {
  /// Waits until the executor has to run again.
  ///
  /// This is called on the executor's thread, once per outer tick, instead of the selector's plain
  /// wait. It returns when the wakeup handle is signalled or the deadline passes. A readiness based
  /// driver waits on the passed in selector, so the executor's timers keep working. Must not call
  /// back into the executor.
  ///
  /// - Parameters:
  ///   - strategy: How long to wait for work to become available.
  ///   - selector: The selector of the executor's thread.
  func wait(strategy: IOWaitStrategy, selector: inout PlatformSelector) throws

  /// Resumes the completions that ``wait(strategy:selector:)`` collected.
  ///
  /// This is called on the executor's thread, right after ``wait(strategy:selector:)``, with no
  /// access to the executor's thread bound state held, so tasks that are resumed inline can submit
  /// again.
  func resumeCompletions()

  /// Takes the work that other threads submitted since the last tick.
  ///
  /// This is called on the executor's thread, inside the executor's lock, in the tick after a
  /// request was made through ``PThreadExecutor/withLockRequestingDriverTick(_:)``.
  func takeSubmittedWorkLocked()

  /// Applies the work that ``takeSubmittedWorkLocked()`` took.
  ///
  /// This is called on the executor's thread, after the executor's lock is released.
  func applySubmittedWork()
}

/// State that extends a ``PThreadTaskExecutor``, installed with
/// ``PThreadTaskExecutor/extensionState(_:)``.
@available(macOS 15.0, iOS 18.0, watchOS 11.0, tvOS 18.0, visionOS 2.0, *)
package protocol PThreadTaskExecutorExtension: AnyObject, Sendable {
  /// Shuts the extension down, releasing the resources it holds.
  func shutdown()
}

#endif
