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

#if canImport(Glibc) || canImport(Musl) || canImport(Android)
#if canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#else
import Android
#endif
import CPlatformExecutors
#if canImport(BasicContainers)
package import BasicContainers
#elseif canImport(_PlatformExecutorsCollections)
package import _PlatformExecutorsCollections
#endif

/// A selector that uses epoll for eventing.
///
/// The selector waits for wake ups, clock deadlines and the readiness of armed file descriptors.
/// It belongs to the executor's thread; a readiness based I/O mechanism layers its operations on
/// top of it.
@available(macOS 14.0, iOS 17.0, watchOS 10.0, tvOS 17.0, *)
@safe
package struct EpollSelector: ~Copyable {
  /// User data supports (un)packing into an `UInt64` because epoll has a user info field that we can attach which is
  /// up to 64 bits wide. We're using all of those 64 bits, 32 for a "registration ID" and 32 for the file descriptor.
  struct UserData {
    var registrationID: UInt32
    var fileDescriptor: CInt

    init(registrationID: UInt32, fileDescriptor: CInt) {
      assert(MemoryLayout<UInt64>.size == MemoryLayout<UserData>.size)
      self.registrationID = registrationID
      self.fileDescriptor = fileDescriptor
    }

    init(rawValue: UInt64) {
      let unpacked = IntegerBitPacking.unpackUInt32CInt(rawValue)
      self = .init(registrationID: unpacked.0, fileDescriptor: unpacked.1)
    }
  }

  /// A handle that other threads use to wake this selector up.
  package struct WakeupHandle: Sendable {
    /// The event file descriptor never changes so we can use it to wakeup the selector from any thread.
    fileprivate let eventFD: CInt
  }

  /// The file descriptor of the epoll instance.
  fileprivate var epollFD: CInt
  /// The event file descriptor to wake the thread when a new job is enqueued.
  fileprivate let eventFD: CInt
  /// The monotonic timer file descriptor to back the suspending clock.
  fileprivate let monotonicTimerFD: CInt
  /// The boottime timer file descriptor to back the continuous clock.
  fileprivate let boottimeTimerFD: CInt
  /// The deadline that the boottime timer is armed for, to avoid re-arming it for a later one.
  fileprivate var armedContinuousClockDeadline: ContinuousClock.Instant?
  /// The deadline that the monotonic timer is armed for, to avoid re-arming it for a later one.
  fileprivate var armedSuspendingClockDeadline: SuspendingClock.Instant?

  /// The events buffer.
  private var events = unsafe UniqueArray<Epoll.epoll_event>(
    minimumCapacity: EpollSelector.maxEvents
  )

  /// A handle that other threads use to wake this selector up.
  package var wakeupHandle: WakeupHandle {
    WakeupHandle(eventFD: self.eventFD)
  }

  /// The event file descriptor that wakes the selector up, for a mechanism that waits
  /// on something other than the selector but has to observe its wake ups.
  package var wakeupEventFileDescriptor: CInt {
    self.eventFD
  }

  package init() throws {
    // We try! all of these since if the creation fails there is nothing we can do to recover.
    self.epollFD = try! Epoll.epoll_create(size: 128)
    self.eventFD = try! EventFileDescriptor.makeEventFileDescriptor(
      initval: 0,
      flags: Int32(EventFileDescriptor.EFD_CLOEXEC | EventFileDescriptor.EFD_NONBLOCK)
    )
    self.monotonicTimerFD = try! TimerFileDescriptor.timerfd_create(
      clockId: CLOCK_MONOTONIC,
      flags: Int32(TimerFileDescriptor.TFD_CLOEXEC | TimerFileDescriptor.TFD_NONBLOCK)
    )
    self.boottimeTimerFD = try! TimerFileDescriptor.timerfd_create(
      clockId: CLOCK_BOOTTIME,
      flags: Int32(TimerFileDescriptor.TFD_CLOEXEC | TimerFileDescriptor.TFD_NONBLOCK)
    )

    var ev = unsafe Epoll.epoll_event()
    unsafe ev.events = Epoll.EPOLLERR | Epoll.EPOLLHUP | Epoll.EPOLLIN
    unsafe ev.data.u64 = UInt64(
      UserData(
        registrationID: .max,
        fileDescriptor: self.eventFD
      )
    )
    try unsafe Epoll.epoll_ctl(
      epfd: self.epollFD,
      op: Epoll.EPOLL_CTL_ADD,
      fd: self.eventFD,
      event: &ev
    )

    var monotonicTimerev = unsafe Epoll.epoll_event()
    unsafe monotonicTimerev.events = Epoll.EPOLLIN | Epoll.EPOLLERR | Epoll.EPOLLRDHUP
    unsafe monotonicTimerev.data.u64 = UInt64(
      UserData(
        registrationID: .max,
        fileDescriptor: self.monotonicTimerFD
      )
    )
    try unsafe Epoll.epoll_ctl(
      epfd: self.epollFD,
      op: Epoll.EPOLL_CTL_ADD,
      fd: self.monotonicTimerFD,
      event: &monotonicTimerev
    )

    var boottimeTimerev = unsafe Epoll.epoll_event()
    unsafe boottimeTimerev.events = Epoll.EPOLLIN | Epoll.EPOLLERR | Epoll.EPOLLRDHUP
    unsafe boottimeTimerev.data.u64 = UInt64(
      UserData(
        registrationID: .max,
        fileDescriptor: self.boottimeTimerFD
      )
    )
    try unsafe Epoll.epoll_ctl(
      epfd: self.epollFD,
      op: Epoll.EPOLL_CTL_ADD,
      fd: self.boottimeTimerFD,
      event: &boottimeTimerev
    )
  }

  deinit {
    // We try! all of the closes because close can only fail in the following ways:
    // - EINTR, which we eat in close
    // - EIO, which can only happen for on-disk files
    // - EBADF, which can't happen here because we would crash as EBADF is marked unacceptable
    // Therefore, we assert here that close will always succeed and if not, that's a bug we need to know
    // about.
    try! close(descriptor: self.boottimeTimerFD)
    try! close(descriptor: self.monotonicTimerFD)
    try! close(descriptor: self.eventFD)
    try! close(descriptor: self.epollFD)
  }

  /// Blocks until a registered file descriptor became ready, a timer fired or the wakeup was called.
  ///
  /// - Parameters:
  ///   - strategy: The strategy to use for blocking.
  /// Returns the timeout of `epoll_wait` for the strategy, arming the timers that wake the wait up.
  private mutating func prepareWait(strategy: IOWaitStrategy) throws -> CInt {
    let timeout: CInt
    switch strategy {
    case .now:
      timeout = 0
    case .blockUntilTimeout(let continuousClockInstant, let suspendingClockInstant):
      var hasDeadlinePassed = false
      // The continuous clock maps to the boottime clock
      if let continuousClockInstant {
        let remaining = ContinuousClock.now.duration(to: continuousClockInstant)
        if remaining <= .zero {
          hasDeadlinePassed = true
        } else if self.armedContinuousClockDeadline.map({ continuousClockInstant < $0 }) ?? true {
          try Self.arm(self.boottimeTimerFD, after: remaining)
          self.armedContinuousClockDeadline = continuousClockInstant
        }
      }
      // The suspending clock maps to the monotonic clock
      if let suspendingClockInstant {
        let remaining = SuspendingClock.now.duration(to: suspendingClockInstant)
        if remaining <= .zero {
          hasDeadlinePassed = true
        } else if self.armedSuspendingClockDeadline.map({ suspendingClockInstant < $0 }) ?? true {
          try Self.arm(self.monotonicTimerFD, after: remaining)
          self.armedSuspendingClockDeadline = suspendingClockInstant
        }
      }
      // The timers wake us up, so we can block until a file descriptor becomes ready.
      timeout = hasDeadlinePassed ? 0 : -1
    case .block:
      // Specifying -1 blocks until a file descriptor becomes ready
      timeout = -1
    }
    return timeout
  }

  /// Arms a timer to fire once after the given positive duration.
  private static func arm(_ timerFD: CInt, after duration: Duration) throws {
    var ts = itimerspec()
    // A timespec has nanosecond precision, so a duration below that
    // would round down to zero, which disarms the timer.
    ts.it_value = timespec(duration: max(duration, .nanoseconds(1)))
    try unsafe TimerFileDescriptor.timerfd_settime(fd: timerFD, flags: 0, newValue: &ts, oldValue: nil)
  }

  /// Waits for events and writes them into the given output span.
  private static func waitForEvents(
    epollFD: CInt,
    timeout: CInt,
    into events: inout OutputSpan<Epoll.epoll_event>
  ) throws {
    try unsafe events.withUnsafeMutableBufferPointer { buffer, initializedCount in
      assert(initializedCount == 0, "The events can only be written into an empty buffer")
      initializedCount = unsafe Int(
        try Epoll.epoll_wait(
          epfd: epollFD,
          events: buffer.baseAddress!,
          maxevents: CInt(buffer.count),
          timeout: timeout
        )
      )
    }
  }

  /// Waits for events, leaving them in ``events``.
  private mutating func collectEvents(strategy: IOWaitStrategy) throws {
    let timeout = try self.prepareWait(strategy: strategy)
    let epollFD = self.epollFD
    unsafe self.events.removeAll()
    try unsafe self.events.edit { events in
      try unsafe Self.waitForEvents(epollFD: epollFD, timeout: timeout, into: &events)
    }
  }

  /// Processes one event that ``collectEvents(strategy:)`` handed back.
  ///
  /// - Parameter ev: The event to process.
  /// - Returns: The readiness of a file descriptor that an operation waits on, or `nil` if the event was one of
  ///   this selector's own.
  private mutating func process(_ ev: Epoll.epoll_event) throws -> ReadinessEvent? {
    let epollUserData = unsafe UserData(rawValue: ev.data.u64)
    let fd = epollUserData.fileDescriptor
    _ = epollUserData.registrationID
    switch fd {
    case self.eventFD:
      // Consume event
      var val = EventFileDescriptor.eventfd_t()
      _ = try unsafe EventFileDescriptor.eventfd_read(fd: self.eventFD, value: &val)
    case self.monotonicTimerFD:
      // Consume event
      var val: UInt64 = 0
      // We are not interested in the result
      _ = try! unsafe TimerFileDescriptor.timerfd_read(
        descriptor: self.monotonicTimerFD,
        pointer: &val,
        size: MemoryLayout.size(ofValue: val)
      )

      // The timer fired so it is not armed anymore.
      self.armedSuspendingClockDeadline = nil
    case self.boottimeTimerFD:
      // Consume event
      var val: UInt64 = 0
      // We are not interested in the result
      _ = try! unsafe TimerFileDescriptor.timerfd_read(
        descriptor: self.boottimeTimerFD,
        pointer: &val,
        size: MemoryLayout.size(ofValue: val)
      )

      // The timer fired so it is not armed anymore.
      self.armedContinuousClockDeadline = nil
    default:
      return unsafe ReadinessEvent(
        registrationID: epollUserData.registrationID,
        fileDescriptor: fd,
        // `EPOLLRDHUP` is reported alongside readiness and the operation that
        // follows surfaces the end of the stream, so we treat it as being ready.
        isReadable: ev.events & (Epoll.EPOLLIN | Epoll.EPOLLRDHUP) != 0,
        isWritable: ev.events & Epoll.EPOLLOUT != 0,
        isError: ev.events & (Epoll.EPOLLERR | Epoll.EPOLLHUP) != 0
      )
    }
    return nil
  }

  /// The maximum number of events that are processed in a single tick.
  private static var maxEvents: Int { 64 }

  /// Arms the interest of a registration.
  ///
  /// The registrations are one-shot, so epoll disables them as soon as they produced an event and an
  /// operation that has to wait again is armed again.
  // TODO: Register every file descriptor once, edge-triggered for both directions
  // (`EPOLLET`, and `EV_CLEAR` on kqueue), and cache its readiness so that
  // operations in the steady state need no `epoll_ctl` at all.
  package mutating func arm(
    fileDescriptor: CInt,
    interest: ReadinessInterest,
    registrationID: UInt32
  ) throws(SyscallError) {
    var events = Epoll.EPOLLONESHOT | Epoll.EPOLLERR | Epoll.EPOLLHUP
    if interest.contains(.read) {
      events |= Epoll.EPOLLIN | Epoll.EPOLLRDHUP
    }
    if interest.contains(.write) {
      events |= Epoll.EPOLLOUT
    }

    var event = unsafe Epoll.epoll_event()
    unsafe event.events = events
    unsafe event.data.u64 = UInt64(
      UserData(
        registrationID: registrationID,
        fileDescriptor: fileDescriptor
      )
    )

    // epoll wants a file descriptor to be added before its interest can be
    // changed, but whether it is in the set is not something we can track.
    // Modifying first and adding only when epoll says it does not know the file
    // descriptor asks the kernel instead, which is always right and costs the
    // extra syscall only on the first operation of a file descriptor.
    do {
      try unsafe Epoll.epoll_ctl(
        epfd: self.epollFD,
        op: Epoll.EPOLL_CTL_MOD,
        fd: fileDescriptor,
        event: &event
      )
    } catch let error where error.errnoCode == ENOENT {
      try unsafe Epoll.epoll_ctl(
        epfd: self.epollFD,
        op: Epoll.EPOLL_CTL_ADD,
        fd: fileDescriptor,
        event: &event
      )
    }
  }

  /// Wakes up a selector from any thread.
  ///
  /// - Parameter handle: The handle of the selector to wake up.
  package static func wakeup(_ handle: WakeupHandle) throws {
    _ = try EventFileDescriptor.eventfd_write(fd: handle.eventFD, value: 1)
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
    // Process the events.
    for index in unsafe self.events.indices {
      _ = try unsafe self.process(unsafe self.events[index])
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
      if let readinessEvent = try unsafe self.process(unsafe self.events[index]) {
        readiness.append(readinessEvent)
      }
    }
  }
}

