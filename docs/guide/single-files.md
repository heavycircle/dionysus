# Single files

Small programs, such as an Advent of Code day, a quick experiment or a one-file tool, don't need a project. (For a build system of your own, see [`dino cc`](#with-another-build-system).) In a folder without a `CMakeLists.txt`, every C or C++ file is a program of its own, and `dino build`, `run` and `test` take the file:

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
dino init --no-project --test day01 # day01.c and a test for it, day01_test.c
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
- **Tests:** files named `test_*.c` or `*_test.c` (or the C++ extensions) are tests using [utest.h](testing.md). `dino test` runs all of them, `dino test day01_test.c` just that one. `dino build` and `dino run` leave them out. See [Testing a solution](#testing-a-solution).
- **A named file is built alone,** so a half-written file next to it can't stop it. With no file, `dino build` builds every program in the folder, and `dino run` runs the folder's only program; when there are several, it lists them so you can name one.
- **From another folder:** `dino run aoc/day-01/main.c` builds in `aoc/day-01/build/`. The files named must share one folder, and `-C` can't be given with a file.
- **Left out:** a file whose name CMake or dino uses itself (`test.c`, `all.c`, `dino_*.c`, ...) and two files that would make the same program (`main.c` and `main.cpp`) are skipped with a warning that says why. Rename them to build them.
- **Projects:** a folder with a `CMakeLists.txt`, or inside one (a project's `src/`), is a project, and a file argument is refused there. Run `dino build` without a file in the project instead.
- **Cleaning:** `dino clean` in the folder removes its `build/`, as in a project.

Behind this, dino writes a CMake project for the folder into its cache and builds it like any other, so the first build of a folder configures it (about a second), and later builds only compile what changed. Adding or removing a file reconfigures it once.

The SDK isn't compiled in each folder: single-file mode always links a copy built once per target and build mode and shared by every folder, as `DINO_SDK_PREBUILT=1` does for projects ([Building the SDK once](building.md#building-the-sdk-once)).

## Testing a solution

A test file is a program of its own, with the `main()` that `UTEST_MAIN()` defines, so it can't link `day01.c`, which has a `main()` too. Instead it includes the solution with its `main` renamed, and can then call every function in it, `static` ones too. `dino init --no-project --test day01` writes such a pair; for a file you already have, `dino init --no-project --test day01.c` adds only `day01_test.c`, with a placeholder test to replace:

```c
#include <utest.h>

// day01.c with its main() renamed, so that UTEST_MAIN() below is this
// program's: the tests can call day01.c's functions, static ones too.
#define main solution_main
#include "day01.c"
#undef main

UTEST(day01, adds_the_example)
{
    EXPECT_EQ(6, solve("1\n2\n3\n"));
}

UTEST_MAIN()
```

- **Give the solution functions that take the input as a string** (or numbers), and keep reading it in `main()`. A test can then pass the puzzle's example straight in. `fmemopen`, which would turn a string into a `FILE *`, doesn't exist on Windows.
- **The leak check** applies as in any test: memory the solution allocates and doesn't free fails the test on Linux targets ([Testing](testing.md#the-leak-check)).
- `dino test` builds only the tests, so a solution that doesn't compile yet fails its own test, nothing else.

## With another build system

`dino cc` and `dino c++` are `zig cc` and `zig c++` with the SDK, for a Makefile, a script, or any build system that takes a compiler command:

```sh
dino cc day01.c -o day01                        # this machine, release
dino cc -target win64 -O2 day01.c -o day01.exe  # dino's target names, or zig triples
dino cc --debug -target arm64 -c a.c            # compile only, debug flags
dino cc --test day01_test.c -o day01_test       # a utest.h test, with the leak check
dino c++ -target ppc main.cpp -o main           # C++
make CC="dino cc -target arm64"                 # a Makefile, unchanged
```

- **What it adds:** the SDK's include paths, definitions and portability warnings, and the build flags of a dino project (release by default, `--debug` for debug). When linking, the SDK's libraries, its startup code and, for Windows, the UTF-8 manifest. It's exactly what `dino build` gives a project: the first use of a target and build type configures a small reference program in dino's cache and keeps the commands CMake generated for it (a few seconds, and nothing printed on stdout).
- **Your arguments win:** they come after dino's flags, so `-O2`, `-g` or `-UNDEBUG` override the defaults. `-target` (or `--target=`), `--debug`, `--release` and `--test` are dino's; everything else goes to zig as it is.
- **Compiling or linking:** `-c`, `-S`, `-E`, or `-M`/`-MM` alone only compile. Anything else links. Dependency files (`-MD`, `-MF`) work as usual.
- **Output names:** the output is named exactly as `-o` says. dino adds no `.exe` for Windows, since make expects the file it named; write `-o day01.exe` if you want one.
- **The cache:** the flags live next to the prebuilt SDK they link, so `dino cache clean` removes old ones with it.

## Growing into a project

When a program outgrows one file, `dino init` in a new folder makes a project; move the file to its `src/` (replacing `src/main.c`). A project builds every `.c` file under `src/` into one program, and can link libraries and set options ([Projects](projects.md)).

## The cache

The generated projects, one per folder, live in dino's cache with the SDK. `dino cache` shows what's there and how much space each part takes, and `dino cache clean` removes what nothing uses any more: projects of folders that are gone, other dino versions' SDKs and other zig versions' prebuilt SDKs. See [the cache](building.md#the-cache).
