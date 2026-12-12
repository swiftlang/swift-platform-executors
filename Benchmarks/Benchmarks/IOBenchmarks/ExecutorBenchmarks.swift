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

import Benchmark
import Synchronization
@_spi(ExperimentalScheduling) @_spi(ConcurrencyExecutors) @_spi(ExperimentalCustomExecutors) import PlatformExecutors
@_spi(ExperimentalScheduling) @_spi(ConcurrencyExecutors) @_spi(ExperimentalCustomExecutors) import _Concurrency

#if canImport(Darwin)
import Dispatch
#endif

/// The number of jobs that each iteration of the enqueue benchmark enqueues.
private let enqueuedJobs = 100_000

/// The number of sleeps that each iteration of the sleep benchmark makes, for all tasks together.
private let sleeps = 10_000

// MARK: - Bodies

/// Enqueues jobs on an executor and waits until all of them ran.
@available(macOS 9999, iOS 9999, watchOS 9999, tvOS 9999, visionOS 9999, *)
func enqueueAndRunJobs(on executor: some Executor, jobCount: Int, benchmark: Benchmark) async {
  let remaining = Atomic(jobCount)
  var jobs = [UnownedJob]()
  jobs.reserveCapacity(jobCount)
  await withCheckedContinuation { continuation in
    for _ in 0..<jobCount {
      let job = _swift_createJobForTestingOnly(priority: .medium) {
        if remaining.wrappingSubtract(1, ordering: .acquiringAndReleasing).newValue == 0 {
          continuation.resume()
        }
      }
      jobs.append(UnownedJob(job))
    }
    benchmark.startMeasurement()
    for job in jobs {
      executor.enqueue(ExecutorJob(job))
    }
  }
  benchmark.stopMeasurement()
}

/// Runs tasks that sleep again and again with a preference for a task executor.
@available(macOS 9999, iOS 9999, watchOS 9999, tvOS 9999, visionOS 9999, *)
func sleep(on executor: some TaskExecutor, tasks: Int, benchmark: Benchmark) async {
  let sleepsPerTask = sleeps / tasks
  await withTaskExecutorPreference(executor) {
    benchmark.startMeasurement()
    await withTaskGroup { group in
      for _ in 0..<tasks {
        group.addTask {
          for _ in 0..<sleepsPerTask {
            try? await Task.sleep(for: .microseconds(10))
          }
        }
      }
      await group.waitForAll()
    }
    benchmark.stopMeasurement()
  }
}

/// An actor that sleeps on a serial executor.
@available(macOS 9999, iOS 9999, watchOS 9999, tvOS 9999, visionOS 9999, *)
private actor SleepingActor<Executor: SerialExecutor> {
  let executor: Executor

  init(executor: Executor) {
    self.executor = executor
  }

  nonisolated var unownedExecutor: UnownedSerialExecutor {
    unsafe self.executor.asUnownedSerialExecutor()
  }

  func sleep(times: Int) async {
    for _ in 0..<times {
      try? await Task.sleep(for: .microseconds(10))
    }
  }
}

/// Runs tasks that sleep again and again on an actor of a serial executor.
@available(macOS 9999, iOS 9999, watchOS 9999, tvOS 9999, visionOS 9999, *)
func sleep(on executor: some SerialExecutor, tasks: Int, benchmark: Benchmark) async {
  let sleepsPerTask = sleeps / tasks
  let actor = SleepingActor(executor: executor)
  benchmark.startMeasurement()
  await withTaskGroup { group in
    for _ in 0..<tasks {
      group.addTask {
        await actor.sleep(times: sleepsPerTask)
      }
    }
    await group.waitForAll()
  }
  benchmark.stopMeasurement()
}

// MARK: - Executors

/// Gives a task executor of the package to a body, for the duration of the body.
@available(macOS 9999, iOS 9999, watchOS 9999, tvOS 9999, visionOS 9999, *)
private struct TaskExecutorUnderTest: Sendable {
  let name: String
  let withExecutor: @Sendable (_ body: (any TaskExecutor) async -> Void) async -> Void
}

/// Gives a serial executor of the package to a body, for the duration of the body.
@available(macOS 9999, iOS 9999, watchOS 9999, tvOS 9999, visionOS 9999, *)
private struct SerialExecutorUnderTest: Sendable {
  let name: String
  let withExecutor: @Sendable (_ body: (any SerialExecutor) async -> Void) async -> Void
}

