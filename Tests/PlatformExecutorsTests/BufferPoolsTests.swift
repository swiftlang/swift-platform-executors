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
#if os(Linux) || os(FreeBSD) || canImport(Darwin)

import BasicContainers
import Dispatch
import Testing
@_spi(ExperimentalScheduling) @_spi(ConcurrencyExecutors) @_spi(ExperimentalCustomExecutors) import PlatformExecutors

/// The tests are synchronous, so that the test's thread is the owner of the pools for the whole test.
@Suite
struct BufferPoolsTests {
  /// Holds a lease so that another thread can return it.
  @available(anyAppleOS 27.0, *)
  private final class Slot: @unchecked Sendable {
    var lease: LeasedBuffer?

    init(_ lease: consuming LeasedBuffer) {
      self.lease = consume lease
    }
  }

  @available(anyAppleOS 27.0, *)
  private static func makePools(retainedByteCount: Int = 1 << 20) -> BufferPools {
    let pool = PThreadIOBackend.ProvidedBuffers.Pool(
      minimumBufferSize: 64,
      maximumBufferSize: 256,
      retainedByteCount: retainedByteCount
    )
    let pools = BufferPools(.init(receive: pool, write: pool, file: pool))
    pools.activate()
    return pools
  }

  @Test(arguments: [(1, 64), (64, 64), (65, 128), (200, 256), (256, 256), (300, 300)])
  @available(anyAppleOS 27.0, *)
  func aWriteLeaseHasTheSmallestClassThatHoldsTheRequestOrTheExactSizeAboveTheMaximum(
    requested: Int,
    capacity: Int
  ) {
    var pools = Self.makePools()
    let lease = pools.leaseWriteBuffer(minimumCapacity: requested)
    let leaseCapacity = lease.capacity
    #expect(leaseCapacity == capacity)
    lease.return()
  }

  @Test
  @available(anyAppleOS 27.0, *)
  func aLeaseThatFindsNoFreeBufferTakesTheReturnedBuffersBack() {
    var pools = Self.makePools()
    let first = pools.leaseWriteBuffer(minimumCapacity: 64)
    let second = pools.leaseWriteBuffer(minimumCapacity: 64)
    first.return()
    second.return()
    #expect(pools.write.freeBufferCount == 0)

    let again = pools.leaseWriteBuffer(minimumCapacity: 64)
    #expect(pools.write.freeBufferCount == 1)
    again.return()
  }

  @Test
  @available(anyAppleOS 27.0, *)
  func aReturnedBufferGoesBackToThePoolItCameFrom() {
    var pools = Self.makePools()
    pools.leaseFileBuffer(capacity: 64).return()
    pools.reclaimReturnedBuffers()
    #expect(pools.file.freeBufferCount == 1)
    #expect(pools.write.freeBufferCount == 0)
    #expect(pools.receive.freeBufferCount == 0)
  }

  @Test
  @available(anyAppleOS 27.0, *)
  func aBufferAboveTheMaximumIsFreedWhenItComesBack() {
    var pools = Self.makePools()
    pools.leaseWriteBuffer(minimumCapacity: 300).return()
    pools.reclaimReturnedBuffers()
    #expect(pools.write.freeBufferCount == 0)
  }

  @Test
  @available(anyAppleOS 27.0, *)
  func aPoolKeepsNoMoreThanItsRetainedBytes() {
    var pools = Self.makePools(retainedByteCount: 256)
    var leases = UniqueArray<LeasedBuffer>()
    for _ in 0..<5 {
      leases.append(pools.leaseWriteBuffer(minimumCapacity: 64))
    }
    while !leases.isEmpty {
      leases.removeLast().return()
    }
    pools.reclaimReturnedBuffers()
    #expect(pools.write.freeBufferCount == 4)
    #expect(pools.write.freeByteCount == 256)
  }

  @Test
  @available(anyAppleOS 27.0, *)
  func aBufferLeasedAndReturnedOnAnotherThreadIsAdopted() {
    var pools = Self.makePools()
    let allocator = pools.write.allocator
    let done = DispatchSemaphore(value: 0)
    DispatchQueue.global().async {
      allocator.allocate(minimumCapacity: 100).return()
      done.signal()
    }
    done.wait()

    pools.reclaimReturnedBuffers()
    #expect(pools.write.freeBufferCount == 1)
    #expect(pools.write.freeByteCount == 128)
  }

