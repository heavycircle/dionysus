# Examples

One small, standalone CMake project per SDK feature. Each shows the `dino_*` call to use where
Linux (musl), Windows (MinGW-w64) and macOS differ, and builds unchanged for every target.

```sh
dino run -C examples/network_example          # build for the host and run
dino build --all -C examples/network_example  # build for every target
dino run arm64 -C examples/io_example         # run a foreign target under qemu/wine
```

Every example runs without arguments. `tests/examples.sh`, and so CI, builds each one for all 15
targets and runs it that way (the macOS builds on a Mac); the socket examples check every step and exit nonzero on failure.

| **Category** | **Location**                                             | **SDK header**                          | **Description**                                                                                                                                                                                                                                                              |
| ------------ | -------------------------------------------------------- | --------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Big Files    | [`fs_example`](./fs_example/main.c)                      | `dino/core/fs.h`                        | Writes a small file with stdio and checks its size with `dino_file_size`, which handles files over 4 GB on every target; then reports `bigfile.img`, if you made one (`truncate -s 5G bigfile.img`), or why it has no size.                                                  |
| Heap         | [`heap_example`](./heap_example/main.c)                  | none                                    | Plain `malloc`/`calloc`/`realloc`/`free` and float formatting, each result checked. Shows the C library's allocator works on every target with no wrapper.                                                                                                                   |
| Pipes        | [`pipe_example`](./pipe_example/main.c)                  | `dino/core/pipe.h`                      | A worker thread writes lines into a pipe and closes it; the reader uses `dino_pipe_wait` and `dino_pipe_read` until end of file.                                                                                                                                             |
| Poll         | [`io_example`](./io_example/main.c)                      | `poll.h`                                | Ping/pong where every receive waits on plain `poll()`, on every target                                                                                                                                                                                                       |
| Event loop   | [`event_example`](./event_example/main.c)                | `dino/core/event.h`                     | An echo server thread and 1000 client connections in one process, each side on its own `dino_event_loop`; every connection is open at once, every reply is checked, and a loop timer fails it after 30 s.                                                                    |
| Shutdown     | [`shutdown_example`](./shutdown_example/main.c)          | `dino/core/event.h`                     | Stops an event loop cleanly on Ctrl-C, `SIGTERM` or a closed terminal (`sigaction`), and on Windows also on a closed console, logoff or shutdown (`SetConsoleCtrlHandler`); the handler only calls `dino_event_wake`. Stops itself after a second; `wait` runs until Ctrl-C. |
| Child stdin  | [`child_io_example`](./child_io_example/main.c)          | `dino/core/event.h`                     | A thread feeds a child's stdin while the event loop reads its stdout; the child reads its own stdin in a thread and hands it to its loop with `dino_event_wake`. The recipes for what a loop can't watch.                                                                    |
| Application  | [`kv_app`](./kv_app/)                                    | network, utest.h                        | A key-value store served over TCP, structured like a real project: logic in a library, a thin `main.c`, and unit plus loopback integration tests in `tests/`. See below.                                                                                                     |
| Libraries    | [`org_library`](./org_library/), [`org_app`](./org_app/) | `DINO_LIBRARY_PATH`                     | An organization library (`org::config`, a `key = value` reader with its own tests) and a program that links it without vendoring it. See below.                                                                                                                              |
| Networking   | [`ipv6_example`](./ipv6_example/main.c)                  | `dino/core/network.h`                   | Echo over `127.0.0.1` and `::1`; one dual-stack `::` listener for an IPv4 client; invalid addresses such as `localhost` are rejected.                                                                                                                                        |
| Logging      | [`logging_example`](./logging_example/main.c)            | `dino/util/logging.h`                   | `DINO_LOG_*` lines on stderr, the level picked by `DINO_LOG` or `dino_log_set_level`; debug and trace compile out under `NDEBUG`.                                                                                                                                            |
| TLS          | [`tls_example`](./tls_example/main.c)                    | `mbedtls/ssl.h`, `dino/util/tls.h`      | An HTTPS request that checks the server against the system's trusted certificates; `dino_tls_set_socket` and `dino_tls_load_system_ca`.                                                                                                                                      |
| Mutexes      | [`mutex_example`](./mutex_example/main.c)                | `pthread.h`, `dino/core/thread.h`       | Eight pthreads increment a shared counter under a `pthread_mutex_t`; the main thread waits for them with `dino_cond_timedwait`                                                                                                                                               |
| Networking   | [`network_example`](./network_example/main.c)            | `dino/core/network.h`                   | TCP ping/pong: `getaddrinfo`, `bind`, `listen` and `recv`, with `dino_socket_*` where the platforms differ                                                                                                                                                                   |
| Processes    | [`process_example`](./process_example/main.c)            | `dino/core/process.h`                   | Runs a shell command with `dino_process_run` (stdout and stderr collected, with a timeout), then streams one with `dino_process_spawn` and a pipe.                                                                                                                           |
| Runtime      | [`runtime_example`](./runtime_example/main.c)            | `dino/core/fs.h`, `dino/core/network.h` | Setup is automatic; this one opts out (`DINO_NO_AUTO_RUNTIME`), does it itself and starts the network up front                                                                                                                                                               |
| Sleep        | [`sleep_example`](./sleep_example/main.c)                | `dino/core/time.h`                      | Sleeps 3 seconds with `dino_sleep_ms`, measures it with `dino_time_monotonic_ns`, and fails if it woke early.                                                                                                                                                                |
| Threading    | [`thread_example`](./thread_example/main.c)              | `pthread.h`                             | Four `pthread_create` workers counting to ten million, each sum returned through `pthread_join`                                                                                                                                                                              |

