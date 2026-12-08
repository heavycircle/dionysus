# Upgrading

What changed in the SDK between versions, and how to update code that uses it. The compiler finds
almost everything here: a removed or renamed name fails to build, and the error points at the line.

## To 1.5

1.5 keeps everything 1.4 had.

### Changes

- **`--all` covers two more targets,** `macos-arm64` and `macos-x86_64`. They build on any host, and `dino test --all` skips their tests anywhere but a Mac and says so in the summary.

### New

| Area    | Added                                                                                                                                                                                                                                   |
| ------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Targets | `macos-arm64` (`aarch64-macos.15.0-none`) and `macos-x86_64` (`x86_64-macos.15.0-none`), for macOS 15 and newer, linked dynamically against the system's libSystem; no leak check and no LTO ([building](../guide/building.md#targets)) |
| Host    | dino runs on a Mac, Apple silicon or Intel, and runs `macos-x86_64` programs through Rosetta on Apple silicon ([install](../guide/install.md))                                                                                          |

Where kqueue and epoll differ, the SDK keeps what macOS does rather than imitate Linux; the [event loop](event.md) lists those cases.

## To 1.4

1.4 keeps everything 1.3 had.

### Changes

- **`--all` covers six more targets,** `mips`, `mips64`, `mips64el`, `mipsel`, `ppc64` and `ppc64le`. `dino build --all` takes longer, and `dino test --all` fails up front on a machine without their qemu emulators. Debian's and Ubuntu's `qemu-user` packages have them all; otherwise name the targets you want in place of `--all`.

### New

