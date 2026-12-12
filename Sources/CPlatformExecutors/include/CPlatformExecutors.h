//===----------------------------------------------------------------------===//
//
// This source file is part of the Swift.org open source project
//
// Copyright (c) 2025 Apple Inc. and the Swift project authors
// Licensed under Apache License v2.0 with Runtime Library Exception
//
// See https://swift.org/LICENSE.txt for license information
// See https://swift.org/CONTRIBUTORS.txt for the list of Swift project authors
//
//===----------------------------------------------------------------------===//

#ifndef C_PLATFORM_EXECUTORS_H
#define C_PLATFORM_EXECUTORS_H

#ifdef __linux__
#include <sys/epoll.h>
#include <sys/eventfd.h>
#include <sys/timerfd.h>
#include <sys/socket.h>
#include <pthread.h>
#include <errno.h>

int CPlatformExecutors_pthread_setname_np(pthread_t thread, const char *name);
int CPlatformExecutors_pthread_getname_np(pthread_t thread, char *name, size_t len);

// `accept4` is a GNU extension that the Glibc module does not export.
int CPlatformExecutors_accept4(int socket, struct sockaddr *address, socklen_t *address_length, int flags);

#endif

#if !defined(__wasi__) && !defined(_WIN32)
#include <dlfcn.h>
#endif

#if !defined(_WIN32) && !defined(__wasi__)
#include <stdbool.h>
#include <sys/socket.h>
#include <sys/uio.h>

// A message header with room for the description of one buffer. Swift fills it with
// `CPlatformExecutors_datagram_message_init` instead of setting the members of `struct iovec`.
typedef struct {
  struct msghdr header;
  struct iovec vector;
} CPlatformExecutors_DatagramMessage;

// Describes the buffer, if `describes_buffer` is set, and the address in the header of the message,
// and returns the header.
static inline struct msghdr *CPlatformExecutors_datagram_message_init(
  CPlatformExecutors_DatagramMessage *message,
  void *bytes,
  size_t count,
  bool describes_buffer,
  void *address,
  socklen_t address_length
) {
  message->vector.iov_base = bytes;
  message->vector.iov_len = count;
  message->header.msg_name = address;
  message->header.msg_namelen = address_length;
  message->header.msg_iov = describes_buffer ? &message->vector : NULL;
  message->header.msg_iovlen = describes_buffer ? 1 : 0;
  return &message->header;
}
#endif

#ifdef __wasi__
// wasm32-unknown-wasip1-threads: wasi-libc maps pthread_create onto
// wasi_thread_spawn.
#include <pthread.h>
#include <stddef.h>
#include <time.h>

#if !defined(_WIN32)
#include <stddef.h>
#endif


// Creates a thread with an explicit stack: wasi-libc's default thread stack
// is small and there is no guard page on wasm, so an executor thread gets a
// 4 MiB stack of its own unless `stackSize` is non-zero
int CPlatformExecutors_wasi_pthread_create(pthread_t *thread, void *(*start)(void *), void *arg, size_t stackSize);

// The realtime clock for pthread_cond_timedwait. CLOCK_REALTIME is a
// pointer macro in wasi-libc, which Swift cannot import; the constant can be.
static const clockid_t CPlatformExecutors_CLOCK_REALTIME = CLOCK_REALTIME;

// The thread-name calls matching the Linux shims use
// (no-ops: wasi-libc declares but does not define them).
int CPlatformExecutors_pthread_setname_np(pthread_t thread, const char *name);
int CPlatformExecutors_pthread_getname_np(pthread_t thread, char *name, size_t len);
#endif

#if !defined(_WIN32)
#include <stddef.h>

// Clamps a requested thread stack size to at least 128 KiB (or
// PTHREAD_STACK_MIN if larger) and rounds it up to a multiple of the page
// size, as pthread_attr_setstacksize requires on some platforms (e.g. Darwin)
size_t CPlatformExecutors_pthread_normalized_stack_size(size_t requested);

// The stack size of the calling thread, or 0 if it cannot be determined
size_t CPlatformExecutors_pthread_current_stack_size(void);
#endif

#ifdef __APPLE__

// Export RTLD_NEXT constant for Swift
static void* const CPlatformExecutors_RTLD_NEXT = RTLD_NEXT;

#endif

#if !defined(__wasi__) && __has_include(<dispatch/dispatch.h>)
#include <dispatch/dispatch.h>
#include <stdbool.h>
#if __has_include(<ptrauth.h>)
#include <ptrauth.h>
#endif
#include <stdint.h>
#include <stdlib.h>

// The Dispatch functions that the Dispatch executors call.

#if __has_feature(objc_arc)
#define CPLATFORM_EXECUTORS_QUEUE(queue) ((__bridge dispatch_queue_t)(queue))
#define CPLATFORM_EXECUTORS_POINTER(queue) ((__bridge void *)(queue))
#else
#define CPLATFORM_EXECUTORS_QUEUE(queue) ((dispatch_queue_t)(queue))
#define CPLATFORM_EXECUTORS_POINTER(queue) ((void *)(queue))
#endif

// The queue lives as long as the process.
static inline void *CPlatformExecutors_dispatch_get_main_queue(void) {
  return CPLATFORM_EXECUTORS_POINTER(dispatch_get_main_queue());
}

// The queue lives as long as the process. Returns NULL if Dispatch has no queue for the flags.
static inline void *CPlatformExecutors_dispatch_get_global_queue(intptr_t qos, uintptr_t flags) {
  return CPLATFORM_EXECUTORS_POINTER(dispatch_get_global_queue(qos, flags));
}

