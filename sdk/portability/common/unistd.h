#pragma GCC system_header
// clang-format off: one redeclaration per call, laid out to be read.
#include_next <unistd.h>

#include "dino_portability.h"

// macOS declares getentropy in <sys/random.h>; musl and glibc in <unistd.h>.
#ifdef __APPLE__
#include <sys/random.h>
#endif

// MinGW has no fsync, getentropy or sysconf; the SDK defines them
// (sdk/src/libc), sysconf for the CPU counts and the page size. Linux's values.
#if defined(_WIN32) && defined(_UNISTD_H) && !defined(DINO_NO_LIBC_SHIMS) && !defined(DINO__UNISTD_SHIMS)
#define DINO__UNISTD_SHIMS
int fsync(int fd);
int getentropy(void *buffer, size_t length);
#ifndef _SC_NPROCESSORS_ONLN
#define _SC_NPROCESSORS_CONF 83
#define _SC_NPROCESSORS_ONLN 84
#define _SC_PAGESIZE 30
#define _SC_PAGE_SIZE _SC_PAGESIZE
long sysconf(int name);
#endif
#endif

#if defined(DINO__WARNINGS) && !defined(DINO__UNISTD_H) && (defined(_UNISTD_H) || defined(_UNISTD_H_))
#define DINO__UNISTD_H

#ifndef _WIN32
__typeof__(pipe) pipe __attribute__((deprecated(
    "pipe() is POSIX-only; use dino_pipe_create() from <dino/core/pipe.h>")));
__typeof__(fork) fork __attribute__((deprecated(
    "fork() doesn't exist on Windows; to run a program use dino_process_spawn() from <dino/core/process.h>")));
__typeof__(execv) execv __attribute__((deprecated(
    "execv() is POSIX-only and replaces the process, which Windows can't do; spawn with dino_process_spawn() from <dino/core/process.h> and exit")));
__typeof__(execvp) execvp __attribute__((deprecated(
    "execvp() is POSIX-only and replaces the process, which Windows can't do; spawn with dino_process_spawn() from <dino/core/process.h> and exit")));
__typeof__(execve) execve __attribute__((deprecated(
    "execve() is POSIX-only and replaces the process, which Windows can't do; spawn with dino_process_spawn() from <dino/core/process.h> and exit")));
__typeof__(execl) execl __attribute__((deprecated(
    "execl() is POSIX-only and replaces the process, which Windows can't do; spawn with dino_process_spawn() from <dino/core/process.h> and exit")));
__typeof__(execlp) execlp __attribute__((deprecated(
    "execlp() is POSIX-only and replaces the process, which Windows can't do; spawn with dino_process_spawn() from <dino/core/process.h> and exit")));
__typeof__(execle) execle __attribute__((deprecated(
    "execle() is POSIX-only and replaces the process, which Windows can't do; spawn with dino_process_spawn() from <dino/core/process.h> and exit")));
#if defined(_GNU_SOURCE) && defined(__linux__)
__typeof__(gettid) gettid __attribute__((deprecated(
    "gettid() is Linux-only; use dino_thread_current_id() from <dino/core/thread.h>", "dino_thread_current_id")));
__typeof__(pipe2) pipe2 __attribute__((deprecated(
    "pipe2() is Linux-only; use dino_pipe_create() from <dino/core/pipe.h>")));
#endif
#endif

// Declared on Windows and, elsewhere, only in the default (non-strict) language
// mode or with _GNU_SOURCE: when unsure, no warning rather than a build error.
// Darwin declares it by its own level, with no feature macro defined.
#if (defined(_WIN32) || defined(_GNU_SOURCE) || defined(_DEFAULT_SOURCE) || defined(_BSD_SOURCE) || defined(__APPLE__)) \
    && (!defined(__APPLE__) || __DARWIN_C_LEVEL >= __DARWIN_C_FULL)
__typeof__(usleep) usleep __attribute__((deprecated(
    "usleep() rounds down to whole milliseconds on Windows and is missing in strict POSIX modes; use dino_sleep_us() from <dino/core/time.h>", "dino_sleep_us")));
#endif

#endif
