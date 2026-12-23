#!/usr/bin/env bash
# End-to-end checks of the dino CLI: configure caching, `dino run`, `dino init`
# and the command line itself. Intended for the Docker image:
#
#   docker run --rm -v "$PWD:/repo:ro" dionysus /repo/tests/cli.sh
#
# Pass case names to run only those.

# The case_ functions are called by name below.
# shellcheck disable=SC2317
set -uo pipefail

repo=$(cd "$(dirname "$0")/.." && pwd)
# Resolved: macOS's /var is /private/var, which is how dino prints it.
work=$(cd "$(mktemp -d)" && pwd -P)
trap 'rm -rf "$work"' EXIT
export DINO_SDK_PATH=$repo/sdk DINO_HOME=${DINO_HOME:-$work/home}
# The cases grep plain output; case_color sets these itself. Some compile
# code that warns on purpose, so CI's -Werror would fail them.
unset NO_COLOR CLICOLOR_FORCE CFLAGS CXXFLAGS

# The host's target and triple, which a command builds when it names none.
host=$(dino targets | awk '$1 == "*" { print $2; exit }')
host_triple=$(dino targets | awk '$1 == "*" { print $3; exit }')
[[ -n $host && -n $host_triple ]] || { echo "no host target"; exit 1; }

# A second target for cases that need one but not a particular one. On a Mac
# it's the other macOS target: there each Linux or Windows target costs about a
# minute on first use, since CI installs zig fresh and zig re-hashes its whole
# C library before trusting a cached one (#339).
if [[ $(uname -s) == Darwin ]]; then
    other=macos-x86_64
    [[ $host == macos-x86_64 ]] && other=macos-arm64
else
    other=arm64
    [[ $host == arm64 ]] && other=x86_64
fi

# Marks the case skipped: what it checks exists only on Linux (the leak
# checker, valgrind, qemu-user, glibc, a child subreaper).
linux_only() {
    [[ $(uname -s) == Linux ]] || exit 77
}

# A fresh project in $work/<name>, without configuring it.
project() {
    rm -rf "${work:?}/$1"
    dino init --no-configure "$work/$1" >/dev/null
    cd "$work/$1" || exit 1
}

# A build made by another zig is started over, as for a new SDK: CMake keeps
# the compiler it found and the objects, so a reconfigure alone wouldn't do.
case_zig_version_starts_over() {
    project zig_version
    dino build >/dev/null 2>&1 || return 1
    mkdir -p "$work/zig_version_bin"
    # shellcheck disable=SC2016 # $1 and $@ are for the wrapper, not this shell
    printf '#!/bin/sh\nif [ "$1" = version ]; then echo 0.17.99; exit 0; fi\nexec %s "$@"\n' \
        "$(command -v zig)" >"$work/zig_version_bin/zig"
    chmod +x "$work/zig_version_bin/zig"
    PATH=$work/zig_version_bin:$PATH dino build -v >out 2>&1 || { cat out; return 1; }
    grep -q 'mutex_posix\.c' out || { echo "SDK not rebuilt"; cat out; return 1; }
    # And with the same zig again, nothing is redone.
    PATH=$work/zig_version_bin:$PATH dino build -v >out 2>&1 || { cat out; return 1; }
    ! grep -q 'mutex_posix\.c' out
}

# Configuring against another SDK starts from a fresh CMake cache, so the old
# toolchain file is no longer used.
case_sdk_switch() {
    project sdk_switch
    dino build >/dev/null || return 1
    cp -r "$repo/sdk" "$work/sdk2"
    DINO_SDK_PATH=$work/sdk2 dino build >/dev/null || return 1
    ! grep -rq "$repo/sdk/" "build/$host"/CMakeFiles/*/CMakeSystem.cmake
}

# A failed configure leaves no stamp that skips the next one: the release
# build reconfigures after a failed debug configure wrote Debug to the cache.
case_failed_configure() {
    project failed_configure
    echo 'if(CMAKE_BUILD_TYPE STREQUAL Debug)
    message(FATAL_ERROR "no debug builds")
endif()' >>CMakeLists.txt
    dino build >/dev/null || return 1
    dino build --debug >/dev/null 2>&1 && return 1
    dino build >/dev/null || return 1
    grep -q '^CMAKE_BUILD_TYPE:STRING=Release$' "build/$host/CMakeCache.txt"
}

# A build type given with `--` stays for run and test, without reconfiguring,
# until --debug or --release.
case_build_type_kept() {
    project build_type
    dino build -- -DCMAKE_BUILD_TYPE=RelWithDebInfo >out 2>&1 || { cat out; return 1; }
    grep -q "$host (.*, RelWithDebInfo)" out || { cat out; return 1; }
    local cmd
    for cmd in 'run -v' 'test -v' 'build -v'; do
        eval "dino $cmd" >out 2>&1 || { cat out; return 1; }
        ! grep -q -- '-S .* -B ' out || { echo "dino $cmd reconfigured"; cat out; return 1; }
    done
    grep -q '^CMAKE_BUILD_TYPE:STRING=RelWithDebInfo$' "build/$host/CMakeCache.txt" || return 1
    dino build --release >/dev/null || return 1
    grep -q '^CMAKE_BUILD_TYPE:STRING=Release$' "build/$host/CMakeCache.txt"
}

# `--` arguments reconfigure only when they change, and a command without
# them keeps what they set.
case_extra_args_reconfigure_once() {
    project extra_args
    # shellcheck disable=SC2016 # for CMake to expand
    echo 'message(WARNING "FLAVOR=${FLAVOR}")' >>CMakeLists.txt
    dino build -- -DFLAVOR=sweet >out 2>&1 || { cat out; return 1; }
    grep -q 'FLAVOR=sweet' out || { cat out; return 1; }
    local cmd
    for cmd in 'build -v' 'run -v' 'build -v -- -DFLAVOR=sweet'; do
        eval "dino $cmd" >out 2>&1 || { cat out; return 1; }
        ! grep -q -- '-S .* -B ' out || { echo "dino $cmd reconfigured"; cat out; return 1; }
    done
    dino build -- -DFLAVOR=sour >out 2>&1 || { cat out; return 1; }
    grep -q 'FLAVOR=sour' out || { cat out; return 1; }
}

# A moved or copied project builds on the first try: CMake refuses a cache
# made for other directories, so dino starts over.
case_moved_project() {
    project moved
    dino build >/dev/null || return 1
    cp -r "$work/moved" "$work/moved_copy"
    mv "$work/moved" "$work/moved_away"
    cd "$work/moved_away" && dino run | grep -qx 'Hello from moved!' || return 1
    cd "$work/moved_copy" && dino run | grep -qx 'Hello from moved!'
}

# A build dir configured with plain CMake isn't taken over: its cache stays.
case_hand_configured_refused() {
    project hand_configured
    cmake -S . -B "build/$host" -DCMAKE_TOOLCHAIN_FILE="$DINO_SDK_PATH/cmake/toolchain.cmake" \
        -DCMAKE_PROJECT_INCLUDE="$DINO_SDK_PATH/cmake/Dino.cmake" -DZIG_TARGET="$host_triple" \
        -DMINE=kept >/dev/null || return 1
    dino build >out 2>&1 && { cat out; return 1; }
    grep -q "build/$host was configured without dino" out || { cat out; return 1; }
    grep -q '^MINE:UNINITIALIZED=kept$' "build/$host/CMakeCache.txt" || return 1
    [[ ! -e build/$host/.cmake/api/v1/query ]]
}

# What CMake generated, deleted by hand, comes back with the next build.
case_generated_files_deleted() {
    project generated_deleted
    dino build >/dev/null || return 1
    rm -r "build/$host/.cmake/api/v1/reply"
    dino run | grep -qx 'Hello from generated_deleted!' || return 1
    rm "build/$host/build.ninja" "build/$host/Makefile" 2>/dev/null
    dino run | grep -qx 'Hello from generated_deleted!'
}

# Editing an SDK checkout's toolchain files starts the build over: CMake reads
# them only on a first configure.
case_sdk_checkout_edit() {
    project sdk_edit
    cp -r "$repo/sdk" "$work/sdk_edit_sdk"
    export DINO_SDK_PATH=$work/sdk_edit_sdk
    dino build >/dev/null || return 1
    echo 'string(APPEND CMAKE_C_FLAGS_RELEASE_INIT " -DEDITED_FLAGS")' >>"$DINO_SDK_PATH/cmake/flags.cmake"
    dino build -v >out 2>&1 || { cat out; return 1; }
    grep -q -- '-DEDITED_FLAGS.*mutex_posix\.c' out || { echo "SDK not rebuilt with the new flags"; cat out; return 1; }
    dino build -v >out 2>&1 || { cat out; return 1; }
    ! grep -q 'mutex_posix\.c' out
}

# An SDK and a project under non-ASCII paths still get the UTF-8 manifest on
# Windows: rc reads the .rc in the Windows code page, not UTF-8.
case_non_ascii_paths_keep_the_manifest() {
    project manifest_é
    rm -rf "$work/sdk_é"
    cp -r "$repo/sdk" "$work/sdk_é"
    rm -rf "$work/sdk_é/tests/build"
    DINO_SDK_PATH=$work/sdk_é dino build win64 >out 2>&1 || { cat out; return 1; }
    grep -aq 'activeCodePage' build/win64/*.exe || { ls build/win64; return 1; }
}

# A library path CMake would split in two is refused by name.
case_library_path_semicolon() {
    project library_semicolon
    mkdir -p "$work/lib;semi/semi" && echo 'add_library(semi INTERFACE)' >"$work/lib;semi/semi/CMakeLists.txt"
    DINO_LIBRARY_PATH="$work/lib;semi/semi" dino build >out 2>&1 && { cat out; return 1; }
    grep -q "has a ';' in its path" out || { cat out; return 1; }
}

# `dino clean` removes a build dir whose first configure failed.
case_clean_failed() {
    project clean_failed
    echo 'message(FATAL_ERROR "broken")' >>CMakeLists.txt
    dino build >/dev/null 2>&1 && return 1
    [[ -d build/$host ]] || return 1
    dino clean >/dev/null || return 1
    [[ ! -e build ]]
}

# `dino clean` prints paths as the other commands do, and leaves an empty
# build/ it didn't empty alone.
case_clean_paths() {
    project clean_paths
    mkdir build
    dino clean >out 2>&1 || { cat out; return 1; }
    [[ -d build ]] || { echo "removed a build/ that wasn't dino's"; return 1; }
    dino build >/dev/null 2>&1 || return 1
    dino clean >out 2>&1 || { cat out; return 1; }
    grep -qx "    removed  build/$host" out || { cat out; return 1; }
    [[ ! -e build ]]
}

# A build/<target>/ that holds files of someone else's is refused, not taken
# over, so `dino clean` never deletes it (#349).
case_clean_leaves_a_foreign_target_dir() {
    project clean_foreign
    mkdir -p "build/$host" && echo mine >"build/$host/mine.txt"
    dino build >out 2>&1 && { cat out; return 1; }
    grep -q "has files dino didn't put there" out || { cat out; return 1; }
    dino clean >/dev/null 2>&1 || return 1
    [[ -f build/$host/mine.txt ]]
}

# `-v` prints commands that can be pasted, quoting a path with a space.
case_verbose_quotes() {
    mkdir -p "$work/my dir" && rm -rf "$work/my dir/quoted"
    dino init --no-configure "$work/my dir/quoted" >/dev/null || return 1
    cd "$work/my dir/quoted" || return 1
    dino build -v >out 2>&1 || { cat out; return 1; }
    grep -qF "\$ cmake -S '$work/my dir/quoted' -B build/$host" out || { grep -- '-S ' out; return 1; }
}

# `dino run` finds an executable built outside the build directory.
case_run_output_outside_build() {
    project run_outside
    # shellcheck disable=SC2016 # for CMake to expand
    sed -i '/^dino_executable/i set(CMAKE_RUNTIME_OUTPUT_DIRECTORY ${CMAKE_SOURCE_DIR}/bin)' CMakeLists.txt
    dino run | grep -qx 'Hello from run_outside!'
}

# `dino run`'s stdout is the program's alone; the build goes to stderr.
case_run_stdout_is_the_programs() {
    project run_stdout
    [[ $(dino run 2>/dev/null) == 'Hello from run_stdout!' ]] || { dino run; return 1; }
    [[ $(dino run -v 2>/dev/null) == 'Hello from run_stdout!' ]]
}

# A program left out of the build (EXCLUDE_FROM_ALL) isn't listed or picked,
# and asking for it by name says why it isn't there.
case_excluded_executable() {
    project excluded
    mkdir -p extra && echo 'int main(void) { return 0; }' >extra/extra.c
    echo 'add_executable(extra EXCLUDE_FROM_ALL extra/extra.c)' >>CMakeLists.txt
    dino build >out 2>&1 || { cat out; return 1; }
    ! grep -q 'extra' out || { cat out; return 1; }
    dino run 2>/dev/null | grep -qx 'Hello from excluded!' || return 1
    dino run --exe extra >out 2>&1 && { cat out; return 1; }
    grep -q "'extra' is left out of the build (EXCLUDE_FROM_ALL)" out || { cat out; return 1; }
}

# `dino run --no-build` after `dino init`, which configures but doesn't build.
case_no_build_before_first_build() {
    rm -rf "$work/unbuilt"
    dino init "$work/unbuilt" >/dev/null 2>&1 || return 1
    cd "$work/unbuilt" || return 1
    dino run --no-build >out 2>&1 && { cat out; return 1; }
    grep -q "$host has not been built yet; run .dino build $host." out || { cat out; return 1; }
}

# A target this host can't run is refused before anything is built.
case_run_checks_runner_first() {
    project runner_first
    local t foreign=aarch64-macos
    [[ $(uname -s) == Darwin ]] && foreign=aarch64-linux-gnu
    for t in "$foreign" x86_64-linux-muslx32; do
        dino run "$t" >out 2>&1 && { cat out; return 1; }
        grep -q "$t binaries cannot be run on this host" out || { cat out; return 1; }
        ! grep -q '^==>' out || { echo "built before checking"; cat out; return 1; }
    done
}

# Targets go by other common spellings too, in any case.
case_target_aliases() {
    project aliases
    dino build AArch64 >out 2>&1 || { cat out; return 1; }
    grep -q '^==> arm64 ' out || { cat out; return 1; }
    [[ -d build/arm64 ]]
}

# A library's executables aren't the project's, even when the library puts
# its binaries outside _dino_libs.
case_library_tool_not_listed() {
    library libs/tooled tooled ''
    # shellcheck disable=SC2016 # for CMake to expand
    printf '%s\n' 'set(CMAKE_RUNTIME_OUTPUT_DIRECTORY ${CMAKE_BINARY_DIR}/bin)' \
        'add_executable(tool src/lib.c)' >>"$work/libs/tooled/CMakeLists.txt"
    export DINO_LIBRARY_PATH=$work/libs/tooled
    project tool_user
    dino build >out 2>&1 || { cat out; return 1; }
    ! grep -q 'bin/tool' out || { cat out; return 1; }
    dino run 2>/dev/null | grep -qx 'Hello from tool_user!'
}

# `dino run --no-build --debug` doesn't run a release build in its place.
case_no_build_checks_mode() {
    project no_build_mode
    dino build >/dev/null || return 1
    dino run --no-build --debug && return 1
    dino run --no-build --release >/dev/null || return 1
    dino run --no-build >/dev/null
}

# Command-line mistakes exit 2, other failures 1.
case_usage_errors() {
    mkdir -p "$work/empty" && cd "$work/empty" || return 1
    local cmd code
    for cmd in 'frob' 'help frob' 'build --bogus' 'build -C ""' 'build -C=' 'build nosuchtarget' \
        'build --all x86_64' 'build -j 0' 'run x86_64 arm' 'test --memcheck arm' 'clean -C ""' \
        'init a b' 'init ""' 'targets x' 'doctor x' 'run --exe' 'test --timeout 0' 'test --timeout soon' \
        'build -j 1_0' 'build -j +3' 'build -j 99999' 'build -C --debug' 'run --exe --' 'test --memcheck --release'; do
        eval "dino $cmd" >/dev/null 2>&1
        code=$?
        [[ $code == 2 ]] || { echo "dino $cmd: exit $code"; return 1; }
    done
    dino build >/dev/null 2>&1
    code=$?
    [[ $code == 1 ]] || { echo "dino build without a project: exit $code"; return 1; }
}

# One target that fails doesn't stop the others: they're built, the summary
# names the failure, and dino exits 1.
case_one_target_fails() {
    project one_fails
    echo 'if(CMAKE_SYSTEM_PROCESSOR STREQUAL i686)
    message(FATAL_ERROR "no i386 here")
endif()' >>CMakeLists.txt
    dino build x86_64 i386 arm64 >out 2>&1
    local code=$?
    [[ $code == 1 ]] || { echo "exit $code"; cat out; return 1; }
    grep -q '^    FAILED   i386$' out || { cat out; return 1; }
    grep -Eq '^    ok       x86_64 +[0-9.]+ KiB$' out || { cat out; return 1; }
    grep -Eq '^    ok       arm64  +[0-9.]+ KiB$' out || { cat out; return 1; }
    [[ -x build/x86_64/one_fails && -x build/arm64/one_fails ]]
}

# Arguments after `--` reach the program unchanged, dino's own options and
# empty ones included, and its exit code is dino's. A crash is said, as the
# shell would, but not a SIGPIPE.
case_run_arguments_and_exit_code() {
    project run_args
    cat >src/main.c <<'C'
#include <signal.h>
#include <stdio.h>
#include <string.h>
int main(int argc, char **argv)
{
    if (argc == 2 && strcmp(argv[1], "segv") == 0)
        raise(SIGSEGV);
    if (argc == 2 && strcmp(argv[1], "pipe") == 0)
        raise(SIGPIPE);
    for (int i = 1; i < argc; i++)
        printf("[%s]\n", argv[i]);
    return 3;
}
C
    dino run -- -C elsewhere --debug 'two words' '' -- >out 2>err
    local code=$?
    [[ $code == 3 ]] || { echo "exit $code"; cat out; return 1; }
    [[ $(cat out) == $'[-C]\n[elsewhere]\n[--debug]\n[two words]\n[]\n[--]' ]] || { cat out; return 1; }
    ! grep -q 'killed' err || { cat err; return 1; }
    dino run --no-build -- segv 2>err
    code=$?
    [[ $code == 139 ]] || { echo "exit $code"; cat err; return 1; }
    grep -qF "error: build/$host/run_args was killed by signal 11 (SIGSEGV)" err || { cat err; return 1; }
    dino run --no-build -- pipe 2>err
    code=$?
    [[ $code == 141 && ! -s err ]] || { echo "exit $code"; cat err; return 1; }
}

# With two programs dino run asks which; --exe picks one.
case_run_several_executables() {
    project run_several
    mkdir -p other && echo 'int main(void) { return 4; }' >other/other.c
    echo 'dino_executable(other other/other.c)' >>CMakeLists.txt
    dino run >out 2>&1 && { cat out; return 1; }
    grep -q 'the project builds several executables; choose one with --exe (.*other.*)' out ||
        grep -q 'the project builds several executables; choose one with --exe (.*run_several.*)' out ||
        { cat out; return 1; }
    dino run --exe other >/dev/null 2>&1
    local code=$?
    [[ $code == 4 ]] || { echo "--exe other: exit $code"; return 1; }
    dino run --exe run_several 2>/dev/null | grep -qx 'Hello from run_several!'
}

# A failing test fails dino test; -R and ctest's own arguments choose tests.
case_test_selection_and_failure() {
    project test_select
    printf '#include <utest.h>\nUTEST(app, fails) { EXPECT_EQ(1, 2); }\nUTEST_MAIN()\n' >tests/test_broken.c
    dino test >out 2>&1
    local code=$?
    [[ $code == 1 ]] || { echo "exit $code"; cat out; return 1; }
    grep -q 'Test #.*test_broken .*Failed' out || { cat out; return 1; }
    dino test -R test_main >out 2>&1 || { cat out; return 1; }
    ! grep -q 'Start .*test_broken' out || { cat out; return 1; }
    dino test -- -E test_broken >out 2>&1 || { cat out; return 1; }
    grep -q 'Test #.*test_main .*Passed' out || { cat out; return 1; }
}

# A project without tests has nothing to pass: dino test fails.
case_test_without_tests() {
    project no_test_files
    rm -r tests
    dino test >out 2>&1 && { cat out; return 1; }
    grep -qi 'no tests' out || { cat out; return 1; }
}

# dino clean removes only what dino built, and only the targets named.
case_clean_scope() {
    project clean_scope
    dino build "$host" "$other" >/dev/null 2>&1 || return 1
    mkdir -p build/mine && touch build/mine/keep
    mkdir -p "$work/outside" && ln -s "$work/outside" build/link
    dino clean "$other" >out 2>&1 || { cat out; return 1; }
    [[ ! -e build/$other && -d build/$host ]] || { ls build; return 1; }
    dino clean >out 2>&1 || { cat out; return 1; }
    [[ ! -e build/$host && ! -e build/dino_sdk_index.c && -e build/mine/keep && -L build/link && -d $work/outside ]] || { ls -la build; return 1; }
}

# -C works the same for every command, given a relative path from elsewhere.
case_dash_c_from_elsewhere() {
    project dash_c
    cd "$work" || return 1
    dino build -C dash_c >out 2>&1 || { cat out; return 1; }
    dino run -C dash_c --no-build 2>/dev/null | grep -qx 'Hello from dash_c!' || return 1
    dino test -C dash_c >out 2>&1 || { cat out; return 1; }
    dino clean -C dash_c >out 2>&1 || { cat out; return 1; }
    [[ ! -e dash_c/build/$host && ! -e build ]]
}

# A required tool that's missing makes doctor fail, and says which.
case_doctor_missing_cmake() {
    mkdir -p "$work/nocmake/bin" && cd "$work/nocmake" || return 1
    ln -sf "$(command -v zig)" bin/zig
    local dino
    dino=$(command -v dino)
    PATH=$work/nocmake/bin "$dino" doctor >out 2>&1 && { cat out; return 1; }
    grep -q '\[MISS\] cmake ' out || { cat out; return 1; }
}

# Every command has help, help and version included.
case_help() {
    local c
    for c in init build run test targets doctor clean update help version; do
        dino help "$c" | grep -q "^Usage: dino $c" || { echo "help $c"; return 1; }
    done
}

# doctor checks what it calls ok: a zig of another version, or one that fails
# or can't be started, is a problem, and the rest of the report still comes.
case_doctor_checks_zig() {
    mkdir -p "$work/doctor/bin" && cd "$work/doctor" || return 1
    dino doctor >out 2>&1 || { cat out; return 1; }
    grep -q '\[ ok \] zig ' out || { cat out; return 1; }
    grep -q ' valgrind ' out || { cat out; return 1; }

    local script
    for script in '#!/bin/sh\necho 0.13.0\n' '#!/bin/sh\nexit 3\n' '#!/no/such/interpreter\n'; do
        # shellcheck disable=SC2059
        printf "$script" >bin/zig
        chmod +x bin/zig
        PATH=$work/doctor/bin:$PATH dino doctor >out 2>&1 && { cat out; return 1; }
        grep -q '\[MISS\] zig ' out || { cat out; return 1; }
        grep -q '\] cmake ' out || { cat out; return 1; }
        grep -q '^1 problem(s) found' out || { cat out; return 1; }
    done
    printf '#!/bin/sh\necho 0.13.0\n' >bin/zig
    PATH=$work/doctor/bin:$PATH dino doctor >out 2>&1
    grep -q 'zig .*0\.13\.0.*dino needs Zig' out || { cat out; return 1; }

    # The Zig `dino update` fetched comes before PATH's, and CMake's builds
    # find it with no zig on PATH at all.
    local own dino ok=0
    own=$DINO_HOME/zig/$(zig version)
    dino=$(command -v dino)
    mkdir -p "$own" "$work/nozig" && ln -sf "$(command -v zig)" "$own/zig"
    PATH=$work/doctor/bin:$PATH dino doctor >out 2>&1
    grep -qF "] zig          $(zig version) ($own/zig)" out || ok=1
    ln -sf "$(command -v cmake)" "$work/nozig/cmake"
    ln -sf "$(command -v ninja || command -v make)" "$work/nozig/"
    project own_zig
    PATH=$work/nozig "$dino" build >>out 2>&1 || ok=1
    rm -rf "$own"
    [[ $ok == 0 ]] || { cat out; return 1; }
}

# dino build and dino run leave the test executables out, and editors still
# see their sources; dino test builds them, and switching back and forth
# never reconfigures. A test asked for by name with --exe is built too.
case_tests_left_out_of_build() {
    project no_tests
    dino build >out 2>&1 || { cat out; return 1; }
    [[ ! -e build/$host/test_main ]] || { echo "dino build built the test"; return 1; }
    ! grep -q test_main out || { cat out; return 1; }
    grep -q 'tests/test_main.c' compile_commands.json || { echo "test source missing from compile_commands.json"; return 1; }
    dino test >out 2>&1 || { cat out; return 1; }
    [[ -x build/$host/test_main ]] || return 1
    dino build -v >out 2>&1 || { cat out; return 1; }
    ! grep -q -- '-S .* -B ' out || { echo "switching back reconfigured"; cat out; return 1; }
    dino clean >/dev/null
    dino run --exe test_main >out 2>&1 || { cat out; return 1; }
}

# A target named twice, even by its triple, is built once.
case_duplicate_targets() {
    project duplicates
    [[ $(dino build x86_64 x86_64-linux-musl x86_64 | grep -c '^==> x86_64 ') == 1 ]]
}

# `dino clean memcheck` removes the build/memcheck of `dino test --memcheck`.
case_clean_memcheck() {
    linux_only
    project clean_memcheck
    dino test --memcheck >/dev/null || return 1
    dino clean memcheck >/dev/null || return 1
    [[ ! -e build/memcheck ]]
}

# Building several targets, as --all does starting with arm, leaves the editor
# on the host's view.
case_several_targets_export_the_host() {
    project several_compdb
    dino build arm "$host" >out 2>&1 || { cat out; return 1; }
    # clang spells Apple silicon arm64.
    grep -Eq "target=(${host_triple%%-*}|$(uname -m))-" compile_commands.json || { grep -o 'target=[^"]*' compile_commands.json | head -1; return 1; }
}

# Every entry in compile_commands.json can find utest.h, a program's too: a
# test written since the last build isn't listed, and clangd gives it the
# flags of a neighbor, which may be a program's.
case_compdb_finds_utest_everywhere() {
    project compdb_utest
    rm tests/test_main.c
    dino build >/dev/null 2>&1 || return 1
    # dino writes one argument per line, the file before the arguments.
    awk '/"file": ".*src\/main\.c"/ { inside = 1 } inside && /testing"/ { found = 1 } inside && /^  }/ { inside = 0 }
        END { exit !found }' compile_commands.json || { echo "no <sdk>/testing for src/main.c"; return 1; }
    # build/dino_sdk_index.c includes every SDK header and the POSIX ones the
    # SDK covers, for clangd's index.
    grep -q '^#include <dino/core/network.h>$' build/dino_sdk_index.c || return 1
    grep -q '^#include <poll.h>$' build/dino_sdk_index.c || return 1
    [[ $(grep -c '"file": ".*/build/dino_sdk_index\.c"' compile_commands.json) == 1 ]] || { echo "index not listed once"; return 1; }
}

