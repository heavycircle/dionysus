# Troubleshooting

Start with `dino doctor`: it checks the tools `dino` uses and says what's missing or the wrong version. Below are the
messages you're most likely to meet, what they mean, and what to do.

## Setup

**``zig was not found: `dino update` fetches Zig 0.17.1 (see `dino doctor`)``**

Run `dino update`: it downloads the Zig this dino builds with into dino's cache ([Installing](install.md)). `dino cache clean --all` removes it too.

**``cmake was not found on PATH (run `dino doctor`)``**

Install it ([Installing](install.md)) and make sure the directory is on `PATH` in the shell that runs `dino`.

**`neither ninja nor make was found on PATH`**

CMake needs a build tool. Install `ninja-build` (faster) or `make`. On Windows, Ninja is required.

**`cmake version 3.x.y; 3.20 or newer is required`** (from `dino doctor`)

Install a newer CMake. Ubuntu 20.04's 3.16 is too old. Kitware's apt repository has current
versions, as does `uv tool install cmake`.

**`cannot locate a cache directory; set DINO_HOME`**

Neither `XDG_CACHE_HOME` nor `HOME` is set (common in minimal containers; only `HOME` counts on macOS, and only `LOCALAPPDATA` on Windows). Set `DINO_HOME` to any
writable directory.

**`DINO_SDK_PATH '...' is not a dino SDK (missing cmake/toolchain.cmake)`**

`DINO_SDK_PATH` must point at the `sdk/` directory of a Dionysus checkout, not at the checkout
itself. Unset it to use the SDK built into `dino`.

**`dino doctor`: `.../sdk/<version>-<hash> differs from this dino's SDK (...)`**

`dino` unpacks its SDK into the cache directory once per SDK content (`sdk/<version>-<hash>`) and makes the files read-only (except on Windows), so that an edit made after an editor's go-to-definition jumped into it can't change every project's build. A file there changed anyway. Remove the directory named in the message; the next command unpacks it again.

## Building

**``no CMakeLists.txt and no C or C++ files in '...' (create a project with `dino init`, or a single file with `dino init --no-project`)``**

Run `dino` in the project directory, or pass `-C <dir>`. For a program of one file, name the file: `dino run main.c` (see [Single files](single-files.md)).

**`src/main.c is inside the project in /path/to/project: build that project, or move the file out of it`**

A project's folders are part of it, even those without a `CMakeLists.txt`, so a file there isn't built on its own. Run `dino build` in the project, or keep single files in a folder outside any project.

**`build/x86_64 has files dino didn't put there; remove it, or move them elsewhere`**

dino builds each target in `build/<target>/` and marks the directories it makes, so `dino clean` deletes only those. A directory with that name that dino didn't make, and that isn't empty, is never taken over. Move its files elsewhere, or remove it.

**`build/x86_64 was configured without dino; remove it, or configure it in another directory`**

The directory holds a CMake build made by running `cmake` directly. dino doesn't reuse or delete it: remove it yourself, or keep your own CMake builds outside `build/`.

**``unknown target 'x' (see `dino targets`)``**

Use a name from `dino targets` (`x86_64`, `arm64`, `win64`, `macos-arm64` and the others it lists, in any case, or `aarch64`, `amd64`, `i686`) or a
full Zig target triple.

**A Windows build fails with `undefined reference to ...`**

The function lives in a Windows library that isn't linked. Link it for Windows only:
`if(WIN32) target_link_libraries(app PRIVATE <lib>) endif()`. The Windows documentation names the
library for each function (for example `advapi32` for the registry functions). Sockets need
nothing: `dino_core` links `ws2_32`.

**`undefined reference to 'dino_...'`**

The target doesn't link the SDK. Use `dino_executable()`, or add
`target_link_libraries(app PRIVATE dino_core)` (or `dino_util` for logging).

**A change to `CFLAGS` has no effect**

CMake reads `CFLAGS` only when a target is first configured. Run `dino clean`, then build again.

**The build behaves as if old settings were still there**

Options given with `-- -DNAME=VALUE` stay in CMake's cache until changed. Run `dino clean <target>`
to start that target from scratch.

**`warning: 'pipe' is deprecated: pipe() is POSIX-only; use dino_pipe_create() ...`**

The [portability warnings](portability-warnings.md): the call has a portable `dino_*` replacement.
Switch to it, or opt out for that call, file, target or project.

