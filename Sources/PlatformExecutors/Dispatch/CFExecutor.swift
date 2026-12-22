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

#if canImport(Darwin)
@_spi(ExperimentalScheduling) @_spi(ConcurrencyExecutors) @_spi(ExperimentalCustomExecutors) import _Concurrency
import Darwin

/// The run loop functions of CoreFoundation, if the process loaded
/// CoreFoundation.
///
/// The package looks the functions up and does not link CoreFoundation, so that
/// a process that does not use CoreFoundation does not load it.
internal enum CoreFoundation {
  private static let path = "/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation"

  /// The handle of CoreFoundation, or `nil` if the process did not load it. `RTLD_NOLOAD` does not load it.
  private nonisolated(unsafe) static let handle = unsafe dlopen(path, RTLD_NOLOAD)

  static var isPresent: Bool {
    unsafe self.handle != nil
  }

  private static func symbol<T>(_ name: String) -> T {
    guard let result = unsafe dlsym(self.handle, name) else {
      fatalError("Unable to look up \(name) in CoreFoundation")
    }
    return unsafe unsafeBitCast(result, to: T.self)
  }

  static let CFRunLoopRun: @convention(c) () -> Void = symbol("CFRunLoopRun")
  static let CFRunLoopGetMain: @convention(c) () -> OpaquePointer = unsafe symbol("CFRunLoopGetMain")
  static let CFRunLoopStop: @convention(c) (OpaquePointer) -> Void = unsafe symbol("CFRunLoopStop")
}

/// A main executor that runs the main run loop of CoreFoundation.
@available(macOS 9999, iOS 9999, watchOS 9999, tvOS 9999, visionOS 9999, *)
package final class CFMainExecutor: DispatchMainExecutor, @unchecked Sendable {
  /// Runs the run loop of the current thread until a call of ``stop()``.
  package override func run() throws {
    CoreFoundation.CFRunLoopRun()
  }

  /// Stops the innermost run of the main run loop. Any thread can call this.
  package override func stop() {
    unsafe CoreFoundation.CFRunLoopStop(CoreFoundation.CFRunLoopGetMain())
  }
}

/// The task executor that the runtime uses together with ``CFMainExecutor``. It is a ``DispatchGlobalTaskExecutor``.
@available(macOS 9999, iOS 9999, watchOS 9999, tvOS 9999, visionOS 9999, *)
package final class CFTaskExecutor: DispatchGlobalTaskExecutor, @unchecked Sendable {}

#endif
