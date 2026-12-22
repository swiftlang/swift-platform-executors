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

// MARK: - Leasing buffers

@available(anyAppleOS 27.0, *)
extension PThreadExecutor {
  /// Lends out an empty buffer of at least the capacity to fill with the bytes of a socket write.
  ///
  /// Any thread can call this. Off the executor's thread the buffer is new, and the pool adopts it when it's returned.
  package func acquireWriteBuffer(minimumCapacity capacity: Int) -> LeasedBuffer {
    guard self.onExecutor else {
      return self.writeBufferAllocator.allocate(minimumCapacity: capacity)
    }
    return self.bufferPools.leaseWriteBuffer(minimumCapacity: capacity)
  }

  /// Lends out an empty buffer of at least the capacity for one chunk of a file read or write.
  ///
  /// Any thread can call this. Off the executor's thread the buffer is new, and the pool adopts it when it's returned.
  package func acquireFileBuffer(capacity: Int) -> LeasedBuffer {
    guard self.onExecutor else {
      return self.fileBufferAllocator.allocate(minimumCapacity: capacity)
    }
    return self.bufferPools.leaseFileBuffer(capacity: capacity)
  }

  /// Lends out an empty buffer of at least the capacity for a socket receive.
  ///
  /// Any thread can call this. Off the executor's thread the buffer is new, and the pool adopts it when it's returned.
  package func acquireReceiveBuffer(minimumCapacity capacity: Int) -> LeasedBuffer {
    guard self.onExecutor else {
      return self.receiveBufferAllocator.allocate(minimumCapacity: capacity)
    }
    return self.bufferPools.leaseReceiveBuffer(minimumCapacity: capacity)
  }

  package func leaseBuffer(minimumSize: Int) -> LeasedBuffer {
    self.acquireWriteBuffer(minimumCapacity: minimumSize)
  }

  /// Takes the returned buffers back and counts the free buffers of each pool, so that tests can check that
  /// leases reuse them.
  ///
  /// - Important: Only the executor's thread can call this.
  package func freeBufferCounts() -> (receive: Int, write: Int, file: Int) {
    self.bufferPools.reclaimReturnedBuffers()
    return (
      self.bufferPools.receive.freeBufferCount,
      self.bufferPools.write.freeBufferCount,
      self.bufferPools.file.freeBufferCount
    )
  }

  /// Waits until the kernel has data to read from the socket, without reading it.
  internal func waitUntilReadable(_ socket: CInt) async throws(IOError) {
    _ = try await unsafe self.perform(.waitReadable(socket: socket)) { continuation in
      .byteCount(continuation)
    }
  }
}

// MARK: - Reading

@available(anyAppleOS 27.0, *)
extension PThreadExecutor {
  /// Reads once from a stream socket into a buffer of the executor.
  ///
  /// This waits until the socket is readable and reads into a buffer of the pool then, so a read that waits holds no
  /// buffer. The size of the buffer follows from what the socket received before.
  ///
  /// - Parameters:
  ///   - socket: The file descriptor of the socket.
  ///   - sizerState: The state of the receive sizer of the socket, which this updates.
  /// - Returns: The buffer with the bytes that were read, which is empty at the end of the stream.
  internal func readSocket(
    _ socket: CInt,
    sizerState: inout AdaptiveReceiveBufferSizer.State
  ) async throws(IOError) -> LeasedBuffer {
    var sizer = self.receiveBufferAllocator.sizeClasses.makeReceiveSizer(state: sizerState)
    // Wait without a buffer, so that a read that waits holds no memory.
    try await self.waitUntilReadable(socket)
    var lease = self.acquireReceiveBuffer(minimumCapacity: sizer.nextSize)
    do throws(IOError) {
      _ = try await lease.edit { span async throws(IOError) in try await self.readSocket(socket, into: &span) }
    } catch {
      lease.return()
      throw error
    }
    return Self.record(lease, with: &sizer, into: &sizerState)
  }

  /// Records what a receive got with the sizer of its socket.
  private static func record(
    _ lease: consuming LeasedBuffer,
    with sizer: inout AdaptiveReceiveBufferSizer,
    into state: inout AdaptiveReceiveBufferSizer.State
  ) -> LeasedBuffer {
    sizer.record(receivedCount: lease.count, capacity: lease.capacity)
    state = sizer.state
    return lease
  }
}
#endif
#endif
