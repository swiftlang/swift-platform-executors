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

// MARK: - TCP socket handles

@available(anyAppleOS 27.0, *)
extension PThreadExecutor {
  /// A connected TCP socket of a ``PThreadExecutor``.
  package typealias TCPConnection = PThreadTCPConnection

  /// A listening TCP socket of a ``PThreadExecutor``.
  package typealias TCPListener = PThreadTCPListener
}

// MARK: - TCP socket operations

@available(anyAppleOS 27.0, *)
extension PThreadExecutor: TCPSocketOperationScheduler {
  package func connect(to address: SocketAddress) async throws(IOError) -> TCPConnection {
    let socket = try SocketSyscall.makeSocket(family: address.family)

    // The kernel reads the address while we are suspended, so it lives in
    // storage that outlives the operation.
    return try await withTemporaryAllocation(of: sockaddr_storage.self, capacity: 1) {
      storage async throws(IOError) -> TCPConnection in
      storage.append(sockaddr_storage())
      var addresses = storage.mutableSpan
      let operation = addresses.withUnsafeMutableBufferPointer { buffer in
        let addressLength = unsafe address.write(into: &buffer[0])
        return unsafe IOOperation.connect(
          socket: socket,
          address: UnsafeRawPointer(buffer.baseAddress!).assumingMemoryBound(to: sockaddr.self),
          addressLength: addressLength
        )
      }
      return try await unsafe self.perform(operation) { continuation in
        .connection(continuation, socket: socket)
      }
    }
  }

  package func listen(on address: SocketAddress, backlog: Int) async throws(IOError) -> TCPListener {
    let socket = try SocketSyscall.makeSocket(family: address.family)
    do {
      try SocketSyscall.setReuseAddress(socket)
      try SocketSyscall.bind(socket, to: address)
      try SocketSyscall.listen(socket, backlog: backlog)
    } catch {
      try? SocketSyscall.close(socket)
      throw error
    }
    return TCPListener(fileDescriptor: socket)
  }

  package func accept(listener: borrowing TCPListener) async throws(IOError) -> TCPConnection {
    try await unsafe self.perform(.accept(socket: listener.fileDescriptor)) { continuation in
      .acceptedConnection(continuation)
    }
  }

  package func read(
    connection: borrowing TCPConnection,
    into buffer: inout OutputRawSpan
  ) async throws(IOError) -> Int {
    try await self.readSocket(connection.fileDescriptor, into: &buffer)
  }

  /// Reads once from a stream socket into the free capacity of the buffer, and waits until it can.
  ///
  /// - Returns: The number of bytes read, which is zero at the end of the stream.
  internal func readSocket(_ socket: CInt, into buffer: inout OutputRawSpan) async throws(IOError) -> Int {
    // The bytes are read into the free capacity of the buffer, which stays
    // alive while we are suspended since we hold the access to it.
    let freeCapacity = unsafe buffer.withUnsafeMutableBytes { bytes, initializedCount in
      unsafe UnsafeMutableRawBufferPointer(rebasing: bytes[initializedCount...])
    }

    let count = try await unsafe self.perform(.read(socket: socket, buffer: freeCapacity)) { continuation in
      .byteCount(continuation)
    }

    // The kernel wrote into the free capacity of the buffer so we have to
    // update the initialized count now.
    unsafe buffer.withUnsafeMutableBytes { _, initializedCount in
      initializedCount += count
    }
    return count
  }

  package func write(connection: borrowing TCPConnection, from buffer: RawSpan) async throws(IOError) -> Int {
    let bytes = buffer.withUnsafeBytes { unsafe $0 }
    let count = try await unsafe self.perform(.write(socket: connection.fileDescriptor, buffer: bytes)) {
      continuation in
      .byteCount(continuation)
    }
    return try IOError.checkingWriteProgress(count, bufferCount: bytes.count)
  }

  package func read(connection: inout TCPConnection) async throws(IOError) -> LeasedBuffer {
    try await self.readSocket(connection.fileDescriptor, sizerState: &connection.receiveSizerState)
  }

  package func shutdown(
    connection: borrowing TCPConnection,
    direction: SocketShutdownDirection
  ) async throws(IOError) {
    try await unsafe self.perform(.shutdown(socket: connection.fileDescriptor, direction: direction)) { continuation in
      .void(continuation)
    }
  }

  package func close(connection: consuming TCPConnection) async throws(IOError) {
    let fileDescriptor = connection.takeFileDescriptor()
    try await unsafe self.perform(.close(fileDescriptor: fileDescriptor)) { continuation in
      .void(continuation)
    }
  }

  package func close(listener: consuming TCPListener) async throws(IOError) {
    let fileDescriptor = listener.takeFileDescriptor()
    try await unsafe self.perform(.close(fileDescriptor: fileDescriptor)) { continuation in
      .void(continuation)
    }
  }

  /// Returns the local address of the connection.
  ///
  /// - Parameter connection: The connection to return the local address of.
  /// - Returns: The address that the connection is bound to locally.
  package func localAddress(of connection: borrowing TCPConnection) throws(IOError) -> SocketAddress {
    try SocketSyscall.localAddress(connection.fileDescriptor)
  }

  /// Returns the address that the listening socket is bound to.
  ///
  /// This is how a listener that was bound to port zero reports the port the platform picked for it.
  ///
  /// - Parameter listener: The listening socket to return the address of.
  /// - Returns: The address that the listening socket is bound to.
  package func localAddress(of listener: borrowing TCPListener) throws(IOError) -> SocketAddress {
    try SocketSyscall.localAddress(listener.fileDescriptor)
  }
}
#endif
#endif
