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

/// The sizes that a pool keeps buffers of: the minimum size, doubled up to the maximum size.
@available(anyAppleOS 27.0, *)
package struct BufferSizeClasses: Hashable, Sendable {
  package let minimumSize: Int

  /// The size of the largest class, which is at most the maximum size.
  package let largestSize: Int

  package let count: Int

  package init(minimumSize: Int, maximumSize: Int) {
    precondition(
      minimumSize >= BufferReturnQueue.headerSize && maximumSize >= minimumSize,
      "The buffers have to hold the header of a returned buffer, and the maximum can't be below the minimum"
    )
    var largestSize = minimumSize
    var count = 1
    while largestSize <= maximumSize / 2 {
      largestSize *= 2
      count += 1
    }
    self.minimumSize = minimumSize
    self.largestSize = largestSize
    self.count = count
  }

  /// The index of the smallest class that holds the capacity, or `nil` if it's larger than every class.
  func index(forCapacity capacity: Int) -> Int? {
    guard capacity <= self.largestSize else {
      return nil
    }
    let ratio = (capacity + self.minimumSize - 1) / self.minimumSize
    return ratio <= 1 ? 0 : Int.bitWidth - (ratio - 1).leadingZeroBitCount
  }

  /// The index of the class of exactly this size, or `nil` if no class has it.
  func index(ofSize size: Int) -> Int? {
    guard let index = self.index(forCapacity: size), self.size(ofClass: index) == size else {
      return nil
    }
    return index
  }

  func size(ofClass index: Int) -> Int {
    self.minimumSize << index
  }

  /// Makes a receive sizer that moves between the sizes of the classes.
  func makeReceiveSizer(state: AdaptiveReceiveBufferSizer.State) -> AdaptiveReceiveBufferSizer {
    AdaptiveReceiveBufferSizer(minimumSize: self.minimumSize, maximumSize: self.largestSize, state: state)
  }
}

#endif
#endif
