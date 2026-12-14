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

/// The buffers of file reads, of the chunk size that the caller asks for.
///
/// It is separate from the other pools, so that large file chunks and their smaller buffers don't evict each
/// other. The executor's thread leases from the free lists. Another thread gets a new buffer from ``allocator``,
/// which the pool adopts when it comes back.
@available(anyAppleOS 27.0, *)
package struct FileBufferPool: ~Copyable {
  private var freeLists: BufferFreeLists

  package let allocator: BufferAllocator

  init(_ configuration: PThreadIOBackend.ProvidedBuffers.Pool, returns: BufferReturnQueue) {
    let sizeClasses = BufferSizeClasses(
      minimumSize: configuration.minimumBufferSize,
      maximumSize: configuration.maximumBufferSize
    )
    self.freeLists = BufferFreeLists(sizeClasses: sizeClasses, retainedByteCount: configuration.retainedByteCount)
    self.allocator = BufferAllocator(sizeClasses: sizeClasses, kind: .file, returns: returns)
  }

  package var freeBufferCount: Int { self.freeLists.freeBufferCount }

  package var freeByteCount: Int { self.freeLists.freeByteCount }

  /// Lends out a free buffer that holds the chunk, or returns `nil` if there is none.
  mutating func leaseFreeBuffer(capacity: Int) -> LeasedBuffer? {
    guard let buffer = self.freeLists.pop(forCapacity: capacity) else {
      return nil
    }
    return self.allocator.lease(buffer)
  }

  /// Lends out a buffer that holds the chunk, which is allocated if there is no free one.
  mutating func lease(capacity: Int) -> LeasedBuffer {
    if let lease = self.leaseFreeBuffer(capacity: capacity) {
      return lease
    }
    return self.allocator.allocate(minimumCapacity: capacity)
  }

  mutating func reclaim(_ buffer: consuming PooledBuffer) {
    self.freeLists.reclaim(buffer)
  }
}

#endif
#endif
