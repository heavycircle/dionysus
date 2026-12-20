<h1 align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/assets/wordmark-dark.svg">
    <img src="docs/assets/wordmark-light.svg" alt="Dionysus" width="420">
  </picture>
</h1>

<p align="center">
  <a href="docs/README.md">Documentation</a> ·
  <a href="docs/guide/install.md">Install</a> ·
  <a href="https://github.com/heavycircle/dionysus/releases/latest">Releases</a> ·
  <a href="https://github.com/heavycircle/dionysus/milestone/2">Roadmap</a>
</p>

<p align="center">
  <a href="https://github.com/heavycircle/dionysus/actions/workflows/ci.yml"><img src="https://github.com/heavycircle/dionysus/actions/workflows/ci.yml/badge.svg" alt="CI"></a>
  <a href="https://github.com/heavycircle/dionysus/releases/latest"><img src="https://img.shields.io/github/v/release/heavycircle/dionysus" alt="Latest release"></a>
  <a href="LICENSE"><img src="https://img.shields.io/github/license/heavycircle/dionysus" alt="MIT license"></a>
</p>

Write C once and get tiny executables for Linux, Windows and macOS on x86, ARM, PowerPC and MIPS, from any machine, with one command:

```sh
dino init hello && cd hello
dino build --all
```

```
build/arm/hello (7.5 KiB)
build/arm64/hello (7.5 KiB)
build/i386/hello (5.8 KiB)
build/macos-arm64/hello (49.7 KiB)
build/macos-x86_64/hello (17.3 KiB)
build/mips/hello (9.8 KiB)
build/mips64/hello (12.5 KiB)
build/mips64el/hello (12.5 KiB)
build/mipsel/hello (9.8 KiB)
build/ppc/hello (9.3 KiB)
build/ppc64/hello (11.8 KiB)
build/ppc64le/hello (11.8 KiB)
build/win32/hello.exe (68.0 KiB)
build/win64/hello.exe (57.5 KiB)
build/x86_64/hello (7.3 KiB)
```

Linux builds are static ELF executables linked against musl; Windows builds are PE executables linked against MinGW-w64, also static; macOS builds are Mach-O executables linked against the system's libSystem, as every macOS program is. (The Windows sizes are a known regression, #26.)

Dionysus is two things:

- **The `dino_*` SDK**, a small C portability layer over the places where Linux, Windows and macOS disagree: sockets, `poll`/`select`, threads, mutexes, large files and process startup. Code written against it builds unchanged for every target.
- **`dino`**, a single executable that carries the SDK and a CMake toolchain built on `zig cc`. Projects are ordinary CMake projects; `dino` cross-compiles them, and runs the results through qemu-user or wine when the target isn't the host.

| Target         | Triple                    |     | Target     | Triple                     |
| -------------- | ------------------------- | --- | ---------- | -------------------------- |
| `x86_64`       | `x86_64-linux-musl`       |     | `ppc`      | `powerpc-linux-musleabihf` |
| `i386`         | `x86-linux-musl`          |     | `ppc64`    | `powerpc64-linux-musl`     |
| `arm64`        | `aarch64-linux-musl`      |     | `ppc64le`  | `powerpc64le-linux-musl`   |
| `arm`          | `arm-linux-musleabihf`    |     | `mips`     | `mips-linux-musleabi`      |
| `win64`        | `x86_64-windows-gnu`      |     | `mipsel`   | `mipsel-linux-musleabi`    |
| `win32`        | `x86-windows-gnu`         |     | `mips64`   | `mips64-linux-muslabi64`   |
| `macos-arm64`  | `aarch64-macos.15.0-none` |     | `mips64el` | `mips64el-linux-muslabi64` |
| `macos-x86_64` | `x86_64-macos.15.0-none`  |     |            |                            |

## Status

Stable since 1.0. The `dino` commands, the CMake functions and the SDK's API follow [semantic versioning](https://semver.org): a 1.x release never breaks a project that builds with an earlier 1.x. The toolchain, the `dino` tool and the SDK work on all 15 targets, including sockets, timing, processes, pipes and an epoll/kqueue/IOCP event loop. What comes next (more targets and more of the SDK) is on the [v2.0 roadmap](https://github.com/heavycircle/dionysus/milestone/2).

## Getting dino

On Linux or macOS, the install script puts `dino` in `~/.local/bin` and fetches the Zig it builds with; it needs no sudo:

```sh
curl -fsSL https://github.com/heavycircle/dionysus/releases/latest/download/install.sh | sh
```

