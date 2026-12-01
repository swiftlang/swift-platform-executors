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

#if ExperimentalIO && !os(WASI)
#if os(Linux) || os(Android) || os(FreeBSD) || canImport(Darwin)

import PlatformExecutors
import _AsyncIOCore

/// The mechanism that a ``PThreadExecutor`` performs its I/O with.
///
/// This connects the executor's event loop with the underlying platform. It allows the platform to use
/// readiness or completion based primitives. A readiness based mechanism layers its operations on the
/// selector of the executor's thread, which is passed to it.
///
/// ## Threading
///
/// ``attempt(_:)`` can be called from any thread. Everything else is only ever called on the
/// executor's thread.
///
/// - Note: Nothing is ever dispatched through this protocol. The event loop will call directly to a
/// backend. The purpose of this protocol is to ensure that all backends provide the same uniform API
@available(macOS 15.0, iOS 18.0, watchOS 11.0, tvOS 18.0, visionOS 2.0, *)
protocol IOBackend: ~Copyable {
  /// Performs the operation if it can be performed without waiting.
  ///
  /// This allows backends to fast-path operations when they are ready i.e. when data is already available.
  ///
  /// - Important: This can be called from any thread.
  ///
  /// - Parameter operation: The operation to perform.
  /// - Returns: The result of the operation, or `nil` if it cannot be performed without waiting.
  static func attempt(_ operation: IOOperation) -> Result<Int, IOError>?

  /// Whether the backend performs file operations.
  static var performsFileOperations: Bool { get }

  /// Submits an operation whose result is reported later.
  ///
  /// - Parameters:
  ///   - operation: The operation to submit.
  ///   - id: The identity to report the result of the operation with.
  ///   - selector: The selector of the executor's thread, which a readiness based backend arms.
  mutating func submit(_ operation: IOOperation, id: IOOperationID, selector: inout PlatformSelector)

  /// Cancels a submitted operation.
  ///
  /// - Important: The operation still reports a result.
  ///
  /// - Parameters:
  ///   - id: The identity of the operation to cancel.
  ///   - selector: The selector of the executor's thread.
  mutating func cancel(_ id: IOOperationID, selector: inout PlatformSelector)

  /// Waits for work to become available and hands over every operation that completed.
  ///
  /// The results are moved into the caller's array rather than reported through a closure. Resuming a submitter
  /// runs its continuation, which is free to submit to this backend again, and a backend cannot be re-entered
  /// while one of its `mutating` methods is on the stack.
  ///
  /// - Parameters:
  ///   - strategy: How long to wait for work to become available.
  ///   - selector: The selector of the executor's thread, which a readiness based backend waits on.
  ///     A completion based backend waits on its own queue and ignores the selector.
  ///   - completions: The array to move the results into. It has to be empty.
  mutating func wait(
    strategy: IOWaitStrategy,
    selector: inout PlatformSelector,
    completions: inout [(IOOperationID, Result<Int, IOError>)]
  ) throws
}

@available(macOS 15.0, iOS 18.0, watchOS 11.0, tvOS 18.0, visionOS 2.0, *)
extension IOBackend where Self: ~Copyable {
  static var performsFileOperations: Bool { false }
}
#endif
#endif
