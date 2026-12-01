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
//===----------------------------------------------------------------------===//
//
// This source file is part of the SwiftNIO open source project
//
// Copyright (c) 2017-2024 Apple Inc. and the SwiftNIO project authors
// Licensed under Apache License v2.0
//
// See LICENSE.txt for license information
// See CONTRIBUTORS.txt for the list of SwiftNIO project authors
//
// SPDX-License-Identifier: Apache-2.0
//
//===----------------------------------------------------------------------===//

#if canImport(Darwin)

import Darwin
#if canImport(BasicContainers)
package import BasicContainers
#elseif canImport(_PlatformExecutorsCollections)
package import _PlatformExecutorsCollections
#endif

private let sysKevent = unsafe kevent

/// A selector that uses kqueue for eventing.
///
/// The selector waits for wake ups, clock deadlines and the readiness of armed file descriptors.
/// It belongs to the executor's thread; a readiness based I/O mechanism layers its operations on
/// top of it.
@available(macOS 15.0, iOS 18.0, watchOS 11.0, tvOS 18.0, visionOS 2.0, *)
@safe
package struct KQueueSelector: ~Copyable {
  /// A handle that other threads use to wake this selector up.
  package struct WakeupHandle: Sendable {
    /// The kqueue file descriptor never changes so we can use it to wakeup the selector from any thread.
    fileprivate let kqueueFD: CInt
  }

  /// The file descriptor of the queue.
  fileprivate var kqueueFD: CInt

  /// The registration changes that have not been applied yet.
  ///
  /// kqueue takes a changelist in the same call that waits for events, so changes are accumulated here and
  /// applied by the next wait.
  private var pendingChanges = unsafe UniqueArray<Darwin.kevent>()

  /// The events buffer.
  private var events = unsafe UniqueArray<Darwin.kevent>(minimumCapacity: KQueueSelector.maxEvents)

  /// A handle that other threads use to wake this selector up.
  package var wakeupHandle: WakeupHandle {
    WakeupHandle(kqueueFD: self.kqueueFD)
  }
  /// The deadline that the continuous clock timer is armed for, to avoid re-arming it for a later one.
  fileprivate var armedContinuousClockDeadline: ContinuousClock.Instant?
  /// The deadline that the suspending clock timer is armed for, to avoid re-arming it for a later one.
  fileprivate var armedSuspendingClockDeadline: SuspendingClock.Instant?

  package init() throws {
    self.kqueueFD = try! Self.kqueue()

    var event = unsafe Darwin.kevent()
    unsafe event.ident = 0
    unsafe event.filter = Int16(EVFILT_USER)
    unsafe event.fflags = UInt32(NOTE_FFNOP)
    unsafe event.data = 0
    unsafe event.udata = nil
    unsafe event.flags = UInt16(EV_ADD | EV_ENABLE | EV_CLEAR)
    try withUnsafeMutablePointer(to: &event) { ptr in
      try unsafe Self.kqueueApplyEventChangeSet(
        kqueueFD: kqueueFD,
        keventBuffer: UnsafeMutableBufferPointer(start: ptr, count: 1)
      )
    }
  }

  deinit {
    // We try! all of the closes because close can only fail in the following ways:
    // - EINTR, which we eat in close
    // - EIO, which can only happen for on-disk files
    // - EBADF, which can't happen here because we would crash as EBADF is marked unacceptable
    // Therefore, we assert here that close will always succeed and if not, that's a bug we need to know
    // about.
    try! close(descriptor: self.kqueueFD)
  }

  @inline(never)
  fileprivate static func kqueue() throws -> CInt {
    return try retryingSyscall(blocking: false) {
      Darwin.kqueue()
    }.result
  }

  @inline(never)
  @discardableResult
  fileprivate static func kevent(
    kq: CInt,
    changelist: UnsafePointer<kevent>?,
    nchanges: CInt,
    eventlist: UnsafeMutablePointer<kevent>?,
    nevents: CInt,
    timeout: UnsafePointer<Darwin.timespec>?
  ) throws -> CInt {
    return try retryingSyscall(blocking: false) {
      unsafe sysKevent(kq, changelist, nchanges, eventlist, nevents, timeout)
    }.result
  }

  /// Apply a kqueue changeset by calling the `kevent` function with the `kevent`s supplied in `keventBuffer`.
  private static func kqueueApplyEventChangeSet(
    kqueueFD: CInt,
    keventBuffer: UnsafeMutableBufferPointer<kevent>
  ) throws {
    guard keventBuffer.count > 0 else {
      // nothing to do
      return
    }
    do {
      try unsafe Self.kevent(
        kq: kqueueFD,
        changelist: keventBuffer.baseAddress!,
        nchanges: CInt(keventBuffer.count),
        eventlist: nil,
        nevents: 0,
        timeout: nil
      )
    } catch let err as SyscallError {
      if err.errnoCode == EINTR {
        // See https://www.freebsd.org/cgi/man.cgi?query=kqueue&sektion=2
        // When kevent() call fails with EINTR error, all changes in the changelist have been applied.
        return
      }
      throw err
    }
  }

  private static func toKQueueTimeSpec(strategy: IOWaitStrategy) -> timespec? {
    switch strategy {
    case .block:
      return nil
    case .blockUntilTimeout:
      // Timer events will be handled by kqueue EVFILT_TIMER, so we block indefinitely
      return nil
    case .now:
      return timespec(tv_sec: 0, tv_nsec: 0)
    }
  }

  /// The maximum number of events that are processed in a single tick.
  private static var maxEvents: Int { 64 }

  /// Blocks until a registered file descriptor became ready, a timer fired or the wakeup was called.
  ///
  /// - Parameters:
  ///   - strategy: The strategy to use for blocking.
  /// Returns the timeout of `kevent` for the strategy.
  private mutating func prepareWait(strategy: IOWaitStrategy) -> timespec? {
    self.appendTimerChanges(strategy: strategy)
    return Self.toKQueueTimeSpec(strategy: strategy)
  }

  /// Applies the changelist, waits for events and writes them into the given output span.
  private static func waitForEvents(
    kqueueFD: CInt,
    changelist: UnsafeBufferPointer<Darwin.kevent>,
    timeout: timespec?,
    into events: inout OutputSpan<Darwin.kevent>
  ) throws {
    try unsafe events.withUnsafeMutableBufferPointer { buffer, initializedCount in
      assert(initializedCount == 0, "The events can only be written into an empty buffer")
      initializedCount = try unsafe timeout.withUnsafeOptionalPointer { ts in
        unsafe Int(
          try Self.kevent(
            kq: kqueueFD,
            changelist: changelist.baseAddress,
            nchanges: CInt(changelist.count),
            eventlist: buffer.baseAddress!,
            nevents: CInt(buffer.count),
            timeout: ts
          )
        )
      }
    }
  }

  /// Applies the changelist and waits, leaving the events in ``events``.
  private mutating func collectEvents(strategy: IOWaitStrategy) throws {
    let timeout = self.prepareWait(strategy: strategy)
    let kqueueFD = self.kqueueFD
    unsafe self.events.removeAll()
    try unsafe self.pendingChanges.span.withUnsafeBufferPointer { changelist in
      try unsafe self.events.edit { events in
        try unsafe Self.waitForEvents(
          kqueueFD: kqueueFD,
          changelist: changelist,
          timeout: timeout,
          into: &events
        )
      }
    }
    // The kernel has taken the changes, so we can clear the array.
    unsafe self.pendingChanges.removeAll()
  }

  /// Processes one event that ``collectEvents(strategy:)`` handed back.
  ///
  /// - Parameter event: The event to process.
  /// - Returns: The readiness of a file descriptor that an operation waits on, or `nil` if the event was one of
  ///   this selector's own or an expected failure of a change.
  private mutating func process(_ event: Darwin.kevent) -> ReadinessEvent? {
    if unsafe event.flags & UInt16(EV_ERROR) != 0 {
      // A change of the changelist failed. Applying changes in batches means
      // we can queue up a delete for a one-shot registration that the kernel
      // removed already, or for a file descriptor that was closed in the meantime,
      // so those two are expected and dropped.
      let errnoCode = unsafe CInt(event.data)
      if errnoCode == ENOENT || errnoCode == EBADF {
        return nil
      }
    }
    switch unsafe Int16(event.filter) {
    case Int16(EVFILT_USER):
      // User wakeup event - nothing to do, just unblocks
      return nil
    case Int16(EVFILT_TIMER):
      // Timer event - reset the corresponding timer state
      switch unsafe Int(event.ident) {
      case 1:
        // The continuous clock timer fired so it is not armed anymore.
        self.armedContinuousClockDeadline = nil
      case 2:
        // The suspending clock timer fired so it is not armed anymore.
        self.armedSuspendingClockDeadline = nil
      default:
        fatalError(unsafe "Unknown timer identifier in kqueue event: \(event.ident)")
      }
      return nil
    case Int16(EVFILT_READ), Int16(EVFILT_WRITE):
      let isRead = unsafe Int16(event.filter) == Int16(EVFILT_READ)
      return unsafe ReadinessEvent(
        registrationID: UInt32(UInt(bitPattern: event.udata)),
        fileDescriptor: CInt(event.ident),
        // `EV_EOF` is reported alongside readiness and the operation that
        // follows surfaces the end of the stream, so we treat it as being ready.
        isReadable: isRead,
        isWritable: !isRead,
        isError: event.flags & UInt16(EV_ERROR) != 0
      )
    default:
      fatalError(unsafe "Unknown filter type in kqueue event: \(event.filter)")
    }
  }

  /// Appends the timer changes for the given strategy.
  private mutating func appendTimerChanges(strategy: IOWaitStrategy) {
    guard case .blockUntilTimeout(let continuousClockInstant, let suspendingClockInstant) = strategy else {
      return
    }

    // Set up continuous clock timer (ident = 1)
    if let continuousClockInstant {
      let shouldSetTimer: Bool
      if let armedContinuousClockDeadline = self.armedContinuousClockDeadline {
        // Only set timer if new deadline is earlier
        shouldSetTimer = continuousClockInstant < armedContinuousClockDeadline
      } else {
        shouldSetTimer = true
      }

      if shouldSetTimer {
        let duration = ContinuousClock.now.duration(
          to: continuousClockInstant
        )
        let nanoseconds =
          Int(duration.components.seconds) * 1_000_000_000 + Int(duration.components.attoseconds / 1_000_000_000)
        unsafe self.pendingChanges.append(Self.timerEvent(ident: 1, nanoseconds: nanoseconds))
        self.armedContinuousClockDeadline = continuousClockInstant
      }
    }

    // Set up suspending clock timer (ident = 2)
    if let suspendingClockInstant {
      let shouldSetTimer: Bool
      if let armedSuspendingClockDeadline = self.armedSuspendingClockDeadline {
        // Only set timer if new deadline is earlier
        shouldSetTimer = suspendingClockInstant < armedSuspendingClockDeadline
      } else {
        shouldSetTimer = true
      }

      if shouldSetTimer {
        let duration = SuspendingClock.now.duration(
          to: suspendingClockInstant
        )
        let nanoseconds =
          Int(duration.components.seconds) * 1_000_000_000 + Int(duration.components.attoseconds / 1_000_000_000)
        unsafe self.pendingChanges.append(Self.timerEvent(ident: 2, nanoseconds: nanoseconds))
        self.armedSuspendingClockDeadline = suspendingClockInstant
      }
    }
  }

  /// The change that arms a kqueue timer for the given instant.
  private static func timerEvent(ident: Int, nanoseconds: Int) -> Darwin.kevent {
    var event = unsafe Darwin.kevent()
    unsafe event.ident = UInt(ident)
    unsafe event.filter = Int16(EVFILT_TIMER)
    unsafe event.flags = UInt16(EV_ADD | EV_ENABLE | EV_ONESHOT)
    unsafe event.fflags = UInt32(NOTE_NSECONDS)
    unsafe event.data = nanoseconds
    unsafe event.udata = nil
    return unsafe event
  }

  /// Wakes up a selector from any thread.
  ///
  /// - Parameter handle: The handle of the selector to wake up.
  package static func wakeup(_ handle: WakeupHandle) throws {
    var event = unsafe Darwin.kevent()
    unsafe event.ident = 0
    unsafe event.filter = Int16(EVFILT_USER)
    unsafe event.fflags = UInt32(NOTE_TRIGGER | NOTE_FFNOP)
    unsafe event.data = 0
    unsafe event.udata = nil
    unsafe event.flags = 0
    try withUnsafeMutablePointer(to: &event) { ptr in
      try unsafe Self.kqueueApplyEventChangeSet(
        kqueueFD: handle.kqueueFD,
        keventBuffer: UnsafeMutableBufferPointer(start: ptr, count: 1)
      )
    }
  }

  /// Arms the interest of a registration.
  ///
  /// The registrations are one-shot, so kqueue removes them as soon as they produced an event and an
  /// operation that has to wait again needs to be re-armed. Arming only appends to the changelist
  /// that the next wait applies, so it cannot fail.
  package mutating func arm(
    fileDescriptor: CInt,
    interest: ReadinessInterest,
    registrationID: UInt32
  ) throws(SyscallError) {
    let filters = [
      (EVFILT_READ, interest.contains(.read)),
      (EVFILT_WRITE, interest.contains(.write)),
    ]
    for (filter, isInterested) in filters where isInterested {
      var event = unsafe Darwin.kevent()
      unsafe event.ident = UInt(UInt32(bitPattern: fileDescriptor))
      unsafe event.filter = Int16(filter)
      unsafe event.flags = UInt16(EV_ADD | EV_ENABLE | EV_ONESHOT)
      unsafe event.fflags = 0
      unsafe event.data = 0
      unsafe event.udata = unsafe UnsafeMutableRawPointer(bitPattern: UInt(registrationID))
      unsafe self.pendingChanges.append(event)
    }
  }

  /// Grows the events buffer so that a single wait can report up to `capacity` events.
  ///
  /// A driver that performs I/O grows the buffer when it is installed. Without one the
  /// selector only reports its own wake ups and timers, which the default buffer fits.
  package mutating func growEventsBuffer(to capacity: Int) {
    guard unsafe self.events.capacity < capacity else {
      return
    }
    unsafe self.events = unsafe UniqueArray(minimumCapacity: capacity)
  }

  /// Blocks until an armed file descriptor became ready, a timer fired or the wakeup was called.
  ///
  /// - Parameter strategy: The strategy to use for blocking.
  package mutating func wait(strategy: IOWaitStrategy) throws {
    try self.collectEvents(strategy: strategy)
    for index in unsafe self.events.indices {
      _ = unsafe self.process(unsafe self.events[index])
    }
  }

  /// Blocks until an armed file descriptor became ready, a timer fired or the wakeup was called,
  /// and hands over the readiness of the armed file descriptors.
  ///
  /// - Parameters:
  ///   - strategy: The strategy to use for blocking.
  ///   - readiness: The array to append the readiness to.
  package mutating func wait(
    strategy: IOWaitStrategy,
    readiness: inout UniqueArray<ReadinessEvent>
  ) throws {
    try self.collectEvents(strategy: strategy)
    for index in unsafe self.events.indices {
      // The event is copied out, since processing it mutates the selector.
      if let readinessEvent = unsafe self.process(unsafe self.events[index]) {
        readiness.append(readinessEvent)
      }
    }
  }
}

extension Optional {
  fileprivate func withUnsafeOptionalPointer<T>(
    _ body: (UnsafePointer<Wrapped>?) throws -> T
  ) rethrows -> T {
    guard var this = self else {
      return try body(nil)
    }
    return try withUnsafePointer(to: &this) { x in
      try unsafe body(x)
    }
  }
}
#endif
