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

#if os(Linux) || os(Android) || os(FreeBSD) || canImport(Darwin) || os(WASI)

#if !canImport(Darwin) && !canImport(Glibc) && !canImport(Musl) && !canImport(Android) && !os(WASI)
#error("Unsupported platform")
#endif

/// The selector of an executor's thread, which waits for wake ups and clock deadlines.
///
/// The selector always belongs to the executor's thread, whether or not an I/O driver is installed
/// on the executor. A driver that performs I/O is handed the selector when the executor waits, so
/// readiness based mechanisms can wait on it, and its wake up handle stays valid when a driver is
/// installed later.
#if canImport(Darwin)
@available(macOS 15.0, iOS 18.0, watchOS 11.0, tvOS 18.0, visionOS 2.0, *)
package typealias PlatformSelector = KQueueSelector
#elseif canImport(Glibc) || canImport(Musl) || canImport(Android)
@available(macOS 14.0, iOS 17.0, watchOS 10.0, tvOS 17.0, *)
package typealias PlatformSelector = EpollSelector
#elseif os(WASI)
@available(macOS 15.0, iOS 18.0, watchOS 11.0, tvOS 18.0, visionOS 2.0, *)
package typealias PlatformSelector = ConditionSelector
#endif

#endif
