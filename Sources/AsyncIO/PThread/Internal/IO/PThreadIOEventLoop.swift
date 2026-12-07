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
@_spi(ExperimentalScheduling) @_spi(ConcurrencyExecutors) @_spi(ExperimentalCustomExecutors) import _Concurrency
internal import Synchronization

#if canImport(BasicContainers)
@_implementationOnly import BasicContainers
@_implementationOnly import DequeModule
#elseif canImport(_SwiftInternalCollections)
internal import _SwiftInternalCollections
#elseif canImport(_PlatformExecutorsCollections)
// TODO: Remove once the Swift toolchain builds `_SwiftInternalCollections`
internal import _PlatformExecutorsCollections
#endif

#if canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#elseif canImport(Darwin)
import Darwin
#endif

/// I/O work that another thread submitted to the executor's thread.
@available(anyAppleOS 27.0, *)
@unsafe internal enum SubmittedIOCommand: ~Copyable, Sendable {
  /// Submit the operation to the backend, resuming the given resumption once it completes.
  case submit(IOOperation, IOOperationID, PThreadExecutor.Resumption)

  /// Cancel the operation with the given identity.
  case cancel(IOOperationID)
}

/// The event loop that performs the I/O of a ``PThreadExecutor``.
///
/// The event loop is the executor's driver: it owns the mechanism that performs the operations,
/// the in-flight operations, the work that other threads submitted and the completions that a wait
/// collected. Everything but ``submit(_:resuming:)``, ``cancel(_:)`` and ``attempt(_:)`` only ever
/// runs on the executor's thread.
@available(anyAppleOS 27.0, *)
@safe
final class PThreadIOEventLoop: PThreadExecutorDriver, @unchecked Sendable {
  /// The executor whose thread runs the event loop.
  unowned(unsafe) let executor: PThreadExecutor

  /// The mechanism that performs the I/O.
  ///
  /// The stored properties that use swift-collections or swift-system, which are imported
  /// implementation-only, are `@_implementationOnly`.
  @_implementationOnly var backend: PlatformIOBackend

  /// The configuration that selected the mechanism, resolved of its platform default.
  ///
  /// This is immutable, so it tells any thread which mechanism attempts an operation.
  let configuration: PThreadIOBackend

  /// The in-flight I/O operations.
  ///
  /// This is a `RigidDictionary`, since a `UniqueDictionary` shrinks when operations complete and has to
  /// grow again when the next ones are submitted.
  @_implementationOnly var inFlightIOOperations = RigidDictionary<IOOperationID, PThreadExecutor.Resumption>(
    capacity: IOOperation.reservedCapacity
  )

  /// The I/O work that other threads handed to the executor's thread.
  ///
  /// - Important: This may only be touched inside ``PThreadExecutor/withLockRequestingDriverTick(_:)``
  ///   or ``takeSubmittedWorkLocked()``, which both hold the executor's lock.
  @_implementationOnly var lockedCommands = unsafe UniqueDeque<SubmittedIOCommand>()

  /// The I/O work that the executor's thread applies next.
  @_implementationOnly var nextSubmittedCommands = unsafe UniqueDeque<SubmittedIOCommand>()

  /// The identity of the next submitted operation.
  let nextOperationID = Atomic<UInt>(1)

  /// The results of the operations that the backend handed over in a tick.
  var completions: [(IOOperationID, Result<Int, IOError>)] = {
    var completions = [(IOOperationID, Result<Int, IOError>)]()
    completions.reserveCapacity(IOOperation.reservedCapacity)
    return completions
  }()

  /// The resumer that offers the executor's thread to the resumed tasks.
  ///
  /// This is created lazily on the executor's thread, because the execution context that it is
  /// built from is only set once the executor's thread is about to run.
  private var _resumer: PThreadExecutor.ContinuationResumer?

  init(ioBackend: PThreadIOBackend, executor: PThreadExecutor) {
    unsafe self.executor = executor
    self.configuration = ioBackend.resolvingPlatformDefault()
    self.backend = PlatformIOBackend(self.configuration)
  }

  deinit {
    precondition(
      unsafe self.lockedCommands.isEmpty && self.nextSubmittedCommands.isEmpty,
      "PThreadIOEventLoop had left over submitted I/O commands when deiniting."
    )
  }

  /// The resumer, built once from the executor's execution context.
  private var resumer: PThreadExecutor.ContinuationResumer {
    if let resumer = self._resumer {
      return resumer
    }
    let resumer = unsafe self.executor.makeContinuationResumer()
    self._resumer = resumer
    return resumer
  }
}

// ==== -----------------------------------------------------------------------
// MARK: Driver

@available(anyAppleOS 27.0, *)
extension PThreadIOEventLoop {
  func wait(strategy: IOWaitStrategy, selector: inout PlatformSelector) throws {
    try self.backend.wait(strategy: strategy, selector: &selector, completions: &self.completions)
  }

  func resumeCompletions() {
    // Resuming a submitter runs its continuation which can lead to another
    // submission. In the future, we might even run the continuations inline by
    // donating our thread.
    let resumer = self.resumer
    for (id, result) in self.completions {
      guard let resumption = self.inFlightIOOperations.removeValue(forKey: id) else {
        fatalError("The I/O backend reported a result for an operation that is not in flight")
      }
      resumption.resume(with: result, using: resumer)
    }
    self.completions.removeAll(keepingCapacity: true)
  }

  func takeSubmittedWorkLocked() {
    unsafe swap(&self.lockedCommands, &self.nextSubmittedCommands)
  }

