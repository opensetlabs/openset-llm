// ptq1-win.h: toolchain shims for the PTQ1_0 CPU kernels on Windows (and the
// portable spellings for everything else). Included before any feature gate.
#pragma once

#if defined(_WIN32)
#ifndef NOMINMAX
#define NOMINMAX
#endif
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <windows.h>
#ifdef min
#undef min
#endif
#ifdef max
#undef max
#endif
#include <stdlib.h>
#include <malloc.h>

static inline void * ptq1_win_aligned_alloc(size_t align, size_t size) {
    return _aligned_malloc(size, align);
}
static inline void ptq1_win_aligned_free(void * p) {
    _aligned_free(p);
}
#define ptq1_aligned_alloc(a, s) ptq1_win_aligned_alloc((a), (s))
#define ptq1_aligned_free(p)     ptq1_win_aligned_free(p)

// The kernels only need a static mutex. SRWLOCK is zero-initialisable and
// needs no destroy call; ggml-cpu.c already declares HANDLE-based pthread_t
// on Windows, so including winpthreads' <pthread.h> here would conflict.
#define pthread_mutex_t             SRWLOCK
#define PTHREAD_MUTEX_INITIALIZER   SRWLOCK_INIT
#define pthread_mutex_lock(m)       AcquireSRWLockExclusive((m))
#define pthread_mutex_unlock(m)     ReleaseSRWLockExclusive((m))

// MSVC defines __AVX2__ under /arch:AVX2 but not the GCC feature macros the
// kernel gates test. Define them only when AVX2 is really enabled. Clang
// (llvm-mingw) defines them itself when -mfma / -mf16c are on.
#if defined(_MSC_VER) && defined(__AVX2__)
#ifndef __FMA__
#define __FMA__ 1
#endif
#ifndef __F16C__
#define __F16C__ 1
#endif
#endif

// GCC __atomic_* builtins are available in clang/llvm-mingw. If MSVC is ever
// used, use the Interlocked intrinsics rather than plain ++ (not atomic).
#if defined(_MSC_VER)
#include <intrin.h>
#ifndef __ATOMIC_ACQUIRE
#define __ATOMIC_ACQUIRE 2
#endif
#ifndef __ATOMIC_RELEASE
#define __ATOMIC_RELEASE 3
#endif
#ifndef __ATOMIC_ACQ_REL
#define __ATOMIC_ACQ_REL 4
#endif
#ifndef __ATOMIC_RELAXED
#define __ATOMIC_RELAXED 0
#endif
#define __atomic_load_n(p, order)  ((void) _ReadWriteBarrier(), *(p))
#define __atomic_store_n(p, v, order) do { __atomic_load_n(p, order); *(p) = (v); _ReadWriteBarrier(); } while (0)
#define __atomic_add_fetch(p, v, order) ((void) _ReadWriteBarrier(), _InterlockedExchangeAdd((volatile long *) (p), (long) (v)) + (long) (v))
#define __thread __declspec(thread)
#endif

#else
#include <stdlib.h>
#include <pthread.h>

#define ptq1_aligned_alloc(a, s) aligned_alloc((a), (s))
#define ptq1_aligned_free(p)     free(p)
#endif
