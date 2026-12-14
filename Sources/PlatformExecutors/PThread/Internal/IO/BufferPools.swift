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

/// The buffer pools of an executor.
@available(anyAppleOS 27.0, *)
package struct BufferPools: ~Copyable {
  package let returns: BufferReturnQueue

  package var receive: AdaptiveReceiveBufferPool

  package var write: WriteBufferPool

  package var file: FileBufferPool

  package init(_ configuration: PThreadIOBackend.ProvidedBuffers) {
    let returns = BufferReturnQueue()
    self.returns = returns
    self.receive = AdaptiveReceiveBufferPool(configuration.receive, returns: returns)
    self.write = WriteBufferPool(configuration.write, returns: returns)
    self.file = FileBufferPool(configuration.file, returns: returns)
  }

  deinit {
    self.returns.close()
  }

  /// Makes the calling thread the owner, whose returns skip the atomic stack.
  package func activate() {
    self.returns.activate()
  }

  /// Frees the returned buffers, and makes later returns free their buffer.
  package func close() {
    self.returns.close()
  }

  package mutating func leaseReceiveBuffer(minimumCapacity capacity: Int) -> LeasedBuffer {
    if let lease = self.leaseFreeReceiveBuffer(minimumCapacity: capacity) {
      return lease
    }
    return self.receive.allocator.allocate(minimumCapacity: capacity)
  }

  /// Lends out a free receive buffer that holds the capacity, or returns `nil` if there is none.
  package mutating func leaseFreeReceiveBuffer(minimumCapacity capacity: Int) -> LeasedBuffer? {
    if let lease = self.receive.leaseFreeBuffer(minimumCapacity: capacity) {
      return lease
    }
    self.reclaimReturnedBuffers()
    return self.receive.leaseFreeBuffer(minimumCapacity: capacity)
  }

  package mutating func leaseWriteBuffer(minimumCapacity capacity: Int) -> LeasedBuffer {
    if let lease = self.write.leaseFreeBuffer(minimumCapacity: capacity) {
      return lease
    }
    self.reclaimReturnedBuffers()
    return self.write.lease(minimumCapacity: capacity)
  }

  package mutating func leaseFileBuffer(capacity: Int) -> LeasedBuffer {
    if let lease = self.file.leaseFreeBuffer(capacity: capacity) {
      return lease
    }
    self.reclaimReturnedBuffers()
    return self.file.lease(capacity: capacity)
  }

  /// Takes the returned buffers back into their pools.
  package mutating func reclaimReturnedBuffers() {
    self.returns.takeAll { buffer, kind in
      switch kind {
      case .receive:
        self.receive.reclaim(buffer)
      case .write:
        self.write.reclaim(buffer)
      case .file:
        self.file.reclaim(buffer)
      }
    }
  }
}

#endif
#endif
