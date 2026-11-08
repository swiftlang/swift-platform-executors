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

/// An adaptive buffer pool that adapts the sizes over the lifetime of the ``AdaptiveReceiveBufferSizer``.
@available(anyAppleOS 27.0, *)
package struct AdaptiveReceiveBufferPool: ~Copyable {
  private var freeLists: BufferFreeLists

  package let allocator: BufferAllocator

  init(_ configuration: PThreadIOBackend.ProvidedBuffers.Pool, returns: BufferReturnQueue) {
    let sizeClasses = BufferSizeClasses(
      minimumSize: configuration.minimumBufferSize,
      maximumSize: configuration.maximumBufferSize
    )
    self.freeLists = BufferFreeLists(sizeClasses: sizeClasses, retainedByteCount: configuration.retainedByteCount)
    self.allocator = BufferAllocator(sizeClasses: sizeClasses, kind: .receive, returns: returns)
  }

  package var freeBufferCount: Int { self.freeLists.freeBufferCount }

  package var freeByteCount: Int { self.freeLists.freeByteCount }

  /// Makes a sizer that continues from the given state.
  ///
  /// - Parameter state: The state of an earlier sizer. The default starts at the smallest size.
  package func makeSizer(state: AdaptiveReceiveBufferSizer.State = .init()) -> AdaptiveReceiveBufferSizer {
    self.allocator.sizeClasses.makeReceiveSizer(state: state)
  }

  /// Lends out a free buffer that holds the capacity, or returns `nil` if there is none.
  mutating func leaseFreeBuffer(minimumCapacity capacity: Int) -> LeasedBuffer? {
    guard let buffer = self.freeLists.pop(forCapacity: capacity) else {
      return nil
    }
    return self.allocator.lease(buffer)
  }

  /// Lends out a buffer that holds the capacity, which is allocated if there is no free one.
  mutating func lease(minimumCapacity capacity: Int) -> LeasedBuffer {
    if let lease = self.leaseFreeBuffer(minimumCapacity: capacity) {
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
