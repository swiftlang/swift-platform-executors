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
//===----------------------------------------------------------------------===//
//
// This source file is part of the SwiftNIO open source project
//
// Copyright (c) 2017-2024 Apple Inc. and the SwiftNIO project authors
// Licensed under Apache License v2.0
//
// See LICENSE.txt for license information
// See CONTRIBUTORS.txt for the list of SwiftNIO project authors
//
// SPDX-License-Identifier: Apache-2.0
//
//===----------------------------------------------------------------------===//

#if ExperimentalIO
#if canImport(Glibc) || canImport(Musl) || canImport(Android)

import PlatformExecutors
import _AsyncIOCore
#if canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#else
import Android
#endif
import CPlatformExecutors
#if canImport(BasicContainers)
internal import BasicContainers
#elseif canImport(_PlatformExecutorsCollections)
internal import _PlatformExecutorsCollections
#endif

/// A readiness based I/O mechanism that layers operations on an ``EpollSelector``.
///
/// The selector belongs to the executor's thread and is passed to the mechanism, which arms the
/// interest of its operations on it and waits on it.
@available(macOS 14.0, iOS 17.0, watchOS 10.0, tvOS 17.0, *)
@safe
struct EpollReadinessBackend: ~Copyable {
  /// The operations that are waiting for their file descriptor to become ready.
  private var operations = ReadinessOperations()

  /// The readiness that a wait reported.
  private var readiness = UniqueArray<ReadinessEvent>(
    minimumCapacity: IOOperation.reservedCapacity
  )

  /// Whether the selector's events buffer was grown to fit a wait's worth of readiness.
  private var didGrowSelectorEventsBuffer = false

  init() {}
}

@available(macOS 14.0, iOS 17.0, watchOS 10.0, tvOS 17.0, *)
extension EpollReadinessBackend: IOBackend {
  static func attempt(_ operation: IOOperation) -> Result<Int, IOError>? {
    unsafe ReadinessOperations.attempt(operation)
  }

  mutating func submit(_ operation: IOOperation, id: IOOperationID, selector: inout EpollSelector) {
    guard let registration = unsafe self.operations.submit(operation, id: id) else {
      return
    }
    self.arm(registration, selector: &selector)
  }

  mutating func cancel(_ id: IOOperationID, selector: inout EpollSelector) {
    guard let registration = self.operations.cancel(id) else {
      return
    }
    self.arm(registration, selector: &selector)
  }

  /// Arms the interest of a registration with the selector, failing the operations
  /// that wait on its file descriptor if it cannot be armed.
  private mutating func arm(
    _ registration: ReadinessOperations.Registration,
    selector: inout EpollSelector
  ) {
    do {
      try selector.arm(
        fileDescriptor: registration.fileDescriptor,
        interest: registration.interest,
        registrationID: registration.registrationID
      )
    } catch {
      self.operations.failPendingOperations(on: registration.fileDescriptor, with: IOError(error))
    }
  }

  mutating func wait(
    strategy: IOWaitStrategy,
    selector: inout EpollSelector,
    completions: inout [(IOOperationID, Result<Int, IOError>)]
  ) throws {
    // Something may have completed without epoll since the last tick,
    // such as a cancelled operation or a close. Nothing wakes us up for
    // those, so we must not block if there are any.
    var strategy = strategy
    if self.operations.hasReadyResults {
      strategy = .now
    }

    if !self.didGrowSelectorEventsBuffer {
      // The selector starts with a small buffer, which a wait that can report
      // readiness grows once.
      self.didGrowSelectorEventsBuffer = true
      selector.growEventsBuffer(to: IOOperation.reservedCapacity)
    }

    self.readiness.removeAll()
    try selector.wait(strategy: strategy, readiness: &self.readiness)

    for index in self.readiness.indices {
      // The event is copied out, since handling it mutates the backend.
      let event = self.readiness[index]
      guard let registration = self.operations.handle(event) else {
        continue
      }
      self.arm(registration, selector: &selector)
    }

    // The results are handed over last, once everything is armed.
    self.operations.takeReadyResults(into: &completions)
  }
}
#endif
#endif
