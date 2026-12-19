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

#if os(Linux) || os(Android) || os(FreeBSD) || canImport(Darwin) || (os(WASI) && _runtime(_multithreaded))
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

  /// The buffers that the executor lends to operations that don't take a buffer from their caller.
  public var providedBuffers: ProvidedBuffers = .default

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

  /// The buffers that an executor lends out: for receiving from sockets, for
  /// the bytes of writes, and for file reads.
  public struct ProvidedBuffers: Hashable, Sendable {
    /// The sizes of the buffers of one pool, and how much of them the pool keeps while idle.
    public struct Pool: Hashable, Sendable {
      /// The smallest buffer size in bytes. It must be at least 16.
      public var minimumBufferSize: Int

      /// The largest buffer size in bytes. A larger buffer is allocated for its lease and freed after it.
      public var maximumBufferSize: Int

      /// The number of bytes of free buffers that the pool keeps.
      public var retainedByteCount: Int

      public init(minimumBufferSize: Int, maximumBufferSize: Int, retainedByteCount: Int) {
        precondition(
          minimumBufferSize >= 16 && maximumBufferSize >= minimumBufferSize,
          "The buffers need at least 16 bytes, and a maximum that is not below the minimum"
        )
        precondition(retainedByteCount >= 0, "The retained byte count can't be negative")
        self.minimumBufferSize = minimumBufferSize
        self.maximumBufferSize = maximumBufferSize
        self.retainedByteCount = retainedByteCount
      }
    }

    /// The buffers that sockets receive into.
    public var receive: Pool

    /// The buffers that tasks fill with the bytes of a write.
    public var write: Pool

    /// The buffers of file reads.
    public var file: Pool

    public init(receive: Pool, write: Pool, file: Pool) {
      self.receive = receive
      self.write = write
      self.file = file
    }

    /// Receive and write buffers of 4 KiB to 64 KiB that keep 1 MiB each, and file buffers of 4 KiB to 1 MiB that
    /// keep 4 MiB.
    public static var `default`: ProvidedBuffers {
      let receiveAndWrite = Pool(
        minimumBufferSize: 4 * 1024,
        maximumBufferSize: 64 * 1024,
        retainedByteCount: 1024 * 1024
      )
      return ProvidedBuffers(
        receive: receiveAndWrite,
        write: receiveAndWrite,
        file: Pool(minimumBufferSize: 4 * 1024, maximumBufferSize: 1024 * 1024, retainedByteCount: 4 * 1024 * 1024)
      )
    }
  }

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
  /// Returns the mechanism that this configuration selects on this system.
  internal func resolvingPlatformDefault() -> PThreadIOBackend {
    guard self.kind == .platformDefault else {
      return self
    }
    #if canImport(Darwin)
    return Self(kind: .kqueue, providedBuffers: self.providedBuffers)
    #elseif canImport(Glibc) || canImport(Musl) || canImport(Android)
    #if ExperimentalIOUring
    // The kernel can be too old for io_uring or not allow it, for example because of a container's seccomp
    // profile. Then we use epoll.
    if (try? Self.ioUring.checkAvailability()) != nil {
      return Self(kind: .ioUring, providedBuffers: self.providedBuffers)
    }
    #endif
    return Self(kind: .epoll, providedBuffers: self.providedBuffers)
    #else
    return self
    #endif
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
