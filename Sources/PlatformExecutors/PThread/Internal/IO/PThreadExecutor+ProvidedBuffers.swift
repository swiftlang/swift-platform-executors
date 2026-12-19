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
#endif
#endif