| Area    | Added                                                                                                                                                                                                                                                                  |
| ------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Targets | `ppc64` (`powerpc64-linux-musl`, big endian, ELFv2) and `ppc64le` (`powerpc64le-linux-musl`), run under qemu ([building](../guide/building.md#targets))                                                                                                                |
| Targets | `mips` and `mipsel` (`mips-linux-musleabi`, `mipsel-linux-musleabi`, soft float), `mips64` and `mips64el` (`mips64-linux-muslabi64`, `mips64el-linux-muslabi64`), run under qemu; no leak check on the two 64-bit ones ([testing](../guide/testing.md#the-leak-check)) |

## To 1.3

1.3 keeps everything 1.2 had.

### Changes

- **A project's own `mmap`, `munmap` or `msync` on Windows,** such as a copy of mman-win32, keeps working when its declarations match POSIX's; one with a different signature gets a conflicting-types error: remove it, or set `DINO_NO_LIBC_SHIMS` before `project()`.

### New

| Area  | Added                                                                                                                                                                                                                                                |
| ----- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Files | `mmap`, `munmap` and `msync` from `<sys/mman.h>` on Windows, where MinGW lacks them ([fs](fs.md#memory-mapped-files)); `sysconf(_SC_PAGESIZE)` on Windows too ([libc](libc.md#use-the-c-library))                                                    |
| TLS   | `dino_crypto`, a TLS 1.2 and 1.3 client, the PSA crypto API and Ascon from Mbed TLS 4.3 and ascon-c, compiled only into programs that link it; `dino_tls_set_socket()`, `dino_tls_load_system_ca()` and `dino_ascon_*` ([tls](tls.md))               |
| CMake | `dino_tests()`, `dino_library()`, `dino_third_party()`, `dino_require_sdk()` and `DINO_TOP_LEVEL`, for the CMake every project and library repeated ([testing](../guide/testing.md#writing-tests), [libraries](../guide/libraries.md#cmake-helpers)) |

## To 1.2

1.2 keeps everything 1.0 and 1.1 had. A few changes can need a code update; the rest is new.

### Changes

- **`dino_stdio_t` has two new values,** `DINO_STDIO_FILE` and `DINO_STDIO_FILE_APPEND`. A `switch` over it without a `default:` gets a `-Wswitch` warning (part of `-Wall`) for each; add their cases or a `default:`.
- **A project's own `fsync`, `sysconf`, `timegm`, `ioctl`, `getline`, `getdelim`, `memmem`, `strsep` or `flock` on Windows:** one defined as a macro (`#define fsync _commit`) keeps working. One defined as a function with a different signature gets a conflicting-types error: remove it, or set `DINO_NO_LIBC_SHIMS` before `project()`.

`dino_process_spawn_opts_t` has new fields (`new_group`, `stdin_path`, `stdout_path`, `stderr_path`, `env_add`), and `dino_process_run_opts_t` has `env_add`; code that zero-initializes them, as the header asks, needs nothing.

### New

| Area      | Added                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                |
| --------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Console   | ANSI escape sequences (colors) work in the Windows console, turned on at startup and off at exit ([UTF-8 on Windows](fs.md#utf-8-on-windows)); `ioctl(fd, TIOCGWINSZ, &ws)` from `<sys/ioctl.h>` for the console's size on Windows too ([libc](libc.md#use-the-c-library))                                                                                                                                                                                                                                                                                           |
| Sockets   | `<sys/un.h>` on Windows, for `AF_UNIX` stream sockets on Windows 10 1803 and later ([network](network.md#local-af_unix-sockets))                                                                                                                                                                                                                                                                                                                                                                                                                                     |
| Time      | `timegm` on Windows, where MinGW lacks it ([libc](libc.md#use-the-c-library))                                                                                                                                                                                                                                                                                                                                                                                                                                                                                        |
| Sockets   | `dino_socket_send_all` and `dino_socket_recv_exact` in the new `dino/util/network.h` ([network](network.md#sending-and-receiving-whole-messages)); linger, buffer sizes and multicast documented ([network](network.md#linger-buffer-sizes-and-multicast))                                                                                                                                                                                                                                                                                                           |
| Machine   | `sysconf(_SC_NPROCESSORS_ONLN)` and `_SC_NPROCESSORS_CONF` on Windows, where MinGW has no `sysconf` ([libc](libc.md#use-the-c-library))                                                                                                                                                                                                                                                                                                                                                                                                                              |
| Files     | `fsync` on Windows, where MinGW lacks it, with Linux's errors ([fs](fs.md#writing-to-disk)); `flock` on Windows, advisory as on Linux ([fs](fs.md#locking-a-file)); `getline`, `getdelim`, `memmem` and `strsep` on Windows, where MinGW lacks them ([libc](libc.md#use-the-c-library)); `dino_path_home`, `dino_path_config` and `dino_path_data` for the home, settings and data directories ([fs](fs.md#home-settings-and-data-directories))                                                                                                                      |
| Processes | `new_group` in the spawn options, `dino_process_terminate` to ask a child to stop, and `dino_process_kill_tree` to end it and everything it started ([processes](process.md#stopping-a-child-and-what-it-started)); `DINO_STDIO_FILE` and `DINO_STDIO_FILE_APPEND` for a file as a child's stdin, stdout or stderr ([processes](process.md#talking-to-a-running-program-dino_process_spawn)); `env_add` to change a few variables of the child's environment, in the spawn and run options ([processes](process.md#talking-to-a-running-program-dino_process_spawn)) |

## To 1.0

1.0 adds what the 1.0 audit found missing and keeps everything 0.9 had. A few changes can need a code update; the rest is new.

### Changes

- **`mkdir(path, mode)` works on Windows too.** The SDK defines POSIX's two-argument form there (see [fs](fs.md#creating-directories)), and MinGW's one-argument `mkdir(path)` keeps working. It's a macro, which shows in three places:
  - **A project's own `mkdir` macro** (`#define mkdir(p, m) _mkdir(p)`, say) wins when it's defined before `<sys/stat.h>` is included. Defined after, it redefines the SDK's, a `-Wmacro-redefined` warning that `-Werror` turns into an error: wrap it in `#ifndef mkdir`.
  - **A struct member called `mkdir`**, called as `ops->mkdir(path, mode)`, is caught by the macro: write `(ops->mkdir)(path, mode)`.
  - **Taking `mkdir`'s address** still gets MinGW's one-argument function.

  To keep MinGW's `mkdir` alone, set `DINO_NO_MKDIR_SHIM` before `project()`; `DINO_NO_LIBC_SHIMS` leaves out every shim.

- **A timed-out receive or send is `DINO_ETIMEDOUT` on Linux too.** After `SO_RCVTIMEO` or `SO_SNDTIMEO` ran out, `dino_socket_recvfrom` and `dino_socket_send` on a blocking socket reported `DINO_EAGAIN` on Linux and `DINO_ETIMEDOUT` on Windows; both now say `DINO_ETIMEDOUT`. A non-blocking socket with nothing to do is still `DINO_EAGAIN`.
- **`dino_stdio_t` has two new values,** `DINO_STDIO_PIPE_END` and `DINO_STDIO_STDOUT`. A `switch` over it without a `default:` gets a `-Wswitch` warning (part of `-Wall`) for each; add their cases or a `default:`.
- **A closed stdio stream is `/dev/null` for a child on POSIX.** When the parent's own stdin, stdout or stderr is closed, a child that inherits it (`DINO_STDIO_INHERIT`, the default) gets `/dev/null` there, as Windows already gave `NUL`. The child used to start with that descriptor closed, where its next `open` could land.

`dino_process_spawn_opts_t` has three new fields (`stdin_pipe`, `stdout_pipe`, `stderr_pipe`); code that zero-initializes it, as the header asks, needs nothing.

To use what 1.0 adds and still build against 0.9, test `#if DINO_VERSION_MAJOR >= 1`: `DINO_VERSION_AT_LEAST` is new in 1.0 itself (see [SDK overview](README.md)).

### New

| Area       | Added                                                                                                                                                                                                              |
| ---------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| Version    | `DINO_VERSION_NUMBER` and `DINO_VERSION_AT_LEAST(major, minor, patch)` in `dino/version.h`, to test for what later versions add ([SDK overview](README.md))                                                        |
| Logging    | `dino_log_set_callback`: each message's level, file, line and text to a function instead of a stream, for syslog or the event log ([logging](logging.md))                                                          |
| Event loop | `dino_event_mod_timer`: move a timer without deleting it, for idle timeouts; it never allocates ([event loop](event.md))                                                                                           |
| Sockets    | `dino_socket_connect_timeout`, and `dino_socket_set_timeouts` for receive and send, with `-1` for no limit ([network](network.md))                                                                                 |
| Files      | `mkdir(path, mode)` on Windows; `dino_mkdir_p` in the new `dino/util/fs.h`; `dino_path_temp` and `dino_path_executable` ([fs](fs.md))                                                                              |
| Processes  | `dino_pipe_create_ex` with `DINO_STDIO_PIPE_END` for an existing pipe as a child's stdio (`a \| b`), `DINO_STDIO_STDOUT` for `2>&1`, `dino_process_detach`, and `dino_process_run_shell` ([processes](process.md)) |

Outside the SDK: `dino test --memcheck` runs on aarch64 hosts too, and the Docker image is built for `linux/arm64` as well as `linux/amd64` (without wine on arm64; see [Docker](../guide/docker.md)). `compile_commands.json` works with clang tools for every target, and after `--all` it describes the host ([editors](../guide/editors.md)).

## To 0.9

0.9 brings the SDK back to plain C: a `dino_*` call stays only where the platforms can't be made to agree behind the standard name, where there is no standard name, or where it is measurably smaller or faster.

### Removed: calls the C library already covers

| Removed                                        | Use instead                                                                                                                            |
| ---------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------- |
| `dino_process_current_id()`                    | `getpid()` from `<unistd.h>`, on every target                                                                                          |
| `dino_time_unix_ms()`                          | `timespec_get(&ts, TIME_UTC)` from `<time.h>`: `ts.tv_sec * 1000 + ts.tv_nsec / 1000000`                                               |
| `dino_runtime_init()`, `<dino/core/runtime.h>` | nothing: setup is automatic. To fail early, call `dino_net_init()`; a program built with `DINO_NO_AUTO_RUNTIME` calls `dino_fs_init()` |
| `dino_runtime_cleanup()`                       | nothing, or `dino_net_cleanup()`, which it called (and which 0.8 made return `int`)                                                    |

### `rename`, `remove`, `setenv`, `unsetenv` and `getentropy` work on Windows

The SDK now defines these on Windows under their standard names, behaving as on Linux and setting `errno`: `rename` replaces an existing file, `remove` deletes read-only files and empty directories, and `setenv`, `unsetenv` and `getentropy`, which MinGW lacks, exist. A project with its own Windows definitions sets `DINO_NO_LIBC_SHIMS` before `project()`.

| Removed                         | Use instead                                                 |
| ------------------------------- | ----------------------------------------------------------- |
| `dino_file_rename(from, to)`    | `rename(from, to)`; check `errno` instead of `dino_error()` |
| `dino_file_remove(path)`        | `remove(path)`                                              |
| `dino_env_get(name, buf, size)` | `getenv(name)`, copying the value if you keep it            |
| `dino_env_set(name, value)`     | `setenv(name, value, 1)`                                    |
| `dino_env_unset(name)`          | `unsetenv(name)`                                            |

On Windows, `getenv` can't see a variable set to an empty value, which `dino_env_get` could.

### Sockets are the POSIX calls

The SDK now provides `<sys/socket.h>`, `<netinet/in.h>`, `<netinet/tcp.h>`, `<arpa/inet.h>`, `<netdb.h>` and `<poll.h>` on Windows, over Winsock, and a real `poll()`, so socket code is POSIX on every target. Winsock starts before `main()` in any program that includes a socket header. `dino_*` stays for create, close, accept, connect, send and recvfrom, which differ in ways the standard names can't hide, and now takes the POSIX arguments.

| Before                                                                                    | Now                                                                                         |
| ----------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------- |
| `dino_socket_create(DINO_AF_INET, DINO_SOCK_STREAM, DINO_IPPROTO_TCP)`                    | `dino_socket_create(AF_INET, SOCK_STREAM, 0)`: the platform constants, protocol `0` allowed |
| `dino_socket_bind(s, ip, port)`, `dino_socket_listen(s, n)`                               | `bind(s, addr, len)`, `listen(s, n)`, with an address from `getaddrinfo` or `inet_pton`     |
| `dino_socket_connect(s, ip, port)`                                                        | `dino_socket_connect(s, addr, len)`                                                         |
| `dino_socket_accept(s)`                                                                   | `dino_socket_accept(s, addr, &len)`, or `(s, NULL, NULL)`                                   |
| `dino_socket_send(s, buf, len)`                                                           | `dino_socket_send(s, buf, len, flags)`                                                      |
| `dino_socket_recv(s, buf, len)`                                                           | `recv(s, buf, len, 0)`; for datagrams, `dino_socket_recvfrom`                               |
| `dino_socket_sendto(s, buf, len, ip, port)`                                               | `sendto(s, buf, len, 0, addr, alen)`                                                        |
| `dino_socket_recvfrom(s, buf, len, &from)`                                                | `dino_socket_recvfrom(s, buf, len, flags, (struct sockaddr *)&from, &fromlen)`              |
| `dino_socket_local_addr`, `dino_socket_peer_addr`, `dino_socket_addr_t`, `DINO_IP_STRLEN` | `getsockname`, `getpeername`, `inet_ntop`/`getnameinfo`, `INET6_ADDRSTRLEN`                 |
| `dino_socket_setopt(s, level, name, &v, sizeof v)`, `dino_socket_set_v6only(s, on)`       | `setsockopt(s, level, name, (const char *)&v, sizeof v)`; `IPV6_V6ONLY` for v6-only         |
| `dino_socket_shutdown(s, DINO_SHUT_WR)`                                                   | `shutdown(s, SHUT_WR)`                                                                      |
| `dino_net_cleanup()`                                                                      | nothing: Windows releases Winsock at exit                                                   |
| `dino_poll`, `dino_pollfd_t`, `DINO_POLL*`, `<dino/core/io.h>`                            | `poll`, `struct pollfd`, `POLL*`, `<poll.h>`                                                |
| `dino_select`, `dino_fd_set_*`                                                            | `select`, `fd_set`, `FD_*`                                                                  |
| a raw call's error from `dino_error()`                                                    | `dino_socket_last_error()`                                                                  |

`dino_socket_t` is now the platform's own type, `int` on Linux and `SOCKET` on Windows, so it passes to the POSIX calls without a cast; pass it through a `void *` as `(void *)(intptr_t)sock`. IP strings with a `%zone` and the IPv4-on-dual-stack mapping went with the string API: `getaddrinfo` handles zones, and a dual-stack socket takes `::ffff:a.b.c.d` addresses.

On Windows, include socket headers before `<windows.h>`, or define `WIN32_LEAN_AND_MEAN`. The `utest.h` that `dino_test()` uses now includes Winsock 2 and `<windows.h>` first unless the test already included `<windows.h>`.

### Threads are plain pthreads

pthreads behave the same on every target (winpthreads on Windows, linked statically, about 8–10 KB), so `dino_thread_*`, `dino_mutex_*`, `dino_cond_*` and `dino_once` are removed, along with `<dino/core/mutex.h>`. What pthreads can't do the same way everywhere stays in `<dino/core/thread.h>`: `dino_thread_current_id`, and a monotonic timed wait on a `pthread_cond_t`.

| Removed                                          | Use instead                                                                                                                      |
| ------------------------------------------------ | -------------------------------------------------------------------------------------------------------------------------------- |
| `dino_thread_t`, `dino_thread_create(&t, fn, a)` | `pthread_t`, `pthread_create(&t, NULL, fn, a)`; `fn` returns `void *` instead of `int`                                           |
| `dino_thread_join(t, &result)`                   | `pthread_join(t, &result)`, with `void *result`                                                                                  |
| `dino_thread_detach(t)`, `dino_thread_yield()`   | `pthread_detach(t)`, `sched_yield()`                                                                                             |
| `dino_mutex_t`, `dino_mutex_create()`            | `pthread_mutex_t`, `PTHREAD_MUTEX_INITIALIZER` or `pthread_mutex_init`; `PTHREAD_MUTEX_RECURSIVE` for the old recursive behavior |
| `dino_mutex_lock/unlock/trylock/destroy`         | `pthread_mutex_lock/unlock/trylock/destroy`; `trylock` returns `EBUSY` where `dino_mutex_trylock` returned `DINO_TIMEOUT`        |
| `dino_cond_t`, `dino_cond_create()`              | `pthread_cond_t` with `dino_cond_init(&c)` if you need timed waits, `pthread_cond_init` otherwise                                |
| `dino_cond_wait/signal/broadcast/destroy`        | `pthread_cond_wait/signal/broadcast/destroy`                                                                                     |
| `dino_cond_timedwait(c, m, ms)`                  | `dino_cond_timedwait(&c, &m, ms)`, on a `pthread_cond_t` from `dino_cond_init` and a `pthread_mutex_t`                           |
| `dino_once_t`, `DINO_ONCE_INIT`, `dino_once`     | `pthread_once_t`, `PTHREAD_ONCE_INIT`, `pthread_once`                                                                            |

Threads from `pthread_create` get the platform's default stack, 128 KiB with musl and 16 MiB on Windows, where `dino_thread_create` gave 8 MB everywhere. Set it with `pthread_attr_setstacksize` if your threads recurse deeply.

### Windows: 64-bit file offsets and `gmtime_r`

Windows targets now build with `_FILE_OFFSET_BITS=64` and `_POSIX_THREAD_SAFE_FUNCTIONS`, as musl always has. `off_t` and `struct stat`'s `st_size` are 64-bit, so `stat`, `fseeko`, `ftello` and `ftruncate` work past 2 GB, and `gmtime_r`/`localtime_r` are declared. A prebuilt Windows library compiled without the flag that passes `off_t` or `struct stat` across its API no longer matches; rebuild it with dino.

### Fewer portability warnings

Calls that behave the same on every target are no longer flagged: `pthread_*`, `sched_yield`, `getpid`, `sleep`, `gettimeofday`, `clock_gettime`, `bind`, `listen`, `recv`, `sendto`, `setsockopt` and `shutdown`. `pthread_condattr_setclock` is flagged instead, since Windows refuses `CLOCK_MONOTONIC`. Several messages now give the real reason, such as `usleep` and `nanosleep` rounding down to whole milliseconds on Windows.

### Smaller Windows programs that log

The SDK's own sources no longer switch MinGW to its static printf: a Windows program that logs is about 18 KB smaller.

## To 0.8

### UDP: `sendto`, `recvfrom` and socket addresses

New: `dino_socket_sendto`, `dino_socket_recvfrom`, `dino_socket_local_addr` and `dino_socket_peer_addr`, with `dino_socket_addr_t` (see [Network](network.md)). Two Windows behaviors now match Linux: a datagram larger than the buffer is returned cut to fit instead of failing, and an unconnected UDP socket no longer fails a receive with `DINO_ECONNRESET` after sending to a port nobody listens on.

### More portability warnings

Calls with a `dino_*` replacement that weren't flagged now are: `kill`, `getpid`, `wait`, `setenv`, `gettimeofday`, `sched_yield`, `epoll_*`, C11 `<threads.h>`, `sendto`/`recvfrom` and their Windows counterparts (`TerminateProcess`, `GetCurrentThreadId`, `SetEnvironmentVariable`, `ioctlsocket`, `WSAGetLastError`, ...); see the table in [Portability warnings](../guide/portability-warnings.md#whats-flagged). A project built with `-Werror` that uses them sees new errors: switch to the `dino_*` call, or opt out as that page shows.

### Toolchain fixes

- **`find_package`, `find_library`, `find_path` and pkg-config no longer search the host's system directories**, whose libraries and headers are for another C library. A project that found a host package by accident now gets "not found" at configure time instead of errors at build time. Point `CMAKE_PREFIX_PATH` at libraries built for the target.
- **The SDK's sources are always C11**, so a project can choose C89.
- **LTO** works with static libraries (on the Linux targets but `mips` and `mipsel`), and **`.rc` files** build for Windows targets, both with zig's own tools.
- **SDK options set after `project()`** now get a warning; they never had an effect.

### `dino` keeps `--` settings

- **A build type given with `--`** (`dino build -- -DCMAKE_BUILD_TYPE=RelWithDebInfo`) stays for later `dino build`, `dino run` and `dino test` until `--debug` or `--release`, instead of being reset to Release by the next command. `--` arguments reconfigure only when they differ from the last ones.
- **A moved or copied project** builds on the first try instead of failing once with CMake cache errors.
- **A `build/<target>` configured with plain CMake** is no longer taken over: `dino` stops instead of deleting its cache. Remove the directory, or configure it elsewhere.

### `dino run` writes only the program's output to stdout

The build's progress and CMake's output now go to stderr, so scripts that read `dino run`'s stdout get the program's output alone. A script that filtered the build lines out can stop doing so.

### Processes: environment entries are checked, output can be capped

- **`opts.env`** entries that are empty or have no `=` now fail `dino_process_spawn` and `dino_process_run` with `DINO_EINVAL` on both platforms. Before, Linux passed them on and Windows silently dropped every variable after an empty one.
- **`dino_process_run`** has a `max_output` option and a `truncated` result, and returns `-1` when reading an output fails, where it used to return `0` with the output cut short.
- **A process handle must not be used after a successful wait:** see the pattern in [Processes](process.md).

### Runtime cleanup, condition waits and logging

- **`dino_runtime_cleanup` and `dino_net_cleanup` return `int`** and refuse, returning `-1` with `DINO_EINVAL`, while a socket from `dino_socket_create` or `dino_socket_accept` is still open. On Windows they used to break every such socket. Code that ignores the result still compiles.
- **`dino_cond_wait` and `dino_cond_timedwait`** return `-1` (`DINO_EINVAL`) when the mutex is held more than once, where they used to hang.
- **`DINO_LOG`** accepts `warning`, and reports any value it doesn't know once on stderr.

### Target conventions fixed for 1.0

- **`CMAKE_SYSTEM_PROCESSOR`** is now what native CMake reports: `ppc` (was `powerpc`), `armv7l` (was `arm`), `x86` for win32 (was `i686`) and `AMD64` for win64 (was `x86_64`). A project or CMake module that matched the old values has to match the new ones (see the table in [Projects](../guide/projects.md)); modules written for native builds already do.
- **The `i386` target** builds for the i686 instead of zig's default Pentium 4, so its programs run on any 32-bit x86 PC and no longer need SSE2. Floating point uses the x87 unit instead; `CFLAGS=-mcpu=pentium4` gives back the old code.
- **Triples whose C library can't link statically** (`x86_64-linux-gnu`, macOS, the BSDs) now link dynamically instead of failing CMake's compiler check.
- **`dino test --all`** skips the targets this host can never run instead of refusing to start.

### Windows executables use UTF-8

Executables from `dino_executable()` and `dino_test()` now carry a manifest that makes their Windows code page UTF-8 (Windows 10 1903 and later), and set the console to UTF-8 while they run: `argv`, `fopen`, `getenv` and `printf` now agree with the SDK's UTF-8 strings. A program that relied on `argv` arriving in the ANSI code page sees UTF-8 instead; one that links its own manifest sets `DINO_NO_UTF8_MANIFEST` (see [fs](fs.md#utf-8-on-windows)).

### `dino_file_rename` and `dino_file_remove`

New, for the two calls whose C library versions differ on Windows: `rename` there fails when the destination exists, `remove` on a read-only file (see [fs](fs.md#renaming-and-removing)).

## To 0.7

0.7 changes the API where it has to change before 1.0 freezes it. The compiler finds the changes to handle types, `argv`, process status and the renamed names; the changes to `dino_mutex_trylock`, to negative lengths and to event flags it doesn't.

### Failures have a reason: `dino_error()`

Every failure was `-1` with nothing to tell one from another, so a non-blocking `recv` that had nothing to read looked like a broken connection. [`dino_error()`](error.md) now gives the reason for the last failed call in the thread, as a `DINO_E*` code that is the same on Linux and Windows. Return values are unchanged, so code that only checks for `-1` keeps working.

```c
// Before: -1 for "nothing yet" and for "connection reset" alike.
if (dino_socket_recv(sock, buf, len) < 0)
    drop(conn);

// After
int n = dino_socket_recv(sock, buf, len);
if (n < 0 && dino_error() != DINO_EAGAIN)
    drop(conn);
```

A non-blocking `dino_socket_connect` fails with `DINO_EINPROGRESS` when it has started, and the new `dino_socket_error(sock)` says how it ended once the socket is writable.

### Handle types are distinct

Every handle type was `uintptr_t`, so `dino_socket_close(pipe)` or swapped arguments compiled without a warning and acted on the wrong object. Now `dino_pipe_t`, `dino_process_t`, `dino_thread_t`, `dino_mutex_t`, `dino_cond_t`, `dino_event_loop_t`, `dino_event_timer_t` and `dino_fd_set_t` are each a pointer to a struct of their own, and mixing them up is a compile error. `dino_socket_t` is still an integer holding the OS socket.

What still works: comparing with `DINO_INVALID_*`, initializing a handle with `0`, and passing one through a `void *`. What breaks is keeping a handle in an integer or doing arithmetic on it:

```c
// Before
uintptr_t saved = (uintptr_t)pipe;
dino_pipe_close((dino_pipe_t)saved);

// After: keep it in its own type, or in a void * with a cast back.
dino_pipe_t saved = pipe;
dino_pipe_close(saved);
```

### Bad arguments fail instead of crashing or being guessed at

- **Null out-parameters** to `dino_thread_create`, `dino_pipe_create`, `dino_process_spawn` and `dino_poll` fail with `-1` and `DINO_EINVAL`; they crashed before.
- **Values outside the socket enums** make `dino_socket_create` return `DINO_INVALID_SOCKET`. Before, an unknown domain, type or protocol quietly became IPv4, stream or "any", so passing a platform's own `AF_INET6` by habit gave an IPv4 socket.
- **`dino_pipe_wait` on a write end** fails with `-1` on Linux too; it timed out there, or reported readable once the reader was gone.
- **`dino_env_get` leaves an empty string** in `buf` when it fails, instead of whatever was there.

### Lengths are `size_t`

`dino_socket_send`, `dino_socket_recv`, `dino_pipe_read`, `dino_pipe_write` and `dino_socket_setopt` take their length as `size_t`, like `strlen` and `sizeof`, so the casts can go. A length over 2 GB used to wrap: a 4 GB + 16 byte buffer was sent as 16 bytes. Now one call moves at most `INT_MAX` bytes and returns how many it moved, which callers already handle, since a transfer may always be short. Return values are still `int`.

```c
// Before
dino_socket_send(sock, msg, (int)strlen(msg));

// After
dino_socket_send(sock, msg, strlen(msg));
```

A negative length used to fail with `-1`. Now it converts to a huge `size_t`, as it would for `memcpy`: pass lengths from `size_t` variables.

### `argv` and `env` are `const char *const`

`dino_process_spawn`, `dino_process_run` and the `env` field of both option structs take `const char *const` arrays, so a list of string literals compiles without a warning in C++ and under `-Wwrite-strings`.

```c
// Before: warns in C++, and in C with -Wwrite-strings
char *const argv[] = { "/bin/sh", "-c", "echo hi", NULL };

// After
const char *const argv[] = { "/bin/sh", "-c", "echo hi", NULL };
```

Arrays declared `char *const argv[]` must change: C doesn't convert them to the new type without a warning. To forward `main`'s `argv` in C, cast it: `dino_process_spawn(&p, (const char *const *)argv, NULL, NULL)`. C++ needs no cast.

### Two renames

| Before                 | After                  |
| ---------------------- | ---------------------- |
| `dino_thread_fn`       | `dino_thread_fn_t`     |
| `dino_event_timer_add` | `dino_event_add_timer` |
| `dino_event_timer_del` | `dino_event_del_timer` |

`dino_thread_fn` was the only type without `_t`, and the timer calls now read like `dino_event_add_socket`. The old names are gone; the compiler points at each use.

### Event flags at the end of a stream are the same on every platform

Three differences between Linux and Windows are gone; each changes what one platform reports:

- **A socket at the end of the stream, or reset, reports `READ`** with `HANGUP` (and `ERROR` for a reset) on Windows too, when it is watched for `READ`. Before, Windows reported `HANGUP` alone, so a handler that only looked at `READ` never saw the connection close.
- **A pipe reports `HANGUP` only once it is drained** on Linux too. Before, Linux reported `READ | HANGUP` as soon as the last writer closed, with data still waiting, so a handler that stopped at `HANGUP` lost the tail of the output.
- **A socket watched for neither `READ` nor `WRITE` no longer reports a peer's close or shutdown**, only a reset. Before, a half-closed peer ended every wait at once for as long as the socket stayed in the loop.

### How a process ended: `dino_process_status_t`

The exit code was an `int` that meant different things per platform: a crashed child gave `139` on Linux and a negative `NTSTATUS` on Windows, with no portable way to tell a crash from an exit. `dino_process_wait`, `dino_process_wait_timeout` and the result of `dino_process_run` now report a `dino_process_status_t` with `code` and `signal`. `signal` is `0` for an exit and the matching `<signal.h>` number for a signal or a crash, on both platforms.

```c
// Before
int code;
dino_process_wait(child, &code);
if (code > 128) /* a signal, on Linux only */;
printf("%d\n", result.exit_code);

// After
dino_process_status_t status;
dino_process_wait(child, &status);
if (status.signal) /* a signal or a crash, on both */;
printf("%d\n", result.status.code);
```

`dino_process_kill` now reports `signal` `9` as well as `code` `DINO_EXIT_KILLED` on Windows too.

### `dino_poll`, `dino_select` and sockets behave the same on Linux and Windows

These change what one platform reports, without any change to the code that calls them:

- **A closed peer is `DINO_POLLIN | DINO_POLLHUP`** from `dino_poll` on both platforms. Linux reported `DINO_POLLIN` alone, Windows `DINO_POLLHUP` alone, so a loop that only checked `DINO_POLLIN` spun on Windows.
- **A failed non-blocking connect is in the write set** of `dino_select` on Windows too. Before, it was only in the exception set there, and a caller watching the write set waited out its timeout.
- **A signal no longer ends a wait with `-1`** on Linux: `dino_poll`, `dino_select`, `dino_socket_recv`, `send` and `accept` carry on as on Windows. An interrupted `dino_socket_connect` fails with `DINO_EINPROGRESS` and finishes in the background.
- **`dino_socket_set_reuseaddr` does nothing on a UDP socket**, as on Windows. On Linux it used to let a second socket bind the same port and take its datagrams.

### Linux release builds link for speed

Release builds on the Linux targets now link at `-O2`, so the C library's `memcpy`, `memset` and allocator are built for speed: about 20 times faster for `memcpy`, for under a kilobyte more per program. Windows targets still link for size. A project that wants the old, smallest binaries on Linux sets `DINO_LINK_FOR` to `size` (see [Building](../guide/building.md#what-release-optimizes-for)).

### `dino_mutex_trylock` returns `DINO_TIMEOUT` when the mutex is held

It returned `-1` both for a mutex another thread holds and for an invalid handle. Held elsewhere is now `DINO_TIMEOUT`, the answer of every other wait that would have had to wait, and `-1` is left for errors.

```c
// Before
if (dino_mutex_trylock(m) != 0)
    return; // busy, or broken

// After: the same test still works, since DINO_TIMEOUT is not 0. To tell them apart:
int rc = dino_mutex_trylock(m);
if (rc == DINO_TIMEOUT)
    return; // busy
```

Code that tested `== -1` for "busy" must test for `DINO_TIMEOUT`.

## To 0.6.2

Fixes only; nothing fails to build. These change what a program sees at run time.

### `dino_file_size` follows symbolic links on Windows

A link to a file was rejected on Windows. It now reports the size of the file it points to, as on Linux; a link to a directory, or one whose target is gone, fails as the directory or the missing file would.

### Unlocking a mutex the thread doesn't hold fails on Windows too

`dino_mutex_unlock` from a thread that doesn't hold the mutex, of a free mutex, or once too often after a recursive lock, returned `-1` on Linux but was undefined on Windows (a test hung under wine). It returns `-1` on both now and leaves the mutex as it was, and `dino_cond_wait` on a mutex the caller doesn't hold fails the same way. (`dino_mutex` is gone in 0.9; see [threads are plain pthreads](#threads-are-plain-pthreads).)

### Very long sleeps no longer return at once

`dino_sleep_us` with a delay from about `UINT64_MAX / 2000` microseconds up wrapped its deadline and returned at once. The deadline now saturates, so a huge delay sleeps for as long as the program runs.

## To 0.6.1

Fixes only; nothing fails to build. These change what a program sees at run time.

### `dino_process_run` keeps to its timeout

A process the child started in the background, holding stdout, stderr or stdin open, kept
`dino_process_run` waiting long past `timeout_ms`. It now stops at the deadline and returns
`DINO_TIMEOUT`, with the output read so far and the child's own `exit_code`, where it used to
return `0` once the background process let go.

### Linux children no longer inherit your descriptors

A descriptor the program opened without close-on-exec (with `open`, `dup` or `socket` rather than
the SDK) reached every child on Linux, though the docs said children get only stdin, stdout and
stderr, as on Windows. It is closed in the child now. A program that handed a child a descriptor
this way now has to send the data through one of the child's stdio pipes.

### A relative program path is found from `cwd` on Windows too

`dino_process_spawn` with `cwd` set and a relative `argv[0]` such as `./tool` looked for the
program in the new directory on Linux but in the parent's on Windows. Both use `cwd` now. Code that
relied on Windows' old behavior passes an absolute path.

## To 0.6

0.6 is the last release before 1.0 allowed to break the API. The API review
([#102](https://github.com/heavycircle/dionysus/issues/102)) made names and return values
consistent across the SDK, so 1.0 starts clean.

### Renamed types

The run and spawn types in `process.h` now start with `dino_process_`, and the socket types in `network.h` with `dino_socket_`. Rename them in your code; their contents are unchanged.

| 0.5                      | 0.6                          |
| ------------------------ | ---------------------------- |
| `dino_spawn_opts_t`      | `dino_process_spawn_opts_t`  |
| `dino_run_opts_t`        | `dino_process_run_opts_t`    |
| `dino_run_result_t`      | `dino_process_result_t`      |
| `dino_run_result_free()` | `dino_process_result_free()` |
| `dino_domain_t`          | `dino_socket_domain_t`       |
| `dino_type_t`            | `dino_socket_type_t`         |
| `dino_protocol_t`        | `dino_socket_protocol_t`     |
| `dino_shutdown_how_t`    | `dino_socket_shutdown_t`     |

The constants (`DINO_AF_INET`, `DINO_SOCK_STREAM`, `DINO_IPPROTO_TCP`, `DINO_SHUT_RDWR`, ...) keep
their names. A `sed` that does it all:

```sh
sed -i -E 's/\bdino_spawn_opts_t\b/dino_process_spawn_opts_t/g; s/\bdino_run_opts_t\b/dino_process_run_opts_t/g;
  s/\bdino_run_result_t\b/dino_process_result_t/g; s/\bdino_run_result_free\b/dino_process_result_free/g;
  s/\bdino_domain_t\b/dino_socket_domain_t/g; s/\bdino_type_t\b/dino_socket_type_t/g;
  s/\bdino_protocol_t\b/dino_socket_protocol_t/g; s/\bdino_shutdown_how_t\b/dino_socket_shutdown_t/g' src/*.c
```

### `dino_file_size` reports errors

It returned `0` for a missing file, the same as for an empty one. It now returns `0` or `-1` and
stores the size through a pointer:

```
/* 0.5 */
uint64_t size = dino_file_size("data.bin");

/* 0.6 */
uint64_t size;
if (dino_file_size("data.bin", &size) != 0)
    /* missing, a directory, or unreadable */;
```

### `dino_fd_isset` is `dino_fd_set_has`

The arguments are now in the same order as `dino_fd_set_add` and `dino_fd_set_del`, set first:

```
/* 0.5 */  if (dino_fd_isset(sock, set)) ...
/* 0.6 */  if (dino_fd_set_has(set, sock)) ...
```

### Removed

| Removed                                                       | Instead                                                                           |
| ------------------------------------------------------------- | --------------------------------------------------------------------------------- |
| `DINO_ENABLE_AUTO_RUNTIME;`                                   | delete the line: setup has been automatic since 0.3                               |
| `LOG_TRACE`, `LOG_DEBUG`, `LOG_INFO`, `LOG_WARN`, `LOG_ERROR` | `DINO_LOG_TRACE` ... `DINO_LOG_ERROR`. The short names clashed with `<syslog.h>`. |
| `dino_fs_cleanup()`                                           | delete the call: it did nothing                                                   |
| `#include <dino/core/kernel.h>`                               | delete the line: the header was empty                                             |

### Timeouts are `int`

`dino_cond_timedwait` took a `uint32_t` and `dino_select` a `long`. Both take `int timeout_ms` now,
like every other timeout, and `dino_cond_timedwait(c, m, -1)` waits forever. Existing calls with a
positive timeout compile unchanged.

### Failures return `-1`

`dino_mutex_lock`, `dino_mutex_unlock`, `dino_runtime_init` and `dino_net_init` could return a
platform error code or `1` on failure. They return `-1` now, like everything else. Code that checks
`!= 0` is unaffected. Code that compared the result against a `pthread` error code must check for
`-1` instead.

### IPv6 sockets are v6-only on Linux too

An IPv6 socket bound to `"::"` accepted IPv4 connections on Linux but not on Windows. It is v6-only
on both now. A Linux server that relied on one socket for both families either binds a second,
IPv4 socket to `"0.0.0.0"` on the same port, or calls `dino_socket_set_v6only(sock, 0)` before
`dino_socket_bind`.

### Accepted sockets are blocking on Windows too

`dino_socket_accept` on a non-blocking listener returned a non-blocking socket on Windows and a
blocking one on Linux. Both return a blocking socket now. Code that relied on the Windows behavior
calls `dino_socket_set_nonblocking(conn, 1)` after accepting, which works on every version.

### New

- **C++:** every header can be included from C++ (the declarations have C linkage).
- **`dino_fd_set_add` returns `int`:** `-1` for a socket that doesn't fit the set (1024 and up on
  Linux, the 65th on Windows), which it used to write out of bounds or drop. Existing calls compile
  unchanged.
- **UTF-8 paths:** `dino_file_size` takes UTF-8 paths on Windows, like the rest of the API.
- **Portability warnings:** calls to platform functions that have a `dino_*` replacement now warn.
  See [portability warnings](../guide/portability-warnings.md).
- **Organization libraries:** `DINO_LIBRARY_PATH` makes your own libraries available to every
  project. See [organization libraries](../guide/libraries.md).
