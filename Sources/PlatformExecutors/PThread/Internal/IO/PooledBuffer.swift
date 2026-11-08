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

/// A buffer that a pool owns, described by its address so that the state of a pool holds no pointers.
///
/// It owns its memory and frees it when it's dropped, unless ``take()`` hands the memory to a lease.
@available(anyAppleOS 27.0, *)
package struct PooledBuffer: ~Copyable {
  let address: UInt
  let size: Int

  init(address: UInt, size: Int) {
    self.address = address
    self.size = size
  }

  init(_ memory: UnsafeMutableRawBufferPointer) {
    self.address = UInt(bitPattern: memory.baseAddress)
    self.size = memory.count
  }

  /// Allocates a buffer. The memory is not touched, so the pages are only committed once the buffer is used.
  static func allocate(_ size: Int) -> PooledBuffer {
    unsafe PooledBuffer(.allocate(byteCount: size, alignment: 16))
  }

  private var memory: UnsafeMutableRawBufferPointer {
    unsafe UnsafeMutableRawBufferPointer(start: UnsafeMutableRawPointer(bitPattern: self.address), count: self.size)
  }

  /// Gives up the ownership of the memory, which the caller then has to free.
  consuming func take() -> UnsafeMutableRawBufferPointer {
    let memory = unsafe self.memory
    discard self
    return unsafe memory
  }

  deinit {
    unsafe self.memory.deallocate()
  }
}

#endif
#endif