@available(macOS 9999, iOS 9999, watchOS 9999, tvOS 9999, visionOS 9999, *)
private let taskExecutors: [TaskExecutorUnderTest] = {
  var executors = [
    // The Dispatch (or CoreFoundation) global executor on Apple platforms, the pthread pool elsewhere.
    TaskExecutorUnderTest(name: "PlatformExecutorFactory.defaultExecutor") { body in
      await body(PlatformExecutorFactory.defaultExecutor)
    },
    TaskExecutorUnderTest(name: "PlatformTaskExecutor") { body in
      await PlatformExecutorFactory.withTaskExecutor(name: "Benchmark") { await body($0) }
    },
  ]
  #if !os(Windows)
  executors.append(
    TaskExecutorUnderTest(name: "PThreadTaskExecutor") { body in
      await PThreadTaskExecutor.withExecutor(name: "Benchmark") { await body($0) }
    }
  )
  executors.append(
    TaskExecutorUnderTest(name: "PThreadTaskExecutor poolSize 1") { body in
      await PThreadTaskExecutor.withExecutor(name: "Benchmark", poolSize: 1) { await body($0) }
    }
  )
  #else
  executors.append(
    TaskExecutorUnderTest(name: "Win32ThreadPoolExecutor") { body in
      await body(Win32ThreadPoolExecutor())
    }
  )
  #endif
  #if canImport(Darwin)
  executors.append(
    TaskExecutorUnderTest(name: "DispatchQueue.global() (Dispatch)") { body in
      await body(DispatchQueue.global())
    }
  )
  #endif
  return executors
}()

@available(macOS 9999, iOS 9999, watchOS 9999, tvOS 9999, visionOS 9999, *)
private let serialExecutors: [SerialExecutorUnderTest] = {
  var executors = [
    SerialExecutorUnderTest(name: "PlatformSerialExecutor") { body in
      await PlatformExecutorFactory.withSerialExecutor(name: "Benchmark") { await body($0) }
    }
  ]
  #if !os(Windows)
  executors.append(
    SerialExecutorUnderTest(name: "PThreadSerialExecutor") { body in
      await PThreadSerialExecutor.withExecutor(name: "Benchmark") { await body($0) }
    }
  )
  #endif
  #if canImport(Darwin)
  executors.append(
    SerialExecutorUnderTest(name: "DispatchSerialQueue (Dispatch)") { body in
      await body(DispatchSerialQueue(label: "Benchmark"))
    }
  )
  #endif
  return executors
}()

// MARK: - Registration

/// Registers the enqueue and the sleep benchmark once for each executor.
func registerExecutorBenchmarks(metrics: [BenchmarkMetric]) {
  guard #available(macOS 9999, iOS 9999, watchOS 9999, tvOS 9999, visionOS 9999, *) else {
    print("The executor benchmarks require the custom executor APIs.")
    return
  }
  let configuration = Benchmark.Configuration(
    metrics: metrics,
    scalingFactor: .one,
    maxDuration: .seconds(10_000_000),
    maxIterations: 5
  )
  for executor in taskExecutors {
    Benchmark("ExecutorEnqueue\(enqueuedJobs)Jobs (\(executor.name))", configuration: configuration) { benchmark in
      await executor.withExecutor { await enqueueAndRunJobs(on: $0, jobCount: enqueuedJobs, benchmark: benchmark) }
    }
    for tasks in [1, 1_000] {
      Benchmark("ExecutorSleep\(tasks)Tasks (\(executor.name))", configuration: configuration) { benchmark in
        await executor.withExecutor { await sleep(on: $0, tasks: tasks, benchmark: benchmark) }
      }
    }
  }
  for executor in serialExecutors {
    Benchmark("ExecutorEnqueue\(enqueuedJobs)Jobs (\(executor.name))", configuration: configuration) { benchmark in
      await executor.withExecutor { await enqueueAndRunJobs(on: $0, jobCount: enqueuedJobs, benchmark: benchmark) }
    }
    for tasks in [1, 1_000] {
      Benchmark("ExecutorSleep\(tasks)Tasks (\(executor.name))", configuration: configuration) { benchmark in
        await executor.withExecutor { await sleep(on: $0, tasks: tasks, benchmark: benchmark) }
      }
    }
  }
}
