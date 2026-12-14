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

/// Allocates leased buffers correctly configuring the release closure.
@available(anyAppleOS 27.0, *)
@safe
package struct BufferAllocator: Sendable {
  let sizeClasses: BufferSizeClasses

  /// Gives a buffer back to the executor, made once so that a lease doesn't allocate a closure.
  let release: @Sendable (UnsafeMutableRawBufferPointer) -> Void

  init(sizeClasses: BufferSizeClasses, kind: BufferPoolKind, returns: BufferReturnQueue) {
    self.sizeClasses = sizeClasses
    unsafe self.release = returns.makeRelease(for: kind)
  }

  /// Allocates a buffer of the class that holds the capacity, or of exactly the capacity if no class does.
  ///
  /// The pool frees a buffer without a class when it comes back.
  package func allocate(minimumCapacity capacity: Int) -> LeasedBuffer {
    let size = self.sizeClasses.index(forCapacity: capacity).map(self.sizeClasses.size(ofClass:))
    return self.lease(.allocate(size ?? capacity))
  }

  func lease(_ buffer: consuming PooledBuffer) -> LeasedBuffer {
    unsafe LeasedBuffer(adopting: buffer.take(), initializedCount: 0, release: self.release)
  }
}

#endif
#endif
