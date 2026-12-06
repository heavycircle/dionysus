# The dino SDK

The `dino_*` API is a small C portability layer over the places where Linux (musl), macOS and Windows
(MinGW-w64) disagree. Code written against it builds and behaves the same on all 15 targets.
Everywhere else (strings, memory, `printf`, files through `stdio.h`) you use the C library as
usual; [dino vs libc](libc.md) says which is which.

Every project `dino` builds can use it: `dino_executable()` links it, or link it yourself with
`target_link_libraries(app PRIVATE dino_core)` (or `dino_util` for logging too).

## Modules

| Module                   | Header                                                                  | Library                  | For                                                                                                                    |
| ------------------------ | ----------------------------------------------------------------------- | ------------------------ | ---------------------------------------------------------------------------------------------------------------------- |
| [Runtime](runtime.md)    | none                                                                    | `dino_core`              | process-wide setup, which is automatic                                                                                 |
| [Errors](error.md)       | `dino/core/error.h`                                                     | `dino_core`              | why a call failed, with the same codes on every platform                                                               |
| [Network](network.md)    | `dino/core/network.h`                                                   | `dino_core`              | TCP and UDP sockets over IPv4 and IPv6                                                                                 |
| [Poll and select](io.md) | `poll.h`                                                                | `dino_core`              | plain `poll()` and `select()` on every target                                                                          |
| [Event loop](event.md)   | `dino/core/event.h`                                                     | `dino_core`              | waiting on many sockets, pipes, processes and timers at once                                                           |
| [Threads](thread.md)     | `dino/core/thread.h`                                                    | `dino_core`              | pthreads everywhere; monotonic timed waits, thread IDs                                                                 |
| [Pipes](pipe.md)         | `dino/core/pipe.h`                                                      | `dino_core`              | byte pipes between threads and processes                                                                               |
| [Processes](process.md)  | `dino/core/process.h`                                                   | `dino_core`              | running programs, their stdio and exit codes; the environment                                                          |
| [Files](fs.md)           | `dino/core/fs.h`, `dino/util/fs.h`                                      | `dino_core`, `dino_util` | file sizes over 2 GB; the temporary directory and the program's path; `mkdir -p`; stdio for programs the kernel starts |
| [Time](time.md)          | `dino/core/time.h`                                                      | `dino_core`              | sleeping, a monotonic clock, the wall clock                                                                            |
| [Logging](logging.md)    | `dino/util/logging.h`                                                   | `dino_util`              | leveled log lines on stderr                                                                                            |
| [TLS](tls.md)            | `mbedtls/ssl.h`, `psa/crypto.h`, `dino/util/tls.h`, `dino/util/ascon.h` | `dino_crypto`            | a TLS 1.2 and 1.3 client, the PSA crypto API and Ascon, linked only when asked for                                     |

Also: [dino vs libc](libc.md), when the C library is already portable,
[gotchas](gotchas.md), the platform differences the API can't hide, and
[upgrading](upgrading.md), what changed between SDK versions.

`dino/version.h` has the SDK's version as the numbers `DINO_VERSION_MAJOR`, `DINO_VERSION_MINOR`
and `DINO_VERSION_PATCH`, and the string `DINO_VERSION` (for example `"1.0.0"`, or `"1.1.0-dev"` between releases). The suffix alone, empty in a release, is `DINO_VERSION_PRERELEASE`.

To use something only where it exists, test the version in `#if`: `DINO_VERSION_AT_LEAST(major, minor, patch)`, or compare `DINO_VERSION_NUMBER` (`MAJOR * 10000 + MINOR * 100 + PATCH`) yourself. A `-dev` build counts as the version it leads to, so code built against `main` can use what is being added. Each page says from which version a function exists when it's newer than 0.9.

The two macros arrived in 1.0 themselves, so code that may still meet a 0.9 SDK tests for 1.0 with `DINO_VERSION_MAJOR`, which every version has; in `#if`, an undefined function-like macro is an error, not false.

```c
#include <dino/version.h>

#if DINO_VERSION_MAJOR >= 1 // 1.0 or later, and readable by 0.9
    dino_log_set_callback(to_syslog, NULL);
#endif

#if DINO_VERSION_AT_LEAST(1, 1, 0) // anything 1.1 adds
#endif
```