`network_example` and `io_example` also run as two processes for a
two-terminal demo: start one with `server`, then the other with `client`. The servers listen on 127.0.0.1, port 8080 (`network_example`) and 8081 (`io_example`); run on their own, the examples let the system pick a free port.

```sh
dino run -C examples/network_example -- server   # terminal 1
dino run -C examples/network_example -- client   # terminal 2
```

## Testing your own project

[`kv_app`](./kv_app/) shows the layout `dino test` is built for:

```
kv_app/
  CMakeLists.txt   kv library + kv_app program + one dino_test() per tests/test_*.c
  src/             kv.c (store), protocol.c (requests), server.c (socket I/O), main.c
  tests/           test_kv.c, test_protocol.c (units), test_server.c (loopback integration)
```

- **Keep the logic in a library and `main()` thin.** The program and the tests link the same
  `kv` library, so the tests exercise exactly the code that ships.

- **Test pure logic without sockets** (`test_protocol.c` feeds request strings to `kv_execute`), and
  the I/O with a client and server in one process over loopback (`test_server.c`). Both run
  unchanged under qemu and wine.

- **Run them** with `dino test` (host), `dino test arm64 win64`, or `dino test --all`.

- **Leaks fail tests on Linux targets.** If `kv_del` forgot to free a value, `test_kv` fails with
  `dino leak check: 1 allocation(s) still live at exit`. `dino test --memcheck` then shows where the
  memory came from:

  ```
  2 bytes in 1 blocks are definitely lost
     at malloc
     by kv_set (src/kv.c:59)
     by utest_run_kv_delete (tests/test_kv.c:42)
  ```

`dino init` creates the same structure in miniature: `src/`, `tests/test_main.c`, and the
`dino_test()` loop in `CMakeLists.txt`.

## Sharing a library across projects

[`org_library`](./org_library/) is laid out the way an organization's shared library should be,
and [`org_app`](./org_app/) uses it with a single `target_link_libraries(org_app PRIVATE org::config)`, without copying or `add_subdirectory()`:

```sh
export DINO_LIBRARY_PATH=$PWD/examples/org_library
dino run -C examples/org_app           # org::config is built and linked like dino_util
dino test --all -C examples/org_library  # the library's tests, on its own
```

```
org_library/
  CMakeLists.txt        org_config + its org::config alias + one dino_test() per tests/test_*.c
  include/org/config.h  public header, included as <org/config.h>
  src/config.c
  tests/test_config.c   run only when org_library is the project being tested
```

`org_app` doesn't configure unless `org_library` is on `DINO_LIBRARY_PATH`. `tests/examples.sh`
registers it for every example, which also shows that a library nobody links is never built. See
[docs/guide/libraries.md](../docs/guide/libraries.md) for the full guide.
