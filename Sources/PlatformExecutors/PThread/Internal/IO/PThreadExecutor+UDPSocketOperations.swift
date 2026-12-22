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
#if os(Linux) || os(Android) || os(FreeBSD) || canImport(Darwin)
@_spi(ExperimentalScheduling) @_spi(ConcurrencyExecutors) @_spi(ExperimentalCustomExecutors) import _Concurrency

#if canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#elseif canImport(Darwin)
import Darwin
#endif
import CPlatformExecutors

/// Runs the body with a message header that describes the buffer and names the storage for the address.
///
/// - Parameters:
///   - buffer: The buffer that holds or receives the bytes of the datagram.
///   - address: The storage for the address, which holds the destination of a send or receives the sender.
///   - addressLength: The length of the address, or the capacity for receiving one.
///   - body: The closure to invoke with the header.
/// - Returns: Whatever is returned by `body`.
private nonisolated(nonsending) func withDatagramMessage<R, E: Error>(
  buffer: UnsafeMutableRawBufferPointer,
  address: inout sockaddr_storage,
  addressLength: socklen_t,
  _ body: nonisolated(nonsending) (UnsafeMutablePointer<msghdr>) async throws(E) -> R
) async throws(E) -> R {
  var message = unsafe CPlatformExecutors_DatagramMessage()
  return try await unsafe withUnsafeMutablePointer(to: &address) { address async throws(E) -> R in
    try await unsafe withUnsafeMutablePointer(to: &message) { message async throws(E) -> R in
      // Some platforms reject a message that has a name of length zero so we use nil instead.
      let header = unsafe CPlatformExecutors_datagram_message_init(
        message,
        buffer.baseAddress,
        buffer.count,
        true,
        addressLength == 0 ? nil : UnsafeMutableRawPointer(address),
        addressLength
      )!
      return try await unsafe body(header)
    }
  }
}

// MARK: - UDP socket handles

@available(anyAppleOS 27.0, *)
extension PThreadExecutor {
  /// A UDP socket of a ``PThreadExecutor``.
  package typealias UDPSocket = PThreadUDPSocket
}

// MARK: - UDP socket operations

@available(anyAppleOS 27.0, *)
extension PThreadExecutor: UDPSocketOperationScheduler {
  package func bind(to address: SocketAddress) async throws(IOError) -> UDPSocket {
    let socket = try SocketSyscall.makeSocket(family: address.family, kind: .udp)
    do {
      try SocketSyscall.bind(socket, to: address)
    } catch {
      try? SocketSyscall.close(socket)
      throw error
    }
    return UDPSocket(fileDescriptor: socket)
  }

  package func connectUDP(to address: SocketAddress) async throws(IOError) -> UDPSocket {
    let socket = try SocketSyscall.makeSocket(family: address.family, kind: .udp)
    do {
      try Self.connect(socket, to: address)
    } catch {
      try? SocketSyscall.close(socket)
      throw error
    }
    return UDPSocket(fileDescriptor: socket)
  }

  package func connectUDP(socket: borrowing UDPSocket, to address: SocketAddress) async throws(IOError) {
    try Self.connect(socket.fileDescriptor, to: address)
  }

  package func receive(
    socket: borrowing UDPSocket,
    into buffer: inout OutputRawSpan
  ) async throws(IOError) -> (count: Int, sender: SocketAddress) {
    let (count, sender) = try await self.receiveDatagram(
      on: socket.fileDescriptor,
      into: &buffer,
      addressCapacity: socklen_t(MemoryLayout<sockaddr_storage>.size)
    )
    guard let sender = SocketAddress(sender) else {
      throw IOError(errnoCode: EAFNOSUPPORT)
    }
    return (count, sender)
  }

  package func read(socket: borrowing UDPSocket, into buffer: inout OutputRawSpan) async throws(IOError) -> Int {
    try await self.receiveDatagram(on: socket.fileDescriptor, into: &buffer, addressCapacity: 0).count
  }

  package func send(
    socket: borrowing UDPSocket,
    from buffer: RawSpan,
    to address: SocketAddress
  ) async throws(IOError) -> Int {
    try await self.sendDatagram(on: socket.fileDescriptor, from: buffer, to: address)
  }

  package func write(socket: borrowing UDPSocket, from buffer: RawSpan) async throws(IOError) -> Int {
    try await self.sendDatagram(on: socket.fileDescriptor, from: buffer, to: nil)
  }

