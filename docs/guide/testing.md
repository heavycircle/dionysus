# Testing

```sh
dino test                  # build and run the tests for this machine
dino test arm64 win64      # under qemu and wine
dino test --all            # every target
dino test -R network       # only tests whose name matches a regex
dino test --timeout 600    # give each test executable ten minutes
dino test --memcheck       # under valgrind
```

Tests are executables defined with `dino_test()` and run with CTest. Each one links the SDK and
[utest.h](https://github.com/sheredom/utest.h), a single-header test framework that the SDK
provides. On Linux targets, every test also fails if it leaks memory.

## Writing tests

The `dino init` template turns every `tests/test_*.c` into a test executable:

```cmake
dino_tests()
```

`dino_tests([globs...] [LIBRARIES targets...] [SOURCES files...])` (SDK 1.3) makes one `dino_test()` per matching file, named after it (`tests/test_kv.c` becomes `test_kv`):

- **Globs** replace the default `tests/test_*.c`, for C++ tests or another folder: `dino_tests(tests/test_*.c tests/test_*.cc)`. Matching nothing isn't an error.
- **`LIBRARIES`** links the code under test, such as a library of the project's own: `dino_tests(LIBRARIES core)`.
- **`SOURCES`** adds shared helpers, such as fixtures or fakes, to every test.

`dino_test(name sources... [LIBRARIES targets...])` defines one test: `add_executable()` plus the test framework, linking the listed targets. For anything else, the name is an ordinary CMake target.

A test file is a set of `UTEST` cases followed by `UTEST_MAIN()`:

```c
#include <string.h>
#include <utest.h>

static int add(int a, int b)
{
    return a + b;
}

UTEST(math, adds)
{
    EXPECT_EQ(5, add(2, 3));
    EXPECT_NE(0, add(-1, 2));
}

UTEST(strings, compares)
{
    const char *name = "dino";
    ASSERT_TRUE(name != NULL); // ASSERT_* stops the case, EXPECT_* carries on
    EXPECT_STREQ("dino", name);
    EXPECT_EQ(4u, strlen(name));
}

UTEST_MAIN()
```

- `EXPECT_*` records a failure and continues the case. `ASSERT_*` stops it.

- The checks are `EQ`, `NE`, `LT`, `LE`, `GT`, `GE`, `TRUE`, `FALSE`, `NEAR` (floats within a
  tolerance), `STREQ`, `STRNE`, `STRNEQ`/`STRNNE` (the first _n_ characters) and `MEMEQ`, each as
  `EXPECT_` and `ASSERT_`, and each with a `_MSG` form that adds a message.

- Every case, setup and teardown needs at least one `ASSERT_*` or `EXPECT_*`: one without leaves utest's result parameter unused, which `-Wextra -Werror` rejects.

- Fixtures share setup and teardown across cases. A failed check in setup skips the case and the teardown, so setup must clean up after itself before it fails:

  ```
  struct server { dino_socket_t s; };
  UTEST_F_SETUP(server) {
      utest_fixture->s = dino_socket_create(...);
      ASSERT_NE(DINO_INVALID_SOCKET, utest_fixture->s);
  }
  UTEST_F_TEARDOWN(server) { EXPECT_EQ(0, dino_socket_close(utest_fixture->s)); }
  UTEST_F(server, accepts) { ... utest_fixture->s ... }
  ```

- A test executable passes when every case passes. CTest shows one line per executable, and its
  output lists each case.

Keep the program's logic in a library that both the program and the tests link, as
[`examples/kv_app`](../../examples/kv_app) does, so the tests exercise exactly the code that ships.

## Running tests

- **Building:** `dino test` builds the project and its test executables, then runs CTest in each target's build directory. `dino build` and `dino run` leave the test executables out, so a project with many tests doesn't compile them every time it runs; switching between the commands never reconfigures.
- **Foreign targets** run under qemu-user or wine, exactly like `dino run`.
- **In parallel:** test executables run in parallel (`-j`, default: the number of CPUs). Tests that
  open sockets should each use their own ports.
- **Filtering:** `-R <regex>` runs only the test executables whose names match.
- **Working directory:** each test runs in `build/<target>/`, not the project root, so a test that opens a fixture file should build its path from the source directory, for example with `target_compile_definitions(test_import PRIVATE FIXTURES="${CMAKE_CURRENT_SOURCE_DIR}/tests/fixtures")`.
- **Timeouts:** a test executable that runs longer than 120 seconds is stopped and fails as `Timeout`. Its output ends with the `[ RUN ]` line of the case that was running, since test executables write to stdout unbuffered. `--timeout <seconds>` changes the limit for one run; for a test that is always slow, set it in `CMakeLists.txt`, which takes precedence over `--timeout`:

  ```cmake
  set_tests_properties(test_import PROPERTIES TIMEOUT 600)
  ```

- **ctest arguments:** anything after `--` goes to `ctest`, e.g.
  `dino test -- --repeat until-fail:20` to hunt a flaky test, or `dino test -- --schedule-random`. dino already passes `--output-on-failure`.
- **Exit code:** non-zero if any test failed on any target, with a summary per target at the end.

## The leak check

On the Linux targets, every `dino_test()` executable is linked with an allocation counter. If
anything is still allocated when the test exits, it fails:

```
dino leak check: 1 allocation(s) still live at exit
```

It counts every `malloc`, `calloc`, `realloc`, `reallocarray`, `aligned_alloc`, `memalign`, `valloc`, `posix_memalign` and `free`, the C library's own included (`strdup`, `fopen`, ...), so a missing `free` or `fclose` is caught.

- **When it checks:** at the very end of the process, after `atexit` handlers and the destructors of
  C++ globals and function-local statics. Memory a global frees in its destructor doesn't count.
- **What it ignores:** memory the C library keeps for itself, for the life of the process or until the next call of the same kind. None of it is yours to free:
  - the environment: the strings and the `environ` array that `setenv`, `putenv`, `unsetenv` and `clearenv` allocate;
  - the list of `atexit` handlers, which is also where C++ registers the destructors of globals;
  - the entries `getpwuid`, `getpwnam`, `getpwent`, `getgrgid`, `getgrnam`, `getgrent`, `gethostbyname` and `gethostbyaddr` return;
  - the time zone that `tzset`, `localtime`, `mktime`, `ctime` and `strftime` read from `TZ`;
  - locales: `setlocale`, `newlocale`, `duplocale` and `freelocale`, so a `locale_t` you forget to free isn't reported either.
- **Child processes:** a child made with `fork()` reports nothing; only the test process itself is checked.
- **A count below zero** (`... more frees than allocations`) also fails the test. It means memory was freed that the check never counted, so a leak of the same size would go unnoticed: a bug in the check, worth reporting, with `DINO_LEAK_CHECK=0` as the way around it.
- **C++:** C++ tests get the same check, including in a project that enables only `CXX`. `new` and
  `delete` go through `malloc` and `free`, so they're counted too.
- **Windows and macOS targets** have no leak check: the C library allocates inside a DLL or libSystem there. The same goes for a Linux build against a dynamic C library (`DINO_DYNAMIC`). **mips64 and mips64el** have none either: the linker can't wrap their C library's calls.
- **Turning it off:** `DINO_LEAK_CHECK=0` in the environment disables it for one run.
  `DINO_NO_LEAK_CHECK` (set before `project()`) leaves it out of the build.

To find _where_ the leak comes from, use `--memcheck`.

## `--memcheck`: valgrind

```sh
dino test --memcheck
```

It builds the tests again in `build/memcheck/`, for the host's own Linux (x86_64 or aarch64) against the dynamic glibc (valgrind
can't see the allocator inside a static binary), and runs each test under valgrind. It always builds Debug, for valgrind's stack traces, so it takes no `--release`, and it leaves `compile_commands.json` on the normal build. As well as
leaks, with the stack that allocated them, it catches reads and writes out of bounds, use after free
and use of uninitialized memory:

```
2 bytes in 1 blocks are definitely lost
   at malloc
   by kv_set (src/kv.c:59)
   by utest_run_kv_delete (tests/test_kv.c:42)
```

It needs an x86_64 or aarch64 Linux host with valgrind installed. The Docker image has it, on both architectures. `dino clean memcheck`
removes `build/memcheck/`.

## In CI

Run the tests for every target in the Docker image, which has all the runners on amd64. Add warnings as
errors through `CFLAGS`. On an arm64 runner, add `--platform linux/amd64`: the arm64 image has no wine, so `--all` there skips the `win32` and `win64` tests (the summary counts them as skipped) and still exits 0. A job that must test every target can check that the summary says `0 skipped`.

```sh
docker run --rm -e CFLAGS="-Wall -Wextra -Werror" -v "$PWD:/work" \
    ghcr.io/heavycircle/dionysus:stable dino test --all
```

See [Docker](docker.md#ci) for a GitHub Actions workflow.