# `dino test --memcheck` leaves the editor's compile_commands.json on the
# normal build, not the glibc one valgrind needs.
case_memcheck_keeps_compdb() {
    linux_only
    project memcheck_compdb
    dino build >/dev/null 2>&1 || return 1
    grep -q 'x86_64-linux-musl' compile_commands.json || return 1
    dino test --memcheck >out 2>&1 || { cat out; return 1; }
    grep -q 'x86_64-linux-musl' compile_commands.json || { echo "repointed at the memcheck build"; return 1; }
}

# C++ entries in compile_commands.json name libc++'s headers.
case_compdb_cxx() {
    project compdb_cxx
    sed -i 's/^project(compdb_cxx C)$/project(compdb_cxx C CXX)/' CMakeLists.txt
    echo 'dino_executable(cxx_app src/app.cpp)' >>CMakeLists.txt
    printf '#include <vector>\nint main() { return std::vector<int>{0}[0]; }\n' >src/app.cpp
    dino build >/dev/null || return 1
    grep -q 'libcxx/include' compile_commands.json || return 1
    [[ $(grep -c 'libcxx/include' compile_commands.json) == 1 ]]
}

# C++ sources get the same per-configuration flags as C.
case_cxx_config_flags() {
    project cxx_flags
    sed -i 's/^project(cxx_flags C)$/project(cxx_flags C CXX)/' CMakeLists.txt
    echo 'dino_executable(cxx_app src/app.cpp)' >>CMakeLists.txt
    echo 'int main() { return 0; }' >src/app.cpp
    dino build -v >out 2>&1 || { cat out; return 1; }
    grep -q -- '-Oz -DNDEBUG -ffunction-sections .*app\.cpp' out || return 1
    dino build -v --debug >out 2>&1 || { cat out; return 1; }
    grep -q -- '-O0 -g .*app\.cpp' out
}