  /// Receives one datagram into the free capacity of the buffer.
  ///
  /// - Parameters:
  ///   - fileDescriptor: The file descriptor of the socket.
  ///   - buffer: The buffer to receive into.
  ///   - addressCapacity: The capacity for the address of the sender, which is zero if it is not wanted.
  private func receiveDatagram(
    on fileDescriptor: CInt,
    into buffer: inout OutputRawSpan,
    addressCapacity: socklen_t
  ) async throws(IOError) -> (count: Int, sender: sockaddr_storage) {
    // The bytes are received into the free capacity of the buffer, which stays
    // alive while we are suspended since we hold the access to it.
    let freeCapacity = unsafe buffer.withUnsafeMutableBytes { bytes, initializedCount in
      unsafe UnsafeMutableRawBufferPointer(rebasing: bytes[initializedCount...])
    }

    // The kernel writes the sender's address while we are suspended.
    var sender = sockaddr_storage()
    let count = try await unsafe withDatagramMessage(
      buffer: freeCapacity,
      address: &sender,
      addressLength: addressCapacity
    ) { header async throws(IOError) -> Int in
      try await unsafe self.perform(
        .receiveMessage(socket: fileDescriptor, message: header)
      ) { continuation in
        .byteCount(continuation)
      }
    }

    // The kernel wrote into the free capacity of the buffer so we have to
    // update the initialized count now.
    unsafe buffer.withUnsafeMutableBytes { _, initializedCount in
      initializedCount += count
    }
    return (count, sender)
  }

  /// Sends the buffer as one datagram.
  ///
  /// - Parameters:
  ///   - fileDescriptor: The file descriptor of the socket.
  ///   - buffer: The bytes of the datagram.
  ///   - address: The address to send to, or `nil` to send to the peer that the socket is connected to.
  private func sendDatagram(
    on fileDescriptor: CInt,
    from buffer: RawSpan,
    to address: SocketAddress?
  ) async throws(IOError) -> Int {
    let bytes = buffer.withUnsafeBytes { unsafe $0 }

    var destination = sockaddr_storage()
    let addressLength = address?.write(into: &destination) ?? 0
    return try await unsafe withDatagramMessage(
      buffer: UnsafeMutableRawBufferPointer(mutating: bytes),
      address: &destination,
      addressLength: addressLength
    ) { header async throws(IOError) -> Int in
      try await unsafe self.perform(
        .sendMessage(socket: fileDescriptor, message: header)
      ) { continuation in
        .byteCount(continuation)
      }
    }
  }

  /// Connects the socket to the address.
  ///
  /// Connecting a datagram socket only records the peer, so it completes right away.
  private static func connect(_ fileDescriptor: CInt, to address: SocketAddress) throws(IOError) {
    try unsafe address.withUnsafeSockAddress { (sockAddr, length) throws(IOError) -> Void in
      _ = try unsafe SocketSyscall.connect(fileDescriptor, to: sockAddr, addressLength: length)
    }
  }

  package func receive(socket: borrowing UDPSocket) async throws(IOError) -> ReceivedDatagram {
    var sender = sockaddr_storage()
    let buffer = try await self.receiveDatagram(
      on: socket.fileDescriptor,
      sender: &sender,
      addressCapacity: socklen_t(MemoryLayout<sockaddr_storage>.size)
    )
    guard let address = SocketAddress(sender) else {
      buffer.return()
      throw IOError(errnoCode: EAFNOSUPPORT)
    }
    return ReceivedDatagram(buffer: buffer, sender: address)
  }

  package func read(socket: borrowing UDPSocket) async throws(IOError) -> LeasedBuffer {
    var sender = sockaddr_storage()
    return try await self.receiveDatagram(on: socket.fileDescriptor, sender: &sender, addressCapacity: 0)
  }

  /// Receives one datagram into a buffer of the executor of the largest receive size.
  ///
  /// - Parameters:
  ///   - fileDescriptor: The file descriptor of the socket.
  ///   - sender: The storage that receives the address of the sender.
  ///   - addressCapacity: The capacity for the address of the sender, which is zero if it is not wanted.
  private func receiveDatagram(
    on fileDescriptor: CInt,
    sender: inout sockaddr_storage,
    addressCapacity: socklen_t
  ) async throws(IOError) -> LeasedBuffer {
    let capacity = self.receiveBufferAllocator.sizeClasses.largestSize
    // Wait without a buffer, so that a receive that waits holds no memory.
    try await self.waitUntilReadable(fileDescriptor)
    var lease = self.acquireReceiveBuffer(minimumCapacity: capacity)
    do throws(IOError) {
      sender = try await lease.edit { span async throws(IOError) in
        try await self.receiveDatagram(on: fileDescriptor, into: &span, addressCapacity: addressCapacity).sender
      }
    } catch {
      lease.return()
      throw error
    }
    return lease
  }

  package func close(socket: consuming UDPSocket) async throws(IOError) {
    let fileDescriptor = socket.takeFileDescriptor()
    try await unsafe self.perform(.close(fileDescriptor: fileDescriptor)) { continuation in
      .void(continuation)
    }
  }

  /// Returns the address that the socket is bound to.
  ///
  /// This is how a socket that was bound to port zero reports the port the platform picked for it.
  ///
  /// - Parameter socket: The socket to return the address of.
  /// - Returns: The address that the socket is bound to.
  package func localAddress(of socket: borrowing UDPSocket) throws(IOError) -> SocketAddress {
    try SocketSyscall.localAddress(socket.fileDescriptor)
  }

  /// Returns the address of the peer that the connected socket is connected to.
  ///
  /// - Parameter socket: The connected socket to return the peer of.
  /// - Returns: The address of the peer.
  package func remoteAddress(of socket: borrowing UDPSocket) throws(IOError) -> SocketAddress {
    try SocketSyscall.peerAddress(socket.fileDescriptor)
  }
}
#endif
#endif
