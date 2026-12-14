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
import Synchronization

/// The pool of an executor that a buffer belongs to.
@available(anyAppleOS 27.0, *)
package enum BufferPoolKind: UInt, Sendable {
  case receive
  case write
  case file
}

/// The returned buffers of an executor's pools, which wait for the executor's thread to take them back.
///
/// Both lists are intrusive: a returned buffer holds the link to the next one and its size in its first bytes.
/// The owner thread returns to a plain list. Other threads push onto a lock-free stack, which the owner takes
/// in one exchange. After ``close()`` a returned buffer is freed right away.
///
/// Leases keep the queue alive, so it can outlive its executor.
@available(anyAppleOS 27.0, *)
@safe
package final class BufferReturnQueue: @unchecked Sendable {
  /// The bytes at the start of a returned buffer that hold the link and the size.
  package static var headerSize: Int { 2 * MemoryLayout<UInt>.size }

  /// The marker of ``returned`` after ``close()``. No buffer can have this address.
  private static var closed: UInt { 1 }

  /// The head of the stack of buffers that other threads returned, or zero if it is empty.
  private let returned = Atomic<UInt>(0)

  /// The identity of the thread that owns the pools, or zero if there is none.
  private let owner = Atomic<UInt>(0)

  /// The head of the list of buffers that the owner returned. Only the owner touches it.
  private var ownerReturned: UInt = 0

  package init() {}

  /// Makes the calling thread the owner.
  package func activate() {
    self.owner.store(PThread.currentThreadIdentity, ordering: .relaxed)
  }

  /// Makes a closure that returns the memory of a lease to the pool of the given kind.
  func makeRelease(for kind: BufferPoolKind) -> @Sendable (UnsafeMutableRawBufferPointer) -> Void {
    { [queue = self] memory in unsafe queue.giveBack(memory, kind: kind) }
  }

  /// Returns a buffer from any thread.
  private func giveBack(_ memory: UnsafeMutableRawBufferPointer, kind: BufferPoolKind) {
    let node = memory.baseAddress!
    unsafe node.storeBytes(
      of: UInt(memory.count) << 3 | kind.rawValue,
      toByteOffset: MemoryLayout<UInt>.size,
      as: UInt.self
    )
    let address = UInt(bitPattern: node)

    if self.owner.load(ordering: .relaxed) == PThread.currentThreadIdentity {
      unsafe node.storeBytes(of: self.ownerReturned, as: UInt.self)
      self.ownerReturned = address
      return
    }

    var head = self.returned.load(ordering: .relaxed)
    while true {
      if head == Self.closed {
        unsafe memory.deallocate()
        return
      }
      unsafe node.storeBytes(of: head, as: UInt.self)
      // The release publishes the header to the owner, which acquires it when it takes the stack.
      let (exchanged, original) = self.returned.compareExchange(
        expected: head,
        desired: address,
        ordering: .releasing
      )
      if exchanged {
        return
      }
      head = original
    }
  }

  /// Hands every returned buffer to the closure.
  ///
  /// - Important: Only the owner can call this.
  package func takeAll(_ body: (consuming PooledBuffer, BufferPoolKind) -> Void) {
    var cursor = self.ownerReturned
    self.ownerReturned = 0
    Self.forEach(startingAt: cursor, body)

    // A relaxed load first, so that a tick with nothing returned does no read-modify-write.
    cursor = self.returned.load(ordering: .relaxed)
    guard cursor != 0 && cursor != Self.closed else {
      return
    }
    cursor = self.returned.exchange(0, ordering: .acquiring)
    Self.forEach(startingAt: cursor, body)
  }

  /// Frees every returned buffer, and makes the threads that return a buffer after this free it.
  ///
  /// - Important: Only the owner can call this, or any thread once the owner thread ended.
  package func close() {
    self.owner.store(0, ordering: .relaxed)
    var cursor = self.ownerReturned
    self.ownerReturned = 0
    Self.forEach(startingAt: cursor, Self.free)
    cursor = self.returned.exchange(Self.closed, ordering: .acquiring)
    if cursor != Self.closed {
      Self.forEach(startingAt: cursor, Self.free)
    }
  }

  /// Frees a buffer by dropping it.
  private static func free(_ buffer: consuming PooledBuffer, kind: BufferPoolKind) {}

  private static func forEach(startingAt address: UInt, _ body: (consuming PooledBuffer, BufferPoolKind) -> Void) {
    var address = address
    while address != 0 {
      let node = unsafe UnsafeMutableRawPointer(bitPattern: address)!
      let next = unsafe node.load(as: UInt.self)
      let sizeAndKind = unsafe node.load(fromByteOffset: MemoryLayout<UInt>.size, as: UInt.self)
      let buffer = PooledBuffer(address: address, size: Int(sizeAndKind >> 3))
      body(buffer, BufferPoolKind(rawValue: sizeAndKind & 0b111)!)
      address = next
    }
  }

  deinit {
    // Every lease holds the queue, so nothing can be returned anymore.
    self.close()
  }
}

#endif
#endif
