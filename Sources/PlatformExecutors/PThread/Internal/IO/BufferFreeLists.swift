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
import BasicContainers

/// The free buffers of a pool.
@available(anyAppleOS 27.0, *)
struct BufferFreeLists: ~Copyable {
  let sizeClasses: BufferSizeClasses

  let retainedByteCount: Int

  /// The free buffers of each size class, by the index of the class.
  private var lists: RigidArray<RigidArray<PooledBuffer>>

  private(set) var freeBufferCount = 0

  private(set) var freeByteCount = 0

  init(sizeClasses: BufferSizeClasses, retainedByteCount: Int) {
    precondition(retainedByteCount >= 0, "The retained byte count can't be negative")
    self.sizeClasses = sizeClasses
    self.retainedByteCount = retainedByteCount
    self.lists = RigidArray(capacity: sizeClasses.count)
    for index in 0..<sizeClasses.count {
      self.lists.append(RigidArray(capacity: retainedByteCount / sizeClasses.size(ofClass: index)))
    }
  }

  /// Takes a free buffer of the class that holds the capacity, or returns `nil` if that class has none.
  mutating func pop(forCapacity capacity: Int) -> PooledBuffer? {
    guard let index = self.sizeClasses.index(forCapacity: capacity),
      let buffer = self.lists[index].popLast()
    else {
      return nil
    }
    self.freeBufferCount -= 1
    self.freeByteCount -= buffer.size
    return buffer
  }

  /// Keeps a returned buffer if it has the size of a class and fits the retained bytes, and frees it otherwise.
  mutating func reclaim(_ buffer: consuming PooledBuffer) {
    guard let index = self.sizeClasses.index(ofSize: buffer.size),
      self.freeByteCount + buffer.size <= self.retainedByteCount
    else {
      return
    }
    self.freeBufferCount += 1
    self.freeByteCount += buffer.size
    self.lists[index].append(buffer)
  }
}

#endif
#endif
