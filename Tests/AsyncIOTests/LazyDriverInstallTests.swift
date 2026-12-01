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

import AsyncIO
import Synchronization
import Testing
@_spi(ExperimentalScheduling) @_spi(ConcurrencyExecutors) @_spi(ExperimentalCustomExecutors) import _Concurrency
@_spi(ExperimentalScheduling) @_spi(ConcurrencyExecutors) @_spi(ExperimentalCustomExecutors) import PlatformExecutors

/// An executor that was created without a mechanism installs the driver that performs its
/// I/O the first time an operation needs it.
@Suite
struct LazyDriverInstallTests {
  @available(SwiftStdlib 6.5, *)
  private static let loopback = SocketAddress.v4(SocketAddress.V4(address: .loopback, port: 0))

  @Test
  @available(SwiftStdlib 6.5, *)
  func ioOnAnExecutorCreatedWithoutAMechanism() async throws {
    try await PThreadExecutor.withExecutor(name: "LazyDriverInstall") { executor in
      #expect(executor.installedDriver == nil)
      try await withOperationScheduler(executor) {
        try await TCPSocketTests.echo()
      }
      #expect(executor.installedDriver != nil)
    }
  }

  @Test
  @available(SwiftStdlib 6.5, *)
  func ioOnAPoolCreatedWithoutAMechanism() async throws {
    try await PThreadTaskExecutor.withExecutor(name: "LazyDriverInstall", poolSize: 2) { executor in
      #expect(executor.executors.allSatisfy { $0.installedDriver == nil })
      try await withTaskExecutorPreference(executor) {
        try await TCPSocketTests.echo()
      }
      #expect(executor.executors.contains { $0.installedDriver != nil })
    }
  }

  #if os(Linux) || os(FreeBSD)
  @Test
  @available(SwiftStdlib 6.5, *)
  func ioOnThePlatformDefaultExecutor() async throws {
    try await withTaskExecutorPreference(PlatformExecutorFactory.defaultExecutor) {
      try await TCPSocketTests.echo()
    }
  }
  #endif

  @Test
  @available(SwiftStdlib 6.5, *)
  func concurrentFirstIOInstallsASingleDriver() async throws {
    try await PThreadExecutor.withExecutor(name: "LazyDriverInstall") { executor in
      let drivers = Mutex<[ObjectIdentifier]>([])
      try await withThrowingTaskGroup(of: Void.self) { group in
        for _ in 0..<16 {
          group.addTask {
            // The tasks run on different threads, so their first operations race
            // to install the driver.
            try await withOperationScheduler(executor) {
              let listener = try await TCPListener.bind(to: Self.loopback)
              let client = try await TCPConnection.connect(to: listener.localAddress)
              let server = try await listener.accept()
              try await client.close()
              try await server.close()
              try await listener.close()
            }
            if let driver = executor.installedDriver {
              drivers.withLock { $0.append(ObjectIdentifier(driver)) }
            }
          }
        }
        try await group.waitForAll()
      }

      let installed = drivers.withLock { $0 }
      #expect(installed.count == 16)
      #expect(Set(installed).count == 1)
    }
  }
}
#endif
#endif
