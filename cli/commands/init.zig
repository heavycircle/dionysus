const std = @import("std");
const Io = std.Io;
const Ctx = @import("../Ctx.zig");
const Args = @import("../Args.zig");
const build = @import("build.zig");
const cmake = @import("../cmake.zig");
const targets = @import("../targets.zig");
const files = @import("../files.zig");
const libraries = @import("../libraries.zig");
const templates = @import("templates");

pub const usage =
    \\Usage: dino init [directory] [--depends <library>]... [options]
    \\       dino init --library [directory] [options]
    \\       dino init --no-project [file] [options]
    \\
    \\Create a new dino project in <directory> (default: the current directory).
    \\Existing files are never overwritten. The project is named after the
    \\directory, which can't be a name CMake or dino already uses (all, clean,
    \\help, install, package, test, test_main, dino_*, ...).
    \\
    \\In a directory that already has a CMakeLists.txt, only the files it lacks
    \\among .gitignore, .clang-format and .clang-tidy are added.
    \\
    \\Creates:
    \\    CMakeLists.txt         Builds every .c file under src/ and links the SDK
    \\    src/main.c             A hello-world program to start from
    \\    tests/test_main.c      A first test (utest.h); run with `dino test`
    \\    .gitignore             Ignores build output
    \\    .clang-format          The SDK's formatting rules, for clang-format and editors
    \\    .clang-tidy            The SDK's clang-tidy checks, for clangd and clang-tidy
    \\    compile_commands.json  For clangd and other editors; init configures the
    \\                           project for this machine so it exists before the
    \\                           first build
    \\
    \\With --library, writes an organization library instead (see
    \\docs/guide/libraries.md): CMakeLists.txt defines the static library
    \\<name> with the alias <name>::<name>, include/<name>/<name>.h is its public
    \\header, src/<name>.c its code and tests/test_<name>.c its first test, which
    \\exists only when the library itself is tested. Its .clang-format sorts
    \\<name/...> includes into a block of their own. Projects link it once its
    \\directory is listed in DINO_LIBRARY_PATH.
    \\
    \\With --depends, the program links an organization library (see
    \\docs/guide/libraries.md): its dino_library() target, by the alias when it
    \\has one. <library> is either the name of a directory in DINO_LIBRARY_PATH,
    \\or a path with a '/' in it (./my_lib, ../my_lib), which CMakeLists.txt
    \\then adds to DINO_LIBRARY_PATH itself, relative to the project, so the
    \\project builds without the variable. Give it once per library. The
    \\project's .clang-format sorts the libraries' includes into a block of
    \\their own.
    \\
    \\With --no-project, writes a single source file instead (default: main.c;
    \\.c is added to a name without an extension, and a missing folder is
    \\created), for `dino run main.c` and the rest of single-file mode (see
    \\`dino help build`). .clang-format and .clang-tidy are added only when the
    \\folder and the folders above it have none, and compile_commands.json
    \\covers every C and C++ file in the folder.
    \\
    \\With --test too, also writes <name>_test.c, which includes the file with
    \\its main() renamed, so the tests can call its functions; `dino test`
    \\runs it. For a file that exists already, only the test is added.
    \\
    \\Options:
    \\    --library           Write a library for DINO_LIBRARY_PATH, not a program
    \\    --depends <lib>     Link an organization library: a name or a path
    \\    --no-project        Write a single source file, not a project
    \\    --test              With --no-project: also write a test for the file
    \\    --no-configure      Only write the files; don't run CMake
    \\    -C <dir>            Work from <dir>: <directory> is relative to it
    \\    -h, --help          Show this message
    \\
;

