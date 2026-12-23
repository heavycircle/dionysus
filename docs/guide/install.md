# Installing dino

There are two ways to get a working setup. Pick one:

- [**A release binary**](#a-release-binary) plus CMake on your machine. Builds run natively, and the editor integration works out of the box.
- [**The Docker image**](#the-docker-image), which has everything, including the runners for foreign
  targets. Nothing to install but Docker.

Either way, finish with [`dino doctor`](#checking-the-setup-with-dino-doctor).

## A release binary

On Linux and macOS, the install script does all of this: it downloads the archive for your machine, checks it against the release's `SHA256SUMS` (not that file's signature, which needs minisign: `dino update` checks that from then on), puts `dino` in `~/.local/bin` (no sudo) and runs `dino update` to fetch Zig. If `~/.local/bin` isn't on your `PATH`, it says what to add.

```sh
curl -fsSL https://github.com/heavycircle/dionysus/releases/latest/download/install.sh | sh
```

`DINO_VERSION=1.7.0` installs that release instead of the newest (`nightly` the [nightly build](#nightly-builds)), `DINO_INSTALL_DIR` puts `dino` elsewhere, and `DINO_UPDATE_URL` reads a [mirror](#from-a-mirror) as `dino update` does. The script is [scripts/install.sh](../../scripts/install.sh); read it first if you'd rather not pipe it to `sh`. Releases from 1.7 on have it.

By hand:

`dino` is a single executable with the SDK inside it (static on Linux). Download the archive for your platform
from the [latest release](https://github.com/heavycircle/dionysus/releases/latest) and put `dino` on
your `PATH`:

```sh
sha256sum --check --ignore-missing SHA256SUMS   # SHA256SUMS is attached to the same release
tar -xJf dino-<version>-x86_64-linux.tar.xz
install -m755 dino-<version>-x86_64-linux/dino ~/.local/bin/
dino update                                     # fetches the Zig this dino builds with
```

To check that an archive was built by this repository's release workflow from the tagged commit, not only that it downloaded whole, verify its provenance attestation with the [GitHub CLI](https://cli.github.com/): `gh attestation verify dino-<version>-x86_64-linux.tar.xz -R heavycircle/dionysus`. Releases from 1.0 on have one (see [SECURITY.md](../../SECURITY.md)).

Archives are published for Linux x86_64 and aarch64 and macOS arm64 and x86_64 (`.tar.xz`), and for Windows x86_64 (`.zip`). Linux and macOS are the supported hosts; Windows hosts aren't tested yet.

### On a Mac

The archives are named `aarch64-macos` (Apple silicon) and `x86_64-macos` (Intel), and need macOS 15 or newer:

```sh
shasum -a 256 --check --ignore-missing SHA256SUMS
xattr -d com.apple.quarantine dino-<version>-aarch64-macos.tar.xz   # only after a browser download
tar -xJf dino-<version>-aarch64-macos.tar.xz
mkdir -p ~/.local/bin
install -m755 dino-<version>-aarch64-macos/dino ~/.local/bin/
dino update
```

- **`PATH`:** a stock Mac has no `~/.local/bin`, and it isn't on `PATH`: add `export PATH="$HOME/.local/bin:$PATH"` to `~/.zshrc`, or install to a directory that is.
- **Quarantine:** dino isn't notarized by Apple. A browser marks what it downloads, `tar` passes the mark on to `dino`, and macOS then refuses to start it: a dialog says it can't be verified, and the shell prints `Killed: 9`. Removing the mark from the archive before unpacking, as above, prevents that. A download with `curl` isn't marked, and there `xattr` only says "No such xattr".
- **Tools:** `brew install cmake ninja`; `dino update` fetches Zig.
- **Running other targets:** `macos-x86_64` runs on Apple silicon through Rosetta (`softwareupdate --install-rosetta --agree-to-license`), and `win64` through Homebrew's wine (`brew install --cask wine-stable`); `win32` can't run on a Mac. The Linux targets only build: qemu on macOS emulates whole machines, not single programs. Run them in [the Docker image](#the-docker-image).

`dino` drives these tools:

| Tool                                 | Version       | Why                                                                                     |
| ------------------------------------ | ------------- | --------------------------------------------------------------------------------------- |
| [Zig](https://ziglang.org/download/) | 0.17          | its bundled clang, musl and MinGW-w64 are the compiler and C libraries for every target |
| [CMake](https://cmake.org/download/) | 3.20 or newer | projects are ordinary CMake projects                                                    |
| [Ninja](https://ninja-build.org/)    | any           | optional on Linux (`make` works too, more slowly); required on Windows                  |

Most distributions package CMake and Ninja (`apt install cmake ninja-build`); they must be on `PATH`. Zig doesn't have to be: each dino builds with the Zig it was built with, and `dino update` downloads that Zig into `~/.local/share/dino/zig` (`$XDG_DATA_HOME/dino/zig`; `~/Library/Application Support/dino/zig` on macOS, `%LOCALAPPDATA%\dino\zig` on Windows) when the `zig` dino would run is another version. The download must be signed with Zig's own key (minisign) and named as the file it was signed as. A `zig` on `PATH` of the same minor version (0.17.x) is used as it is, and nothing is downloaded: the [Docker image](#the-docker-image) has one. Zig is about 60 MB to download and 360 MB unpacked.

To run binaries for other targets, `dino run` and `dino test` also need:

| Runner                                                                                                                           | For                                        | Package (Debian/Ubuntu)                                                     |
| -------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------ | --------------------------------------------------------------------------- |
| `qemu-arm`, `qemu-aarch64`, `qemu-mips`, `qemu-mips64`, `qemu-mips64el`, `qemu-mipsel`, `qemu-ppc`, `qemu-ppc64`, `qemu-ppc64le` | every Linux target but `i386` and `x86_64` | `qemu-user` (or `qemu-user-static`)                                         |
| `wine`                                                                                                                           | `win64`; `win32` also needs 32-bit wine    | `wine`, plus `wine32:i386` for win32 (after `dpkg --add-architecture i386`) |
| `valgrind`                                                                                                                       | `dino test --memcheck`                     | `valgrind`                                                                  |

None of these are needed just to _build_ for those targets.

### From source

```sh
git clone https://github.com/heavycircle/dionysus && cd dionysus
zig build -Drelease --prefix ~/.local     # installs ~/.local/bin/dino
```

Nightly builds of `main` are on the [nightly release](https://github.com/heavycircle/dionysus/releases/tag/nightly), and `dino update` can [follow them](#nightly-builds).

## Updating

`dino update` replaces dino with the newest release, fetches the Zig the new one builds with if it differs, removes the Zig the old one used, then runs `dino cache clean`, which removes the old SDK:

```sh
dino update --check            # only say whether there is a newer release
dino update                    # install it
dino update --version 1.6.0    # install that one, an older one included
```

In a terminal, a status line shows what it is connecting to, then a bar with the size and current speed of each download. A bar that stops moving is a stalled connection. Zig is about 55 MB, and ziglang.org can take a few minutes to send it.

Before anything is replaced:

- **Signature:** `SHA256SUMS` must be signed with dino's release key (minisign, as Zig's own releases are), and the archive must match it. A mirror can serve releases but can't forge them. Releases before 1.6.0 aren't signed, so `dino update` can't install them.
- **The new dino must run:** it has to report the version it was downloaded as, and fetch its Zig. It's written next to the old one and renamed over it, so an interrupted update leaves the old one in place. The old file's permissions are kept.
- **Refused:** a dino that a package manager installed (Nix, Homebrew), and one in a directory you can't write to. Update those the way they were installed. In the [Docker image](#the-docker-image), pull a newer image instead.

### Nightly builds

`dino update --version nightly` switches to the nightly build of `main`, and from then on `dino update` installs the newest nightly. `dino update --version latest` (or `stable`) switches back to releases, even when the release is older. dino tells which it follows from its own version: a nightly's is a prerelease such as `1.7.0-dev.12+gabcdef0`, and so is a dino built from a checkout of `main`. The install script takes `DINO_VERSION=nightly` too.

Nightlies are signed with the release key, with their version in the signature. Nightlies built before 1.7.0 aren't, so `dino update` can't install them.

### From a mirror

`DINO_UPDATE_URL` points at another copy of the releases, laid out as on GitHub: the newest release in `latest/download/`, every release in `download/v<version>/`, each with its archives, `SHA256SUMS` and `SHA256SUMS.minisig`. A `file://` URL reads a folder, such as a share on a network without internet access:

```sh
export DINO_UPDATE_URL=https://mirror.example.com/dino/releases
export DINO_UPDATE_URL=file:///mnt/share/dino   # /mnt/share/dino/latest/download/SHA256SUMS, ...
```

Copy the files as they are: the signature covers `SHA256SUMS`, and `SHA256SUMS` covers the archives. Zig comes from `DINO_ZIG_URL`, laid out like `https://ziglang.org/download` (`0.17.1/zig-x86_64-linux-0.17.1.tar.xz` and its `.minisig`), so a mirror without internet access holds both. `HTTPS_PROXY` and `NO_PROXY` are followed, and `SSL_CERT_FILE` replaces the system's CA certificates, for a proxy that inspects TLS. An organization that builds and signs its own releases sets `DINO_UPDATE_PUBLIC_KEY` to its minisign public key.

### Building from source

For a mirror of the repository without its releases, such as a GitLab copy, `dino update --source` builds a tag instead. It takes the newest `vX.Y.Z` tag of `DINO_UPDATE_GIT` (by default this repository on GitHub, and setting it implies `--source`), clones it and runs `zig build -Drelease`. It needs git on `PATH` and a zig (the one `dino update` fetched will do), and takes about a minute:

```sh
export DINO_UPDATE_GIT=https://gitlab.example.com/mirrors/dionysus.git
dino update
```

Nothing is signed on this path: the git server is trusted as it is for any clone.

## Shell completions

Tab completion for bash, fish and zsh covers dino's commands, each command's options, target names, and the C and C++ files in the folder:

```sh
dino completions          # installs it for your shell (from $SHELL)
dino completions fish     # prints the script for bash, fish or zsh
```

Installing writes one file where your shell looks for completions, and edits no configuration file:

| Shell | File                                                                              | Loaded                                                                                    |
| ----- | --------------------------------------------------------------------------------- | ----------------------------------------------------------------------------------------- |
| fish  | `~/.config/fish/completions/dino.fish` (under `$XDG_CONFIG_HOME` if set)          | by new fish shells                                                                        |
| bash  | `~/.local/share/bash-completion/completions/dino` (under `$XDG_DATA_HOME` if set) | by new bash shells, through the bash-completion package                                   |
| zsh   | `~/.zfunc/_dino`                                                                  | once `~/.zfunc` is on `fpath`: `fpath=(~/.zfunc $fpath)` in `~/.zshrc`, before `compinit` |

- **After upgrading dino,** run it again for new commands and options. `dino doctor` says when the installed file doesn't match the dino you have.
- **Its own file only:** it replaces a file it wrote earlier, and refuses to overwrite one it didn't.
- **To manage it yourself,** redirect the printed script: `dino completions bash > ~/.bash_completion.d/dino`, for example.
- **The release archives** carry the three scripts in `completions/` (`dino.bash`, `dino.fish` and `_dino`), and the Docker image's bash completes dino out of the box.

## The Docker image

The image has `dino`, Zig, CMake, Ninja, qemu-user, wine (32 and 64-bit) and valgrind, for amd64 and arm64 hosts. The arm64 image has no wine: it builds the Windows targets but can't run them (see [Docker](docker.md)). Mount your project at `/work` and put the `dino` command after the image name:

```sh
docker run --rm -v "$PWD:/work" ghcr.io/heavycircle/dionysus:stable dino build --all
docker run --rm -v "$PWD:/work" ghcr.io/heavycircle/dionysus:stable dino run arm64
```

Files it writes into your project belong to you, with no `-u` flag needed. [Docker](docker.md) covers
tags, file ownership, CI and derived images.

## Checking the setup with `dino doctor`

```sh
dino doctor
```

```
Required:
  [ ok ] zig        0.17.1 (/opt/zig/zig)
  [ ok ] cmake      cmake version 3.31.6 (/usr/bin/cmake)
  [ ok ] generator  ninja (/usr/bin/ninja)
  [ ok ] sdk        /home/you/.cache/dino/sdk/1.5.0-...
  [ ok ] prebuilt   off (DINO_SDK_PREBUILT=1 builds the SDK once per target, for every project)
  [ ok ] cache      /home/you/.cache/dino (31.2 MiB; `dino cache` shows what's in it)

Libraries (DINO_LIBRARY_PATH):
  none

Runners for `dino run` and `dino test` (optional):
  [ ok ] arm        /usr/bin/qemu-arm
  [ ok ] arm64      /usr/bin/qemu-aarch64
  [ ok ] i386       native
  [ -- ] macos-arm64  build only (runs on a Mac)
  [ -- ] macos-x86_64 build only (runs on a Mac)
  [ ok ] mips       /usr/bin/qemu-mips
  [ ok ] mips64     /usr/bin/qemu-mips64
  [ ok ] mips64el   /usr/bin/qemu-mips64el
  [ ok ] mipsel     /usr/bin/qemu-mipsel
  [ ok ] ppc        /usr/bin/qemu-ppc
  [ ok ] ppc64      /usr/bin/qemu-ppc64
  [ ok ] ppc64le    /usr/bin/qemu-ppc64le
  [ ok ] win32      /usr/bin/wine (needs its 32-bit support, which isn't checked)
  [ ok ] win64      /usr/bin/wine
  [ ok ] x86_64     native

For `dino test --memcheck` (optional):
  [ ok ] valgrind   /usr/bin/valgrind

Shell completions (optional):
  [ ok ] completions /home/you/.config/fish/completions/dino.fish

All required tools found.
```

- **Required** must all be `ok`, or `dino doctor` exits non-zero. A missing generator means
  neither `ninja` nor `make` is on `PATH`, and CMake older than 3.20 is reported as a problem.
  So is a Zig that isn't 0.17 (any 0.17.x passes; dino is tested with 0.17.1), and a `zig` or `cmake` that is on `PATH` but fails to run.
- **sdk** is where `dino` unpacked its built-in SDK, once per SDK content (`sdk/<version>-<hash>`), under `$DINO_HOME` (by
  default `~/.cache/dino`, `~/Library/Caches/dino` on macOS). Its files are read-only (except on Windows), and doctor checks that they still match the SDK inside `dino`. Set `DINO_SDK_PATH` to build against another SDK checkout instead. What `dino` keeps under `$DINO_HOME` and how it's laid out is internal and may change between versions; don't script against it.
- **Libraries** lists your [organization libraries](libraries.md), and any broken entry counts as a
  problem.
- **Runners** are optional. A `MISS` only means `dino run` and `dino test` can't run that target
  here; `dino build` still builds it. `native` means the host runs it directly: an x86_64 Linux
  machine runs `i386` binaries without qemu, and a Mac runs both macOS targets (`macos-x86_64` through Rosetta on Apple silicon, which doctor reports as `MISS` until it's installed). `--` means the target can't run on this kind of host at all, which isn't a fault of its setup: the macOS targets on Linux, and the Linux targets on a Mac, which has no qemu-user. For `win32`, doctor only finds `wine`; whether that wine can run 32-bit programs (a `wine32` package, or a WoW64 build) is not something it can tell.
- **valgrind** is only needed for `dino test --memcheck`, which runs on x86_64 and aarch64 Linux hosts.
- **completions** are optional: doctor says whether [shell completions](#shell-completions) are installed for the shell in `$SHELL`, and whether they match this dino.

## Environment variables

| Variable                 | Effect                                                                                                                                                                                                                 |
| ------------------------ | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `DINO_HOME`              | Where `dino` keeps its unpacked SDK, and the Zig `dino update` fetches in `zig/`. Default for the SDK: `$XDG_CACHE_HOME/dino` or `~/.cache/dino` (`~/Library/Caches/dino` on macOS, `%LOCALAPPDATA%\dino` on Windows). |
| `DINO_SDK_PATH`          | Build against this SDK directory instead of the built-in one. Used when working on the SDK itself.                                                                                                                     |
| `DINO_SDK_PREBUILT`      | `1`: build the SDK once per zig version, target and build mode and share it between projects ([Building](building.md#building-the-sdk-once)).                                                                          |
| `DINO_LIBRARY_PATH`      | [Organization libraries](libraries.md) every project can link.                                                                                                                                                         |
| `DINO_UPDATE_URL`        | Where [`dino update`](#updating) finds releases. Default: `https://github.com/heavycircle/dionysus/releases`.                                                                                                          |
| `DINO_UPDATE_GIT`        | A git repository whose tags `dino update` builds instead of downloading releases ([From source](#building-from-source)).                                                                                               |
| `DINO_UPDATE_PUBLIC_KEY` | The minisign public key releases must be signed with, in place of dino's own.                                                                                                                                          |
| `DINO_ZIG_URL`           | Where `dino update` downloads Zig ([From a mirror](#from-a-mirror)). Default: `https://ziglang.org/download`.                                                                                                          |
| `NO_COLOR`               | Set and not empty: no colors in dino's output or compiler errors, even in a terminal ([no-color.org](https://no-color.org)).                                                                                           |
| `CLICOLOR_FORCE`         | Set and not `0`: colors even when the output isn't a terminal, for CI logs that show them (GitHub Actions does). `NO_COLOR` wins.                                                                                      |
| `CFLAGS`                 | Read by CMake on a project's first configure and added to every compile, e.g. `CFLAGS="-Wall -Wextra"`.                                                                                                                |

Next: [your first project](first-project.md).