// Returns a new queue that the caller owns and releases with CPlatformExecutors_dispatch_release.
static inline void *CPlatformExecutors_dispatch_queue_create(const char *label, bool concurrent) {
  dispatch_queue_t queue = dispatch_queue_create(label, concurrent ? DISPATCH_QUEUE_CONCURRENT : DISPATCH_QUEUE_SERIAL);
#if __has_feature(objc_arc)
  return (__bridge_retained void *)queue;
#else
  return (void *)queue;
#endif
}

static inline void CPlatformExecutors_dispatch_release(void *queue) {
#if __has_feature(objc_arc)
  (void)(__bridge_transfer dispatch_queue_t)queue;
#else
  dispatch_release(CPLATFORM_EXECUTORS_QUEUE(queue));
#endif
}

static inline void CPlatformExecutors_dispatch_async_f(void *queue, void *context, dispatch_function_t work) {
  dispatch_async_f(CPLATFORM_EXECUTORS_QUEUE(queue), context, work);
}

// The prefix of the Dispatch metadata of a Swift job, `TargetDispatchClassMetadata` in
// include/swift/ABI/Metadata.h.
typedef struct {
  uintptr_t kind;
  void *opaque;
#ifdef __APPLE__
  void *opaqueObjC[3];
#endif
  unsigned long vtableType;
  void (*
#if __has_feature(ptrauth_calls)
    __ptrauth(ptrauth_key_process_independent_code, 1, 0xf493)
#endif
    vtableInvoke)(void *, void *, uint32_t);
} CPlatformExecutors_DispatchClassMetadata;

// Runs a Swift job as `__swift_run_job`: it calls the invoke function in the
// Dispatch metadata of the job. The runtime then runs the job on the executor
// that the queue word of the job selects.
static inline void CPlatformExecutors_run_job(void *job) {
  const CPlatformExecutors_DispatchClassMetadata *metadata = *(const CPlatformExecutors_DispatchClassMetadata **)job;
  metadata->vtableInvoke(job, NULL, 0);
}

#ifdef __APPLE__
// Apple's libdispatch exports this function from macOS 12, iOS 15, tvOS 15 and
// watchOS 8 on. It is weak, so that a process on an older system can start and
// use the fallback.
extern void dispatch_async_swift_job(dispatch_queue_t queue, void *job, dispatch_qos_class_t qos)
  __attribute__((weak_import));
#endif

// Enqueues a Swift job, as `dispatchEnqueue` in the runtime: with
// `dispatch_async_swift_job` if Dispatch has it, and with `dispatch_async_f`
// and `CPlatformExecutors_run_job` if not. The caller sets the queue word of
// the job first.
static inline void CPlatformExecutors_dispatch_enqueue_job(void *queue, void *job, unsigned int qos) {
#ifdef __APPLE__
  if (dispatch_async_swift_job != NULL) {
    dispatch_async_swift_job(CPLATFORM_EXECUTORS_QUEUE(queue), job, (dispatch_qos_class_t)qos);
    return;
  }
#endif
  (void)qos;
  dispatch_async_f(CPLATFORM_EXECUTORS_QUEUE(queue), job, CPlatformExecutors_run_job);
}

// Runs a Swift job at a Dispatch time, as `dispatch_after_f` in
// `swift_dispatchEnqueueWithDeadline`.
static inline void CPlatformExecutors_dispatch_after_job(uint64_t when, void *queue, void *job) {
  dispatch_after_f((dispatch_time_t)when, CPLATFORM_EXECUTORS_QUEUE(queue), job, CPlatformExecutors_run_job);
}

// The context of the timer source of a job with a tolerance, `__swift_job_source` in DispatchGlobalExecutor.cpp.
typedef struct {
  void *source;
  void *job;
} CPlatformExecutors_JobSource;

static inline void CPlatformExecutors_run_job_leeway(void *context) {
  CPlatformExecutors_JobSource *jobSource = (CPlatformExecutors_JobSource *)context;
  void *job = jobSource->job;
#if __has_feature(objc_arc)
  (void)(__bridge_transfer dispatch_source_t)jobSource->source;
#else
  dispatch_release((dispatch_source_t)jobSource->source);
#endif
  free(jobSource);
  CPlatformExecutors_run_job(job);
}

// Runs a Swift job at a Dispatch time with a leeway in nanoseconds, with a timer source as
// `swift_dispatchEnqueueWithDeadline` does when the job has a tolerance.
static inline void CPlatformExecutors_dispatch_after_job_with_leeway(
  uint64_t when,
  uint64_t leeway,
  void *queue,
  void *job
) {
  dispatch_source_t source = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, CPLATFORM_EXECUTORS_QUEUE(queue));
  dispatch_source_set_timer(source, (dispatch_time_t)when, DISPATCH_TIME_FOREVER, leeway);
  CPlatformExecutors_JobSource *jobSource = (CPlatformExecutors_JobSource *)malloc(sizeof(CPlatformExecutors_JobSource));
  jobSource->job = job;
#if __has_feature(objc_arc)
  jobSource->source = (__bridge_retained void *)source;
#else
  jobSource->source = (void *)source;
#endif
  dispatch_set_context(source, jobSource);
  dispatch_source_set_event_handler_f(source, CPlatformExecutors_run_job_leeway);
  dispatch_activate(source);
}
#endif

#endif // C_PLATFORM_EXECUTORS_H