/// {0s} the name, {1s} what goes before project(), {2s} the libraries it links.
const cmake_template =
    \\cmake_minimum_required(VERSION 3.20)
    \\{1s}project({0s} C)
    \\
    \\file(GLOB_RECURSE SOURCES CONFIGURE_DEPENDS src/*.c)
    \\
    \\# dino_executable() is add_executable() plus linking the dino SDK (dino_core, dino_util).
    \\dino_executable({0s} ${{SOURCES}})
    \\target_include_directories({0s} PRIVATE src)
    \\{2s}
    \\# Every tests/test_*.c is a test executable (utest.h); `dino test` runs them.
    \\dino_tests()
    \\
;

const test_template =
    \\#include <utest.h>
    \\
    \\#include <dino/core/network.h>
    \\
    \\UTEST(app, creates_a_socket)
    \\{{
    \\    dino_socket_t s = dino_socket_create(AF_INET, SOCK_STREAM, 0);
    \\    EXPECT_NE(DINO_INVALID_SOCKET, s);
    \\    dino_socket_close(s);
    \\}}
    \\
    \\UTEST_MAIN()
    \\
;

const main_template =
    \\#include <stdio.h>
    \\
    \\int main(void)
    \\{{
    \\    puts("Hello from {0s}!");
    \\    return 0;
    \\}}
    \\
;

/// main_template with the greeting in a function, for the test to call.
const testable_main_template =
    \\#include <stdio.h>
    \\
    \\static const char *greeting(void)
    \\{{
    \\    return "Hello from {0s}!";
    \\}}
    \\
    \\int main(void)
    \\{{
    \\    puts(greeting());
    \\    return 0;
    \\}}
    \\
;

/// A test for a single file: {0s} the file, {1s} the tests.
/// The file's main() is renamed, so the one UTEST_MAIN() defines is the
/// program's and the tests can call the file's functions, static ones too.
const single_test_template =
    \\#include <utest.h>
    \\
    \\// {0s} with its main() renamed, so that UTEST_MAIN() below is this
    \\// program's: the tests can call {0s}'s functions, static ones too.
    \\#define main solution_main
    \\#include "{0s}"
    \\#undef main
    \\
    \\{1s}
    \\
    \\UTEST_MAIN()
    \\
;

const greeting_test =
    \\UTEST({0s}, greets)
    \\{{
    \\    EXPECT_STREQ("Hello from {1s}!", greeting());
    \\}}
;

/// For a file dino didn't write: what to call is the user's to fill in. Take
/// strings rather than a FILE *: fmemopen, which would make one from a string,
/// doesn't exist on Windows.
const placeholder_test =
    \\UTEST({0s}, works)
    \\{{
    \\    // Replace with calls to {1s}'s functions, passing input as a string, e.g.
    \\    //     EXPECT_EQ(6, solve("1\n2\n3\n"));
    \\    EXPECT_TRUE(1);
    \\}}
;

const library_cmake_template =
    \\cmake_minimum_required(VERSION 3.20)
    \\project({0s} C)
    \\
    \\dino_require_sdk(1.3)
    \\
    \\file(GLOB_RECURSE SOURCES CONFIGURE_DEPENDS src/*.c)
    \\
    \\# A static library; include/ is its public headers. Projects that list this
    \\# directory in DINO_LIBRARY_PATH link it by the alias, e.g.
    \\#     target_link_libraries(app PRIVATE {0s}::{0s})
    \\# Rename the alias to your organization's namespace (acme::log) as you like.
    \\# Link dino_util PUBLIC once a header in include/ includes an SDK header.
    \\dino_library({0s} ALIAS {0s}::{0s} SOURCES ${{SOURCES}} LINK PRIVATE dino_util)
    \\
    \\# Every tests/test_*.c is a test executable (utest.h); `dino test` runs them.
    \\# With LIBRARIES they exist only when this library is the project being
    \\# tested, so they can't clash with the tests of the projects that link it.
    \\dino_tests(LIBRARIES {0s}::{0s})
    \\
;

/// {0s} the library's name as a C identifier, {1s} the header guard.
const library_header_template =
    \\#ifndef {1s}
    \\#define {1s}
    \\
    \\// An example to replace with the library's own functions.
    \\const char *{0s}_greeting(void);
    \\
    \\#endif
    \\
;

const library_source_template =
    \\#include <{0s}/{0s}.h>
    \\
    \\const char *{1s}_greeting(void)
    \\{{
    \\    return "Hello from {0s}!";
    \\}}
    \\
;

const library_test_template =
    \\#include <utest.h>
    \\
    \\#include <{0s}/{0s}.h>
    \\
    \\UTEST({1s}, greets)
    \\{{
    \\    EXPECT_STREQ("Hello from {0s}!", {1s}_greeting());
    \\}}
    \\
    \\UTEST_MAIN()
    \\
;

/// A file init writes, at `path` under the directory. `source` is one that an
/// existing project's CMakeLists.txt would compile, so it's written only into a new one.
const Output = struct { path: []const u8, data: []const u8, source: bool = false };

const gitignore_template =
    \\build/
    \\compile_commands.json
    \\
;

pub fn main(ctx: *Ctx, raw: []const []const u8) Ctx.Error!u8 {
    var args: Args = .{ .items = raw };
    var dir: ?[]const u8 = null;
    var base: ?[]const u8 = null;
    var configure = true;
    var no_project = false;
    var with_test = false;
    var library = false;
    var depends: std.ArrayList([]const u8) = .empty;
    while (args.next()) |arg| {
        if (Args.isHelp(arg)) {
            ctx.print("{s}", .{usage});
            return 0;
        } else if (std.mem.eql(u8, arg, "--no-configure")) {
            configure = false;
        } else if (std.mem.eql(u8, arg, "--no-project")) {
            no_project = true;
        } else if (std.mem.eql(u8, arg, "--library")) {
            library = true;
        } else if (std.mem.eql(u8, arg, "--test")) {
            with_test = true;
        } else if (try args.value(ctx, arg, &.{"--depends"})) |v| {
            depends.append(ctx.arena, v) catch @panic("OOM");
        } else if (try args.value(ctx, arg, &.{"-C"})) |v| {
            base = v;
        } else if (std.mem.startsWith(u8, arg, "-")) {
            return ctx.usage("unknown option '{s}'\n\n{s}", .{ arg, usage });
        } else if (dir != null) {
            return ctx.usage("`dino init` takes a single directory (or with --no-project, a single file)", .{});
        } else if (arg.len == 0) {
            return ctx.usage("the directory for `dino init` is empty", .{});
        } else {
            dir = arg;
        }
    }
    // DINO_LIBRARY_PATH takes directories with a CMakeLists.txt, and single-file
    // mode only builds programs: a one-file library could be neither.
    if (depends.items.len != 0 and (library or no_project)) {
        return ctx.usage("--depends goes with a program project; a library links others in its dino_library(... LINK ...)", .{});
    }
    if (library and no_project) return ctx.usage("--library writes a project directory, so it can't go with --no-project", .{});
    if (with_test and !no_project) return ctx.usage("--test goes with --no-project: a project has tests/ already", .{});
    if (no_project) return singleFile(ctx, dir, base, configure, with_test);
    // -C as in the other commands and in git and make: an absolute directory
    // is not moved under it.
    const root = if (dir) |d|
        (if (base != null and !std.fs.path.isAbsolute(d)) ctx.join(&.{ base.?, d }) else d)
    else
        base orelse ".";
    const cwd = Io.Dir.cwd();
    // Named before anything is created, so a refused name leaves nothing behind.
    const here = cwd.realPathFileAlloc(ctx.io, ".", ctx.arena) catch |e|
        return ctx.fail("resolving the current directory: {t}", .{e});
    const abs = std.fs.path.resolve(ctx.arena, &.{ here, root }) catch @panic("OOM");
    const name = projectName(ctx.arena, std.fs.path.basename(abs));
    // A directory that has a CMakeLists.txt is a project already: it keeps its
    // name, whatever that is, and gets no second main() or sample test, which
    // its own CMakeLists.txt would pick up. Only the tooling files are added.
    const is_new = !ctx.exists(ctx.join(&.{ root, "CMakeLists.txt" }));
    if (!is_new and depends.items.len != 0) {
        return ctx.usage("{s} has a CMakeLists.txt already, which init doesn't change: link the library there with target_link_libraries()", .{if (std.mem.eql(u8, root, ".")) "this directory" else root});
    }
    if (is_new and isReserved(name)) {
        return ctx.usage("'{s}' can't be a project name: CMake or dino already has a target by that name; use a directory with another name", .{name});
    }
    var before_project: std.ArrayList(u8) = .empty;
    var links: std.ArrayList(u8) = .empty;
    var prefixes: std.ArrayList([]const u8) = .empty;
    for (depends.items) |dep| {
        const found = try dependency(ctx, dep, base, here, abs);
        includePrefixes(ctx, found.dir, &prefixes);
        if (found.relative) |rel| {
            if (before_project.items.len == 0) before_project.appendSlice(ctx.arena,
                \\
                \\# Libraries next to this project, built and linked like those in
                \\# DINO_LIBRARY_PATH; before project(), where dino adds them.
                \\
            ) catch @panic("OOM");
            before_project.print(ctx.arena, "list(APPEND DINO_LIBRARY_PATH \"${{CMAKE_CURRENT_SOURCE_DIR}}/{s}\")\n", .{rel}) catch @panic("OOM");
        }
        links.print(ctx.arena, " {s}", .{found.target}) catch @panic("OOM");
    }
    if (before_project.items.len != 0) before_project.append(ctx.arena, '\n') catch @panic("OOM");
    const link_block = if (links.items.len == 0)
        ctx.sprint("# Libraries listed in DINO_LIBRARY_PATH are linked by target name, e.g.\n# target_link_libraries({s} PRIVATE org::config)\n", .{name})
    else
        ctx.sprint("target_link_libraries({s} PRIVATE{s})\n", .{ name, links.items });

    // Before any file: a failure here must not leave a CMakeLists.txt behind,
    // which would make the next attempt take this for an existing project.
    if (is_new) {
        const dirs = [_][]const u8{ "src", "tests", ctx.join(&.{ "include", name }) };
        for (dirs[0..if (library) dirs.len else 2]) |sub| {
            const path = ctx.join(&.{ root, sub });
            cwd.createDirPath(ctx.io, path) catch |e| return ctx.fail("creating {s}: {t}", .{ path, e });
        }
    }

    const tooling = [_]Output{
        .{ .path = ".gitignore", .data = gitignore_template },
        .{ .path = ".clang-format", .data = if (library)
            withIncludeBlock(ctx.arena, "This library's own headers", &.{name})
        else if (prefixes.items.len != 0)
            withIncludeBlock(ctx.arena, "The libraries this program links", prefixes.items)
        else
            templates.clang_format },
        .{ .path = ".clang-tidy", .data = templates.clang_tidy },
    };
    const outputs = std.mem.concat(ctx.arena, Output, &.{ if (library) &libraryFiles(ctx, name) else &.{
        .{ .path = "CMakeLists.txt", .data = ctx.sprint(cmake_template, .{ name, before_project.items, link_block }) },
        .{ .path = "src/main.c", .data = ctx.sprint(main_template, .{name}), .source = true },
        .{ .path = "tests/test_main.c", .data = ctx.sprint(test_template, .{}), .source = true },
    }, &tooling }) catch @panic("OOM");
    for (outputs) |file| {
        const dest = ctx.join(&.{ root, file.path });
        if (ctx.exists(dest)) {
            ctx.print("    exists   {s}\n", .{dest});
            continue;
        }
        if (file.source and !is_new) {
            ctx.print("    skipped  {s} (the project already exists)\n", .{dest});
            continue;
        }
        cwd.writeFile(ctx.io, .{ .sub_path = dest, .data = file.data, .flags = .{ .exclusive = true } }) catch |e| switch (e) {
            // Something is there that exists() can't see through: a symbolic
            // link to a file that is gone.
            error.PathAlreadyExists => {
                ctx.print("    exists   {s}\n", .{dest});
                continue;
            },
            else => return ctx.fail("writing {s}: {t}", .{ dest, e }),
        };
        ctx.print("    created  {s}\n", .{dest});
    }

    const status: u8 = if (configure) try configureHost(ctx, root, null) else 0;

    ctx.print("\nNext:\n", .{});
    if (!std.mem.eql(u8, root, ".")) ctx.print("    {s}\n", .{cmake.commandLine(ctx, &.{ "cd", root })});
    if (library) {
        ctx.print("    dino test         # build and run tests/\n", .{});
        ctx.print("    dino build --all  # build for every target\n", .{});
        ctx.print("\nAdd {s} to DINO_LIBRARY_PATH; projects then link it with\n", .{abs});
        ctx.print("    target_link_libraries(<program> PRIVATE {s}::{s})\n", .{ name, name });
        return status;
    }
    ctx.print("    dino build        # build for this machine\n", .{});
    ctx.print("    dino run          # build and run\n", .{});
    ctx.print("    dino build --all  # build for every target\n", .{});
    ctx.print("    dino test         # build and run tests/\n", .{});
    return status;
}

fn libraryFiles(ctx: *Ctx, name: []const u8) [4]Output {
    const ident = identifier(ctx.arena, name);
    const guard = ctx.sprint("{s}_H", .{std.ascii.allocUpperString(ctx.arena, ident) catch @panic("OOM")});
    return .{
        .{ .path = "CMakeLists.txt", .data = ctx.sprint(library_cmake_template, .{name}) },
        .{ .path = ctx.sprint("include/{s}/{s}.h", .{ name, name }), .data = ctx.sprint(library_header_template, .{ ident, guard }), .source = true },
        .{ .path = ctx.sprint("src/{s}.c", .{name}), .data = ctx.sprint(library_source_template, .{ name, ident }), .source = true },
        .{ .path = ctx.sprint("tests/test_{s}.c", .{name}), .data = ctx.sprint(library_test_template, .{ name, ident }), .source = true },
    };
}

/// The catch-all for angle-bracket includes, the system headers' block.
const system_category = "  - Regex: '^<'\n";

/// The SDK's .clang-format with a block of its own for `<prefix/...>` includes,
/// after the SDK's: otherwise library headers sort among the system headers.
fn withIncludeBlock(arena: std.mem.Allocator, what: []const u8, prefixes: []const []const u8) []const u8 {
    const alternatives = std.mem.join(arena, "|", prefixes) catch @panic("OOM");
    const pattern = if (prefixes.len == 1) alternatives else std.fmt.allocPrint(arena, "({s})", .{alternatives}) catch @panic("OOM");
    const own = std.fmt.allocPrint(arena, "  # {s}, after the SDK's.\n  - Regex: '^<{s}/'\n    Priority: 6\n", .{ what, pattern }) catch @panic("OOM");
    return std.mem.replaceOwned(u8, arena, templates.clang_format, system_category, std.mem.concat(arena, u8, &.{ own, system_category }) catch @panic("OOM")) catch @panic("OOM");
}

test withIncludeBlock {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    try std.testing.expectEqual(1, std.mem.count(u8, templates.clang_format, system_category));
    const one = withIncludeBlock(a, "Own", &.{"acme_log"});
    try std.testing.expect(std.mem.indexOf(u8, one, "  # Own, after the SDK's.\n  - Regex: '^<acme_log/'\n    Priority: 6\n" ++ system_category) != null);
    const two = withIncludeBlock(a, "Linked", &.{ "acme_log", "acme_proto" });
    try std.testing.expect(std.mem.indexOf(u8, two, "  - Regex: '^<(acme_log|acme_proto)/'\n") != null);
}

/// Adds each directory under `dir`/include to `out`: the `<prefix/...>` its
/// headers are included by, under the dino_library() convention.
fn includePrefixes(ctx: *Ctx, dir: []const u8, out: *std.ArrayList([]const u8)) void {
    var include = Io.Dir.cwd().openDir(ctx.io, ctx.join(&.{ dir, "include" }), .{ .iterate = true }) catch return;
    defer include.close(ctx.io);
    var it = include.iterate();
    while (it.next(ctx.io) catch null) |entry| {
        if (entry.kind == .directory) out.append(ctx.arena, ctx.arena.dupe(u8, entry.name) catch @panic("OOM")) catch @panic("OOM");
    }
}

const Dependency = struct {
    /// What the program links: the library's dino_library() alias, or its name.
    target: []const u8,
    /// From the project to a library given by path, with '/'; null for one
    /// found in DINO_LIBRARY_PATH.
    relative: ?[]const u8,
    /// The library's directory, absolute.
    dir: []const u8,
};

/// `arg` with a '/' (or on Windows a '\\') is a library's directory, relative to
/// -C's `base` like the project's; otherwise the name of a DINO_LIBRARY_PATH
/// directory. `here` is the current directory and `project` the project's,
/// both absolute.
fn dependency(ctx: *Ctx, arg: []const u8, base: ?[]const u8, here: []const u8, project: []const u8) Ctx.Error!Dependency {
    const is_path = std.mem.indexOfAny(u8, arg, if (@import("builtin").os.tag == .windows) "/\\" else "/") != null;
    const dir = if (is_path) blk: {
        // Resolved as text first: -C's directory may not exist yet.
        const given = std.fs.path.resolve(ctx.arena, &.{ here, base orelse ".", arg }) catch @panic("OOM");
        break :blk Io.Dir.cwd().realPathFileAlloc(ctx.io, given, ctx.arena) catch
            return ctx.usage("--depends {s}: no such directory", .{arg});
    } else blk: {
        const registered = try libraries.resolve(ctx);
        for (registered) |path| {
            if (std.mem.eql(u8, std.fs.path.basename(path), arg)) break :blk path;
        }
        return ctx.usage("--depends {s}: no directory of that name in {s}; give a path to it instead, such as ./{s}", .{ arg, libraries.env_var, arg });
    };
    const text = Io.Dir.cwd().readFileAlloc(ctx.io, ctx.join(&.{ dir, "CMakeLists.txt" }), ctx.arena, .limited(1 << 20)) catch
        return ctx.usage("--depends {s}: {s} has no CMakeLists.txt", .{ arg, dir });
    const targets_found = libraryTargets(ctx.arena, text);
    if (targets_found.len != 1) {
        return ctx.usage("--depends {s}: {s}/CMakeLists.txt has {d} dino_library() calls, so which target to link isn't clear; link it with target_link_libraries() yourself", .{ arg, dir, targets_found.len });
    }
    if (!is_path) return .{ .target = targets_found[0], .relative = null, .dir = dir };
    const rel = std.fs.path.relativeAlloc(ctx.arena, here, null, project, dir) catch @panic("OOM");
    std.mem.replaceScalar(u8, rel, '\\', '/');
    return .{ .target = targets_found[0], .relative = rel, .dir = dir };
}

/// The target of each dino_library() call in a CMakeLists.txt: its ALIAS when
/// it has one, else its name. Comments are skipped; arguments are taken as
/// written, so a variable stays a variable.
fn libraryTargets(arena: std.mem.Allocator, text: []const u8) []const []const u8 {
    var code: std.ArrayList(u8) = .empty;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        code.appendSlice(arena, line[0 .. std.mem.indexOfScalar(u8, line, '#') orelse line.len]) catch @panic("OOM");
        code.append(arena, '\n') catch @panic("OOM");
    }
    var found: std.ArrayList([]const u8) = .empty;
    var rest = code.items;
    while (std.mem.indexOf(u8, rest, "dino_library(")) |at| {
        // Not the end of a longer name, such as my_dino_library(.
        const whole = at == 0 or !(std.ascii.isAlphanumeric(rest[at - 1]) or rest[at - 1] == '_');
        rest = rest[at + "dino_library(".len ..];
        if (!whole) continue;
        const args = rest[0 .. std.mem.indexOfScalar(u8, rest, ')') orelse rest.len];
        var tokens = std.mem.tokenizeAny(u8, args, " \t\r\n");
        const name = tokens.next() orelse continue;
        var target = name;
        while (tokens.next()) |t| {
            if (std.mem.eql(u8, t, "ALIAS")) {
                target = tokens.next() orelse name;
                break;
            }
        }
        found.append(arena, target) catch @panic("OOM");
    }
    return found.items;
}

test libraryTargets {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const one = libraryTargets(a,
        \\project(Org C)
        \\# dino_library(old ALIAS old::old)
        \\dino_library(org_config
        \\    ALIAS org::config SOURCES src/config.c LINK PUBLIC dino_util)
        \\my_dino_library(other)
    );
    try std.testing.expectEqual(1, one.len);
    try std.testing.expectEqualStrings("org::config", one[0]);
    const plain = libraryTargets(a, "dino_library(acme_log SOURCES a.c)\ndino_library(acme_proto INTERFACE)\n");
    try std.testing.expectEqual(2, plain.len);
    try std.testing.expectEqualStrings("acme_log", plain[0]);
    try std.testing.expectEqual(0, libraryTargets(a, "add_library(x STATIC x.c)\n").len);
}

/// A missing toolchain only skips this step: the files are still a valid
/// project, and `dino build` reports the missing tool when it's needed.
fn configureHost(ctx: *Ctx, root: []const u8, folder: ?files.Folder) Ctx.Error!u8 {
    for (build.required_tools) |tool| {
        if (ctx.findProgram(tool) == null) {
            ctx.warn("{s} not found, skipping configure; compile_commands.json appears after the first `dino build`", .{tool});
            return 0;
        }
    }
    const host = targets.host() orelse {
        ctx.warn("no default target for this host, skipping configure", .{});
        return 0;
    };
    ctx.step("configuring for {s} ({s})", .{ host.name, host.triple });
    // An error it has already reported (a bad DINO_LIBRARY_PATH entry, say)
    // is the same outcome: the project is there, the configure step isn't.
    const configured = build.configureOnly(ctx, .{ .project = root, .targets = &.{host}, .folder = folder }) catch false;
    if (!configured) {
        ctx.errorMessage("files were created, but configuring failed (see above)", .{});
        return 1;
    }
    // A configure that worked may still have written none to export.
    const compdb = inFolder(ctx, root, "compile_commands.json");
    if (ctx.exists(compdb)) ctx.print("    created  {s}\n", .{compdb});
    return 0;
}

/// `dino init --no-project [file]`: one source file, the editor's config files
/// if no folder above has them, and compile_commands.json for the folder.
fn singleFile(ctx: *Ctx, arg: ?[]const u8, base: ?[]const u8, configure: bool, with_test: bool) Ctx.Error!u8 {
    const given = arg orelse "main.c";
    var path = if (base != null and !std.fs.path.isAbsolute(given)) ctx.join(&.{ base.?, given }) else given;
    if (std.mem.endsWith(u8, path, "/") or std.mem.endsWith(u8, path, std.fs.path.sep_str) or isDirectory(ctx, path)) {
        path = ctx.join(&.{ path, "main.c" });
    } else if (std.fs.path.extension(std.fs.path.basename(path)).len == 0) {
        path = ctx.sprint("{s}.c", .{path});
    } else if (!files.isSource(path)) {
        return ctx.usage("'{s}' isn't a C or C++ file (.c, .cc, .cpp or .cxx)", .{given});
    }
    const file = std.fs.path.basename(path);
    const stem = file[0 .. file.len - std.fs.path.extension(file).len];
    const name = files.targetName(ctx.arena, stem);
    if (files.isReserved(name)) {
        return ctx.usage("'{s}' can't be a program name: CMake or dino already has a target by that name; pick another file name", .{name});
    }
    const ext = std.fs.path.extension(file);
    const test_file = ctx.sprint("{s}_test{s}", .{ stem, ext });
    if (with_test and (std.mem.startsWith(u8, stem, "test_") or std.mem.endsWith(u8, stem, "_test"))) {
        return ctx.usage("{s} is a test file already; --test writes the test for a program", .{file});
    }
    const folder = std.fs.path.dirname(path) orelse ".";
    if (ctx.exists(ctx.join(&.{ folder, "CMakeLists.txt" }))) {
        return ctx.fail("{s} has a CMakeLists.txt, so it's a project: add the file to its sources, or use another folder", .{if (std.mem.eql(u8, folder, ".")) "this folder" else folder});
    }
    const cwd = Io.Dir.cwd();
    // Resolved before anything is created: the folder may not exist yet.
    const here = cwd.realPathFileAlloc(ctx.io, ".", ctx.arena) catch |e|
        return ctx.fail("resolving the current directory: {t}", .{e});
    const abs = std.fs.path.resolve(ctx.arena, &.{ here, folder }) catch @panic("OOM");
    if (files.enclosingProject(ctx, abs)) |root| {
        return ctx.fail("{s} is inside the project in {s}: add the file to that project, or use a folder outside it", .{ if (std.mem.eql(u8, folder, ".")) "this folder" else folder, root });
    }
    cwd.createDirPath(ctx.io, folder) catch |e| return ctx.fail("creating {s}: {t}", .{ folder, e });
    const source = if (with_test) ctx.sprint(testable_main_template, .{name}) else ctx.sprint(main_template, .{name});
    const new_source = try create(ctx, path, source);
    if (with_test) {
        const group = identifier(ctx.arena, stem);
        // Only a file written just now is known to have greeting().
        const body = if (new_source) ctx.sprint(greeting_test, .{ group, name }) else ctx.sprint(placeholder_test, .{ group, file });
        _ = try create(ctx, inFolder(ctx, folder, test_file), ctx.sprint(single_test_template, .{ file, body }));
    }

    // clang-format and clang-tidy use the nearest one up the tree, so one
    // written here would hide a repository's own.
    for ([_]struct { []const u8, []const u8 }{ .{ ".clang-format", templates.clang_format }, .{ ".clang-tidy", templates.clang_tidy } }) |config| {
        if (nearest(ctx, abs, config[0])) |found| {
            ctx.print("    uses     {s}\n", .{found});
        } else {
            _ = try create(ctx, inFolder(ctx, folder, config[0]), config[1]);
        }
    }

    var status: u8 = 0;
    if (configure) {
        const sel = try files.resolve(ctx, folder, false, &.{});
        status = try configureHost(ctx, folder, if (sel) |s| s.folder else null);
    }

    const shown = if (std.mem.eql(u8, folder, ".")) file else path;
    ctx.print("\nNext:\n", .{});
    ctx.print("    dino run {s}        # build and run for this machine\n", .{shown});
    ctx.print("    dino run win64 {s}  # the same under wine\n", .{shown});
    ctx.print("    dino build --all {s}\n", .{shown});
    if (with_test) ctx.print("    dino test {s}\n", .{inFolder(ctx, folder, test_file)});
    ctx.print("\nIf you use git, ignore build/ and compile_commands.json (and clangd's .cache/).\n", .{});
    return status;
}

/// A path to show: `name` in the current folder, not `./name`.
fn inFolder(ctx: *Ctx, folder: []const u8, name: []const u8) []const u8 {
    return if (std.mem.eql(u8, folder, ".")) name else ctx.join(&.{ folder, name });
}

fn isDirectory(ctx: *Ctx, path: []const u8) bool {
    const stat = Io.Dir.cwd().statFile(ctx.io, path, .{}) catch return false;
    return stat.kind == .directory;
}

/// `name` in `dir` or the closest folder above it that has one.
fn nearest(ctx: *Ctx, dir: []const u8, name: []const u8) ?[]const u8 {
    var current: ?[]const u8 = dir;
    while (current) |d| : (current = std.fs.path.dirname(d)) {
        const candidate = ctx.join(&.{ d, name });
        if (ctx.exists(candidate)) return candidate;
    }
    return null;
}

/// Writes a new file; one that exists is left as it is. True when written.
fn create(ctx: *Ctx, dest: []const u8, data: []const u8) Ctx.Error!bool {
    Io.Dir.cwd().writeFile(ctx.io, .{ .sub_path = dest, .data = data, .flags = .{ .exclusive = true } }) catch |e| switch (e) {
        error.PathAlreadyExists => {
            ctx.print("    exists   {s}\n", .{dest});
            return false;
        },
        else => return ctx.fail("writing {s}: {t}", .{ dest, e }),
    };
    ctx.print("    created  {s}\n", .{dest});
    return true;
}

/// A C identifier for UTEST's group name: what files.targetName keeps but a
/// name can't hold (`-`) becomes `_`, and a leading digit gets one before it.
fn identifier(arena: std.mem.Allocator, stem: []const u8) []const u8 {
    var out: std.ArrayList(u8) = .empty;
    if (stem.len == 0 or std.ascii.isDigit(stem[0])) out.append(arena, '_') catch @panic("OOM");
    for (stem) |c| out.append(arena, if (std.ascii.isAlphanumeric(c)) c else '_') catch @panic("OOM");
    return out.items;
}

test identifier {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    try std.testing.expectEqualStrings("day01", identifier(a, "day01"));
    try std.testing.expectEqualStrings("day_01", identifier(a, "day-01"));
    try std.testing.expectEqualStrings("_01", identifier(a, "01"));
    try std.testing.expectEqualStrings("day_1", identifier(a, "day 1"));
}

/// The directory name as a target: files.targetName. CMake would also take
/// `.` and `+` in a target name, but the name is the program's file name too.
fn projectName(arena: std.mem.Allocator, base: []const u8) []const u8 {
    return files.targetName(arena, base);
}

/// files.reserved, and the test target the generated CMakeLists.txt adds.
fn isReserved(name: []const u8) bool {
    return files.isReserved(name) or std.mem.eql(u8, name, "test_main");
}

test isReserved {
    try std.testing.expect(isReserved("test"));
    try std.testing.expect(isReserved("dino_core"));
    try std.testing.expect(isReserved("ZERO_CHECK"));
    try std.testing.expect(isReserved("preinstall"));
    try std.testing.expect(isReserved("_dino_libs"));
    try std.testing.expect(isReserved("test_main"));
    try std.testing.expect(!isReserved("testing"));
    try std.testing.expect(!isReserved("dino"));
}

test projectName {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    try std.testing.expectEqualStrings("hello", projectName(arena, "hello"));
    try std.testing.expectEqualStrings("my_app-2", projectName(arena, "my app-2"));
    try std.testing.expectEqualStrings("app", projectName(arena, ""));
}

test "the .clang-format for projects has no key that needs clang-format 19" {
    try std.testing.expect(std.mem.indexOf(u8, templates.clang_format, "MainIncludeChar") == null);
    try std.testing.expect(std.mem.indexOf(u8, templates.clang_format, "SDK only") == null);
    // The rest is there, to the last line.
    try std.testing.expect(std.mem.startsWith(u8, templates.clang_format, "BasedOnStyle: WebKit\n"));
    try std.testing.expect(std.mem.indexOf(u8, templates.clang_format, "\nIncludeIsMainRegex:") != null);
    try std.testing.expect(std.mem.endsWith(u8, templates.clang_format, "    Priority: 1\n"));
}
