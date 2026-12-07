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

#if !canImport(Darwin) && !canImport(Glibc) && !canImport(Musl) && !canImport(Android)
#error("Unsupported platform")
#endif

/// The I/O mechanism of an executor's event loop which is picked when the executor is created.
///
/// The readiness based mechanisms are handed the selector of the executor's thread, which they arm
/// and wait on. A completion based mechanism waits on its own queue and ignores the selector; it
/// observes the selector's wake ups through the selector's wakeup event file descriptor.
///
/// `@_implementationOnly`, because the io_uring mechanism stores types of swift-system, which is imported
/// implementation-only.
@available(macOS 15.0, iOS 18.0, watchOS 11.0, tvOS 18.0, visionOS 2.0, *)
@_implementationOnly
enum PlatformIOBackend: ~Copyable {
  #if canImport(Darwin)
  case kqueue(KQueueReadinessBackend)
  #elseif canImport(Glibc) || canImport(Musl) || canImport(Android)
  case epoll(EpollReadinessBackend)
  #if ExperimentalIOUring
  case ioUring(IOUringBackend)
  #endif
  #endif

  /// Creates the mechanism that the configuration selects.
  ///
  /// - Parameter configuration: The configuration that selects the mechanism.
  init(_ configuration: PThreadIOBackend) {
    switch configuration.kind {
    case .platformDefault:
      self = Self(configuration.resolvingPlatformDefault())
    #if canImport(Darwin)
    case .kqueue:
      self = .kqueue(KQueueReadinessBackend())
    #elseif canImport(Glibc) || canImport(Musl) || canImport(Android)
    case .epoll:
      self = .epoll(EpollReadinessBackend())
    #if ExperimentalIOUring
    case .ioUring:
      do {
        self = .ioUring(try IOUringBackend())
      } catch {
        fatalError("Creating an io_uring failed: \(error)")
      }
    #endif
    #endif
    }
  }

  /// Submits an operation whose result is reported later.
  ///
  /// - Parameters:
  ///   - operation: The operation to submit.
  ///   - id: The identity to report the result of the operation with.
  ///   - selector: The selector of the executor's thread.
  mutating func submit(_ operation: IOOperation, id: IOOperationID, selector: inout PlatformSelector) {
    switch consume self {
    #if canImport(Darwin)
    case .kqueue(var backend):
      unsafe backend.submit(operation, id: id, selector: &selector)
      self = .kqueue(backend)
    #elseif canImport(Glibc) || canImport(Musl) || canImport(Android)
    case .epoll(var backend):
      unsafe backend.submit(operation, id: id, selector: &selector)
      self = .epoll(backend)
    #if ExperimentalIOUring
    case .ioUring(var backend):
      unsafe backend.submit(operation, id: id, selector: &selector)
      self = .ioUring(backend)
    #endif
    #endif
    }
  }

  /// Cancels a submitted operation, which still reports a result.
  ///
  /// - Parameters:
  ///   - id: The identity of the operation to cancel.
  ///   - selector: The selector of the executor's thread.
  mutating func cancel(_ id: IOOperationID, selector: inout PlatformSelector) {
    switch consume self {
    #if canImport(Darwin)
    case .kqueue(var backend):
      backend.cancel(id, selector: &selector)
      self = .kqueue(backend)
    #elseif canImport(Glibc) || canImport(Musl) || canImport(Android)
    case .epoll(var backend):
      backend.cancel(id, selector: &selector)
      self = .epoll(backend)
    #if ExperimentalIOUring
    case .ioUring(var backend):
      backend.cancel(id, selector: &selector)
      self = .ioUring(backend)
    #endif
    #endif
    }
  }

  /// Waits for work to become available and hands over every operation that completed.
  ///
  /// - Parameters:
  ///   - strategy: How long to wait for work to become available.
  ///   - selector: The selector of the executor's thread.
  ///   - completions: The array to move the results into. It has to be empty.
  mutating func wait(
    strategy: IOWaitStrategy,
    selector: inout PlatformSelector,
    completions: inout [(IOOperationID, Result<Int, IOError>)]
  ) throws {
    switch consume self {
    #if canImport(Darwin)
    case .kqueue(var backend):
      do {
        try backend.wait(strategy: strategy, selector: &selector, completions: &completions)
      } catch {
        self = .kqueue(backend)
        throw error
      }
      self = .kqueue(backend)
    #elseif canImport(Glibc) || canImport(Musl) || canImport(Android)
    case .epoll(var backend):
      do {
        try backend.wait(strategy: strategy, selector: &selector, completions: &completions)
      } catch {
        self = .epoll(backend)
        throw error
      }
      self = .epoll(backend)
    #if ExperimentalIOUring
    case .ioUring(var backend):
      do {
        try backend.wait(strategy: strategy, selector: &selector, completions: &completions)
      } catch {
        self = .ioUring(backend)
        throw error
      }
      self = .ioUring(backend)
    #endif
    #endif
    }
  }
}
#endif
#endif