internal enum Epoll {
  internal typealias epoll_event = CPlatformExecutors.epoll_event

  internal static let EPOLL_CTL_ADD: CInt = numericCast(CPlatformExecutors.EPOLL_CTL_ADD)
  internal static let EPOLL_CTL_MOD: CInt = numericCast(CPlatformExecutors.EPOLL_CTL_MOD)
  internal static let EPOLL_CTL_DEL: CInt = numericCast(CPlatformExecutors.EPOLL_CTL_DEL)

  #if os(Android)
  internal static let EPOLLIN: CUnsignedInt = 1  //numericCast(EPOLLIN)
  internal static let EPOLLOUT: CUnsignedInt = 4  //numericCast(EPOLLOUT)
  internal static let EPOLLERR: CUnsignedInt = 8  // numericCast(EPOLLERR)
  internal static let EPOLLRDHUP: CUnsignedInt = 8192  //numericCast(EPOLLRDHUP)
  internal static let EPOLLHUP: CUnsignedInt = 16  //numericCast(EPOLLHUP)
  internal static let EPOLLET: CUnsignedInt = 2_147_483_648  //numericCast(EPOLLET)
  internal static let EPOLLONESHOT: CUnsignedInt = 1_073_741_824  //numericCast(EPOLLONESHOT)
  #elseif canImport(Musl)
  internal static let EPOLLIN: CUnsignedInt = numericCast(CPlatformExecutors.EPOLLIN)
  internal static let EPOLLOUT: CUnsignedInt = numericCast(CPlatformExecutors.EPOLLOUT)
  internal static let EPOLLERR: CUnsignedInt = numericCast(CPlatformExecutors.EPOLLERR)
  internal static let EPOLLRDHUP: CUnsignedInt = numericCast(CPlatformExecutors.EPOLLRDHUP)
  internal static let EPOLLHUP: CUnsignedInt = numericCast(CPlatformExecutors.EPOLLHUP)
  internal static let EPOLLET: CUnsignedInt = numericCast(CPlatformExecutors.EPOLLET)
  internal static let EPOLLONESHOT: CUnsignedInt = numericCast(CPlatformExecutors.EPOLLONESHOT)
  #else
  internal static let EPOLLIN: CUnsignedInt = numericCast(CPlatformExecutors.EPOLLIN.rawValue)
  internal static let EPOLLOUT: CUnsignedInt = numericCast(CPlatformExecutors.EPOLLOUT.rawValue)
  internal static let EPOLLERR: CUnsignedInt = numericCast(CPlatformExecutors.EPOLLERR.rawValue)
  internal static let EPOLLRDHUP: CUnsignedInt = numericCast(CPlatformExecutors.EPOLLRDHUP.rawValue)
  internal static let EPOLLHUP: CUnsignedInt = numericCast(CPlatformExecutors.EPOLLHUP.rawValue)
  internal static let EPOLLET: CUnsignedInt = numericCast(CPlatformExecutors.EPOLLET.rawValue)
  internal static let EPOLLONESHOT: CUnsignedInt = numericCast(CPlatformExecutors.EPOLLONESHOT.rawValue)
  #endif