# CMAKE_SYSTEM_PROCESSOR names the target's architecture as uname -m would.
case_system_processor() {
    linux_only # what toolchain.cmake sets is the same on any host; 13 targets are slow on a Mac
    project processor
    # shellcheck disable=SC2016 # for CMake to expand
    echo 'message(STATUS "processor: ${CMAKE_SYSTEM_PROCESSOR}")' >>CMakeLists.txt
    local t want
    for t in x86_64:x86_64 i386:i686 arm:armv7l arm64:aarch64 mips:mips mips64:mips64 mips64el:mips64 mipsel:mips ppc:ppc ppc64:ppc64 ppc64le:ppc64le win32:x86 win64:AMD64 macos-arm64:arm64 macos-x86_64:x86_64; do
        want=${t#*:}
        t=${t%%:*}
        dino build -v "$t" >out 2>&1 || { cat out; return 1; }
        grep -qx -- "-- processor: $want" out || { echo "$t: $(grep 'processor:' out)"; return 1; }
    done
}

# The compile database probe writes nothing where dino runs: for the macOS
# targets zig creates its output even with -### (#349).
case_compdb_probe_writes_nothing() {
    project probe_nothing
    local target=macos-arm64
    [[ $host == macos-arm64 ]] && target=macos-x86_64
    mkdir -p "$work/probe_elsewhere" && cd "$work/probe_elsewhere" || return 1
    dino build -C "$work/probe_nothing" "$target" >out 2>&1 || { cat out; return 1; }
    [[ ! -e probe.o && ! -e $work/probe_nothing/probe.o ]] || { ls; return 1; }
}

# The compile database comes from one target only (the host's, when it's
# built), even when that one fails to configure.
case_compdb_one_target() {
    project compdb_one
    printf 'if(ZIG_TARGET STREQUAL %s)\n    message(FATAL_ERROR "not the host")\nendif()\n' "$host_triple" >>CMakeLists.txt
    dino build "$other" "$host" >/dev/null 2>&1 && return 1
    [[ ! -e compile_commands.json ]]
}

# dinos started together unpack the embedded SDK into an empty cache without
# getting in each other's way.
case_parallel_sdk_unpack() {
    local i pids=() failed=0
    for i in 1 2 3 4 5 6; do
        project "unpack$i"
    done
    for i in 1 2 3 4 5 6; do
        (cd "$work/unpack$i" && DINO_SDK_PATH='' DINO_HOME=$work/unpack_home dino build >log 2>&1) &
        pids+=($!)
    done
    for i in "${pids[@]}"; do wait "$i" || failed=1; done
    ((failed == 0)) || { cat "$work"/unpack*/log; return 1; }
    [[ $(ls "$work/unpack_home/sdk") != *.tmp-* ]]
}

# An unpacked SDK without its marker (from an older dino, or a cleanup cut
# short) is replaced, and the temporaries of a killed unpack are removed once
# they are old enough not to be a running dino's.
case_sdk_leftover_replaced() {
    project leftover
    export DINO_SDK_PATH='' DINO_HOME=$work/leftover_home
    dino doctor >/dev/null 2>&1
    local sdk
    sdk=$(echo "$DINO_HOME"/sdk/*)
    [[ -f $sdk/.dino-sdk ]] || return 1
    rm "$sdk/.dino-sdk"
    mkdir -p "$sdk.tmp-dead/include" "$sdk.tmp-alive"
    touch -d '-1 hour' "$sdk.tmp-dead"
    dino build >out 2>&1 || { cat out; return 1; }
    [[ -f $sdk/.dino-sdk ]] || return 1
    [[ ! -e $sdk.tmp-dead && -d $sdk.tmp-alive ]] || { ls "$DINO_HOME/sdk"; return 1; }
    [[ $(ls "$DINO_HOME/sdk") != *.stale-* ]]
}

# The unpacked SDK is read-only, and doctor finds a file that changed anyway.
case_sdk_read_only_and_verified() {
    mkdir -p "$work/verify" && cd "$work/verify" || return 1
    export DINO_SDK_PATH='' DINO_HOME=$work/verify_home
    dino doctor >out 2>&1 || { cat out; return 1; }
    local header
    header=$(echo "$DINO_HOME"/sdk/*/include/dino/core/fs.h)
    [[ -f $header && ! -w $header ]] || { ls -l "$header"; return 1; }
    chmod u+w "$header" && echo '// edited' >>"$header"
    dino doctor >out 2>&1 && { cat out; return 1; }
    grep -q 'differs from this dino.s SDK (include/dino/core/fs.h)' out || { cat out; return 1; }
}

# The probe doesn't need a project source to exist: the first one may be
# generated by the build that comes after the database is written.
case_compdb_generated_source() {
    project compdb_generated
    cat >CMakeLists.txt <<'CMAKE'
cmake_minimum_required(VERSION 3.20)
project(compdb_generated C)
add_custom_command(OUTPUT gen.c
    COMMAND ${CMAKE_COMMAND} -E copy ${CMAKE_CURRENT_SOURCE_DIR}/src/main.c gen.c
    DEPENDS src/main.c)
add_executable(gen ${CMAKE_CURRENT_BINARY_DIR}/gen.c)
dino_executable(compdb_generated src/main.c)
CMAKE
    dino build >out 2>&1 || { cat out; return 1; }
    ! grep -q 'not rewritten' out || { cat out; return 1; }
    grep -q '"clang"' compile_commands.json
}

# With DINO_SDK_PREBUILT=1 the SDK is built once per zig version, target and
# build type, outside any project, and imported. These cases share one
# DINO_HOME, so only the first to need a set builds it.
prebuilt() {
    DINO_SDK_PATH='' DINO_HOME=$work/prebuilt_home DINO_SDK_PREBUILT=1 dino "$@"
}

# Whether the build log in $1 compiled the SDK in the project.
sdk_compiled() {
    grep -q 'mutex_posix\.c' "$1"
}

# A second project compiles no SDK source and its program runs; without the
# variable the SDK is compiled in the project as before.
case_prebuilt_shared() {
    project prebuilt_a
    prebuilt build >out 2>&1 || { cat out; return 1; }
    project prebuilt_b
    prebuilt build -v >out 2>&1 || { cat out; return 1; }
    sdk_compiled out && { echo "the SDK was compiled again"; return 1; }
    "build/$host/prebuilt_b" | grep -q 'Hello' || return 1
    rm -rf build
    DINO_SDK_PATH='' DINO_HOME=$work/prebuilt_home dino build -v >out 2>&1 || { cat out; return 1; }
    sdk_compiled out
}

# dino_crypto (mbedTLS and Ascon) is compiled only into a program that links
# it, from a checkout and from the embedded SDK with a prebuilt one alike.
crypto_program() {
    cat >src/main.c <<'C'
#include <stdio.h>

#include <psa/crypto.h>
#include <dino/util/ascon.h>

int main(void)
{
    uint8_t ascon[DINO_ASCON_HASH_SIZE], sha[32];
    size_t  len;
    dino_ascon_hash(ascon, (const uint8_t *)"", 0);
    if (psa_crypto_init() != PSA_SUCCESS
        || psa_hash_compute(PSA_ALG_SHA_256, (const uint8_t *)"abc", 3, sha, sizeof(sha), &len) != PSA_SUCCESS)
        return 1;
    mbedtls_psa_crypto_free();
    printf("%02x %02x\n", ascon[0], sha[0]);
    return 0;
}
C
    echo "target_link_libraries($1 PRIVATE dino_crypto)" >>CMakeLists.txt
}

case_crypto_only_when_linked() {
    project crypto_unlinked
    dino build -v >out 2>&1 || { cat out; return 1; }
    ! grep -q 'vendor/mbedtls' out || { echo "mbedTLS compiled without being linked"; return 1; }
    project crypto_linked
    crypto_program crypto_linked
    dino build -v >out 2>&1 || { cat out; return 1; }
    grep -q 'vendor/mbedtls' out || { cat out; return 1; }
    [[ $(dino run --no-build) == "0b ba" ]] || { dino run --no-build; return 1; }
    rm -rf build
    prebuilt build -v >out 2>&1 || { cat out; return 1; }
    sdk_compiled out && { echo "the prebuilt SDK wasn't used"; return 1; }
    [[ $("build/$host/crypto_linked") == "0b ba" ]]
}

# Debug and release are separate sets, built from their own flags: NDEBUG
# sets the default log level (logging.c). Switching back reuses the first.
case_prebuilt_modes() {
    project prebuilt_modes
    cat >src/main.c <<'C'
#include <stdio.h>
#include <dino/util/logging.h>

int main(void)
{
    printf("level %d\n", (int)dino_log_get_level());
    return 0;
}
C
    prebuilt build >/dev/null 2>&1 || return 1
    local release debug
    release=$("build/$host/prebuilt_modes")
    prebuilt build --debug >/dev/null 2>&1 || return 1
    debug=$("build/$host/prebuilt_modes")
    [[ $release != "$debug" ]] || { echo "both builds print '$release'"; return 1; }
    prebuilt build -v >out 2>&1 || { cat out; return 1; }
    ! sdk_compiled out && [[ $("build/$host/prebuilt_modes") == "$release" ]] &&
        [[ -d $(echo "$work"/prebuilt_home/sdk/*/lib/zig-*/"$host_triple"-debug) ]]
}

# Flags that can't change the SDK's code, such as CI's, still use the set.
case_prebuilt_neutral_flags() {
    project prebuilt_neutral
    CFLAGS='-Wall -Wextra -Werror -std=c11 -fcolor-diagnostics' prebuilt build -v >out 2>&1 || { cat out; return 1; }
    ! sdk_compiled out
}

# A prebuilt set's build that was interrupted leaves its temporary directory;
# the next set built sweeps it once it's old, and leaves a fresh one alone.
case_prebuilt_sweeps_leftovers() {
    project prebuilt_sweep
    prebuilt build >out 2>&1 || { cat out; return 1; }
    local set
    set=$(find "$work/prebuilt_home" -type f -name dino-prebuilt.cmake -path "*$host_triple*" | head -1)
    local dir=${set%/*/*}
    mkdir -p "$dir/old.tmp-1" "$dir/new.tmp-2"
    touch -d '2 hours ago' "$dir/old.tmp-1"
    prebuilt build arm >out 2>&1 || { cat out; return 1; }
    [[ ! -e $dir/old.tmp-1 ]] || { echo "old leftover kept"; ls "$dir"; return 1; }
    [[ -e $dir/new.tmp-2 ]] || { echo "fresh one removed"; return 1; }
}

# Anything that could change the SDK's code keeps the source build, and with
# the flag: the set was built without it.
case_prebuilt_flag_fallback() {
    project prebuilt_fallback
    CFLAGS=-DDINO_TEST_X prebuilt build -v >out 2>&1 || { cat out; return 1; }
    grep 'mutex_posix\.c' out | grep -q -- -DDINO_TEST_X || { echo "CFLAGS"; cat out; return 1; }
    rm -rf build
    prebuilt build -v -- -DCMAKE_C_FLAGS=-fshort-enums >out 2>&1 || { cat out; return 1; }
    grep 'mutex_posix\.c' out | grep -q -- -fshort-enums || { echo "CMAKE_C_FLAGS"; cat out; return 1; }
    rm -rf build
    prebuilt build -v -- "-DCMAKE_C_FLAGS_RELEASE=-O2 -DNDEBUG" >out 2>&1 || { cat out; return 1; }
    grep 'mutex_posix\.c' out | grep -q -- '-O2 -DNDEBUG' || { echo "CMAKE_C_FLAGS_RELEASE"; cat out; return 1; }
    rm -rf build
    sed -i 's/^project(/add_compile_definitions(DINO_TEST_Y)\nproject(/' CMakeLists.txt
    prebuilt build -v >out 2>&1 || { cat out; return 1; }
    grep 'mutex_posix\.c' out | grep -q -- -DDINO_TEST_Y || { echo "add_compile_definitions"; cat out; return 1; }
}

# Another zig gets its own set, and the project starts over with it.
case_prebuilt_zig_version() {
    project prebuilt_zig
    prebuilt build >/dev/null 2>&1 || return 1
    mkdir -p "$work/prebuilt_zig_bin"
    # shellcheck disable=SC2016 # $1 and $@ are for the wrapper, not this shell
    printf '#!/bin/sh\nif [ "$1" = version ]; then echo 0.17.98; exit 0; fi\nexec %s "$@"\n' \
        "$(command -v zig)" >"$work/prebuilt_zig_bin/zig"
    chmod +x "$work/prebuilt_zig_bin/zig"
    PATH=$work/prebuilt_zig_bin:$PATH prebuilt build >out 2>&1 || { cat out; return 1; }
    grep -q 'building the SDK' out && [[ -d $(echo "$work"/prebuilt_home/sdk/*/lib/zig-0.17.98) ]]
}

# Projects started together on an empty DINO_HOME all succeed, whichever
# builds the set first, and leave nothing temporary behind.
case_prebuilt_parallel() {
    local i pids=() failed=0 lib
    for i in 1 2 3 4; do
        project "prebuilt_par$i"
    done
    for i in 1 2 3 4; do
        (cd "$work/prebuilt_par$i" &&
            DINO_SDK_PATH='' DINO_HOME=$work/prebuilt_par_home DINO_SDK_PREBUILT=1 dino build >log 2>&1) &
        pids+=($!)
    done
    for i in "${pids[@]}"; do wait "$i" || failed=1; done
    ((failed == 0)) || { cat "$work"/prebuilt_par*/log; return 1; }
    lib=$(echo "$work"/prebuilt_par_home/sdk/*/lib/zig-*)
    [[ $(ls "$lib") == "$host_triple-release" ]] || { ls "$lib"; return 1; }
}

# A set without its marker is reported and never linked; nor is it deleted,
# since it may be another dino's, just renamed into place.
case_prebuilt_incomplete() {
    project prebuilt_incomplete
    export DINO_SDK_PATH='' DINO_HOME=$work/prebuilt_incomplete_home DINO_SDK_PREBUILT=1
    dino build >/dev/null 2>&1 || return 1
    local set
    set=$(echo "$DINO_HOME"/sdk/*/lib/zig-*/"$host_triple"-release)
    rm "$set/dino-prebuilt.cmake"
    rm -rf build
    dino build -v >out 2>&1 || { cat out; return 1; }
    grep -q 'not a complete prebuilt SDK' out && sdk_compiled out && [[ -f $set/libdino_core.a ]]
}