  func applySubmittedWork() {
    unsafe self.executor.withSelector { selector in
      while let submitted = unsafe self.nextSubmittedCommands.popFirst() {
        switch unsafe consume submitted {
        case .submit(let operation, let id, let resumption):
          unsafe self.submit(operation, id: id, resuming: resumption, selector: &selector)
        case .cancel(let id):
          // A cancellation can arrive after its operation completed
          // so we filter out anything that is no longer in-flight.
          _ = self.cancelIfInFlight(id, selector: &selector)
        }
      }
    }
  }
}

// ==== -----------------------------------------------------------------------
// MARK: Submitting

@available(anyAppleOS 27.0, *)
extension PThreadIOEventLoop {
  /// Performs the operation if the mechanism can perform it without waiting.
  ///
  /// - Important: This can be called from any thread.
  ///
  /// - Parameter operation: The operation to perform.
  /// - Returns: The result of the operation, or `nil` if it cannot be performed without waiting.
  private func attempt(_ operation: IOOperation) -> Result<Int, IOError>? {
    switch self.configuration.kind {
    case .platformDefault:
      fatalError("The configuration was resolved of its platform default when the event loop was created")
    #if canImport(Darwin)
    case .kqueue:
      return unsafe KQueueReadinessBackend.attempt(operation)
    #elseif canImport(Glibc) || canImport(Musl) || canImport(Android)
    case .epoll:
      return unsafe EpollReadinessBackend.attempt(operation)
    #if ExperimentalIOUring
    case .ioUring:
      return unsafe IOUringBackend.attempt(operation)
    #endif
    #endif
    }
  }

  /// Submits the operation and holds on to what to resume once it completes.
  ///
  /// - Parameters:
  ///   - operation: The operation to perform.
  ///   - resumption: What to resume once the operation completes.
  /// - Returns: The identity of the operation, or `nil` if it completed synchronously.
  func submit(
    _ operation: IOOperation,
    resuming resumption: consuming PThreadExecutor.Resumption
  ) -> IOOperationID? {
    // We first try to attempt the operation if it can be done synchronously.
    if let result = unsafe self.attempt(operation) {
      resumption.resume(with: result)
      return nil
    }

    let id = IOOperationID(
      rawValue: self.nextOperationID.wrappingAdd(1, ordering: .relaxed).oldValue
    )

    // If we are on the executor we can submit right away otherwise
    // we have to hand it over and let the next tick pick it up.
    if unsafe self.executor.onExecutor {
      var resumption = Optional(consume resumption)
      unsafe self.executor.withSelector { selector in
        unsafe self.submit(operation, id: id, resuming: resumption.take()!, selector: &selector)
      }
    } else {
      var resumption = Optional(consume resumption)
      unsafe self.executor.withLockRequestingDriverTick {
        unsafe self.lockedCommands.append(.submit(operation, id, resumption.take()!))
      }
    }

    return id
  }

  /// Cancels the operation with the given identity.
  ///
  /// - Parameter id: The identity of the operation.
  func cancel(_ id: IOOperationID) {
    // If we are on the executor and the operation reached the backend we can
    // cancel right away. Otherwise we have to hand it over and let the next tick pick it up.
    if unsafe self.executor.onExecutor {
      let cancelled = unsafe self.executor.withSelector { selector in
        self.cancelIfInFlight(id, selector: &selector)
      }
      if cancelled {
        return
      }
    }
    unsafe self.executor.withLockRequestingDriverTick {
      unsafe self.lockedCommands.append(.cancel(id))
    }
  }

  /// Escalates the priority of the operation with the given identity.
  ///
  /// - Parameters:
  ///   - id: The identity of the operation.
  ///   - newPriority: The new priority to set.
  func escalatePriority(
    of id: IOOperationID,
    to newPriority: TaskPriority
  ) {
    // Neither a readiness based nor a completion based mechanism
    // can re-prioritize an operation that is already submitted,
    // so there is nothing to do here.
  }
}

// ==== -----------------------------------------------------------------------
// MARK: Running on the executor's thread

@available(anyAppleOS 27.0, *)
extension PThreadIOEventLoop {
  /// Submits the operation to the backend and holds on to what to resume once it completes.
  ///
  /// - Parameters:
  ///   - operation: The operation to perform.
  ///   - id: The identity of the operation.
  ///   - resumption: What to resume once the operation completes.
  ///   - selector: The selector of the executor's thread.
  private func submit(
    _ operation: IOOperation,
    id: IOOperationID,
    resuming resumption: consuming PThreadExecutor.Resumption,
    selector: inout PlatformSelector
  ) {
    // There is no more room in the dictionary so we have to grow it.
    if self.inFlightIOOperations.isFull {
      self.inFlightIOOperations.reserveCapacity(2 * self.inFlightIOOperations.capacity)
    }
    let rejected = self.inFlightIOOperations.insertValue(resumption, forKey: id)
    guard case .none = consume rejected else {
      fatalError("An operation was submitted with the identity of one that is still in flight")
    }
    unsafe self.backend.submit(operation, id: id, selector: &selector)
  }

  /// Cancels the operation with the given identity if it reached the backend and has not completed.
  ///
  /// - Parameters:
  ///   - id: The identity of the operation.
  ///   - selector: The selector of the executor's thread.
  /// - Returns: Whether the operation was in flight.
  private func cancelIfInFlight(_ id: IOOperationID, selector: inout PlatformSelector) -> Bool {
    guard self.inFlightIOOperations.containsKey(id) else {
      return false
    }
    self.backend.cancel(id, selector: &selector)
    return true
  }
}

@available(anyAppleOS 27.0, *)
extension PThreadExecutor {
  /// Installs the event loop that performs the executor's I/O with the mechanism
  /// that the configuration selects.
  internal func installIOEventLoopIfNeeded(_ ioBackend: PThreadIOBackend) {
    _ = self.installDriver {
      PThreadIOEventLoop(ioBackend: ioBackend, executor: self)
    }
  }
}
#endif
#endif
