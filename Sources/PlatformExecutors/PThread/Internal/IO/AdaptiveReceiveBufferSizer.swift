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

/// Decides the size of the next buffer from how many bytes the earlier buffers got.
///
/// The size doubles when the bytes filled a buffer, up to the maximum, and halves again after two small
/// counts in a row, down to the minimum.
@available(anyAppleOS 27.0, *)
package struct AdaptiveReceiveBufferSizer: Hashable, Sendable {
  /// What the user of a sizer keeps between buffers.
  package struct State: Hashable, Sendable {
    /// The size of the next buffer. The sizer clamps it to its sizes, so zero starts at the smallest one.
    package var nextSize: Int

    /// Whether the last buffer got a small count, so that a second one makes the buffers shrink.
    package var lastUseWasSmall: Bool

    package init(nextSize: Int = 0, lastUseWasSmall: Bool = false) {
      self.nextSize = nextSize
      self.lastUseWasSmall = lastUseWasSmall
    }
  }

  package let minimumSize: Int

  package let maximumSize: Int

  package private(set) var state: State

  package var nextSize: Int { self.state.nextSize }

  init(minimumSize: Int, maximumSize: Int, state: State) {
    self.minimumSize = minimumSize
    self.maximumSize = maximumSize
    self.state = state
    self.state.nextSize = min(max(state.nextSize, minimumSize), maximumSize)
  }

  /// Records how many bytes a buffer of the given capacity got.
  package mutating func record(receivedCount count: Int, capacity: Int) {
    if count >= capacity {
      // The bytes filled the buffer, so there may have been more.
      self.state.nextSize = max(self.state.nextSize, min(capacity * 2, self.maximumSize))
      self.state.lastUseWasSmall = false
    } else if count <= self.state.nextSize / 4 && self.state.nextSize > self.minimumSize {
      // Shrink after two small counts in a row, so that a single small one doesn't undo the growth.
      if self.state.lastUseWasSmall {
        self.state.nextSize = max(self.state.nextSize / 2, self.minimumSize)
        self.state.lastUseWasSmall = false
      } else {
        self.state.lastUseWasSmall = true
      }
    } else {
      self.state.lastUseWasSmall = false
    }
  }
}

#endif
#endif