# A set that can't be written is a warning, and the SDK is compiled in the
# project.
case_prebuilt_readonly() {
    project prebuilt_readonly
    export DINO_SDK_PATH='' DINO_HOME=$work/prebuilt_ro_home
    dino doctor >/dev/null 2>&1
    local sdk
    sdk=$(echo "$DINO_HOME"/sdk/*)
    chmod a-w "$sdk"
    DINO_SDK_PREBUILT=1 dino build -v >out 2>&1
    local rc=$?
    chmod u+w "$sdk"
    ((rc == 0)) || { cat out; return 1; }
    grep -q 'compiling the SDK in the project instead' out && sdk_compiled out
}

# The SDK's options are applied to the imported set as to the source build.
case_prebuilt_options() {
    project prebuilt_options
    prebuilt build -v >out 2>&1 || { cat out; return 1; }
    grep -q 'dino__runtime_auto' out || { echo "no -u dino__runtime_auto"; return 1; }
    prebuilt build -v -- -DDINO_NO_AUTO_RUNTIME=ON -DDINO_NO_PLATFORM_WARNINGS=ON >out 2>&1 || { cat out; return 1; }
    ! grep -q 'dino__runtime_auto' out || { echo "DINO_NO_AUTO_RUNTIME ignored"; return 1; }
    grep -q 'DINO_ALLOW_PLATFORM_CALLS' out || { echo "DINO_NO_PLATFORM_WARNINGS ignored"; return 1; }
    [[ $(uname -s) == Linux ]] || return 0 # the leak check below is Linux's
    prebuilt test -v >out 2>&1 || { cat out; return 1; }
    grep -q 'wrap=malloc' out || { echo "no leak check"; return 1; }
    prebuilt test -v -- -DDINO_NO_LEAK_CHECK=ON >out 2>&1 || { cat out; return 1; }
    ! grep -q 'wrap=malloc' out && ! sdk_compiled out
}

# The leak check works with the imported objects, a C++-only project included.
case_prebuilt_leak_check() {
    linux_only
    export DINO_SDK_PATH='' DINO_HOME=$work/prebuilt_home DINO_SDK_PREBUILT=1
    case_leak_check_allocators && case_leak_check_cxx_only
}

# The i386 target is built for an i686, without SSE2, rather than zig's
# default Pentium 4. qemu-user doesn't enforce a CPU model's features, so the
# compiler's own macros tell which CPU it built for.
case_i386_builds_for_i686() {
    linux_only
    project i386_cpu
    cat >src/main.c <<'C'
#include <stdio.h>

int main(void)
{
#if defined(__SSE2__)
    puts("sse2");
#elif defined(__i686__)
    puts("i686");
#else
    puts("other");
#endif
    return 0;
}
C
    dino build i386 >out 2>&1 || { cat out; return 1; }
    [[ $(dino run i386 --no-build 2>&1) == i686 ]] || { dino run i386 --no-build; return 1; }
    # win32 keeps zig's default: Windows itself needs SSE2.
    dino build win32 >out 2>&1 || { cat out; return 1; }
    [[ $(dino run win32 --no-build 2>/dev/null | tr -d '\r') == sse2 ]]
}

# A triple whose C library can't be linked statically (glibc here) builds
# dynamically instead of failing CMake's compiler check.
case_glibc_triple_links_dynamically() {
    linux_only
    project glibc
    dino build x86_64-linux-gnu >out 2>&1 || { cat out; return 1; }
    file build/x86_64-linux-gnu/glibc | grep -q 'dynamically linked' || { file build/x86_64-linux-gnu/glibc; return 1; }
    [[ $(build/x86_64-linux-gnu/glibc) == *Hello* ]]
}

# find_path and find_package don't find the host's headers and libraries,
# which are for another C library; find_program still finds host tools.
case_find_skips_host_paths() {
    project find_host
    cat >>CMakeLists.txt <<'CMAKE'
find_path(DINO_TEST_STDIO stdio.h)
find_package(ZLIB QUIET)
find_program(DINO_TEST_SH sh)
message(STATUS "find: ${DINO_TEST_STDIO} | ${ZLIB_FOUND} | ${DINO_TEST_SH}")
CMAKE
    dino build -v >out 2>&1 || { cat out; return 1; }
    local line
    line=$(grep -- '-- find:' out)
    if [[ $line != "-- find: DINO_TEST_STDIO-NOTFOUND | "*" | /"*sh || $line == *"| TRUE |"* ]]; then
        echo "$line"
        return 1
    fi
}

# A project may pick C89 (CMAKE_C_STANDARD or CFLAGS); the SDK's sources are
# C11 either way. Its tests can't: utest.h needs C99.
case_c89_project() {
    project c89
    sed -i 's/^project(/set(CMAKE_C_STANDARD 90)\nset(CMAKE_C_EXTENSIONS OFF)\nproject(/' CMakeLists.txt
    dino build >out 2>&1 || { cat out; return 1; }
    rm -rf build
    CFLAGS=-std=c89 dino build >out 2>&1 || { cat out; return 1; }
}

# The wrappers don't redeclare anything in -std=c89 -pedantic code: the
# pragma comes first, before any // comment.
case_wrappers_quiet_under_c89_pedantic() {
    project c89_pedantic
    cat >src/main.c <<'C'
#include <stdio.h>
#include <unistd.h>
#include <pthread.h>

int main(void)
{
    puts("ok");
    return 0;
}
C
    rm tests/test_main.c
    CFLAGS='-std=c89 -pedantic-errors' dino build >out 2>&1 || { cat out; return 1; }
    # On Windows the SDK's own POSIX headers come in (sys/stat.h, the sockets):
    # the project's warnings mustn't reach them.
    sed -i 's|#include <pthread.h>|#include <pthread.h>\n#include <sys/stat.h>\n#include <sys/socket.h>\n#include <netdb.h>\n#include <poll.h>|' src/main.c
    CFLAGS='-std=c89 -pedantic-errors' dino build x86_64 win64 >out 2>&1 || { cat out; return 1; }
}

# Every form of mkdir builds on Windows with -Werror: POSIX's two arguments,
# MinGW's one, and a project's own macro defined first. DINO_NO_MKDIR_SHIM
# leaves MinGW's alone.
case_mkdir_forms_on_windows() {
    project mkdir_forms
    cat >src/main.c <<'C'
#include <sys/stat.h>

int one_argument(const char *p);
int own_macro(const char *p);

int main(void)
{
    int rc = mkdir("dino_two", 0755);
#ifdef _WIN32
    rc |= mkdir("dino_one");
#endif
    return rc | one_argument("dino_a") | own_macro("dino_b");
}
C
    cat >src/one.c <<'C'
#include <sys/stat.h>
#ifdef _WIN32
int one_argument(const char *p) { return mkdir(p); }
#else
int one_argument(const char *p) { return mkdir(p, 0755); }
#endif
C
    cat >src/own.c <<'C'
#ifdef _WIN32
#include <direct.h>
#define mkdir(p, m) _mkdir(p)
#endif
#include <sys/stat.h>
int own_macro(const char *p) { return mkdir(p, 0755); }
C
    rm tests/test_main.c
    CFLAGS='-Werror' dino build win64 x86_64 >out 2>&1 || { cat out; return 1; }
    # Turned off, MinGW's one-argument mkdir is the one left, so the
    # two-argument call no longer builds.
    dino build win64 -- -DDINO_NO_MKDIR_SHIM=ON >out 2>&1 && { cat out; return 1; }
    grep -q "too many arguments to function call, expected 1, have 2" out || { cat out; return 1; }
}

# A project's own header with a wrapped name (spawn.h here, process.h on
# Windows) is found through the wrapper without breaking the build. The
# project's own include directories come before the wrappers'; a linked
# library's come after them, so its header is the one #include_next reaches.
case_own_header_with_a_wrapped_name() {
    project own_header
    cat >>CMakeLists.txt <<'CMAKE'
add_library(own_headers INTERFACE)
target_include_directories(own_headers INTERFACE include)
target_link_libraries(own_header PRIVATE own_headers)
CMAKE
    mkdir -p include
    printf '#define OWN_SPAWN 1\n' >include/spawn.h
    printf '#define OWN_PROCESS 2\n' >include/process.h
    mkdir -p src/net
    cat >src/net/use.c <<'C'
#include "spawn.h"
#include "process.h"

int own_headers(void)
{
    return OWN_SPAWN + OWN_PROCESS;
}
C
    dino build x86_64 win64 >out 2>&1 || { cat out; return 1; }
}

# LTO (IPO) works for the SDK and the project's own static libraries: CMake
# archives LTO objects with the compiler's archiver, which is zig's.
case_lto_static_libraries() {
    # zig links Mach-O with its own linker, which can't do LTO.
    linux_only
    project lto
    sed -i 's/^project(/set(CMAKE_INTERPROCEDURAL_OPTIMIZATION ON)\nproject(/' CMakeLists.txt
    cat >>CMakeLists.txt <<'CMAKE'
include(CheckIPOSupported)
check_ipo_supported(RESULT ipo OUTPUT ipo_output)
message(STATUS "ipo: ${ipo} ${ipo_output}")
add_library(lto_lib STATIC lib/lib.c)
target_link_libraries(lto PRIVATE lto_lib)
CMAKE
    mkdir -p lib && printf 'int lto_lib(void) { return 1; }\n' >lib/lib.c
    dino build -v >out 2>&1 || { cat out; return 1; }
    grep -q -- '-- ipo: YES' out || { grep -- '-- ipo:' out; return 1; }
    grep -q -- '-flto' out || { echo "no -flto"; return 1; }
    # Where zig can't link LTO, the build goes on without it and says so.
    local t
    for t in win32 win64 mips mipsel macos-arm64; do
        dino build -v "$t" >out 2>&1 || { cat out; return 1; }
        grep -q "LTO can't link" out || { echo "$t: no warning"; return 1; }
        # The project's own compile lines: check_ipo_supported's output above
        # holds its test project's, which keep CMake's flags.
        ! grep 'CMakeFiles/lto\.dir/' out | grep -q -- '-flto' || { echo "$t: -flto"; return 1; }
    done
}

# A .rc file builds for Windows targets with zig's resource compiler, without a
# host windres.
case_windows_resource_file() {
    project rc
    cat >src/app.rc <<'RC'
1 VERSIONINFO
FILEVERSION 1,2,3,4
BEGIN
END
RC
    cat >>CMakeLists.txt <<'CMAKE'
if(WIN32)
    target_sources(rc PRIVATE src/app.rc)
endif()
CMAKE
    dino build win64 -v >out 2>&1 || { cat out; return 1; }
    grep -q 'dino-tools/rc' out || { echo "not built with zig rc"; grep -i 'app.rc' out; return 1; }
    # Its entry in compile_commands.json is kept as is, and the rest rewritten.
    ! grep -q 'not rewritten' out || { cat out; return 1; }
}

# The SDK's Windows setenv and rename are used by default; with
# DINO_NO_LIBC_SHIMS a project's own definitions link without clashing.
case_libc_shims() {
    project libc_shims
    cat >src/main.c <<'C'
#include <stdio.h>
#include <stdlib.h>

int main(void)
{
    if (setenv("DINO_SHIM", "on", 1) != 0 || rename("missing", "other") == 0)
        return 1;
    puts(getenv("DINO_SHIM"));
    return 0;
}
C
    dino build win64 -v >out 2>&1 || { cat out; return 1; }
    grep -q 'libdino_libc.a' out || { echo "dino_libc not linked"; return 1; }
    cat >src/main.c <<'C'
#include <stdio.h>
#include <stdlib.h>

int setenv(const char *name, const char *value, int overwrite)
{
    (void)name, (void)value, (void)overwrite;
    return 0;
}

int main(void)
{
    return setenv("X", "1", 1);
}
C
    dino build win64 -v -- -DDINO_NO_LIBC_SHIMS=ON >out 2>&1 || { cat out; return 1; }
    ! grep -q 'libdino_libc.a' out || { echo "DINO_NO_LIBC_SHIMS ignored"; return 1; }
}

# The prebuilt SDK's wrapper headers come before the C library's, as in the
# source build: as -isystem, zig would search its own headers first, and
# neither the warnings nor the Windows declarations would be seen.
case_prebuilt_wrappers() {
    project prebuilt_wrappers
    cat >src/main.c <<'C'
#include <stdlib.h>
#include <unistd.h>

int main(void)
{
    (void)usleep(1);
    return setenv("X", "1", 1);
}
C
    prebuilt build win64 -v >out 2>&1 || { cat out; return 1; }
    grep -q "mutex_win32\.c" out && { echo "prebuilt SDK not used"; return 1; }
    grep -q "usleep() rounds down" out || { echo "no portability warning"; return 1; }
}

# An SDK option set after project() is too late, and the configure says so.
case_late_sdk_option_warns() {
    project late_option
    printf 'set(DINO_NO_LEAK_CHECK ON)\nset(DINO_NO_MKDIR_SHIM ON)\n' >>CMakeLists.txt
    dino build -v >out 2>&1 || { cat out; return 1; }
    grep -q 'DINO_NO_LEAK_CHECK is ON here, but the SDK read it as OFF' out || { cat out; return 1; }
    grep -q 'DINO_NO_MKDIR_SHIM is ON here, but the SDK read it as OFF' out || { cat out; return 1; }
    sed -i '$d' CMakeLists.txt
    sed -i '$d' CMakeLists.txt
    sed -i 's/^project(/set(DINO_NO_LEAK_CHECK ON)\nproject(/' CMakeLists.txt
    rm -rf build
    dino build -v >out 2>&1 || { cat out; return 1; }
    ! grep -q 'DINO_NO_LEAK_CHECK is' out
}

# The build doesn't depend on finding zig on PATH again: the compiler and the
# ar wrapper name the zig found at configure time.
case_build_without_zig_on_path() {
    project zig_path
    cat >>CMakeLists.txt <<'CMAKE'
add_library(zig_path_lib STATIC lib/lib.c)
target_link_libraries(zig_path PRIVATE zig_path_lib)
CMAKE
    mkdir -p lib && printf 'int zig_path_lib(void) { return 1; }\n' >lib/lib.c
    dino build >out 2>&1 || { cat out; return 1; }
    printf 'int zig_path_lib(void) { return 2; }\n' >lib/lib.c
    local cmake_dir
    cmake_dir=$(dirname "$(command -v cmake)")
    PATH=$cmake_dir:/usr/bin:/bin cmake --build "build/$host" >out 2>&1 || { cat out; return 1; }
}

# Names CMake or dino already use are refused before anything is written.
case_init_reserved_names() {
    local name
    for name in test all help install clean package preinstall dino_core dino_anything test_main \
        CMakeFiles Testing _dino _dino_libs; do
        mkdir -p "$work/reserved/$name"
        (cd "$work/reserved/$name" && dino init --no-configure)
        [[ $? == 2 ]] || { echo "$name: not refused"; return 1; }
        [[ -z $(ls -A "$work/reserved/$name") ]] || { echo "$name: files written"; return 1; }
    done
    dino init --no-configure "$work/reserved/new/help"
    [[ $? == 2 && ! -e $work/reserved/new ]] || { echo "new dir created"; return 1; }
    # Apart from Testing: macOS's file system ignores case.
    mkdir -p "$work/reserved_lower/testing" && cd "$work/reserved_lower/testing" && dino init --no-configure >/dev/null || return 1
    # A project that already exists keeps its name: init only adds to it.
    mkdir -p "$work/reserved/existing/test" && cd "$work/reserved/existing/test" || return 1
    echo 'project(mine C)' >CMakeLists.txt
    dino init --no-configure >/dev/null || { echo "existing project refused"; return 1; }
    [[ -f .clang-tidy ]]
}

# In a project that already exists, init adds the tooling files and nothing
# that its CMakeLists.txt would compile: no second main(), no sample test.
case_init_existing_project() {
    project init_existing
    mv src/main.c src/app.c
    rm tests/test_main.c .clang-tidy
    dino init --no-configure >out || { cat out; return 1; }
    cat out
    [[ ! -e src/main.c && ! -e tests/test_main.c && -f .clang-tidy ]] || return 1
    [[ $(grep -c 'skipped' out) == 2 ]] || return 1
    dino build >/dev/null 2>&1
}

# What goes wrong is named, and nothing is left that looks like a project.
case_init_failures() {
    mkdir -p "$work/init_fail/blocked" && cd "$work/init_fail" || return 1
    touch blocked/src
    dino init --no-configure blocked >out 2>&1 && { cat out; return 1; }
    grep -q 'creating blocked/src' out || { cat out; return 1; }
    [[ ! -e blocked/CMakeLists.txt ]] || { echo "CMakeLists.txt was written"; return 1; }

    # A link to nothing counts as there: the other files are still written.
    mkdir dangling && ln -s missing dangling/.gitignore
    dino init --no-configure dangling >out 2>&1 || { cat out; return 1; }
    [[ -f dangling/.clang-tidy && -L dangling/.gitignore ]] || { cat out; return 1; }

    # Configuring is a second step: when it can't run, the project is there
    # and init says so.
    DINO_LIBRARY_PATH=$work/init_fail/no_such_library dino init unconfigured >out 2>&1
    local code=$?
    cat out
    [[ $code == 1 && -f unconfigured/src/main.c ]] || return 1
    grep -q 'files were created, but configuring failed' out && grep -q '^Next:' out
}

# init --depends links a library's dino_library() alias: one given by path is
# added to DINO_LIBRARY_PATH by the project itself, relative to it, and once
# even when the variable lists it too; one given by name must be in the
# variable. What can't work is refused before anything is written.
case_init_depends() {
    mkdir -p "$work/depends" && cd "$work/depends" || return 1
    dino init --library --no-configure libs/greet >/dev/null || return 1
    printf '#include <stdio.h>\n\n#include <greet/greet.h>\n\nint main(void)\n{\n    puts(greet_greeting());\n    return 0;\n}\n' >main.c
    dino init --no-configure -C apps by_path --depends ../libs/greet >out 2>&1 || { cat out; return 1; }
    # shellcheck disable=SC2016 # for CMake to expand
    grep -qF 'list(APPEND DINO_LIBRARY_PATH "${CMAKE_CURRENT_SOURCE_DIR}/../../libs/greet")' apps/by_path/CMakeLists.txt || return 1
    grep -qx 'target_link_libraries(by_path PRIVATE greet::greet)' apps/by_path/CMakeLists.txt || return 1
    cp main.c apps/by_path/src/main.c
    [[ $(dino run -C apps/by_path 2>/dev/null) == 'Hello from greet!' ]] || return 1
    # Its headers sort into a block of their own, come as <greet/...> from the
    # editor (a system include directory) and are in clangd's index.
    grep -qF "  - Regex: '^<greet/'" apps/by_path/.clang-format || return 1
    grep -q -- '-isystem.*/libs/greet/include' apps/by_path/build/*/compile_commands.json || return 1
    grep -q '^#include <greet/greet.h>$' apps/by_path/build/dino_sdk_index.c || return 1
    [[ $(DINO_LIBRARY_PATH=$work/depends/libs/greet dino run -C apps/by_path 2>/dev/null) == 'Hello from greet!' ]] || return 1

    export DINO_LIBRARY_PATH=$work/depends/libs/greet
    dino init --no-configure by_name --depends greet >/dev/null || return 1
    ! grep -q 'list(APPEND' by_name/CMakeLists.txt || return 1
    cp main.c by_name/src/main.c
    [[ $(dino run -C by_name 2>/dev/null) == 'Hello from greet!' ]] || return 1

    printf 'project(plain C)\nadd_library(plain STATIC plain.c)\n' >CMakeLists.txt.plain
    mkdir -p libs/plain && mv CMakeLists.txt.plain libs/plain/CMakeLists.txt
    local cmd code
    for cmd in 'init x --depends nope' 'init x --depends ./libs/none' 'init x --depends ./libs/plain' \
        'init --library x --depends greet' 'init --no-project x --depends greet' 'init by_name --depends greet'; do
        eval "dino $cmd" >/dev/null 2>&1
        code=$?
        [[ $code == 2 ]] || { echo "dino $cmd: exit $code"; return 1; }
    done
    [[ ! -e x && ! -e x.c ]]
}

# dino update installs a release from a file:// mirror only once its signed
# SHA256SUMS and the archive check out, and builds the newest git tag with
# --source. Whatever fails leaves the old dino as it was. The new "dino" is a
# script that answers `version` and `cache clean`; the test key's signer is
# tests/fixtures/update/minisign_sign.py.
case_update() {
    command -v python3 >/dev/null && command -v git >/dev/null || exit 77
    local arch os sign version
    arch=$(uname -m)
    [[ $arch == arm64 ]] && arch=aarch64
    os=linux
    [[ $(uname -s) == Darwin ]] && os=macos
    sign=$repo/tests/fixtures/update/minisign_sign.py
    mkdir -p "$work/update" && cd "$work/update" || return 1
    # shellcheck disable=SC2016 # for the stub to expand
    stub() { printf '#!/bin/sh\ncase "$1" in version) echo "dino %s" ;; cache) echo cleaned ;; esac\n' "$1"; }
    fresh() { cp "$(command -v dino)" bin/dino && chmod 700 bin/dino; }
    mkdir -p bin "rel/dino-9.9.9-$arch-$os" mirror/latest/download
    stub 9.9.9 >"rel/dino-9.9.9-$arch-$os/dino"
    chmod +x "rel/dino-9.9.9-$arch-$os/dino"
    tar -C rel -cf - "dino-9.9.9-$arch-$os" | xz >"mirror/latest/download/dino-9.9.9-$arch-$os.tar.xz"
    (cd mirror/latest/download && shasum -a 256 dino-* >SHA256SUMS && python3 "$sign" sign SHA256SUMS) || return 1
    export DINO_UPDATE_URL=file://$work/update/mirror
    DINO_UPDATE_PUBLIC_KEY=$(python3 "$sign" public) || return 1
    export DINO_UPDATE_PUBLIC_KEY
    version=$(dino version)

    # scripts/install.sh, from the same mirror: off PATH, so it says how to add it.
    DINO_INSTALL_DIR=$work/update/installed sh "$repo/scripts/install.sh" >out 2>&1 || { cat out; return 1; }
    [[ $(installed/dino version) == 'dino 9.9.9' ]] || return 1
    grep -q "isn't on PATH" out || { cat out; return 1; }

    fresh
    # The dino under test may be a nightly (1.7.0-dev.N), which follows nightly: say releases.
    bin/dino update --check --version latest | grep -q '^dino 9.9.9 is available' || return 1
    # A changed archive, and another key.
    cp "mirror/latest/download/dino-9.9.9-$arch-$os.tar.xz" good.tar.xz
    echo >>"mirror/latest/download/dino-9.9.9-$arch-$os.tar.xz"
    bin/dino update --version latest >out 2>&1 && return 1
    grep -q "doesn't match its SHA256SUMS entry" out || { cat out; return 1; }
    DINO_INSTALL_DIR=$work/update/tampered sh "$repo/scripts/install.sh" >out 2>&1 && return 1
    grep -q "doesn't match its SHA256SUMS entry" out || { cat out; return 1; }
    [[ ! -e tampered ]] || return 1
    mv good.tar.xz "mirror/latest/download/dino-9.9.9-$arch-$os.tar.xz"
    DINO_UPDATE_PUBLIC_KEY=RWQf6LRCGA9i53mlYecO4IzT51TGPpvWucNSCh1CBM0QTaLn73Y7GFO3 bin/dino update --version latest >out 2>&1 && return 1
    grep -q 'WrongKey' out || { cat out; return 1; }
    [[ $(bin/dino version) == "$version" ]] || return 1
    # Over HTTP, without a status line when stderr isn't a terminal. No proxy:
    # Zig's HTTP client doesn't read NO_PROXY.
    local server port
    python3 -u -m http.server 0 --bind 127.0.0.1 --directory mirror >port 2>/dev/null &
    server=$!
    for _ in {1..50}; do grep -q port port && break; sleep 0.1; done
    port=$(sed -n 's/.* port \([0-9]*\).*/\1/p' port)
    env -u http_proxy -u HTTP_PROXY -u all_proxy -u ALL_PROXY DINO_UPDATE_URL="http://127.0.0.1:$port" \
        bin/dino update --version stable >out 2>err
    kill "$server"
    [[ $(grep -c "^cleaned$" out) == 1 && ! -s err ]] || { cat out err; return 1; }
    [[ $(bin/dino version) == 'dino 9.9.9' ]] || return 1
    # The old file's mode, not 0777 (chmod skips the umask).
    [[ $(stat -c %a bin/dino 2>/dev/null || stat -f %Lp bin/dino) == 700 ]] || return 1

    # Nightly: dino-nightly-<platform>, its version in the signature. A
    # nightly dino follows it; --version nightly switches to it.
    local nightly=9.9.10-dev.1+gabcdef0
    mkdir -p "rel/dino-nightly-$arch-$os" mirror/download/nightly
    stub "$nightly" >"rel/dino-nightly-$arch-$os/dino"
    chmod +x "rel/dino-nightly-$arch-$os/dino"
    tar -C rel -cf - "dino-nightly-$arch-$os" | xz >"mirror/download/nightly/dino-nightly-$arch-$os.tar.xz"
    (cd mirror/download/nightly && shasum -a 256 dino-* >SHA256SUMS && python3 "$sign" sign SHA256SUMS "version:$nightly") || return 1
    fresh
    if [[ $version == *-* ]]; then
        bin/dino update --check | grep -qF "dino $nightly is available" || return 1
    fi
    bin/dino update --version nightly | grep -q '^cleaned$' || return 1
    [[ $(bin/dino version) == "dino $nightly" ]] || return 1
    DINO_VERSION=nightly DINO_INSTALL_DIR=$work/update/nightly sh "$repo/scripts/install.sh" >out 2>&1 || { cat out; return 1; }
    [[ $(nightly/dino version) == "dino $nightly" ]] || return 1
    # One signed without its version, as nightlies before this were not signed at all.
    (cd mirror/download/nightly && python3 "$sign" sign SHA256SUMS) || return 1
    fresh
    bin/dino update --version nightly >out 2>&1 && return 1
    grep -q "isn't signed with its version" out || { cat out; return 1; }

    # --source: the newest release tag, not a prerelease.
    git init -q src && cd src || return 1
    printf 'const std = @import("std");\npub fn build(b: *std.Build) void {\n    _ = b.option(bool, "release", "");\n    b.getInstallStep().dependOn(&b.addInstallBinFile(b.path("dino"), "dino").step);\n}\n' >build.zig
    for v in 9.9.8 9.9.9 10.0.0-rc1; do
        stub "$v" >dino && chmod +x dino && git add -A &&
            git -c user.name=t -c user.email=t@t commit -qm "$v" && git tag "v$v" || return 1
    done
    cd .. && fresh
    DINO_UPDATE_GIT=file://$work/update/src bin/dino update >/dev/null 2>&1 || return 1
    [[ $(bin/dino version) == 'dino 9.9.9' ]]
}

# init -C <dir> works from <dir>, as -C does elsewhere.
case_init_dash_c() {
    mkdir -p "$work/c" && cd "$work/c" || return 1
    dino init --no-configure -C base app >/dev/null || return 1
    [[ -f base/app/CMakeLists.txt ]] || return 1
    grep -q 'project(app C)' base/app/CMakeLists.txt || return 1
    dino init --no-configure -C here >out || return 1
    grep -q 'project(here C)' here/CMakeLists.txt || return 1
    ! grep -q 'here/\./' out || { cat out; return 1; }
    # An absolute directory is not moved under -C.
    dino init --no-configure -C base "$work/c/absolute" >/dev/null || return 1
    [[ -f $work/c/absolute/CMakeLists.txt && ! -e base/${work#/} ]]
}

# init --library writes a library whose test passes, free of warnings on Linux
# and Windows, and a project links it through DINO_LIBRARY_PATH without
# getting its test. It writes nothing beside --no-project.
case_init_library() {
    mkdir -p "$work/init_lib" && cd "$work/init_lib" || return 1
    export CFLAGS='-Wall -Wextra -Werror'
    dino init --library acme-log >out 2>&1 || { cat out; return 1; }
    grep -q 'DINO_LIBRARY_PATH' out || { cat out; return 1; }
    grep -q 'dino_library(acme-log ALIAS acme-log::acme-log' acme-log/CMakeLists.txt || return 1
    grep -q 'const char \*acme_log_greeting(void);' acme-log/include/acme-log/acme-log.h || return 1
    grep -q "^  - Regex: '^<acme-log/'$" acme-log/.clang-format || return 1
    dino test -C acme-log >out 2>&1 || { cat out; return 1; }
    grep -Eq '100% tests passed(, 0 tests failed)? out of 1$' out || { cat out; return 1; }
    dino build win64 -C acme-log >out 2>&1 || { cat out; return 1; }

    export DINO_LIBRARY_PATH=$work/init_lib/acme-log
    project init_lib_app
    ! grep -q 'acme-log' .clang-format || { echo "the app's .clang-format names the library"; return 1; }
    echo 'target_link_libraries(init_lib_app PRIVATE acme-log::acme-log)' >>CMakeLists.txt
    printf '#include <stdio.h>\n\n#include <acme-log/acme-log.h>\n\nint main(void)\n{\n    puts(acme_log_greeting());\n    return 0;\n}\n' >src/main.c
    [[ $(dino run 2>/dev/null) == 'Hello from acme-log!' ]] || return 1
    dino test >out 2>&1 || { cat out; return 1; }
    grep -Eq '100% tests passed(, 0 tests failed)? out of 1$' out || { cat out; return 1; }

    cd "$work/init_lib" || return 1
    local cmd code
    for cmd in 'init --library --no-project x' 'init --library --test x'; do
        eval "dino $cmd" >/dev/null 2>&1
        code=$?
        [[ $code == 2 ]] || { echo "dino $cmd: exit $code"; return 1; }
    done
    [[ ! -e x && ! -e x.c ]]
}

# The SDK and the test harness build under strict ISO C, whether it's asked
# for in CFLAGS or with CMAKE_C_STANDARD before project().
case_strict_c() {
    project strict_c
    CFLAGS=-std=c11 dino test >/dev/null || return 1
    project strict_c_standard
    sed -i '/^project/i set(CMAKE_C_STANDARD 11)\nset(CMAKE_C_EXTENSIONS OFF)' CMakeLists.txt
    dino test -v >out 2>&1 || { cat out; return 1; }
    grep -q 'std=c11 .*mutex_posix\.c' out
}

# The project's warning flags and -Werror don't reach the SDK's sources, which
# have their own set; DINO_SDK_WERROR makes that set fatal.
case_sdk_warnings() {
    project sdk_warnings
    CFLAGS='-Wall -Wextra -Wpedantic -Wconversion -Wshadow -Wcast-qual -Werror' \
        dino test -v >out 2>&1 || { cat out; return 1; }
    ! grep -q 'warning:' out || { grep 'warning:' out; return 1; }
    dino clean >/dev/null
    dino build -v -- -DDINO_SDK_WERROR=ON >out 2>&1 || { cat out; return 1; }
    grep -q -- '-Wno-everything -Wall -Wextra -Werror .*mutex_posix\.c' out
}

# A C++ project whose tests are tests/test_*.cpp.
# A test that outlives --timeout fails as a timeout and its output names the
# case that was running; the test's own TIMEOUT property takes precedence.
case_test_timeout() {
    project test_timeout
    cat >tests/test_main.c <<'C'
#include <utest.h>

#include <dino/core/time.h>

UTEST(slow, passes_first)
{
    EXPECT_EQ(1, 1);
}

UTEST(slow, sleeps)
{
    dino_sleep_ms(3000);
    EXPECT_EQ(1, 1);
}

UTEST_MAIN()
C
    dino test --timeout 1 >out 2>&1 && { cat out; return 1; }
    grep -q 'test_main .*Timeout' out || { cat out; return 1; }
    grep -q 'OK \] slow.passes_first' out || { cat out; return 1; }
    [[ $(grep 'slow\.' out | tail -n 1) == *'RUN      ] slow.sleeps' ]] || { cat out; return 1; }

    echo 'set_tests_properties(test_main PROPERTIES TIMEOUT 60)' >>CMakeLists.txt
    dino test --timeout 1 >out 2>&1 || { cat out; return 1; }
}

# Started with stdin, stdout and stderr closed, a program's first files must
# not become descriptors 0-2, not even the ones its own constructors open: the
# SDK's setup runs before them. Without the setup they do.
case_closed_stdio() {
    project closed_stdio
    cat >src/main.c <<'C'
#include <fcntl.h>
#include <stdio.h>

static int g_early = -1;

__attribute__((constructor)) static void open_early(void)
{
    g_early = open("early.txt", O_WRONLY | O_CREAT | O_TRUNC, 0644);
}

int main(void)
{
    FILE *result = fopen("result.txt", "w");
    if (!result)
        return 1;
    fprintf(result, "%d %d\n", g_early, fileno(result));
    return fclose(result) == 0 ? 0 : 1;
}
C
    dino build >out 2>&1 || { cat out; return 1; }
    "build/$host/closed_stdio" 0<&- 1>&- 2>&- || return 1
    [[ $(cat result.txt) == '3 4' ]] || { echo "with the setup: $(cat result.txt)"; return 1; }

    dino build -- -DDINO_NO_AUTO_RUNTIME=ON >out 2>&1 || { cat out; return 1; }
    "build/$host/closed_stdio" 0<&- 1>&- 2>&- || return 1
    [[ $(cat result.txt) == '0 1' ]] || { echo "without the setup: $(cat result.txt)"; return 1; }
}

# Memory from every allocator entry point is counted: a block that is freed
# leaves the count at zero, and one that isn't is reported.
case_leak_check_allocators() {
    linux_only
    project leak_allocators
    cat >tests/test_main.c <<'C'
#define _GNU_SOURCE
#include <malloc.h>
#include <stdlib.h>
#include <string.h>
#include <utest.h>

static void *volatile kept;

UTEST(leak, allocator)
{
    const char *which = getenv("LEAK");
    void *p = NULL;
    if (!which || strcmp(which, "memalign") == 0)
        p = memalign(64, 100);
    else if (strcmp(which, "valloc") == 0)
        p = valloc(100);
    else if (strcmp(which, "reallocarray") == 0)
        p = reallocarray(NULL, 4, 8);
    else if (strcmp(which, "aligned_alloc") == 0)
        p = aligned_alloc(64, 128);
    ASSERT_TRUE(p != NULL);
    if (which)
        kept = p;
    else
        free(p);
}

UTEST_MAIN()
C
    dino test >out 2>&1 || { cat out; return 1; }
    local which
    for which in memalign valloc reallocarray aligned_alloc; do
        LEAK=$which dino test >out 2>&1 && { echo "$which"; cat out; return 1; }
        grep -q 'dino leak check: 1 allocation(s) still live at exit' out || { echo "$which"; cat out; return 1; }
    done
}

# What libc keeps for itself isn't reported, but a real leak next to it is.
case_leak_check_libc_caches() {
    linux_only
    project leak_caches
    cat >tests/test_main.c <<'C'
#include <netdb.h>
#include <pwd.h>
#include <stdlib.h>
#include <time.h>
#include <utest.h>

static void *volatile kept;

UTEST(leak, libc_keeps_these)
{
    EXPECT_TRUE(getpwuid(0) != NULL);
    gethostbyname("localhost");
    ASSERT_EQ(0, setenv("TZ", "/usr/share/zoneinfo/America/Argentina/ComodRivadavia", 1));
    time_t now = time(NULL);
    EXPECT_TRUE(localtime(&now) != NULL);
    if (getenv("LEAK"))
        kept = malloc(3);
}

UTEST_MAIN()
C
    dino test >out 2>&1 || { cat out; return 1; }
    LEAK=1 dino test >out 2>&1 && { cat out; return 1; }
    grep -q 'dino leak check: 1 allocation(s) still live at exit' out || { cat out; return 1; }
}

# More objects with destructors than fit in libc's first block of exit
# handlers, and a locale, which libc++ and libc keep loaded.
case_leak_check_cxx_statics() {
    linux_only
    cxx_project leak_cxx_many
    cat >tests/test_main.cpp <<'CPP'
#include <locale>
#include <string>
#include <utest.h>

struct Named
{
    std::string name{"long enough to need a heap allocation, not SSO"};
    ~Named() {}
};
static Named g_a[1], g_b[1], g_c[1], g_d[1], g_e[1], g_f[1], g_g[1], g_h[1], g_i[1], g_j[1];
#define FOUR(n) static Named g_##n##0, g_##n##1, g_##n##2, g_##n##3;
FOUR(k) FOUR(l) FOUR(m) FOUR(n) FOUR(o) FOUR(p) FOUR(q) FOUR(r) FOUR(s) FOUR(t)

UTEST(cxx, many_globals)
{
    std::locale named("");
    EXPECT_EQ(1u, sizeof(g_a) / sizeof(g_a[0]));
}

UTEST_MAIN()
CPP
    LANG=en_US.UTF-8 dino test >out 2>&1 || { cat out; return 1; }
}

# A library in $work/<directory> for DINO_LIBRARY_PATH: target <name>, alias
# <name>::<name>, and a test_main, the name every `dino init` project uses.
# <tests> is the CMake that defines the test.
library() {
    local dir=$work/$1 name=$2 tests=$3
    rm -rf "$dir"
    mkdir -p "$dir/src" "$dir/tests"
    echo "int ${name}_value(void) { return 7; }" >"$dir/src/lib.c"
    cat >"$dir/tests/test_main.c" <<C
#include <utest.h>

int ${name}_value(void);

UTEST($name, value)
{
    EXPECT_EQ(7, ${name}_value());
}

UTEST_MAIN()
C
    cat >"$dir/CMakeLists.txt" <<CMAKE
cmake_minimum_required(VERSION 3.20)
project($name C)
add_library($name STATIC src/lib.c)
add_library($name::$name ALIAS $name)
$tests
CMAKE
}

# Libraries whose tests have the same names as the project's, and as each
# other's, are no problem when dino_test() gets LIBRARIES: only the tests of
# the project being tested exist.
case_library_tests_stay_out() {
    library libs/one one 'dino_test(test_main tests/test_main.c LIBRARIES one::one)'
    library libs/two two 'dino_test(test_main tests/test_main.c LIBRARIES two::two)'
    export DINO_LIBRARY_PATH=$work/libs/one:$work/libs/two
    project library_app
    dino test >out 2>&1 || { cat out; return 1; }
    grep -Eq '100% tests passed(, 0 tests failed)? out of 1$' out || { cat out; return 1; }
    dino test -C "$work/libs/one" >out 2>&1 || { cat out; return 1; }
    grep -Eq '100% tests passed(, 0 tests failed)? out of 1$' out || { cat out; return 1; }
}

# Without LIBRARIES the library's test target exists in every project, and the
# error says which library to fix. On its own the library still works.
case_library_test_name_clash() {
    library libs/old old 'dino_test(test_main tests/test_main.c)
target_link_libraries(test_main PRIVATE old::old)'
    export DINO_LIBRARY_PATH=$work/libs/old
    project clash_app
    dino test >out 2>&1 && { cat out; return 1; }
    grep -q 'dino_test(test_main): the library in' out || { cat out; return 1; }
    grep -q "$work/libs/old" out || { cat out; return 1; }
    dino test -C "$work/libs/old" >out 2>&1 || { cat out; return 1; }
}

# Testing a checkout of a library while another copy of it is registered.
case_library_checkout() {
    library libs/same same 'dino_test(test_main tests/test_main.c LIBRARIES same::same)'
    library checkout/same same 'dino_test(test_main tests/test_main.c LIBRARIES same::same)'
    export DINO_LIBRARY_PATH=$work/libs/same
    cd "$work/checkout/same" || return 1
    dino test -v >out 2>&1 || { cat out; return 1; }
    grep -q 'another copy of this project (same)' out || { cat out; return 1; }
}

# dino_tests(): the template's default glob, other globs, SOURCES shared by
# every test, and no tests at all.
case_dino_tests_helper() {
    project tests_helper
    grep -qx 'dino_tests()' CMakeLists.txt || { cat CMakeLists.txt; return 1; }
    echo 'int fixture(void) { return 3; }' >tests/fixture.c
    printf '#include <utest.h>\nint fixture(void);\nUTEST(f, three) { EXPECT_EQ(3, fixture()); }\nUTEST_MAIN()\n' >tests/test_fixture.c
    cp tests/test_fixture.c tests/check_more.c
    sed -i 's|^dino_tests()$|dino_tests(tests/test_*.c tests/check_*.c SOURCES tests/fixture.c)|' CMakeLists.txt
    dino test >out 2>&1 || { cat out; return 1; }
    grep -Eq '100% tests passed(, 0 tests failed)? out of 3$' out || { cat out; return 1; }
    rm tests/*.c
    dino build >out 2>&1 || { cat out; return 1; }
}

# dino_library(): the alias, include/ by default, INTERFACE, LINK, SHARED
# refused; dino_tests(LIBRARIES) creates nothing in a project using it, and
# dino_third_party() keeps upstream warnings out of both.
case_library_helpers() {
    local lib=$work/libs/helped
    rm -rf "$lib" && mkdir -p "$lib/src" "$lib/include/helped" "$lib/headers/hdr" "$lib/tests"
    cd "$lib" || return 1
    echo 'int helped_value(void);' >"$lib/include/helped/helped.h"
    echo '#include <helped/helped.h>
int helped_value(void) { return 7; }' >"$lib/src/lib.c"
    echo '#define HDR_VALUE 7' >"$lib/headers/hdr/hdr.h"
    printf '#include <helped/helped.h>\n#include <hdr/hdr.h>\n#include <utest.h>\nUTEST(h, v) { EXPECT_EQ(HDR_VALUE, helped_value()); }\nUTEST_MAIN()\n' >"$lib/tests/test_main.c"
    cat >"$lib/CMakeLists.txt" <<'CMAKE'
cmake_minimum_required(VERSION 3.20)
project(helped C)
dino_require_sdk(1.3)
dino_library(helped_hdr INTERFACE ALIAS helped::hdr INCLUDE headers)
dino_library(helped ALIAS helped::helped SOURCES src/lib.c LINK PUBLIC helped::hdr)
dino_third_party(helped::helped)
dino_tests(LIBRARIES helped::helped)
message(NOTICE "helped: DINO_TOP_LEVEL=${DINO_TOP_LEVEL}")
CMAKE
    dino test -v -C "$lib" >out 2>&1 || { cat out; return 1; }
    grep -q 'helped: DINO_TOP_LEVEL=ON' out || { cat out; return 1; }

    export DINO_LIBRARY_PATH=$lib
    project helped_app
    printf '#include <helped/helped.h>\nint main(void) { return helped_value() == 7 ? 0 : 1; }\n' >src/main.c
    # shellcheck disable=SC2016
    echo 'target_link_libraries(helped_app PRIVATE helped::helped)
message(NOTICE "app: DINO_TOP_LEVEL=${DINO_TOP_LEVEL}")' >>CMakeLists.txt
    dino test -v >out 2>&1 || { cat out; return 1; }
    grep -Eq '100% tests passed(, 0 tests failed)? out of 1$' out || { cat out; return 1; }
    grep -q 'helped: DINO_TOP_LEVEL=OFF' out || { cat out; return 1; }
    grep -q 'app: DINO_TOP_LEVEL=ON' out || { cat out; return 1; }
    dino run >out 2>&1 || { cat out; return 1; }
    # -w on the library's own sources; its headers are system ones for the app.
    # One argument per line, after the entry's "file".
    entry() { awk -v f="$1" 'index($0, "\"file\": ") && index($0, f) { p = 1 } p { print } p && /^  }/ { p = 0 }' compile_commands.json; }
    entry src/lib.c | grep -qx '  *"-w",' || { entry src/lib.c; return 1; }
    entry src/main.c | grep -A1 -x '  *"-isystem",' | grep -q "\"$lib/include\"" || { entry src/main.c; return 1; }

    echo 'dino_library(helped_shared SHARED SOURCES src/lib.c)' >>"$lib/CMakeLists.txt"
    dino build >out 2>&1 && { cat out; return 1; }
    grep -q 'dino_library(helped_shared): every dino program is linked statically' out || { cat out; return 1; }
}

# dino_require_sdk() passes for this SDK and names the project when it's older.
case_require_sdk() {
    project require_sdk
    sed -i 's/^project(require_sdk C)$/&\ndino_require_sdk(1.0)/' CMakeLists.txt
    dino build >out 2>&1 || { cat out; return 1; }
    sed -i 's/dino_require_sdk(1.0)/dino_require_sdk(99.0)/' CMakeLists.txt
    dino build >out 2>&1 && { cat out; return 1; }
    grep -q 'require_sdk needs the dino SDK 99.0 or newer (found 1\.' out || { cat out; return 1; }
}

# Tests a library registers with add_test() run when the library is tested,
# and are disabled, not run and not failed, in a project that uses it.
case_library_add_test() {
    library libs/third third 'enable_testing()
add_executable(third_selftest tests/selftest.c)
add_test(NAME third_selftest COMMAND third_selftest "" "a;b")
set_tests_properties(third_selftest PROPERTIES TIMEOUT 60)
add_test(third_old third_selftest)'
    echo 'int main(int argc, char **argv) { return argc == 3 && !argv[1][0] ? 0 : 1; }' >"$work/libs/third/tests/selftest.c"
    export DINO_LIBRARY_PATH=$work/libs/third
    project add_test_app
    dino test >out 2>&1 || { cat out; return 1; }
    grep -Eq '100% tests passed(, 0 tests failed)? out of 1$' out || { cat out; return 1; }
    grep -q 'third_selftest (Disabled)' out || { cat out; return 1; }
    grep -q 'third_old (Disabled)' out || { cat out; return 1; }
    # third_old passes no arguments, so only third_selftest can pass: the
    # empty argument and the one with a semicolon arrived as written.
    dino test -C "$work/libs/third" >out 2>&1 && { cat out; return 1; }
    grep -q 'third_selftest \.* *Passed' out || { cat out; return 1; }
}

cxx_project() {
    project "$1"
    sed -i "s/^project($1 C)\$/project($1 C CXX)/; s/^dino_tests()\$/dino_tests(tests\/test_*.cpp)/" CMakeLists.txt
    rm tests/test_main.c
}

# Memory a C++ global frees in its destructor isn't reported, since the
# report runs after static destructors; a real leak still is.
case_leak_check_cxx_global() {
    linux_only
    cxx_project leak_cxx
    cat >tests/test_main.cpp <<'CPP'
#include <cstdlib>
#include <string>
#include <vector>
#include <utest.h>

static std::vector<std::string> g_names{"long enough to need a heap allocation, not SSO"};

std::string *volatile kept;

UTEST(cxx, global)
{
    ASSERT_EQ(g_names.size(), 1u);
    if (std::getenv("LEAK"))
        kept = new std::string(g_names[0]);
}

UTEST_MAIN()
CPP
    dino test >out 2>&1 || { cat out; return 1; }
    LEAK=1 dino test >out 2>&1 && return 1
    grep -q 'dino leak check: .* still live at exit' out
}

# libc keeps what setenv and friends allocate for the environment; that isn't
# reported, a real leak in the same test is.
case_leak_check_setenv() {
    linux_only
    project leak_setenv
    cat >tests/test_main.c <<'C'
#include <stdlib.h>
#include <utest.h>

static char entry[] = "DINO_PUT=1";

UTEST(env, kept)
{
    ASSERT_EQ(setenv("DINO_A", "1", 1), 0);
    ASSERT_EQ(setenv("DINO_A", "a longer value", 1), 0);
    ASSERT_EQ(setenv("DINO_B", "2", 0), 0);
    ASSERT_EQ(putenv(entry), 0);
    ASSERT_EQ(unsetenv("DINO_B"), 0);
    if (getenv("LEAK"))
    {
        void *volatile p = malloc(16);
        (void)p;
    }
}

UTEST_MAIN()
C
    dino test >out 2>&1 || { cat out; return 1; }
    ! grep -q 'more frees' out || { cat out; return 1; }
    LEAK=1 dino test >out 2>&1 && return 1
    grep -q 'dino leak check: 1 allocation(s) still live at exit' out
}

# A project with only CXX enabled gets dino_test() and its leak check: the
# check is C, built in the SDK's directory, where C is enabled.
case_leak_check_cxx_only() {
    linux_only
    project leak_cxx_only
    sed -i 's/^project(leak_cxx_only C)$/project(leak_cxx_only CXX)/; s/\*\.c)/*.cpp)/; s|^dino_tests()$|dino_tests(tests/test_*.cpp)|' CMakeLists.txt
    mv src/main.c src/main.cpp
    cat >tests/test_main.cpp <<'CPP'
#include <cstdlib>
#include <utest.h>

int *volatile kept;

UTEST(cxx, only)
{
    if (std::getenv("LEAK"))
        kept = new int(1);
}

UTEST_MAIN()
CPP
    rm tests/test_main.c
    dino test >out 2>&1 || { cat out; return 1; }
    LEAK=1 dino test >out 2>&1 && return 1
    grep -q 'dino leak check: 1 allocation(s) still live at exit' out
}

# A program that exits 7 after its first SIGINT or SIGTERM, and reports how
# many arrived.
signal_program() {
    cat >src/main.c <<'C'
#include <signal.h>
#include <stdio.h>
#include <unistd.h>

static volatile sig_atomic_t got;

static void on_signal(int sig)
{
    (void)sig;
    got++;
}

int main(void)
{
    signal(SIGINT, on_signal);
    signal(SIGTERM, on_signal);
    puts("ready");
    fflush(stdout);
    while (!got)
        pause();
    usleep(300000); // a second delivery would arrive meanwhile
    printf("got %d\n", (int)got);
    return 7;
}
C
    dino build >/dev/null
}

wait_for_ready() {
    for _ in $(seq 100); do
        grep -q ready "$1" 2>/dev/null && return 0
        sleep 0.1
    done
    return 1
}

# SIGTERM sent to `dino run` reaches the program, and dino waits for it and
# exits with its status.
case_run_forwards_sigterm() {
    project run_sigterm
    signal_program || return 1
    dino run --no-build >out &
    local pid=$!
    wait_for_ready out || return 1
    kill -TERM "$pid"
    timeout 10 tail --pid="$pid" -f /dev/null || { pkill run_sigterm; return 1; }
    wait "$pid"
    local code=$?
    cat out
    [[ $code == 7 ]] && grep -qx 'got 1' out
}

# A signal that was ignored when dino started stays ignored in what it runs:
# nohup and background jobs of a script depend on it. Bits 0 and 1 of SigIgn
# are SIGHUP and SIGINT.
case_ignored_signals_stay_ignored() {
    linux_only # reads /proc
    project ignored_signals
    cat >src/main.c <<'C'
#include <stdio.h>
#include <string.h>

int main(void)
{
    char  line[256];
    FILE *status = fopen("/proc/self/status", "r");
    if (!status)
        return 1;
    while (fgets(line, sizeof(line), status))
        if (strncmp(line, "SigIgn:", 7) == 0)
            fputs(line, stdout);
    fclose(status);
    return 0;
}
C
    dino build >/dev/null || return 1
    (trap '' HUP INT; dino run --no-build) >out || { cat out; return 1; }
    cat out
    grep -Eq '^SigIgn:.*[37bf]$' out
}

# A signal sent to dino alone also ends what the program started. The program
# dies of it and would otherwise leave its child running.
case_signal_reaches_grandchildren() {
    linux_only
    project grandchildren
    cat >src/main.c <<'C'
#include <stdio.h>
#include <unistd.h>

int main(void)
{
    pid_t child = fork();
    if (child == 0)
    {
        sleep(60);
        return 0;
    }
    printf("%d\nready\n", (int)child);
    fflush(stdout);
    pause();
    return 0;
}
C
    dino build >/dev/null 2>&1 || return 1
    dino run --no-build >out &
    local pid=$!
    wait_for_ready out || return 1
    local grandchild
    grandchild=$(head -n 1 out)
    kill -TERM "$pid"
    wait "$pid"
    local code=$?
    [[ $code == 143 ]] || { echo "dino exited $code"; kill "$grandchild"; return 1; }
    for _ in $(seq 50); do
        kill -0 "$grandchild" 2>/dev/null || return 0
        sleep 0.1
    done
    echo "the program's child $grandchild is still running"
    kill "$grandchild"
    return 1
}

# Interrupted while building one target, dino stops instead of going on to
# the next, and exits 128 + the signal.
case_interrupted_build_stops() {
    project interrupted
    echo 'if(ZIG_TARGET MATCHES x86_64)
    message(STATUS "configuring slowly")
    execute_process(COMMAND sleep 5)
endif()' >>CMakeLists.txt
    dino build -v x86_64 i386 >out 2>&1 &
    local pid=$!
    for _ in $(seq 100); do
        grep -q 'configuring slowly' out && break
        sleep 0.1
    done
    kill -TERM "$pid"
    wait "$pid"
    local code=$?
    cat out
    [[ $code == 143 ]] && ! grep -q '^==> i386' out
}

# Ctrl-C at a terminal reaches the program once (from the terminal, not again
# from dino), and dino exits with the program's status.
# script runs the command through $SHELL; bash execs it, dash would stay
# in between and die of the Ctrl-C itself.
case_run_ctrl_c() {
    project run_ctrl_c
    signal_program || return 1
    # Ctrl-C is typed once the program has written to out.
    local pty=(script -qefc 'dino run --no-build' /dev/null)
    [[ $(uname -s) == Darwin ]] && pty=(script -qe /dev/null dino run --no-build)
    # shellcheck disable=SC2094
    { wait_for_ready out && printf '\003' && sleep 2; } |
        SHELL=/bin/bash timeout 20 "${pty[@]}" >out
    local code=$?
    cat out
    [[ $code == 7 ]] && grep -q 'got 1' out
}

# A folder of single files in $work/<name>, with no CMakeLists.txt.
single() {
    rm -rf "${work:?}/$1"
    mkdir -p "$work/$1" && cd "$work/$1" || exit 1
}

# A program that sums the numbers on its stdin, as an Advent of Code day would.
sum_program() {
    cat >"$1" <<'C'
#include <stdio.h>

int main(void)
{
    long sum = 0, n;
    while (scanf("%ld", &n) == 1)
        sum += n;
    printf("%ld\n", sum);
    return 0;
}
C
}

# Without a CMakeLists.txt, a file is a program: run with and without its
# name, output and the compile database in the folder, nothing else written.
case_single_file_run() {
    single single_run
    sum_program main.c
    printf '1\n2\n3\n' >input.txt
    echo 'print(6)' >main.py
    [[ $(dino run <input.txt 2>/dev/null) == 6 ]] || { dino run <input.txt; return 1; }
    [[ $(dino run main.c <input.txt 2>/dev/null) == 6 ]] || return 1
    [[ $(dino run "$host" main.c --release <input.txt 2>/dev/null) == 6 ]] || return 1
    [[ -x build/$host/main ]] || return 1
    grep -q '"file": ".*main.c"' compile_commands.json || { echo "main.c missing from compile_commands.json"; return 1; }
    [[ ! -e CMakeLists.txt ]] || return 1
    # Arguments after -- reach the program, its exit code comes back.
    cat >args.c <<'C'
#include <stdio.h>
int main(int argc, char **argv) { puts(argv[argc - 1]); return 3; }
C
    [[ $(dino run args.c -- --part 2 2>/dev/null) == 2 ]] || return 1
    dino run args.c >/dev/null 2>&1
    [[ $? == 3 ]]
}

# A named file is built alone, so a neighbor that doesn't compile yet can't
# stop it; the whole folder (no file) still reports it.
case_single_file_neighbor_broken() {
    single single_broken
    sum_program main.c
    echo 'int main(void) { return syntax error; }' >part2.c
    [[ $(echo 5 | dino run main.c 2>/dev/null) == 5 ]] || { echo 5 | dino run main.c; return 1; }
    dino build -v main.c >out 2>&1 || { cat out; return 1; }
    ! grep -q 'part2' out || { echo "part2.c was compiled"; return 1; }
    dino run >out 2>&1 && return 1
    grep -q 'several programs (main.c, part2.c); name one' out || { cat out; return 1; }
    dino build part2.c >/dev/null 2>&1 && return 1
    dino build >/dev/null 2>&1 && return 1
    return 0
}

# A file elsewhere names its folder: output goes there. -C can't be given too,
# and the files must share one folder.
case_single_file_elsewhere() {
    single single_elsewhere
    mkdir -p day-01 day-02
    sum_program day-01/main.c
    sum_program day-02/main.c
    [[ $(echo 4 | dino run day-01/main.c 2>/dev/null) == 4 ]] || return 1
    [[ -x day-01/build/$host/main && ! -e build ]] || { echo "output not in day-01"; return 1; }
    dino run -C day-01 day-01/main.c >/dev/null 2>&1
    [[ $? == 2 ]] || { echo "-C with a file isn't a usage error"; return 1; }
    dino build day-01/main.c day-02/main.c >/dev/null 2>&1
    [[ $? == 2 ]] || { echo "files in two folders aren't a usage error"; return 1; }
    dino run day-01/nosuch.c >out 2>&1 && return 1
    grep -q 'no such file' out
}

# A folder with a CMakeLists.txt is a project: a file argument is refused,
# and a folder with neither says how to start.
case_single_file_in_a_project() {
    project single_project
    echo 'int main(void) { return 0; }' >tool.c
    dino run tool.c >out 2>&1 && return 1
    grep -q 'has a CMakeLists.txt, so it.s a project' out || { cat out; return 1; }
    # Its src/ has no CMakeLists.txt of its own, but is part of it.
    dino run src/main.c >out 2>&1 && return 1
    grep -q 'src/main.c is inside the project in .*single_project' out || { cat out; return 1; }
    (cd src && dino build >out 2>&1) && return 1
    grep -q 'this folder is inside the project' src/out || { cat src/out; return 1; }
    [[ ! -e src/build ]] || return 1
    single single_nothing
    dino build >out 2>&1 && return 1
    grep -q 'no CMakeLists.txt and no C or C++ files.*dino init --no-project' out || { cat out; return 1; }
}

# test_*.c and *_test.c are tests, with the leak check; a test file runs
# alone, a program isn't a test, and -R doesn't mix with files.
case_single_file_tests() {
    single single_tests
    sum_program main.c
    cat >main_test.c <<'C'
#include <utest.h>

UTEST(sum, adds) { ASSERT_EQ(3, 1 + 2); }

UTEST_MAIN()
C
    cat >test_leak.c <<'C'
#include <stdlib.h>
#include <utest.h>

void *volatile kept;
UTEST(leak, keeps_memory) { kept = malloc(16); }

UTEST_MAIN()
C
    dino test main_test.c >out 2>&1 || { cat out; return 1; }
    grep -Eq '100% tests passed(, 0 tests failed)? out of 1' out || { cat out; return 1; }
    if [[ $(uname -s) == Linux ]]; then # the leak checker's
        dino test >out 2>&1 && return 1
        grep -q 'still live at exit' out || { cat out; return 1; }
    fi
    dino test main.c >out 2>&1 && return 1
    grep -q "main.c isn't a test" out || { cat out; return 1; }
    dino test -R sum main_test.c >/dev/null 2>&1
    [[ $? == 2 ]] || return 1
    # The tests aren't programs to run.
    [[ $(echo 1 | dino run 2>/dev/null) == 1 ]]
}

# A file whose name CMake uses, or two files that would make one program, are
# left out with a reason, and the rest still build.
case_single_file_skipped() {
    single single_skipped
    sum_program day.c
    echo 'int main(void) { return 0; }' >test.c
    [[ $(echo 2 | dino run day.c 2>/dev/null) == 2 ]] || return 1
    dino build >out 2>&1 || { cat out; return 1; }
    grep -q "skipping test.c: 'test' is a name CMake or dino uses" out || { cat out; return 1; }
    dino run test.c >out 2>&1 && return 1
    grep -q "test.c: 'test' is a name" out || { cat out; return 1; }
    cp day.c day.cpp
    dino run day.c >out 2>&1 && return 1
    grep -q 'day.cpp would also be the program .day.' out || { cat out; return 1; }
}

# Odd file names (#350): a FIFO named like a source is refused with a message
# (it reached `unreachable`), a leading dash doesn't become an option to
# cmake, and a path that would break out of the generated CMakeLists.txt is
# refused.
case_single_file_odd_names() {
    single single_odd
    mkfifo pipe.c
    dino build pipe.c >out 2>&1
    [[ $? == 1 ]] || { cat out; return 1; }
    grep -q 'pipe.c: not a source file in' out || { cat out; return 1; }
    rm pipe.c
    sum_program ./-v.c
    [[ $(echo 2 3 | dino run ./-v.c 2>/dev/null) == 5 ]] || { dino run ./-v.c </dev/null; return 1; }
    [[ -x build/$host/_v ]] || return 1
    single 'single_odd]==]'
    sum_program main.c
    dino build >out 2>&1 && { cat out; return 1; }
    grep -q "a line break or ']==]' in a path" out || { cat out; return 1; }
}

# C++ files are programs too, and Windows builds go to build/win64.
case_single_file_cxx_and_windows() {
    single single_cxx
    cat >main.cpp <<'CPP'
#include <cstdio>
#include <string>
int main() { std::string s = "cxx"; std::puts(s.c_str()); return 0; }
CPP
    [[ $(dino run main.cpp 2>/dev/null) == cxx ]] || { dino run main.cpp; return 1; }
    dino build win64 main.cpp >out 2>&1 || { cat out; return 1; }
    [[ -f build/win64/main.exe ]]
}

# Single-file mode always links the prebuilt SDK, built once per target and
# shared by every folder, where a project compiles it.
case_single_file_prebuilt() {
    single single_prebuilt
    sum_program main.c
    DINO_SDK_PATH='' DINO_HOME=$work/prebuilt_home dino build -v main.c >out 2>&1 || { cat out; return 1; }
    ! sdk_compiled out || { echo "the SDK was compiled in the folder"; return 1; }
    [[ $(echo 7 | DINO_SDK_PATH='' DINO_HOME=$work/prebuilt_home dino run --no-build 2>/dev/null) == 7 ]]
}

# init --no-project writes one file and the folder's compile database, takes
# the editor config from a folder above when there is one, and never
# overwrites.
case_init_no_project() {
    single init_single
    echo 'BasedOnStyle: LLVM' >.clang-format
    dino init --no-project aoc/day01 >out 2>&1 || { cat out; return 1; }
    [[ -f aoc/day01.c && -f aoc/.clang-tidy && ! -e aoc/.clang-format ]] || { ls -A aoc; return 1; }
    grep -q "uses .*/init_single/.clang-format" out || { cat out; return 1; }
    grep -q '"file": ".*day01.c"' aoc/compile_commands.json || return 1
    [[ $(dino run aoc/day01.c 2>/dev/null) == 'Hello from day01!' ]] || return 1
    echo '// mine' >>aoc/day01.c
    dino init --no-project aoc/day01.c >out 2>&1 || { cat out; return 1; }
    grep -q 'exists   aoc/day01.c' out || { cat out; return 1; }
    grep -q '// mine' aoc/day01.c || { echo "day01.c was overwritten"; return 1; }
    # A folder argument gets main.c, and init in a project folder is refused.
    dino init --no-project --no-configure aoc/day02/ >/dev/null 2>&1 && [[ -f aoc/day02/main.c ]] || return 1
    project init_single_project
    dino init --no-project extra.c >/dev/null 2>&1 && return 1
    dino init --no-project src/tools/gen.c >out 2>&1 && return 1
    grep -q 'inside the project' out || { cat out; return 1; }
    [[ ! -e src/tools ]] || { echo "src/tools was created"; return 1; }
    local cmd code
    for cmd in 'init --no-project notes.txt' 'init --no-project test.c' 'init --no-project a.c b.c'; do
        eval "dino $cmd" >/dev/null 2>&1
        code=$?
        [[ $code == 2 ]] || { echo "dino $cmd: exit $code"; return 1; }
    done
}

# init --no-project --test adds a test that includes the file with its main()
# renamed: a passing example for a new file, a placeholder for an existing
# one, both free of warnings on Linux and Windows.
case_init_no_project_test() {
    single init_single_test
    export CFLAGS='-Wall -Wextra -Werror'
    dino init --no-project --test day-01 >out 2>&1 || { cat out; return 1; }
    grep -q 'created  day-01_test.c' out || { cat out; return 1; }
    grep -q '#include "day-01.c"' day-01_test.c || return 1
    dino test >out 2>&1 || { cat out; return 1; }
    grep -Eq '100% tests passed(, 0 tests failed)? out of 1' out || { cat out; return 1; }
    [[ $(dino run day-01.c 2>/dev/null) == 'Hello from day-01!' ]] || return 1
    dino build win64 day-01_test.c >out 2>&1 || { cat out; return 1; }
    [[ -f build/win64/day-01_test.exe ]] || return 1
    # An existing file keeps its code and gets a placeholder test that passes.
    mkdir -p mine && sum_program mine/main.c
    dino init --no-project --test mine/main.c >out 2>&1 || { cat out; return 1; }
    grep -q 'exists   mine/main.c' out || { cat out; return 1; }
    grep -q 'scanf' mine/main.c || { echo "main.c was overwritten"; return 1; }
    dino test mine/main_test.c >out 2>&1 || { cat out; return 1; }
    dino build win64 mine/main_test.c >out 2>&1 || { cat out; return 1; }
    local cmd code
    for cmd in 'init --test x' 'init --no-project --test foo_test.c'; do
        eval "dino $cmd" >/dev/null 2>&1
        code=$?
        [[ $code == 2 ]] || { echo "dino $cmd: exit $code"; return 1; }
    done
}

# dino cache lists what's unused, clean removes only that, and clean --all
# removes dino's own folders and nothing else in DINO_HOME.
case_cache() {
    export DINO_HOME=$work/cache_home
    rm -rf "$DINO_HOME"
    single cache_folder
    sum_program main.c
    dino build >/dev/null 2>&1 || return 1
    mkdir -p "$work/cache_gone" && (cd "$work/cache_gone" && sum_program main.c && dino build >/dev/null 2>&1) || return 1
    rm -rf "$work/cache_gone"
    mkdir -p "$DINO_HOME/sdk/0.1.0-0123456789abcdef/cmake"
    echo old >"$DINO_HOME/sdk/0.1.0-0123456789abcdef/cmake/toolchain.cmake"
    # What dino didn't make stays, with clean and with --all (#349).
    mkdir -p "$DINO_HOME/sdk/android-ndk" "$DINO_HOME/files/taxes" "$DINO_HOME/cc/mycompiler"
    echo mine >"$DINO_HOME/files/taxes/2026.txt"
    dino cache >out 2>&1 || { cat out; return 1; }
    grep -q 'sdk  *0.1.0-0123456789abcdef .* unused' out || { cat out; return 1; }
    grep -q '1 single-file folder .* in use' out || { cat out; return 1; }
    grep -q '1 that no longer exists .* unused' out || { cat out; return 1; }
    dino cache clean >out 2>&1 || { cat out; return 1; }
    grep -q 'removed  sdk 0.1.0-0123456789abcdef' out || { cat out; return 1; }
    grep -q 'removed  folder .*cache_gone' out || { cat out; return 1; }
    dino cache >out 2>&1 || { cat out; return 1; }
    grep -q 'nothing unused' out || { cat out; return 1; }
    dino build -v >out 2>&1 || { cat out; return 1; }
    ! grep -q 'configuring' out || { echo "clean made the folder reconfigure"; return 1; }
    echo mine >"$DINO_HOME/notes"
    dino cache clean --all >/dev/null 2>&1 || return 1
    [[ -f $DINO_HOME/notes && -d $DINO_HOME/sdk/android-ndk && -f $DINO_HOME/files/taxes/2026.txt && -d $DINO_HOME/cc/mycompiler ]] || { ls -AR "$DINO_HOME"; return 1; }
    [[ $(ls "$DINO_HOME/sdk") == android-ndk && $(ls "$DINO_HOME/files") == taxes ]] || { ls -AR "$DINO_HOME"; return 1; }
    dino run main.c </dev/null >/dev/null 2>&1 || { echo "no build after clean --all"; return 1; }
    dino cache bogus >/dev/null 2>&1
    [[ $? == 2 ]]
}

# dino cc: a program compiled and linked with the SDK, stdout left to the
# compiler, the user's flags after dino's, and compiling and linking apart.
case_cc_compile_and_link() {
    single cc_basic
    sum_program day.c
    cat >sdk_use.c <<'C'
#include <stdio.h>
#include <dino/core/time.h>
int main(void) { printf("%d\n", dino_time_monotonic_ns() > 0); return 0; }
C
    dino cc sdk_use.c -o sdk_use >stdout 2>stderr || { cat stderr; return 1; }
    [[ ! -s stdout ]] || { echo "dino cc wrote to stdout:"; cat stdout; return 1; }
    [[ $(./sdk_use) == 1 ]] || return 1
    dino cc -c day.c -o day.o -MD -MF day.d 2>stderr || { cat stderr; return 1; }
    [[ -f day.o && -f day.d ]] || { echo "no object or dependency file"; return 1; }
    dino cc day.o -o day 2>stderr || { cat stderr; return 1; }
    [[ $(echo 2 3 | ./day) == 5 ]] || return 1
    # The user's flags come after dino's: release defines NDEBUG, -UNDEBUG wins.
    printf '#include <stdio.h>\n#ifdef NDEBUG\nint main(void) { puts("release"); }\n#else\nint main(void) { puts("mine"); }\n#endif\n' >flags.c
    dino cc flags.c -o flags 2>/dev/null || return 1
    [[ $(./flags) == release ]] || { echo "release didn't define NDEBUG"; return 1; }
    dino cc flags.c -UNDEBUG -o flags 2>/dev/null || return 1
    [[ $(./flags) == mine ]] || { echo "-UNDEBUG didn't win"; return 1; }
    # --debug: the debug flags, so the program keeps its symbols.
    dino cc --debug day.c -o day_debug 2>/dev/null || return 1
    if [[ $(uname -s) == Darwin ]]; then
        # file says nothing about symbols in a Mach-O.
        nm day_debug | grep -q ' _main$'
    else
        file day_debug | grep -q 'not stripped'
    fi
}

# Several dino cc started at once on an empty cache, as `make -j` does: the
# SDK unpack and the setup of the flags don't get in each other's way, and
# the flags are set up once. Again with only the flags missing, where the
# setups start closer together than after the SDK builds of a cold cache.
case_cc_parallel_first_run() {
    mkdir -p "$work/cc_parallel" && cd "$work/cc_parallel" || return 1
    export DINO_SDK_PATH='' DINO_HOME=$work/cc_parallel_home
    local i round
    for i in 1 2 3 4 5 6; do echo "int f$i(void) { return $i; }" >"f$i.c"; done
    for round in cold flags; do
        local pids=() failed=0
        [[ $round == flags ]] && rm -rf "$DINO_HOME"/sdk/*/lib/zig-*/*.c
        for i in 1 2 3 4 5 6; do
            dino cc -c "f$i.c" -o "f$i.o" >"log$i" 2>&1 &
            pids+=($!)
        done
        for i in "${pids[@]}"; do wait "$i" || failed=1; done
        ((failed == 0)) || { echo "$round:"; cat log*; return 1; }
        [[ $(cat log* | grep -c 'setting up dino cc') == 1 ]] || { echo "$round:"; cat log*; return 1; }
    done
}

# A Makefile drives dino cc for a foreign target; a second make is a no-op.
case_cc_makefile() {
    single cc_make
    echo 'int add(int a, int b) { return a + b; }' >add.c
    printf '#include <stdio.h>\nint add(int, int);\nint main(void) { printf("%%d\\n", add(2, 3)); return 0; }\n' >main.c
    # shellcheck disable=SC2016 # make's variables, not the shell's
    printf 'app: main.o add.o\n\t$(CC) $^ -o $@\n' >Makefile
    local target=arm format='ARM, EABI5'
    [[ $(uname -s) == Darwin ]] && target=$other format=Mach-O
    make -s CC="dino cc -target $target" >out 2>&1 || { cat out; return 1; }
    file app | grep -q "$format" || { file app; return 1; }
    if [[ $(uname -s) == Linux ]]; then
        local qemu
        qemu=$(command -v qemu-arm || command -v qemu-arm-static) || { echo "no qemu-arm"; return 1; }
        [[ $("$qemu" ./app) == 5 ]] || return 1
    fi
    local again
    again=$(make CC="dino cc -target $target" 2>&1)
    [[ $again == *'up to date'* ]] || { echo "$again"; return 1; }
}

# Windows output gets the UTF-8 manifest, as a project's does, and the name
# -o gives, .exe or not.
case_cc_windows() {
    single cc_windows
    echo 'int main(void) { return 0; }' >main.c
    dino cc -target win64 main.c -o main 2>stderr || { cat stderr; return 1; }
    [[ -f main && ! -e main.exe ]] || { ls; return 1; }
    file main | grep -q 'PE32+' || { file main; return 1; }
    grep -aq 'activeCodePage' main
}

# --test links the test runner and the leak check; dino c++ compiles C++;
# the SDK's portability warnings reach dino cc's builds too.
case_cc_tests_cxx_and_warnings() {
    single cc_more
    printf '#include <utest.h>\nUTEST(a, passes) { ASSERT_TRUE(1); }\nUTEST_MAIN()\n' >ok_test.c
    printf '#include <stdlib.h>\n#include <utest.h>\nvoid *volatile kept;\nUTEST(a, leaks) { kept = malloc(8); }\nUTEST_MAIN()\n' >leak_test.c
    dino cc --test ok_test.c -o ok_test 2>/dev/null || return 1
    ./ok_test >/dev/null || { echo "passing test failed"; return 1; }
    if [[ $(uname -s) == Linux ]]; then
        dino cc --test leak_test.c -o leak_test 2>/dev/null || return 1
        ./leak_test >out 2>&1 && { echo "the leak wasn't caught"; return 1; }
        grep -q 'still live at exit' out || { cat out; return 1; }
    fi
    printf '#include <cstdio>\n#include <string>\nint main() { std::string s = "cxx"; std::puts(s.c_str()); }\n' >m.cpp
    dino c++ m.cpp -o m 2>stderr || { cat stderr; return 1; }
    [[ $(./m) == cxx ]] || return 1
    printf '#include <unistd.h>\nint main(void) { int p[2]; return pipe(p); }\n' >w.c
    dino cc -c w.c -o w.o >out 2>&1 || { cat out; return 1; }
    grep -q "'pipe' is deprecated" out || { cat out; return 1; }
}

# Nothing to compile goes to zig for the target alone; mistakes are usage
# errors.
case_cc_usage() {
    single cc_usage
    [[ $(dino cc -target win64 -dumpmachine 2>/dev/null) == x86_64-unknown-windows-gnu ]] || return 1
    dino cc --help | grep -q 'Usage: dino cc' || return 1
    local cmd code
    for cmd in 'cc' 'cc -target nosuch a.c' 'cc -target'; do
        eval "dino $cmd" >/dev/null 2>&1
        code=$?
        [[ $code == 2 ]] || { echo "dino $cmd: exit $code"; return 1; }
    done
}

# The summary of several targets ends with each one's size, in a column:
# the programs only, not the tests, and a count when there are several.
case_summary_sizes() {
    single summary_sizes
    sum_program a.c
    sum_program b.c
    printf '#include <utest.h>\nUTEST(a, b) { EXPECT_TRUE(1); }\nUTEST_MAIN()\n' >a_test.c
    dino build x86_64 win64 >out 2>&1 || { cat out; return 1; }
    grep -Eq '^    ok       x86_64 +2 programs, [0-9.]+ KiB$' out || { cat out; return 1; }
    grep -Eq '^    ok       win64  +2 programs, [0-9.]+ KiB$' out || { cat out; return 1; }
    # Right-aligned: both lines end in the same column.
    [[ $(grep -E '^    ok ' out | awk '{ print length($0) }' | sort -u | wc -l) == 1 ]] || { cat out; return 1; }
    dino build x86_64 i386 a.c >out 2>&1 || { cat out; return 1; }
    grep -Eq '^    ok       i386   +[0-9.]+ KiB$' out || { cat out; return 1; }
}

# Colors only in a terminal, CLICOLOR_FORCE for logs, and NO_COLOR over
# both: dino's own lines, compiler errors in a build, and dino cc's.
case_color() {
    single color
    sum_program good.c
    printf 'int main(void) { return y; }\n' >bad.c
    local esc=$'\e['
    dino build "$host" "$other" good.c >out 2>&1 || { cat out; return 1; }
    ! grep -qF "$esc" out || { echo "colors in a pipe"; cat -v out; return 1; }
    CLICOLOR_FORCE=1 dino build "$host" "$other" good.c >out 2>&1 || { cat -v out; return 1; }
    grep -qF "${esc}1;34m==>" out || { cat -v out; return 1; }
    grep -qF "    ${esc}32mok${esc}0m " out || { cat -v out; return 1; }
    CLICOLOR_FORCE=1 dino build bad.c >out 2>&1 && { echo "bad.c built"; return 1; }
    grep -qF "${esc}0;1;31merror: " out || { echo "compiler error without color"; cat -v out; return 1; }
    grep -q "use of undeclared identifier 'y'" out || { cat -v out; return 1; }
    CLICOLOR_FORCE=1 dino cc -c bad.c -o bad.o >out 2>&1 && return 1
    grep -qF "${esc}0;1;31merror: " out || { echo "dino cc without color"; cat -v out; return 1; }
    CLICOLOR_FORCE=1 dino doctor >out 2>&1
    grep -qF "[${esc}32m ok ${esc}0m] zig" out || { cat -v out; return 1; }
    CLICOLOR_FORCE=1 dino build nosuch >out 2>&1
    grep -qF "${esc}1;31merror:${esc}0m unknown target" out || { cat -v out; return 1; }
    # NO_COLOR wins, for dino, the compiler and dino cc alike.
    NO_COLOR=1 CLICOLOR_FORCE=1 dino build "$host" bad.c good.c >out 2>&1 && return 1
    NO_COLOR=1 CLICOLOR_FORCE=1 dino cc -c bad.c -o bad.o >>out 2>&1 && return 1
    grep -q "use of undeclared identifier 'y'" out || { cat -v out; return 1; }
    ! grep -qF "$esc" out || { echo "colors with NO_COLOR"; cat -v out; return 1; }
    # Neither starts the build over.
    CLICOLOR_FORCE=1 dino build -v good.c >out 2>&1 || { cat -v out; return 1; }
    ! grep -q 'Configuring' out || { echo "reconfigured"; cat -v out; return 1; }
}

# `dino completions` installs for the shell in SHELL, where that shell looks,
# replaces only its own file, and dino doctor says how things stand.
case_completions_install() {
    local home=$work/completions_home
    rm -rf "$home"
    as() { env -u XDG_DATA_HOME -u XDG_CONFIG_HOME HOME="$home" SHELL="$1" "${@:2}"; }
    as /bin/bash dino completions >out 2>&1 || { cat out; return 1; }
    [[ -f $home/.local/share/bash-completion/completions/dino ]] || { cat out; return 1; }
    as /usr/bin/fish env XDG_CONFIG_HOME="$home/config" dino completions >out 2>&1 || { cat out; return 1; }
    [[ -f $home/config/fish/completions/dino.fish ]] || { cat out; return 1; }
    as /bin/zsh dino completions >out 2>&1 || { cat out; return 1; }
    [[ -f $home/.zfunc/_dino ]] || { cat out; return 1; }
    # shellcheck disable=SC2016
    grep -qF 'fpath=(~/.zfunc $fpath)' out || { cat out; return 1; }
    as /bin/bash dino doctor >out 2>&1
    grep -q '\[ ok \] completions' out || { cat out; return 1; }
    # Again: its own file is replaced; one it didn't write is left alone.
    as /bin/zsh dino completions >out 2>&1 || { cat out; return 1; }
    echo mine >"$home/.zfunc/_dino"
    as /bin/zsh dino completions >out 2>&1 && { echo "replaced a file dino didn't write"; return 1; }
    [[ $(cat "$home/.zfunc/_dino") == mine ]] || return 1
    as /bin/zsh dino doctor >out 2>&1
    grep -q "wasn't written by dino" out || { cat out; return 1; }
    rm "$home/config/fish/completions/dino.fish"
    as /usr/bin/fish env XDG_CONFIG_HOME="$home/config" dino doctor >out 2>&1
    grep -q 'not installed' out || { cat out; return 1; }
    # A shell without completions fails; an unknown name is a usage error.
    as /bin/tcsh dino completions >/dev/null 2>&1
    [[ $? == 1 ]] || return 1
    dino completions pwsh >/dev/null 2>&1
    [[ $? == 2 ]] || return 1
    [[ $(dino completions bash | head -n 1) == "# bash completion for dino"* ]]
}

cases=("$@")
if ((${#cases[@]} == 0)); then
    while read -r c; do cases+=("$c"); done < <(declare -F | sed -n 's/^declare -f case_//p')
fi
failed=0
for c in "${cases[@]}"; do
    (case_"$c") >"$work/log" 2>&1
    rc=$?
    if ((rc == 0)); then
        printf '%-24s ok\n' "$c"
    elif ((rc == 77)); then
        printf '%-24s skipped (Linux only)\n' "$c"
    else
        printf '%-24s FAILED\n' "$c"
        tail -n 20 "$work/log" | sed 's/^/    /'
        failed=1
    fi
done
exit $failed