  @Test
  @available(anyAppleOS 27.0, *)
  func noBufferIsLostWhenManyThreadsReturnAtOnce() {
    let count = 512
    var pools = Self.makePools()
    var slots = [Slot]()
    for _ in 0..<count {
      slots.append(Slot(pools.leaseWriteBuffer(minimumCapacity: 64)))
    }

    let all = slots
    let threads = 8
    DispatchQueue.concurrentPerform(iterations: threads) { thread in
      for index in stride(from: thread, to: count, by: threads) {
        all[index].lease.take()!.return()
      }
    }
    pools.reclaimReturnedBuffers()
    #expect(pools.write.freeBufferCount == count)
  }

  @Test
  @available(anyAppleOS 27.0, *)
  func aBufferReturnedAfterClosingIsFreed() {
    var pools = Self.makePools()
    let onOwner = pools.leaseWriteBuffer(minimumCapacity: 64)
    let onOther = Slot(pools.leaseWriteBuffer(minimumCapacity: 64))
    pools.close()

    onOwner.return()
    let done = DispatchSemaphore(value: 0)
    DispatchQueue.global().async {
      onOther.lease.take()!.return()
      done.signal()
    }
    done.wait()

    pools.reclaimReturnedBuffers()
    #expect(pools.write.freeBufferCount == 0)
  }

  @Test
  @available(anyAppleOS 27.0, *)
  func aReceiveLeaseHasTheSizersNextSize() {
    var pools = Self.makePools()
    var sizer = pools.receive.makeSizer()
    sizer.record(receivedCount: 64, capacity: 64)
    let lease = pools.leaseReceiveBuffer(minimumCapacity: sizer.nextSize)
    let capacity = lease.capacity
    #expect(capacity == 128)
    lease.return()
  }

  @Test
  @available(anyAppleOS 27.0, *)
  func aSizerRestoredFromItsStateContinuesWhereItStopped() {
    let pools = Self.makePools()
    var sizer = pools.receive.makeSizer()
    sizer.record(receivedCount: 64, capacity: 64)
    sizer.record(receivedCount: 1, capacity: 128)
    var restored = pools.receive.makeSizer(state: sizer.state)
    #expect(restored.nextSize == 128)
    // The small receive before the state was kept counts, so a second one shrinks the buffers.
    restored.record(receivedCount: 1, capacity: 128)
    #expect(restored.nextSize == 64)
  }

  @Test
  @available(anyAppleOS 27.0, *)
  func theSizerGrowsWhenReceivesFillTheBufferUpToTheLargestClass() {
    let pools = Self.makePools()
    var sizer = pools.receive.makeSizer()
    sizer.record(receivedCount: 64, capacity: 64)
    #expect(sizer.nextSize == 128)
    sizer.record(receivedCount: 128, capacity: 128)
    #expect(sizer.nextSize == 256)
    sizer.record(receivedCount: 256, capacity: 256)
    #expect(sizer.nextSize == 256)
  }

  @Test
  @available(anyAppleOS 27.0, *)
  func theSizerShrinksAfterTwoSmallReceivesInARow() {
    let pools = Self.makePools()
    var sizer = pools.receive.makeSizer()
    sizer.record(receivedCount: 64, capacity: 64)
    sizer.record(receivedCount: 128, capacity: 128)
    #expect(sizer.nextSize == 256)

    sizer.record(receivedCount: 1, capacity: 256)
    #expect(sizer.nextSize == 256)
    // A receive in between that is not small starts over.
    sizer.record(receivedCount: 200, capacity: 256)
    sizer.record(receivedCount: 1, capacity: 256)
    #expect(sizer.nextSize == 256)
    sizer.record(receivedCount: 1, capacity: 256)
    #expect(sizer.nextSize == 128)

    for _ in 0..<10 {
      sizer.record(receivedCount: 1, capacity: 128)
    }
    #expect(sizer.nextSize == 64)
  }
}
#endif
#endif
