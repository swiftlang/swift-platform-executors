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

#if ExperimentalIO
#if os(Linux) || os(Android) || os(FreeBSD) || canImport(Darwin) || os(WASI)
/// The mechanism that the threads of a PThread based executor wait for events and perform their I/O with.
public struct PThreadIOBackend: Sendable, Hashable, CustomStringConvertible {
  /// The mechanisms that a configuration can select.
  enum Kind: Hashable {
    case platformDefault
    #if canImport(Darwin)
    case kqueue
    #elseif canImport(Glibc) || canImport(Musl) || canImport(Android)
    case epoll
    #if ExperimentalIOUring
    case ioUring
    #endif
    #endif
  }

  /// The mechanism that this configuration selects.
  let kind: Kind

  /// The default mechanism to use on a platform.
  ///
  /// This will be decided at runtime depending on platform and kernel version.
  public static var platformDefault: Self {
    Self(kind: .platformDefault)
  }

  #if canImport(Darwin)
  /// The `kqueue` mechanism.
  public static var kqueue: Self {
    Self(kind: .kqueue)
  }
  #elseif canImport(Glibc) || canImport(Musl) || canImport(Android)
  /// The `epoll` mechanism.
  public static var epoll: Self {
    Self(kind: .epoll)
  }

  #if ExperimentalIOUring
  /// The `io_uring` mechanism.
  ///
  /// - Important: Creating an executor with it traps if the kernel does not allow creating a ring. Use
  ///   ``platformDefault`` to fall back to `epoll` instead.
  public static var ioUring: Self {
    Self(kind: .ioUring)
  }
  #endif
  #endif

  public var description: String {
    switch self.kind {
    case .platformDefault:
      return "platformDefault"
    #if canImport(Darwin)
    case .kqueue:
      return "kqueue"
    #elseif canImport(Glibc) || canImport(Musl) || canImport(Android)
    case .epoll:
      return "epoll"
    #if ExperimentalIOUring
    case .ioUring:
      return "ioUring"
    #endif
    #endif
    }
  }
}

extension PThreadIOBackend {
  /// The mechanism that ``platformDefault`` selects on this system.
  ///
  /// This is resolved once per process, so that every executor, no matter which thread
  /// installs its driver, agrees on the mechanism.
  static let resolvedPlatformDefault: PThreadIOBackend = {
    #if canImport(Darwin)
    return .kqueue
    #elseif canImport(Glibc) || canImport(Musl) || canImport(Android)
    #if ExperimentalIOUring
    // The kernel can be too old for io_uring or not allow it, for example because of a container's seccomp
    // profile. Then we use epoll.
    if (try? PThreadIOBackend.ioUring.checkAvailability()) != nil {
      return .ioUring
    }
    #endif
    return .epoll
    #else
    return .platformDefault
    #endif
  }()

  /// Returns the mechanism that this configuration selects on this system.
  internal func resolvingPlatformDefault() -> PThreadIOBackend {
    guard self.kind == .platformDefault else {
      return self
    }
    return Self.resolvedPlatformDefault
  }

  #if ExperimentalIO && !os(WASI)
  /// Whether the mechanism performs file operations.
  internal var performsFileOperations: Bool {
    switch self.kind {
    case .platformDefault:
      return false
    #if canImport(Darwin)
    case .kqueue:
      return KQueueReadinessBackend.performsFileOperations
    #elseif canImport(Glibc) || canImport(Musl) || canImport(Android)
    case .epoll:
      return EpollReadinessBackend.performsFileOperations
    #if ExperimentalIOUring
    case .ioUring:
      return IOUringBackend.performsFileOperations
    #endif
    #endif
    }
  }
  #endif

  /// Checks that an executor can be created with this mechanism.
  public func checkAvailability() throws {
    #if canImport(Glibc) && ExperimentalIOUring
    if self.kind == .ioUring {
      _ = try IOUringBackend()
    }
    #endif
  }
}
#endif
#endif