Or download the archive for your platform from the [latest release](https://github.com/heavycircle/dionysus/releases/latest) (Linux and macOS, x86_64 and aarch64, as `.tar.xz`; Windows x86_64 as `.zip`, though Windows hosts are not yet tested; see [installing](docs/guide/install.md) for the Mac steps), and put `dino` on your `PATH`:

```sh
tar -xJf dino-<version>-x86_64-linux.tar.xz
install -m755 dino-<version>-x86_64-linux/dino ~/.local/bin/
dino update                               # fetches the Zig this dino builds with; later, the newest release
dino doctor                               # checks zig, cmake, a generator, qemu, wine and valgrind
dino completions                          # tab completion for bash, fish or zsh (optional)
```

`dino` is a single executable with the SDK inside it (static on Linux). Building projects with it requires CMake 3.20+ on your `PATH` and Zig 0.17, which `dino update` fetches. `qemu-user` and `wine` are only needed to _run_ foreign targets.

To build `dino` from source instead:

```sh
git clone https://github.com/heavycircle/dionysus && cd dionysus
zig build -Drelease --prefix ~/.local     # installs ~/.local/bin/dino
```

Alternatively, the Docker image has everything (dino, Zig, CMake, qemu-user and wine). It's built for amd64 and arm64; the arm64 image has no wine, so it builds the Windows targets but can't run them (add `--platform linux/amd64` for those):

```sh
docker run --rm -v "$PWD:/work" ghcr.io/heavycircle/dionysus:stable dino build --all
docker run --rm -v "$PWD:/work" ghcr.io/heavycircle/dionysus:stable dino run arm64
```

Files dino writes into your project (`build/`, `compile_commands.json`) belong to you: the image runs as the owner of the mounted directory, with no `-u` flag needed, including under rootless Docker and Docker Desktop.

Tags: `:stable` (newest release), `:X.Y.Z`, and `:nightly` (latest `main`). The [nightly prerelease](https://github.com/heavycircle/dionysus/releases/tag/nightly) has `main`'s dino as downloads too.

## Using it

```sh
dino build                    # host target, Release, output in build/<target>/
dino build arm64 win64        # specific targets
dino build --debug            # unoptimized, with symbols
dino run arm64 -- --port 80   # build, then run under qemu-aarch64
dino test arm64 win64          # build and run tests/ (utest.h) under qemu/wine
dino targets                  # what this machine can build and run
dino help <command>
```

### Single files

A program of one file needs no project. In a folder without a `CMakeLists.txt`, every `.c` (or C++) file is a program of its own, with every target, the SDK, qemu and wine, the leak check and editor support:

```sh
dino init --no-project day01.c        # day01.c and compile_commands.json for clangd
dino run day01.c < input.txt          # build for this machine, then run
dino run win64 day01.c < input.txt    # the same under wine
dino build --all day01.c              # every target
```

For a Makefile or any other build system, `dino cc` and `dino c++` are `zig cc` and `zig c++` with the SDK: `make CC="dino cc -target arm64"`. [docs/guide/single-files.md](docs/guide/single-files.md) covers tests, folders of several files, `dino cc`, and `dino cache`, which shows and cleans dino's cache.

### Existing projects

An existing CMake project only needs `target_link_libraries(app PRIVATE dino_core)` (plus `dino_util` for extras such as logging), or `dino_executable(app main.c)`, which links both. `dino` makes the SDK available, so the project never vendors it. See [`examples/`](examples) for one project per SDK feature.

### Portability warnings

Code that links the SDK is warned, in `dino build` and in your editor, when it calls a platform API that has a portable `dino_*` replacement:

```
src/main.c:7:9: warning: 'pipe' is deprecated: pipe() is POSIX-only; use dino_pipe_create() from <dino/core/pipe.h> [-Wdeprecated-declarations]
```

It needs no particular clangd or clang-tidy version. [docs/guide/portability-warnings.md](docs/guide/portability-warnings.md) lists what's flagged and how to opt out for a project, a file or a single call.

### Organization libraries

Your own shared libraries can be just as available as the SDK. List their directories in `DINO_LIBRARY_PATH` once (per user, machine or Docker image) and every project links them by name, built for each target with dino's toolchain:

```sh
export DINO_LIBRARY_PATH=/opt/acme/acme_log:/opt/acme/acme_proto
```

```cmake
target_link_libraries(app PRIVATE acme::proto)
```

`dino init --library acme_log` starts one, and `dino init billing --depends acme_log` a program that links it. [docs/guide/libraries.md](docs/guide/libraries.md) covers the layout a library needs, testing one with `dino test`, wrapping third-party code, and Docker and CI.

## Documentation

[docs/](docs/README.md) has the user guide (installing, building and testing projects, Docker, editors, organization libraries, troubleshooting) and a page for every SDK module. New here? Start with [Installing](docs/guide/install.md) and [your first project](docs/guide/first-project.md).

## Contributing

Start with [CONTRIBUTING.md](CONTRIBUTING.md). It covers setting up Zig and the cross runners, the Docker and devcontainer workflows, how the toolchain works, SDK design rules, commit and PR conventions, and how versions and releases are cut. Issues labeled [`complexity:low`](https://github.com/heavycircle/dionysus/labels/complexity%3Alow) are a good place to start.