  internal static let ENOENT: CUnsignedInt = numericCast(CPlatformExecutors.ENOENT)

  @inline(never)
  internal static func epoll_create(size: CInt) throws(SyscallError) -> CInt {
    return try retryingSyscall(blocking: false) {
      CPlatformExecutors.epoll_create(size)
    }.result
  }

  @inline(never)
  @discardableResult
  internal static func epoll_ctl(
    epfd: CInt,
    op: CInt,
    fd: CInt,
    event: UnsafeMutablePointer<epoll_event>
  ) throws(SyscallError) -> CInt {
    return try retryingSyscall(blocking: false) {
      unsafe CPlatformExecutors.epoll_ctl(epfd, op, fd, event)
    }.result
  }

  @inline(never)
  internal static func epoll_wait(
    epfd: CInt,
    events: UnsafeMutablePointer<epoll_event>,
    maxevents: CInt,
    timeout: CInt
  ) throws(SyscallError) -> CInt {
    return try retryingSyscall(blocking: false) {
      unsafe CPlatformExecutors.epoll_wait(epfd, events, maxevents, timeout)
    }.result
  }
}

extension UInt64 {
  init(_ epollUserData: EpollSelector.UserData) {
    let fd = epollUserData.fileDescriptor
    assert(fd >= 0, "\(fd) is not a valid file descriptor")
    self = IntegerBitPacking.packUInt32CInt(epollUserData.registrationID, fd)
  }
}
#endif