## Running

**`qemu-aarch64 is needed to run arm64 binaries; install qemu-user (or use the dino Docker image)`**

Install `qemu-user` (or `qemu-user-static`), or run in the [Docker image](docker.md).

**`wine is needed to run win64 binaries; install wine (or use the dino Docker image)`**

Install wine. For `win32`, 32-bit wine too (`dpkg --add-architecture i386` then `wine32:i386` on
Debian and Ubuntu). On a Mac, `brew install --cask wine-stable` (`win64` only).

**`win64 binaries cannot be run on this host`** (or any other target)

No runner exists for that target on this kind of machine, so `dino run` and `dino test` refuse it, and `dino test --all` skips it: the macOS targets anywhere but a Mac, the Linux targets on a Mac, `win32` on a Mac, and `win32` and `win64` on an ARM64 Linux machine, where wine runs only ARM programs. In the arm64 Docker image, add `--platform linux/amd64` to run the Windows builds (see [Docker](docker.md)).

**`exec format error`** when running a foreign binary directly

The kernel can't run another architecture's binary by itself. Use `dino run <target>`, which goes
through qemu, or register qemu with binfmt_misc (`qemu-user-binfmt` on Debian/Ubuntu) so the
kernel hands such binaries to qemu.

**wine: `... is not owned by you`, or wine hangs on first start**

wine refuses a prefix (`~/.wine`) that belongs to another user, which happens after running wine
with `sudo` or in a container as another user. Remove the prefix or fix its owner. The first wine
start in a new prefix takes a while as it builds one. The Docker image avoids both.

**`the project builds several executables; choose one with --exe (a, b)`**

`dino run --exe a`.

**``this folder has several programs (a.c, b.c); name one: `dino run a.c` ``**

In a folder of single files, `dino run` with no file only works when there's one program; name the one to run.

**``arm64 has not been built yet; run `dino build arm64` ``**

`--no-build` needs an existing build for that target.

**`build/x86_64 holds a Release build, not Debug; run without --no-build to build it`**

`build/<target>/` holds one build mode at a time, whichever was built last. Drop `--no-build`, or
the `--debug`/`--release` that asks for the other mode.

**`'test' can't be a project name: CMake or dino already has a target by that name`**

`dino init` names the project after its directory, and CMake and dino already define targets named
`all`, `clean`, `help`, `install`, `package`, `preinstall`, `test`, `test_main`, CMake's other target names (`package_source`, `edit_cache`, `rebuild_cache`, ...) and `dino_*`; `CMakeFiles`, `Testing`, `_dino` and `_dino_libs` are directories in `build/<target>/`, where the program would have to go. Use a directory with
another name.

**A program that works on Linux fails under wine, or the other way round**

Look for platform calls that only work on one side: the [portability warnings](portability-warnings.md)
point most of them out, and [SDK gotchas](../sdk/gotchas.md) lists the subtler differences (file
sizes over 2 GB, `SOCKET` handles, `printf` formats for 64-bit integers).

## Testing

**`dino leak check: N allocation(s) still live at exit`**

The test leaked memory (Linux targets only). Run `dino test --memcheck` to see where it was
allocated. See [Testing](testing.md#the-leak-check).

**`--memcheck needs valgrind; install it (or use the dino Docker image)`**

Install valgrind. `--memcheck` also needs an x86_64 or aarch64 Linux host, and takes no targets.

**`No tests were found!!!`**

The project defines no `dino_test()` targets, or `-R` matched none of them.

**A test passes alone but fails under `dino test`**

Tests run in parallel. Two tests using the same port, file or directory interfere. Give each its
own, or run with `-j 1` to confirm.

## Editors

**clangd can't find `<dino/core/...>` or reports errors the build doesn't**

`compile_commands.json` is missing or stale. Run `dino build` once, then restart clangd. Make
sure no other `compile_commands.json` (for example inside `build/`) is configured in the editor in
its place.

**clang-tidy or clangd ignores `.clang-tidy`**

A `.clang-tidy` from an older `dino init` uses a format clang-tidy 14 can't read. Copy the
`CheckOptions` list form from a freshly generated one.

## Still stuck

Run the command again with `-v`, which prints every CMake command and the full compiler output, and
[open an issue](https://github.com/heavycircle/dionysus/issues) with that output, `dino version` and
`dino doctor`.
