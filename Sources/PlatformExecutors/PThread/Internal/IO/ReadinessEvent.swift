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

#if os(Linux) || os(Android) || os(FreeBSD) || canImport(Darwin)
/// The events that a registration is interested in.
package struct ReadinessInterest: OptionSet, Hashable {
  package var rawValue: UInt8

  package init(rawValue: UInt8) {
    self.rawValue = rawValue
  }

  /// The file descriptor became readable.
  package static var read: ReadinessInterest { ReadinessInterest(rawValue: 1 << 0) }

  /// The file descriptor became writable.
  package static var write: ReadinessInterest { ReadinessInterest(rawValue: 1 << 1) }
}

/// An event that a readiness based backend reported for a registered file descriptor.
package struct ReadinessEvent {
  /// The identifier of the registration that this event belongs to.
  package var registrationID: UInt32

  /// The file descriptor that this event belongs to.
  package var fileDescriptor: CInt

  /// Whether the file descriptor is readable.
  ///
  /// This is also set when the peer closed its side of the connection since the read that follows reports
  /// the end of the stream.
  package var isReadable: Bool

  /// Whether the file descriptor is writable.
  package var isWritable: Bool

  /// Whether the file descriptor has a pending error.
  package var isError: Bool

  package init(
    registrationID: UInt32,
    fileDescriptor: CInt,
    isReadable: Bool,
    isWritable: Bool,
    isError: Bool
  ) {
    self.registrationID = registrationID
    self.fileDescriptor = fileDescriptor
    self.isReadable = isReadable
    self.isWritable = isWritable
    self.isError = isError
  }
}
#endif
