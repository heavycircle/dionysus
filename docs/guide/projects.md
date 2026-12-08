# Projects

A dino project is an ordinary CMake project. `dino` adds the SDK and a few functions to every
project it builds, through CMake's `CMAKE_PROJECT_INCLUDE` hook, so a `CMakeLists.txt` never needs
to know where the SDK is:

| Provided                                                 | What it is                                                                                                                                   |
| -------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------- |
| `dino_executable(name sources...)`                       | `add_executable()` plus linking `dino_util` (and with it `dino_core`)                                                                        |
| `dino_test(name sources... [LIBRARIES targets...])`      | a test executable with utest.h and the leak check, registered with CTest (see [Testing](testing.md))                                         |
| `dino_tests([globs...] [LIBRARIES ...] [SOURCES ...])`   | one `dino_test()` per `tests/test_*.c`, from SDK 1.3 (see [Testing](testing.md))                                                             |
| `dino_library(name ...)`, `dino_third_party(targets...)` | a library with the usual conventions, and upstream code built as is, from SDK 1.3 (see [Organization libraries](libraries.md#cmake-helpers)) |
| `dino_require_sdk(version)`, `DINO_TOP_LEVEL`            | stop on an older SDK, and whether this is the project being built, from SDK 1.3 (see [Organization libraries](libraries.md#cmake-helpers))   |
| `dino_core`                                              | the portability layer: sockets, threads, processes, pipes, the event loop, ...                                                               |
| `dino_util`                                              | extras built on it, such as logging                                                                                                          |
| `DINO_SDK_VERSION`                                       | the SDK's version, for example `1.5.0`                                                                                                       |

Everything else is plain CMake, so any CMake guide applies. This page covers what most projects
need.

`dino_core`, `dino_util` and `dino_testing` are names to link against and nothing more. Don't set properties on them (`target_compile_options(dino_core ...)`) or rely on their being built inside your project's build directory: a later dino may build them elsewhere.

## Sources

The `dino init` template builds every `.c` file under `src/`:

```cmake
file(GLOB_RECURSE SOURCES CONFIGURE_DEPENDS src/*.c)
dino_executable(hello ${SOURCES})
target_include_directories(hello PRIVATE src)
```

`CONFIGURE_DEPENDS` makes the next build notice files you add or remove. To list sources explicitly
instead:

```cmake
dino_executable(hello src/main.c src/config.c src/net/server.c)
```

## Include paths and definitions

```cmake
target_include_directories(hello PRIVATE src include)
target_compile_definitions(hello PRIVATE APP_VERSION="1.2.0" ENABLE_METRICS)
target_compile_options(hello PRIVATE -Wall -Wextra)
```

Set flags on targets rather than through `CMAKE_C_FLAGS`. The target triple, optimization and
stripping already come from dino's toolchain.

## Several executables

Call `dino_executable()` once per program. Code they share belongs in a static library that each of
them links, so it's compiled once:

```cmake
add_library(core STATIC src/core/store.c src/core/protocol.c)
target_include_directories(core PUBLIC src/core)
target_link_libraries(core PUBLIC dino_core)

dino_executable(server src/server_main.c)
target_link_libraries(server PRIVATE core)

dino_executable(client src/client_main.c)
target_link_libraries(client PRIVATE core)
```

`dino build` builds both. `dino run` asks which one to run (`dino run --exe server`).
[`examples/kv_app`](../../examples/kv_app) is a complete project laid out this way, with tests that
link the same library.

## Subdirectories

A large project can give each part its own `CMakeLists.txt`:

```cmake
# CMakeLists.txt
cmake_minimum_required(VERSION 3.20)
project(app C)
add_subdirectory(lib/storage)
dino_executable(app src/main.c)
target_link_libraries(app PRIVATE storage)
```

```cmake
# lib/storage/CMakeLists.txt
add_library(storage STATIC storage.c)
target_include_directories(storage PUBLIC include)
target_link_libraries(storage PUBLIC dino_core)
```

## Libraries

Everything links statically (on Windows, all but the system's C runtime DLL; on macOS, all but libSystem), so libraries need to be static (`STATIC`), or header-only (`INTERFACE`).

- **Your own code or vendored third-party code** in the repository: `add_library()` or
  `add_subdirectory()`, as above. Silence warnings in code you don't own with
  `dino_third_party(vendored)`.

- **Libraries shared across many projects:** register them once in `DINO_LIBRARY_PATH`, and every
  project links them by name. See [Organization libraries](libraries.md).

- **System libraries** come from the target's C library, not the host's:

  - On Linux, musl's libc already contains the math and thread functions, so `-lm` and `-pthread`
    aren't needed (and are harmless).
  - On Windows, MinGW-w64 provides the usual import libraries; `dino_core` already links `ws2_32`.

  ```cmake
  if(WIN32)
      target_link_libraries(app PRIVATE user32 advapi32)
  endif()
  ```

- **Host packages** (`find_package()` for something installed by apt) won't work for foreign targets:
  they're built for the host and usually not static. Build such libraries from source as part of the
  project, or register them as organization libraries. So that a host copy isn't picked up by mistake, `find_package`, `find_library`, `find_path` and pkg-config don't search the host's system directories (`/usr/include`, `/usr/lib`, ...) at all: they report the package missing. A library you built for the target is found through `CMAKE_PREFIX_PATH`, or the `HINTS`/`PATHS` of the call, as usual. `find_program` still finds host tools on `PATH`.
- **Windows resources:** a `.rc` file (an icon, version information) in a Windows target's sources is compiled with zig's resource compiler; no host `windres` is needed. A manifest of your own needs `DINO_NO_UTF8_MANIFEST` (see [UTF-8 on Windows](../sdk/fs.md#utf-8-on-windows)).
- **LTO:** `CMAKE_INTERPROCEDURAL_OPTIMIZATION` (or the `INTERPROCEDURAL_OPTIMIZATION` property) works on `x86_64`, `i386`, `arm`, `arm64`, `mips64`, `mips64el`, `ppc`, `ppc64` and `ppc64le`, static libraries included: they are archived with zig's own archiver. On the Windows, macOS, `mips` and `mipsel` targets zig can't link it, so the build goes on without LTO, and setting the variable gets a warning at configure.

## Platform-specific code

Prefer the `dino_*` API, which hides the difference. When a project really needs its own platform
code, split it by file rather than by `#ifdef` inside a function:

```cmake
if(WIN32)
    target_sources(app PRIVATE src/platform_win32.c)
else()
    target_sources(app PRIVATE src/platform_posix.c)
endif()
```

In C, `_WIN32` is defined for both Windows targets, `__linux__` for the Linux ones and `__APPLE__` for the macOS ones. In CMake, `CMAKE_SYSTEM_NAME` is `Windows`, `Linux` or `Darwin` (`WIN32` and `APPLE` are set to match), and `CMAKE_SYSTEM_PROCESSOR` is what CMake reports when it builds on that platform itself, so modules written for native builds match it: `uname -m` on Linux and macOS, `PROCESSOR_ARCHITECTURE` on Windows.

| Target         | `CMAKE_SYSTEM_PROCESSOR` |
| -------------- | ------------------------ |
| `x86_64`       | `x86_64`                 |
| `i386`         | `i686`                   |
| `arm`          | `armv7l`                 |
| `arm64`        | `aarch64`                |
| `ppc`          | `ppc`                    |
| `win32`        | `x86`                    |
| `win64`        | `AMD64`                  |
| `macos-arm64`  | `arm64`                  |
| `macos-x86_64` | `x86_64`                 |

Another triple gets the Linux or Windows spelling of its architecture where one differs from zig's (`ppc64le`, `ARM64`), and zig's name otherwise.

## Compiler flags and the SDK

The SDK is built with dino's own flags. A project's `CFLAGS`, C standard and other CMake settings apply to the project's code and to the SDK's headers it includes; whether they also reach the SDK's own sources is not something a project may rely on.

- **Language standard:** any C standard from C89 on works for a project's code, strict ISO C included (`CFLAGS=-std=c11`, or `CMAKE_C_STANDARD 11` with `CMAKE_C_EXTENSIONS OFF`): the SDK's headers are checked to compile under it, and the SDK's own sources are always built as C11. Two limits: tests need C99 or later (`utest.h` uses `inline`), and C89 with `-pedantic` warns about the SDK's headers, which use `//` comments.
- **Warnings:** the project's warning flags don't apply to the SDK's own sources, which build with
  `-Wall -Wextra` of their own and never fail the build, so `CFLAGS="-Wconversion -Werror"` checks
  the project's code without tripping over the SDK's. The SDK's headers are compiled with the
  project's flags, and are checked to be warning-free with `-Wpedantic`, `-Wconversion`, `-Wshadow`,
  `-Wcast-qual` and `-Wstrict-prototypes`.

## SDK options

These change how the SDK is built, so they must be set **before `project()`**, which is where dino
adds the SDK. They can also be passed as `dino build -- -D<OPTION>=ON`. One set or changed after `project()` has no effect, and the configure warns about it.

```cmake
cmake_minimum_required(VERSION 3.20)
set(DINO_NO_PLATFORM_WARNINGS ON)
project(app C)
```

| Option                      | Effect                                                                                                                                                                                                                                                                                            |
| --------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `DINO_NO_AUTO_RUNTIME`      | don't run the SDK's setup before `main()` (see [runtime](../sdk/runtime.md))                                                                                                                                                                                                                      |
| `DINO_NO_LIBC_SHIMS`        | don't provide the SDK's Windows `rename`, `remove`, `setenv`, `unsetenv`, `getentropy`, `fsync`, `sysconf`, `timegm`, `ioctl`, `getline`, `getdelim`, `memmem`, `strsep`, `flock`, `mmap`, `munmap`, `msync`, `poll` and `mkdir` (see [dino vs libc](../sdk/libc.md)), for a project with its own |
| `DINO_NO_MKDIR_SHIM`        | leave out only the Windows two-argument `mkdir`, a macro that can clash with a project's own (see [fs](../sdk/fs.md#creating-directories))                                                                                                                                                        |
| `DINO_NO_LEAK_CHECK`        | don't link the leak check into `dino_test()` executables                                                                                                                                                                                                                                          |
| `DINO_NO_UTF8_MANIFEST`     | don't make Windows executables use UTF-8 or turn on ANSI escape sequences in the console, for a project with its own manifest (see [UTF-8 on Windows](../sdk/fs.md#utf-8-on-windows))                                                                                                             |
| `DINO_NO_PLATFORM_WARNINGS` | don't warn about platform calls that have a `dino_*` replacement                                                                                                                                                                                                                                  |
| `DINO_LINK_FOR`             | `speed` or `size`: what a Release build links for (see [Building](building.md#what-release-optimizes-for)); `speed` on Linux, `size` on Windows by default                                                                                                                                        |

## Using the SDK from an existing project

A project that already has its own `CMakeLists.txt` builds with `dino build` unchanged, with one exception: no target can be named `test`. dino enables CTest for every project, and CMake then reserves that name (`The target name "test" is reserved when CTest testing is enabled`). To use the SDK, link it:

```cmake
target_link_libraries(existing_app PRIVATE dino_core)   # or dino_util for logging too
```

Don't copy the SDK into the project or `add_subdirectory()` it: `dino` already provides it, at the
version that matches the `dino` binary.

## Building with plain CMake

The CMake settings `dino` adds are listed under [Building without dino](building.md#without-dino).
