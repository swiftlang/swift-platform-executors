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
/// A connected TCP socket.
///
/// A connection is created by connecting to a listening socket with ``connect(to:)`` or by accepting one
/// with ``TCPListener/accept()``.
///
/// A connection uniquely owns the underlying platform resource, so it cannot be copied. It must be closed
/// explicitly with ``close()`` since closing is an asynchronous operation, and destroying a connection
/// without closing it traps.
///
/// ```swift
/// var connection = try await TCPConnection.connect(to: address)
/// try await connection.write(from: request.bytes)
/// let count = try await connection.read(into: &response)
/// try await connection.close()
/// ```
@available(anyAppleOS 27.0, *)
public struct TCPConnection: ~Copyable, Sendable {
  /// The scheduler that services the socket.
  private let scheduler: any TCPSocketOperationScheduler

  /// The scheduler's handle of the socket, or `nil` once the socket is closed.
  private var connection: (any Sendable)?

  init<Scheduler: TCPSocketOperationScheduler>(
    scheduler: Scheduler,
    connection: Scheduler.TCPConnection
  ) {
    self.scheduler = scheduler
    self.connection = connection
  }

  /// Creates a new socket and connects it to the given address.
  ///
  /// - Parameter address: The address to connect to.
  /// - Returns: The connected socket.
  public static func connect(
    to address: SocketAddress
  ) async throws(IOError) -> TCPConnection {
    guard
      let scheduler = OperationSchedulerPreference.resolve(as: (any TCPSocketOperationScheduler).self)
    else {
      fatalError(
        "No operation scheduler for TCP sockets found. Use withOperationScheduler or a task executor preference."
      )
    }
    return try await Self.connect(to: address, on: scheduler)
  }

  private static func connect<Scheduler: TCPSocketOperationScheduler>(
    to address: SocketAddress,
    on scheduler: Scheduler
  ) async throws(IOError) -> TCPConnection {
    let connection = try await scheduler.connect(to: address)
    return TCPConnection(scheduler: scheduler, connection: connection)
  }

  /// The address that the socket is bound to locally.
  public var localAddress: SocketAddress {
    get throws(IOError) {
      try Self.localAddress(connection: self.connection, on: self.scheduler)
    }
  }

  private static func localAddress<Scheduler: TCPSocketOperationScheduler>(
    connection: (any Sendable)?,
    on scheduler: Scheduler
  ) throws(IOError) -> SocketAddress {
    try scheduler.localAddress(of: Self.connection(connection, of: scheduler))
  }

  /// Reads once from the socket into the free capacity of the given buffer.
  ///
  /// The bytes are appended to the buffer. A read can return fewer bytes than the free capacity of the buffer.
  ///
  /// - Parameter buffer: The buffer to read into.
  /// - Returns: The number of bytes read. Zero indicates that the peer closed its side of the connection, or
  ///   that the buffer has no free capacity.
  @discardableResult
  public mutating func read(into buffer: inout OutputRawSpan) async throws(IOError) -> Int {
    try await Self.read(into: &buffer, connection: self.connection, on: self.scheduler)
  }

  private static func read<Scheduler: TCPSocketOperationScheduler>(
    into buffer: inout OutputRawSpan,
    connection: (any Sendable)?,
    on scheduler: Scheduler
  ) async throws(IOError) -> Int {
    try await scheduler.read(connection: Self.connection(connection, of: scheduler), into: &buffer)
  }

  /// Reads once from the socket into a buffer that the platform provides.
  ///
  /// - Returns: The buffer with the bytes that were read, which the caller has to return. It holds no bytes if the
  ///   peer closed its side of the connection.
  public mutating func read() async throws(IOError) -> LeasedBuffer {
    try await Self.read(connection: &self.connection, on: self.scheduler)
  }

  private static func read<Scheduler: TCPSocketOperationScheduler>(
    connection: inout (any Sendable)?,
    on scheduler: Scheduler
  ) async throws(IOError) -> LeasedBuffer {
    var handle = Self.connection(connection, of: scheduler)
    defer { connection = handle }
    return try await scheduler.read(connection: &handle)
  }

  /// Reads once from the socket into a buffer that the platform provides, and hands the bytes that were read to
  /// the given closure.
  ///
  /// - Parameter body: The closure to invoke with the bytes that were read. Its span is empty if the peer closed
  ///   its side of the connection.
  /// - Returns: Whatever is returned by `body`.
  public mutating func read<Return: ~Copyable>(
    _ body: (inout OutputRawSpan) -> Return
  ) async throws(IOError) -> Return {
    try await Self.read(connection: &self.connection, on: self.scheduler, body)
  }

