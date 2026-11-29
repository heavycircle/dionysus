# Single files

Small programs, such as an Advent of Code day, a quick experiment or a one-file tool, don't need a project. In a folder without a `CMakeLists.txt`, every C or C++ file is a program of its own, and `dino build`, `run` and `test` take the file:

```sh
dino run day01.c < input.txt          # build for this machine, then run
dino run win64 day01.c < input.txt    # the same under wine
dino run --debug day01.c -- --part 2  # flags before the file, program arguments after --
dino build --all day01.c              # every target
dino test day01_test.c                # a test file, with the leak check
```

Everything a project gets comes along: every target, the SDK, qemu and wine for foreign builds, debug and release builds, the leak check and `--memcheck`, and `compile_commands.json` for your editor.

## Starting a file

`dino init --no-project` writes a hello world to start from, and what an editor needs:

```sh
dino init --no-project              # main.c in this folder
dino init --no-project day01        # day01.c (.c is added)
dino init --no-project aoc/day-01/  # aoc/day-01/main.c, creating the folders
```

- **`compile_commands.json`** covers every C and C++ file in the folder, so clangd works at once. It's refreshed on every `dino build`, `run` and `test`.
- **`.clang-format` and `.clang-tidy`** are written only when neither the folder nor a folder above it has one: in a repository with its own `.clang-format` at the top, that one keeps applying. `init` says which file it uses.
- **Existing files** are never overwritten.
- **Git:** add `build/` and `compile_commands.json` to your `.gitignore` (and clangd's `.cache/`, if you use clangd).

Any `.c` file works the same, written by `init` or not:

```c
#include <stdio.h>

int main(void)
{
    long sum = 0, n;
    while (scanf("%ld", &n) == 1)
        sum += n;
    printf("%ld\n", sum);
    return 0;
}
```

## How a folder is built

- **One program per file,** named after it: `day01.c` builds `build/<target>/day01` (`day01.exe` for Windows), next to the file. A name with characters a program name can't hold has them made `_` (`day 1.c` builds `day_1`).
- **Sources:** `.c` files are C, and `.cc`, `.cpp` and `.cxx` files are C++. Headers in the folder are found with `#include "util.h"`; to share code between days, put it in a header.
- **Tests:** files named `test_*.c` or `*_test.c` (or the C++ extensions) are tests using [utest.h](testing.md). `dino test` runs all of them, `dino test day01_test.c` just that one. `dino build` and `dino run` leave them out.
- **A named file is built alone,** so a half-written file next to it can't stop it. With no file, `dino build` builds every program in the folder, and `dino run` runs the folder's only program; when there are several, it lists them so you can name one.
- **From another folder:** `dino run aoc/day-01/main.c` builds in `aoc/day-01/build/`. The files named must share one folder, and `-C` can't be given with a file.
- **Left out:** a file whose name CMake or dino uses itself (`test.c`, `all.c`, `dino_*.c`, ...) and two files that would make the same program (`main.c` and `main.cpp`) are skipped with a warning that says why. Rename them to build them.
- **Projects:** a folder with a `CMakeLists.txt`, or inside one (a project's `src/`), is a project, and a file argument is refused there. Run `dino build` without a file in the project instead.
- **Cleaning:** `dino clean` in the folder removes its `build/`, as in a project.

Behind this, dino writes a CMake project for the folder into its cache and builds it like any other, so the first build of a folder configures it (about a second), and later builds only compile what changed. Adding or removing a file reconfigures it once.

The SDK isn't compiled in each folder: single-file mode always links a copy built once per target and build mode and shared by every folder, as `DINO_SDK_PREBUILT=1` does for projects ([Building the SDK once](building.md#building-the-sdk-once)).

## Growing into a project

When a program outgrows one file, `dino init` in a new folder makes a project; move the file to its `src/` (replacing `src/main.c`). A project builds every `.c` file under `src/` into one program, and can link libraries and set options ([Projects](projects.md)).

## The cache

The generated projects, one per folder, live in dino's cache with the SDK. `dino cache` shows what's there and how much space each part takes, and `dino cache clean` removes what nothing uses any more: projects of folders that are gone, other dino versions' SDKs and other zig versions' prebuilt SDKs. See [the cache](building.md#the-cache).
