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
public import PlatformExecutors
@_spi(ExperimentalScheduling) @_spi(ConcurrencyExecutors) @_spi(ExperimentalCustomExecutors) import _Concurrency
public import _AsyncIOCore
@_spi(SplitContinuation) import _Concurrency

#if canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#elseif canImport(Darwin)
import Darwin
#endif

// MARK: - File operations

/// Depending on the backend either the backend performs the file operations or we fallback to a pool of threads.
@available(anyAppleOS 27.0, *)
extension PThreadTaskExecutor: FileOperationScheduler {
  public typealias FileHandle = PThreadFile

  public func open(
    path: String,
    configuration: FileOpenConfiguration
  ) async throws(IOError) -> FileHandle {
    if self.ioState.performsFileOperations {
      return try await self.current().openFile(path: path, configuration: configuration)
    }

    return try await unsafe FileSyscall.withCPath(path) { path async throws(IOError) -> FileHandle in
      let fileDescriptor = try await unsafe self.performBlocking(
        .openFile(
          path: path,
          flags: FileSyscall.flags(for: configuration),
          permissions: FileSyscall.permissions(for: configuration)
        )
      )
      return PThreadFile(fileDescriptor: CInt(fileDescriptor))
    }
  }

  public func read(
    file: borrowing FileHandle,
    into buffer: inout OutputRawSpan,
    at offset: Int64
  ) async throws(IOError) -> Int {
    if self.ioState.performsFileOperations {
      return try await self.current().readFile(file, into: &buffer, at: offset)
    }

    // The bytes are read into the free capacity of the buffer.
    let freeCapacity = unsafe buffer.withUnsafeMutableBytes { bytes, initializedCount in
      unsafe UnsafeMutableRawBufferPointer(rebasing: bytes[initializedCount...])
    }
    let count = try await unsafe self.performBlocking(
      .readFile(file: file.fileDescriptor, buffer: freeCapacity, offset: offset)
    )
    unsafe buffer.withUnsafeMutableBytes { _, initializedCount in
      initializedCount += count
    }
    return count
  }

  public func write(
    file: borrowing FileHandle,
    from buffer: RawSpan,
    at offset: Int64
  ) async throws(IOError) -> Int {
    if self.ioState.performsFileOperations {
      return try await self.current().writeFile(file, from: buffer, at: offset)
    }

    let bytes = buffer.withUnsafeBytes { unsafe $0 }
    let count = try await unsafe self.performBlocking(
      .writeFile(file: file.fileDescriptor, buffer: bytes, offset: offset)
    )
    return try IOError.checkingWriteProgress(count, bufferCount: bytes.count)
  }

  // TODO: Implement the operations that lease buffers.
  public func read(file: borrowing FileHandle, at offset: Int64) async throws(IOError) -> LeasedBuffer {
    fatalError("Leasing buffers is not implemented yet")
  }

  public func close(file: consuming FileHandle) async throws(IOError) {
    if self.ioState.performsFileOperations {
      return try await self.current().closeFile(file)
    }
    _ = try await unsafe self.performBlocking(.close(fileDescriptor: file.fileDescriptor))
  }

  /// Performs the operation with a blocking syscall on one of the threads for blocking work.
  ///
  /// - Parameter operation: The operation to perform.
  /// - Returns: The result of the operation.
  private func performBlocking(_ operation: IOOperation) async throws(IOError) -> Int {
    let queue = self.ioState.blockingQueue()
    return try await withContinuation(of: Int.self, throwing: IOError.self) {
      (continuation, waiter) async throws(IOError) -> Int in
      let priority = Task.currentPriority
      let id = unsafe queue.submit(
        operation: operation,
        priority: priority,
        continuation: continuation
      )
      let escalate: @Sendable (TaskPriority, TaskPriority) -> Void = { _, newPriority in
        // The handler also runs once when the wait starts, with the priority that the task has then.
        guard newPriority > priority else { return }
        queue.escalate(id, to: newPriority)
      }
      if unsafe operation.ignoresCancellation {
        // The operation runs to completion, so it needs no cancellation handler.
        return try await waiter.wait(onPriorityEscalated: escalate)
      }
      return try await waiter.wait(onCancel: { _ in queue.cancel(id) }, onPriorityEscalated: escalate)
    }
  }
}
#endif
#endif