## Conventions

These hold across every module, so each page only mentions exceptions.

**Handles.** Sockets, pipes, processes and event loops are opaque handles (`dino_socket_t`, `dino_pipe_t`, ...). Each kind is its own C type, so passing a pipe where a socket is expected, or swapping two arguments, fails to compile. Each type has an invalid value, `DINO_INVALID_SOCKET`, `DINO_INVALID_PIPE` and so on, which functions return on failure and which you can use to mean "none". Compare against the named constant rather than 0: `DINO_INVALID_SOCKET` is all bits set, not zero.

`dino_socket_t` is the one integer among them: it is the operating system's socket (an `int` descriptor on Linux and macOS, a `SOCKET` on Windows), so it goes straight to the POSIX socket calls. Pass it through a `void *` (event-loop userdata) as `(void *)(intptr_t)sock`. The other handles are pointers; keep them in variables of their own type, and pass them through a `void *` with a cast back to that type.

**Names.** Everything the SDK defines starts with `dino_` (functions and types) or `DINO_` (macros and constants), followed by the thing acted on: `dino_socket_send`, `dino_event_add_timer`, `dino_cond_timedwait`. Types end in `_t`. Names with a double underscore (`dino__*`, `DINO__*`) are internal.

**Creating handles.** Functions that only construct something return the new handle, or its invalid
value on failure: `dino_socket_create`, `dino_event_loop_create`. Functions that
start something or produce more than one result take out-parameters and return `0` or `-1`:
`dino_process_spawn`, `dino_pipe_create`, `dino_file_size`.

**Return values.** Functions that do something return `0` on success and `-1` on failure. Counts (bytes read, events ready) are non-negative, with `-1` for an error. After any failure, [`dino_error()`](error.md) gives the reason as a `DINO_E*` code that is the same on every platform; "would block" on a non-blocking socket is `DINO_EAGAIN`.

**Waits** come in two kinds, and `0` means opposite things in them:

- Waits for one thing return `0` when it happened and `DINO_TIMEOUT` (`1`) when the time ran out: `dino_pipe_wait`, `dino_cond_timedwait`, `dino_process_wait_timeout` and `dino_socket_connect_timeout`, and `dino_process_run` and `dino_process_run_shell` with a timeout in their options.
- Waits for any of several things return how many are ready, so `0` is the timeout: `dino_event_wait`, as `poll` and `select` do.

**Timeouts** are in milliseconds: `-1` waits forever, `0` checks and returns at once. Two exceptions: `timeout_ms` in the options of `dino_process_run`, where `0` (the value a zeroed struct has) means no timeout, and `dino_socket_set_timeouts`, which refuses `0` (a socket limit of 0 would mean no limit to the system, not "check once"). A receive or send that runs out of a socket limit fails with `DINO_ETIMEDOUT`, since the socket can't be used after it.

**Arguments.** A null pointer where the function needs one, an invalid handle, or a value outside an enum fails with `-1` (or the invalid handle) and `dino_error()` of `DINO_EINVAL`, never a crash. Out-parameters are set even on failure: handles to their invalid value, strings to empty.

**Ownership.** Whatever creates a handle must release it exactly once: close sockets and pipes,
join or detach threads, wait for processes (or detach them with `dino_process_detach`), destroy mutexes and loops. Functions that allocate
for you (`dino_process_run`) have a matching free.

**Threads.** Unless a page says otherwise, functions are safe to call from any thread on different
handles. Using one handle from several threads at once is only safe where the header says so (the
event loop, for example, is designed for it).

**Strings** are UTF-8 on every platform, including paths, arguments and environment variables
passed to the process functions. On Windows, programs built with `dino_executable()` also get `argv`, `fopen` and `printf` in UTF-8 (see [fs](fs.md#utf-8-on-windows)).

**Setup** is automatic. Nothing needs to be called before using any module; see [runtime](runtime.md).

**C++.** Every header can be included from C++ as well as C: the declarations have C linkage.

## Reading the headers

Each page here explains a module with an example. The headers in
[`sdk/include/dino/`](../../sdk/include/dino) are the reference: every function has a doc comment
with its parameters, return values and platform notes. Your editor shows them on hover once
[clangd is set up](../guide/editors.md).