  private static func read<Scheduler: TCPSocketOperationScheduler, Return: ~Copyable>(
    connection: inout (any Sendable)?,
    on scheduler: Scheduler,
    _ body: (inout OutputRawSpan) -> Return
  ) async throws(IOError) -> Return {
    var handle = Self.connection(connection, of: scheduler)
    defer { connection = handle }
    return try await scheduler.read(connection: &handle, body: body)
  }

  /// Writes all bytes of the given buffer to the socket.
  ///
  /// This can take several writes if the platform accepts only part of the bytes at a time.
  ///
  /// - Parameter buffer: The buffer to write.
  public mutating func write(from buffer: RawSpan) async throws(IOError) {
    try await Self.write(from: buffer, connection: self.connection, on: self.scheduler)
  }

  /// Writes the bytes that the given closure produces to the socket, using a buffer that the platform provides.
  ///
  /// - Parameters:
  ///   - minimumSize: The number of bytes that the buffer holds at least.
  ///   - body: The closure to invoke with the buffer to fill.
  /// - Returns: Whatever is returned by `body`.
  public mutating func write<Return: ~Copyable>(
    minimumSize: Int,
    _ body: (inout OutputRawSpan) -> Return
  ) async throws(IOError) -> Return {
    try await Self.write(connection: self.connection, on: self.scheduler, minimumSize: minimumSize, body)
  }

  private static func write<Scheduler: TCPSocketOperationScheduler, Return: ~Copyable>(
    connection: (any Sendable)?,
    on scheduler: Scheduler,
    minimumSize: Int,
    _ body: (inout OutputRawSpan) -> Return
  ) async throws(IOError) -> Return {
    try await scheduler.write(
      connection: Self.connection(connection, of: scheduler),
      minimumSize: minimumSize,
      body: body
    )
  }

  private static func write<Scheduler: TCPSocketOperationScheduler>(
    from buffer: RawSpan,
    connection: (any Sendable)?,
    on scheduler: Scheduler
  ) async throws(IOError) {
    let connection = Self.connection(connection, of: scheduler)
    var remaining = buffer
    while !remaining.isEmpty {
      let count = try await scheduler.write(connection: connection, from: remaining)
      assert(count > 0, "The scheduler wrote no byte of a buffer that isn't empty")
      remaining = remaining.extracting(droppingFirst: count)
    }
  }

  /// Shuts down one or both directions of the socket.
  ///
  /// Shutting down the write direction sends a `FIN` to the peer, which observes it as the end of the stream
  /// once it has received all data that is still in flight. The socket can still be read from afterwards.
  ///
  /// - Parameter direction: The direction to shut down.
  public mutating func shutdown(_ direction: SocketShutdownDirection) async throws(IOError) {
    try await Self.shutdown(direction, connection: self.connection, on: self.scheduler)
  }

  private static func shutdown<Scheduler: TCPSocketOperationScheduler>(
    _ direction: SocketShutdownDirection,
    connection: (any Sendable)?,
    on scheduler: Scheduler
  ) async throws(IOError) {
    try await scheduler.shutdown(connection: Self.connection(connection, of: scheduler), direction: direction)
  }

  /// Closes the socket.
  public consuming func close() async throws(IOError) {
    try await Self.close(self.connection.take(), on: self.scheduler)
  }

  private static func close<Scheduler: TCPSocketOperationScheduler>(
    _ connection: (any Sendable)?,
    on scheduler: Scheduler
  ) async throws(IOError) {
    let connection = connection as! Scheduler.TCPConnection
    try await scheduler.close(connection: connection)
  }

  /// Returns the handle of the socket as the handle type of the given scheduler.
  ///
  /// - Parameters:
  ///   - connection: The erased handle of the socket.
  ///   - scheduler: The scheduler that services the socket.
  private static func connection<Scheduler: TCPSocketOperationScheduler>(
    _ connection: (any Sendable)?,
    of scheduler: Scheduler
  ) -> Scheduler.TCPConnection {
    // The handle was created by this scheduler, and it is only `nil` once
    // the socket is closed, which consumes it. So the cast cannot fail.
    connection as! Scheduler.TCPConnection
  }

  deinit {
    if self.connection != nil {
      fatalError("A TCPConnection was destroyed without being closed.")
    }
  }
}

// MARK: - Reading and writing concurrently

@available(anyAppleOS 27.0, *)
extension TCPConnection {
  /// The read direction of a connection, lent out by ``TCPConnection/withSplit(_:)``.
  public struct ReadHalf: ~Copyable, ~Escapable, Sendable {
    /// The scheduler that services the socket.
    private let scheduler: any TCPSocketOperationScheduler

    /// The scheduler's handle of the socket.
    private var connection: (any Sendable)?

    @_lifetime(borrow owner)
    fileprivate init(_ owner: borrowing TCPConnection) {
      self.scheduler = owner.scheduler
      self.connection = owner.connection
    }

    /// Reads once from the socket into the free capacity of the given buffer.
    ///
    /// The bytes are appended to the buffer. A read can return fewer bytes than the free capacity of the
    /// buffer.
    ///
    /// - Parameter buffer: The buffer to read into.
    /// - Returns: The number of bytes read. Zero indicates that the peer closed its side of the connection, or
    ///   that the buffer has no free capacity.
    @discardableResult
    public mutating func read(into buffer: inout OutputRawSpan) async throws(IOError) -> Int {
      try await TCPConnection.read(into: &buffer, connection: self.connection, on: self.scheduler)
    }

    /// Reads once from the socket into a buffer that the platform provides.
    ///
    /// - Returns: The buffer with the bytes that were read, which the caller has to return.
    public mutating func read() async throws(IOError) -> LeasedBuffer {
      try await TCPConnection.read(connection: &self.connection, on: self.scheduler)
    }

    /// Reads once from the socket into a buffer that the platform provides, and hands the bytes that were read
    /// to the given closure.
    ///
    /// - Parameter body: The closure to invoke with the bytes that were read. Its span is empty if the peer
    ///   closed its side of the connection.
    /// - Returns: Whatever is returned by `body`.
    public mutating func read<Return: ~Copyable>(
      _ body: (inout OutputRawSpan) -> Return
    ) async throws(IOError) -> Return {
      try await TCPConnection.read(connection: &self.connection, on: self.scheduler, body)
    }
  }

  /// The write direction of a connection, lent out by ``TCPConnection/withSplit(_:)``.
  public struct WriteHalf: ~Copyable, ~Escapable, Sendable {
    /// The scheduler that services the socket.
    private let scheduler: any TCPSocketOperationScheduler

    /// The scheduler's handle of the socket.
    private let connection: (any Sendable)?

    @_lifetime(borrow owner)
    fileprivate init(_ owner: borrowing TCPConnection) {
      self.scheduler = owner.scheduler
      self.connection = owner.connection
    }

    /// Writes all bytes of the given buffer to the socket.
    ///
    /// This can take several writes if the platform accepts only part of the bytes at a time.
    ///
    /// - Parameter buffer: The buffer to write.
    public mutating func write(from buffer: RawSpan) async throws(IOError) {
      try await TCPConnection.write(from: buffer, connection: self.connection, on: self.scheduler)
    }

    /// Writes the bytes that the given closure produces to the socket, using a buffer that the platform
    /// provides.
    ///
    /// - Parameters:
    ///   - minimumSize: The number of bytes that the buffer holds at least.
    ///   - body: The closure to invoke with the buffer to fill.
    /// - Returns: Whatever is returned by `body`.
    public mutating func write<Return: ~Copyable>(
      minimumSize: Int,
      _ body: (inout OutputRawSpan) -> Return
    ) async throws(IOError) -> Return {
      try await TCPConnection.write(connection: self.connection, on: self.scheduler, minimumSize: minimumSize, body)
    }

    /// Shuts down the write direction of the socket.
    ///
    /// This sends a `FIN` to the peer, which observes it as the end of the stream once it has received all
    /// data that is still in flight.
    public mutating func shutdown() async throws(IOError) {
      try await TCPConnection.shutdown(.write, connection: self.connection, on: self.scheduler)
    }
  }

  /// Lends the read and the write direction of the connection to the given closure.
  ///
  /// The halves can be used concurrently allowing protocols to sends and receives independently. Their
  /// methods are `mutating`, so that every half is only used by one task at a time.
  ///
  /// ```swift
  /// let reply = try await connection.withSplit { readHalf, writeHalf in
  ///   let (reply, _) = try await withConcurrently {
  ///     try await readReply(from: &readHalf)
  ///   } _: {
  ///     try await writeHalf.write(from: request.bytes)
  ///     try await writeHalf.shutdown()
  ///   }
  ///   return reply
  /// }
  /// ```
  ///
  /// - Important: The halves cannot escape the closure, so the connection keeps owning the socket
  /// and must still be closed afterwards.
  ///
  /// - Parameter body: The closure that the halves are lent to.
  /// - Returns: The value that the closure returned.
  public nonisolated(nonsending) func withSplit<Return, Failure: Error>(
    _ body: nonisolated(nonsending) (inout ReadHalf, inout WriteHalf) async throws(Failure) -> Return
  ) async throws(Failure) -> Return {
    var readHalf = ReadHalf(self)
    var writeHalf = WriteHalf(self)
    return try await body(&readHalf, &writeHalf)
  }
}
#endif
