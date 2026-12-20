//! CMake writes every compile_commands.json entry as `zig cc -target <t> ...`.
//! Clang tools can't parse that: they take `zig` as the compiler and `cc` as
//! an input file, then fall back to the host's own libc headers. The copy dino
//! puts at the project root is rewritten into a plain clang command line that
//! names the target's real musl/MinGW headers, so clangd and clang-tidy see
//! exactly what the build compiles, Windows-only code included.
const std = @import("std");
const builtin = @import("builtin");
const Io = std.Io;
const Ctx = @import("Ctx.zig");
const zig = @import("zig.zig");

/// What `zig cc -###` adds for a target on top of the user's flags.
pub const Probe = struct {
    triple: []const u8,
    flags: []const []const u8,
};

const Entry = struct {
    directory: []const u8,
    file: []const u8,
    command: ?[]const u8 = null,
    arguments: ?[]const []const u8 = null,
    output: ?[]const u8 = null,
};

const OutEntry = struct {
    directory: []const u8,
    file: []const u8,
    arguments: []const []const u8,
    output: ?[]const u8,
};

/// Writes `src` to `dest`, rewritten for clang tools. Entries that aren't a
/// zig compile (a resource compiler, an assembler) are kept as they are. Falls
/// back to a plain copy if the database can't be read or zig can't be probed,
/// so the build never fails over editor support.
///
/// Every rewritten entry can also find the SDK's utest.h (`sdk`/testing), not
/// only those of test targets: a file the database doesn't list yet, such as
/// a test written since the last build, gets the flags of a neighbor, which
/// may be a program's. Only what the editor sees changes; a program that
/// includes utest.h still fails to build.
pub fn write(ctx: *Ctx, src: []const u8, dest: []const u8, target: []const u8, sdk: []const u8) void {
    const cwd = Io.Dir.cwd();
    const rewritten = rewriteFile(ctx, src, dest, target, sdk) catch |e| {
        ctx.warn("compile_commands.json not rewritten for clang tools ({t}); copying it as is", .{e});
        cwd.copyFile(src, cwd, dest, ctx.io, .{}) catch |ce|
            ctx.warn("could not copy compile_commands.json: {t}", .{ce});
        return;
    };
    cwd.writeFile(ctx.io, .{ .sub_path = dest, .data = rewritten }) catch |e|
        ctx.warn("could not write {s}: {t}", .{ dest, e });
}

const RewriteError = error{ UnreadableDatabase, ProbeFailed } || std.mem.Allocator.Error;

fn rewriteFile(ctx: *Ctx, src: []const u8, dest: []const u8, target: []const u8, sdk: []const u8) RewriteError![]const u8 {
    const bytes = Io.Dir.cwd().readFileAlloc(ctx.io, src, ctx.arena, .limited(64 << 20)) catch
        return error.UnreadableDatabase;
    const entries = std.json.parseFromSliceLeaky([]Entry, ctx.arena, bytes, .{ .ignore_unknown_fields = true }) catch
        return error.UnreadableDatabase;
    if (entries.len == 0) return bytes;

    // C and C++ need their own probe: only `zig c++` adds libc++'s headers.
    var probes: std.EnumArray(Driver, ?Probe) = .initFill(null);
    const out = try ctx.arena.alloc(OutEntry, entries.len);
    for (entries, out) |entry, *o| {
        const args = entry.arguments orelse if (entry.command) |command|
            if (builtin.os.tag == .windows) try splitWindowsCommand(ctx.arena, command) else try splitCommand(ctx.arena, command)
        else
            return error.UnreadableDatabase;
        o.* = .{ .directory = entry.directory, .file = entry.file, .arguments = args, .output = entry.output };
        const compile = zigCompile(args) orelse continue;
        const probe = probes.get(compile.driver) orelse withTesting(ctx.arena, try probeZig(ctx, target, compile.driver), sdk);
        probes.set(compile.driver, probe);
        o.arguments = try rewriteArgs(ctx.arena, args, probe);
    }
    const base = indexBase(out) orelse return stringify(ctx.arena, out);
    const toolchain = if (probes.get(.cc)) |probe| includeDirs(ctx.arena, probe.flags) else &.{};
    // src is <build root>/<target>/compile_commands.json, dest is at the project's root.
    const build_root = std.fs.path.dirname(std.fs.path.dirname(src) orelse ".") orelse ".";
    const index = writeSdkIndex(ctx, build_root, std.fs.path.dirname(dest) orelse ".", sdk, includeDirs(ctx.arena, out[base].arguments), toolchain) orelse
        return stringify(ctx.arena, out);
    return stringify(ctx.arena, try withSdkIndex(ctx.arena, out, base, index, sdk));
}

fn stringify(arena: std.mem.Allocator, all: []const OutEntry) RewriteError![]const u8 {
    return std.json.Stringify.valueAlloc(arena, all, .{ .whitespace = .indent_2, .emit_null_optional_fields = false });
}

/// clangd indexes only the files under the project, so a function that no
/// project file includes yet is unknown to it, and it can't offer the include
/// a portability warning's quick fix or a completion needs. This file in the
/// build root includes every public SDK header, the POSIX headers the SDK's
/// portability layer covers that this target has, and the headers of the
/// libraries the project links (`dirs` outside the project, the SDK and the
/// `toolchain`), for the database to list (see withSdkIndex). Returns its
/// absolute path, or null if it can't be written.
pub const sdk_index_file = "dino_sdk_index.c";

fn writeSdkIndex(ctx: *Ctx, build_root: []const u8, project: []const u8, sdk: []const u8, dirs: []const []const u8, toolchain: []const []const u8) ?[]const u8 {
    if (sdk.len == 0) return null;
    var text: std.ArrayList(u8) = .empty;
    text.appendSlice(ctx.arena, "// Written by dino for clangd's index; not built.\n") catch @panic("OOM");
    for (headersUnder(ctx, ctx.join(&.{ sdk, "include" }))) |h| text.print(ctx.arena, "#include <{s}>\n", .{h}) catch @panic("OOM");

    // A wrapper there #include_next's the real header, so a name counts only
    // where another directory has it: <sys/epoll.h> on Linux, not on macOS.
    const wrappers = [_][]const u8{ ctx.join(&.{ sdk, "portability", "common" }), ctx.join(&.{ sdk, "portability", "posix" }) };
    var posix: std.ArrayList([]const u8) = .empty;
    for ([_][]const u8{ "common", "posix", "win32-posix" }) |sub| {
        for (headersUnder(ctx, ctx.join(&.{ sdk, "portability", sub }))) |h| {
            if (std.mem.eql(u8, h, "dino_portability.h")) continue;
            for (posix.items) |seen| {
                if (std.mem.eql(u8, seen, h)) break;
            } else posix.append(ctx.arena, h) catch @panic("OOM");
        }
    }
    sortStrings(posix.items);
    for (posix.items) |h| {
        for (dirs) |d| {
            if (isUnder(d, &wrappers)) continue;
            if (!ctx.exists(ctx.join(&.{ d, h }))) continue;
            text.print(ctx.arena, "#include <{s}>\n", .{h}) catch @panic("OOM");
            break;
        }
    }

    for (dirs) |d| {
        if (isUnder(d, &.{ project, sdk }) or isUnder(d, toolchain)) continue;
        for (headersUnder(ctx, d)) |h| text.print(ctx.arena, "#include <{s}>\n", .{h}) catch @panic("OOM");
    }
    const file = ctx.join(&.{ build_root, sdk_index_file });
    Io.Dir.cwd().writeFile(ctx.io, .{ .sub_path = file, .data = text.items }) catch return null;
    return Io.Dir.cwd().realPathFileAlloc(ctx.io, file, ctx.arena) catch null;
}

/// Every .h under `dir`, relative to it with '/', sorted; none if it can't be read.
fn headersUnder(ctx: *Ctx, dir_path: []const u8) []const []const u8 {
    var dir = Io.Dir.cwd().openDir(ctx.io, dir_path, .{ .iterate = true }) catch return &.{};
    defer dir.close(ctx.io);
    var walker = dir.walk(ctx.arena) catch @panic("OOM");
    defer walker.deinit();
    var headers: std.ArrayList([]const u8) = .empty;
    while (walker.next(ctx.io) catch null) |entry| {
        if (entry.kind != .file or !std.mem.endsWith(u8, entry.basename, ".h")) continue;
        const path = ctx.arena.dupe(u8, entry.path) catch @panic("OOM");
        std.mem.replaceScalar(u8, path, '\\', '/');
        headers.append(ctx.arena, path) catch @panic("OOM");
    }
    sortStrings(headers.items);
    return headers.items;
}

fn sortStrings(items: [][]const u8) void {
    std.mem.sort([]const u8, items, {}, struct {
        fn lessThan(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.order(u8, a, b) == .lt;
        }
    }.lessThan);
}

/// Whether `path` is one of `roots` or inside one.
fn isUnder(path: []const u8, roots: []const []const u8) bool {
    for (roots) |root| {
        if (root.len == 0 or !std.mem.startsWith(u8, path, root)) continue;
        if (path.len == root.len or std.fs.path.isSep(path[root.len])) return true;
    }
    return false;
}

/// The directories of `args`' -I and -isystem flags, attached or not.
fn includeDirs(arena: std.mem.Allocator, args: []const []const u8) []const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        for ([_][]const u8{ "-isystem", "-I" }) |flag| {
            if (!std.mem.startsWith(u8, args[i], flag)) continue;
            if (args[i].len > flag.len) {
                out.append(arena, args[i][flag.len..]) catch @panic("OOM");
            } else if (i + 1 < args.len) {
                i += 1;
                out.append(arena, args[i]) catch @panic("OOM");
            }
            break;
        }
    }
    return out.items;
}

test includeDirs {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const got = includeDirs(arena_state.allocator(), &.{ "clang", "-I/a", "-I", "/b", "-isystem", "/c", "-isystem/d", "-DI", "-c", "x.c" });
    try std.testing.expectEqual(4, got.len);
    try std.testing.expectEqualStrings("/b", got[1]);
    try std.testing.expectEqualStrings("/d", got[3]);
}

test isUnder {
    try std.testing.expect(isUnder("/p/include", &.{ "/x", "/p" }));
    try std.testing.expect(isUnder("/p", &.{"/p"}));
    try std.testing.expect(!isUnder("/pp/include", &.{"/p"}));
    try std.testing.expect(!isUnder("/p", &.{""}));
}

/// The first C file whose arguments name it: the index is compiled like it.
fn indexBase(out: []const OutEntry) ?usize {
    for (out, 0..) |o, i| {
        if (!std.mem.endsWith(u8, o.file, ".c")) continue;
        for (o.arguments) |a| {
            if (std.mem.eql(u8, a, o.file)) return i;
        }
    }
    return null;
}

/// `out` plus an entry for `index` (see writeSdkIndex), compiled like
/// `out[base]` and with the SDK's include directory, which that file may not link.
fn withSdkIndex(arena: std.mem.Allocator, out: []const OutEntry, base: usize, index: []const u8, sdk: []const u8) ![]const OutEntry {
    const o = out[base];
    const args = try arena.alloc([]const u8, o.arguments.len);
    for (o.arguments, args) |a, *b| b.* = if (std.mem.eql(u8, a, o.file)) index else a;
    const include = try std.fs.path.join(arena, &.{ sdk, "include" });
    const extra: OutEntry = .{ .directory = o.directory, .file = index, .arguments = try std.mem.concat(arena, []const u8, &.{ args, &.{ "-I", include } }), .output = null };
    return std.mem.concat(arena, OutEntry, &.{ out, &.{extra} });
}

test withSdkIndex {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const out = [_]OutEntry{
        .{ .directory = "/p/build/x", .file = "/p/src/app.rc", .arguments = &.{ "rc", "/p/src/app.rc" }, .output = null },
        .{ .directory = "/p/build/x", .file = "/p/src/main.c", .arguments = &.{ "clang", "-DX", "-c", "/p/src/main.c" }, .output = "main.o" },
    };
    try std.testing.expectEqual(1, indexBase(&out));
    const got = try withSdkIndex(a, &out, 1, "/p/build/dino_sdk_index.c", "/sdk");
    try std.testing.expectEqual(3, got.len);
    try std.testing.expectEqualStrings("/p/build/dino_sdk_index.c", got[2].file);
    try std.testing.expectEqualStrings("/p/build/dino_sdk_index.c", got[2].arguments[3]);
    try std.testing.expectEqualStrings("-DX", got[2].arguments[1]);
    try std.testing.expectEqualStrings("-I", got[2].arguments[4]);
    // No C file whose arguments name it: nothing to copy the flags from.
    try std.testing.expectEqual(null, indexBase(out[0..1]));
}

/// The probe's flags plus the SDK's testing/ include directory, where utest.h is.
fn withTesting(arena: std.mem.Allocator, probe: Probe, sdk: []const u8) Probe {
    if (sdk.len == 0) return probe;
    const testing = std.fs.path.join(arena, &.{ sdk, "testing" }) catch @panic("OOM");
    var out = probe;
    out.flags = std.mem.concat(arena, []const u8, &.{ probe.flags, &.{ "-isystem", testing } }) catch @panic("OOM");
    return out;
}

test withTesting {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const probe: Probe = .{ .triple = "x86_64-unknown-linux-musl", .flags = &.{ "-nostdlibinc", "-isystem", "/libc" } };
    const got = withTesting(a, probe, "/sdk");
    try std.testing.expectEqual(@as(usize, 5), got.flags.len);
    try std.testing.expectEqualStrings("-isystem", got.flags[3]);
    try std.testing.expectEqualStrings("/sdk" ++ std.fs.path.sep_str ++ "testing", got.flags[4]);
    try std.testing.expectEqual(@as(usize, 3), withTesting(a, probe, "").flags.len);
}

fn probeZig(ctx: *Ctx, target: []const u8, driver: Driver) RewriteError!Probe {
    // -### prints the clang -cc1 line zig would run, without compiling or
    // reading the input, so stdin stands in for a source file: a project's
    // own may be generated and not exist yet.
    const language = switch (driver) {
        .cc => "c",
        .@"c++" => "c++",
    };
    // For the macOS targets zig creates the output even with -###, so it
    // goes nowhere rather than into the working directory.
    const null_device = if (builtin.os.tag == .windows) "NUL" else "/dev/null";
    const exe = zig.find(ctx) orelse return error.ProbeFailed;
    const result = ctx.capture(&.{ exe, @tagName(driver), "-target", target, "-###", "-x", language, "-c", "-", "-o", null_device }) catch
        return error.ProbeFailed;
    if (result.code != 0) return error.ProbeFailed;
    return parseProbe(ctx.arena, result.stderr) catch error.ProbeFailed;
}

/// Pulls the target triple, libc include paths and defines out of `zig cc -###`.
pub fn parseProbe(arena: std.mem.Allocator, stderr: []const u8) !Probe {
    var lines = std.mem.splitScalar(u8, stderr, '\n');
    const cc1 = while (lines.next()) |line| {
        if (std.mem.indexOf(u8, line, "\"-cc1\"") != null) break line;
    } else return error.NoCc1Line;

    const args = try splitCommand(arena, cc1);
    var triple: ?[]const u8 = null;
    // -nostdlibinc drops the host's libc headers but keeps each tool's own
    // builtin headers (stddef.h, intrinsics), which must match its clang version.
    var flags: std.ArrayList([]const u8) = .empty;
    try flags.append(arena, "-nostdlibinc");
    for (args[0..args.len -| 1], args[1..]) |flag, value| {
        if (std.mem.eql(u8, flag, "-triple")) triple = value;
        if (std.mem.eql(u8, flag, "-isystem")) {
            // zig's own clang builtin headers; see -nostdlibinc above.
            if (std.mem.endsWith(u8, value, "/lib/include") or std.mem.endsWith(u8, value, "\\lib\\include")) continue;
            try flags.appendSlice(arena, &.{ "-isystem", value });
        } else if (std.mem.eql(u8, flag, "-D")) {
            try flags.append(arena, try std.fmt.allocPrint(arena, "-D{s}", .{value}));
        }
    }
    return .{ .triple = triple orelse return error.NoTriple, .flags = flags.items };
}

/// The zig subcommand an entry compiles with, named as on the command line.
const Driver = enum { cc, @"c++" };

pub const ZigCompile = struct { driver: Driver, rest: usize };

/// Where `zig cc`/`zig c++` starts in an entry, after any launcher (ccache,
/// CMAKE_<LANG>_COMPILER_LAUNCHER), or null when the entry isn't one.
pub fn zigCompile(args: []const []const u8) ?ZigCompile {
    for (0..args.len -| 1) |i| {
        if (!isZig(args[i])) continue;
        const driver = std.meta.stringToEnum(Driver, args[i + 1]) orelse return null;
        return .{ .driver = driver, .rest = i + 2 };
    }
    return null;
}

/// `[launcher] zig cc -target T <rest>` becomes `clang --target=<triple> <probe
/// flags> <rest>`, and `zig c++` becomes `clang++`. Anything else is kept.
///
/// zig's own spellings in <rest> are dropped or translated, since clang reads
/// them differently: CMake's `--target=<zig target>` (from
/// CMAKE_<LANG>_COMPILER_TARGET) would override the probe's triple with one
/// clang doesn't know, and on x86 zig's `-mcpu=` is clang's `-march=`.
pub fn rewriteArgs(arena: std.mem.Allocator, args: []const []const u8, probe: Probe) ![]const []const u8 {
    const compile = zigCompile(args) orelse return args;
    const driver: []const u8 = switch (compile.driver) {
        .cc => "clang",
        .@"c++" => "clang++",
    };

    var out: std.ArrayList([]const u8) = .empty;
    try out.appendSlice(arena, &.{ driver, try std.fmt.allocPrint(arena, "--target={s}", .{probe.triple}) });
    try out.appendSlice(arena, probe.flags);
    const x86 = std.mem.startsWith(u8, probe.triple, "i386") or std.mem.startsWith(u8, probe.triple, "i686") or
        std.mem.startsWith(u8, probe.triple, "x86_64");
    var i: usize = compile.rest;
    while (i < args.len) : (i += 1) {
        const arg = args[i];
        if (std.mem.eql(u8, arg, "-target") or std.mem.eql(u8, arg, "--target")) {
            i += 1;
            continue;
        }
        if (std.mem.startsWith(u8, arg, "--target=")) continue;
        if (x86 and std.mem.startsWith(u8, arg, "-mcpu=")) {
            try out.append(arena, try std.fmt.allocPrint(arena, "-march={s}", .{arg["-mcpu=".len..]}));
            continue;
        }
        try out.append(arena, arg);
    }
    return out.items;
}

fn isZig(path: []const u8) bool {
    const base = std.fs.path.basename(path);
    return std.mem.eql(u8, base, "zig") or std.ascii.eqlIgnoreCase(base, "zig.exe");
}

/// Splits a shell-quoted command line as CMake writes it on POSIX hosts, and as
/// clang's -### prints it everywhere: whitespace separates arguments, and
/// single quotes, double quotes and backslashes quote.
pub fn splitCommand(arena: std.mem.Allocator, command: []const u8) ![]const []const u8 {
    var args: std.ArrayList([]const u8) = .empty;
    var current: std.ArrayList(u8) = .empty;
    var in_arg = false;
    var quote: ?u8 = null;
    var i: usize = 0;
    while (i < command.len) : (i += 1) {
        const c = command[i];
        if (quote) |q| {
            if (c == q) {
                quote = null;
            } else if (c == '\\' and q == '"' and i + 1 < command.len and std.mem.indexOfScalar(u8, "\"\\$`", command[i + 1]) != null) {
                i += 1;
                try current.append(arena, command[i]);
            } else {
                try current.append(arena, c);
            }
        } else if (c == ' ' or c == '\t' or c == '\n') {
            if (in_arg) {
                try args.append(arena, try current.toOwnedSlice(arena));
                in_arg = false;
            }
        } else {
            in_arg = true;
            if (c == '\'' or c == '"') {
                quote = c;
            } else if (c == '\\' and i + 1 < command.len) {
                i += 1;
                try current.append(arena, command[i]);
            } else {
                try current.append(arena, c);
            }
        }
    }
    if (in_arg) try args.append(arena, try current.toOwnedSlice(arena));
    return args.items;
}

/// Splits a command line as CMake writes it on Windows, by the rules
/// CommandLineToArgvW and the C runtime use: a backslash is literal unless a
/// run of them ends in a double quote, where each pair is one backslash and an
/// odd one escapes the quote.
pub fn splitWindowsCommand(arena: std.mem.Allocator, command: []const u8) ![]const []const u8 {
    var args: std.ArrayList([]const u8) = .empty;
    var current: std.ArrayList(u8) = .empty;
    var in_arg = false;
    var quoted = false;
    var i: usize = 0;
    while (i < command.len) {
        const c = command[i];
        if (!quoted and (c == ' ' or c == '\t' or c == '\n')) {
            if (in_arg) {
                try args.append(arena, try current.toOwnedSlice(arena));
                in_arg = false;
            }
            i += 1;
            continue;
        }
        in_arg = true;
        if (c == '\\') {
            var n: usize = 0;
            while (i < command.len and command[i] == '\\') : (i += 1) n += 1;
            const before_quote = i < command.len and command[i] == '"';
            try current.appendNTimes(arena, '\\', if (before_quote) n / 2 else n);
            if (before_quote and n % 2 == 1) {
                try current.append(arena, '"');
                i += 1;
            }
        } else if (c == '"') {
            // "" inside quotes is a literal quote.
            if (quoted and i + 1 < command.len and command[i + 1] == '"') {
                try current.append(arena, '"');
                i += 2;
            } else {
                quoted = !quoted;
                i += 1;
            }
        } else {
            try current.append(arena, c);
            i += 1;
        }
    }
    if (in_arg) try args.append(arena, try current.toOwnedSlice(arena));
    return args.items;
}

test splitWindowsCommand {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const expectArgs = struct {
        fn f(alloc: std.mem.Allocator, expected: []const []const u8, line: []const u8) !void {
            const got = try splitWindowsCommand(alloc, line);
            try std.testing.expectEqual(expected.len, got.len);
            for (expected, got) |e, g| try std.testing.expectEqualStrings(e, g);
        }
    }.f;
    try expectArgs(a, &.{ "C:\\zig\\zig.exe", "cc", "-IC:\\proj\\src", "-c", "C:\\proj\\src\\main.c" }, "C:\\zig\\zig.exe cc  -IC:\\proj\\src -c C:\\proj\\src\\main.c");
    try expectArgs(a, &.{ "C:\\Program Files\\zig\\zig.exe", "-DMSG=\"hi there\"" }, "\"C:\\Program Files\\zig\\zig.exe\" \"-DMSG=\\\"hi there\\\"\"");
    try expectArgs(a, &.{ "a\\b c", "d\\\\", "x\\y z", "e\"f" }, "\"a\\b c\" d\\\\ x\\\\\"y z\" \"e\"\"f\"");
}

test splitCommand {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const expectArgs = struct {
        fn f(alloc: std.mem.Allocator, expected: []const []const u8, line: []const u8) !void {
            const got = try splitCommand(alloc, line);
            try std.testing.expectEqual(expected.len, got.len);
            for (expected, got) |e, g| try std.testing.expectEqualStrings(e, g);
        }
    }.f;
    try expectArgs(a, &.{ "/opt/zig/zig", "cc", "-target", "x86_64-linux-musl", "-c", "a.c" }, "/opt/zig/zig cc -target x86_64-linux-musl  -c a.c");
    try expectArgs(a, &.{ "zig", "-DMSG=hello world", "-I/my dir" }, "zig \"-DMSG=hello world\" -I/my\\ dir");
    try expectArgs(a, &.{ "zig", "-DQ=\"x\"", "it's" }, "zig -DQ=\\\"x\\\" 'it'\\''s'");
    // An empty quoted argument is still an argument.
    try expectArgs(a, &.{ "zig", "", "-c" }, "zig \"\" -c");
    // Malformed input never fails: an unterminated quote runs to the end, and
    // a trailing backslash stays.
    try expectArgs(a, &.{ "zig", "-DX=a b" }, "zig \"-DX=a b");
    try expectArgs(a, &.{ "zig", "a\\" }, "zig a\\");
}

test parseProbe {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const stderr =
        \\zig version 0.17.1
        \\ "/opt/zig/zig" "-cc1" "-triple" "x86_64-unknown-windows-gnu" "-isystem" "/opt/zig/lib/include" "-isystem" "/opt/zig/lib/libc/include/x86_64-windows-gnu" "-isystem" "/opt/zig/lib/libc/include/any-windows-any" "-D" "_WIN32_WINNT=0x0a00" "-o" "probe.o"
        \\
    ;
    const probe = try parseProbe(a, stderr);
    try std.testing.expectEqualStrings("x86_64-unknown-windows-gnu", probe.triple);
    const expected = [_][]const u8{
        "-nostdlibinc",
        "-isystem",
        "/opt/zig/lib/libc/include/x86_64-windows-gnu",
        "-isystem",
        "/opt/zig/lib/libc/include/any-windows-any",
        "-D_WIN32_WINNT=0x0a00",
    };
    try std.testing.expectEqual(expected.len, probe.flags.len);
    for (expected, probe.flags) |e, g| try std.testing.expectEqualStrings(e, g);
    try std.testing.expectError(error.NoCc1Line, parseProbe(a, "no compile line here"));
}

test rewriteArgs {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const probe: Probe = .{ .triple = "x86_64-unknown-linux-musl", .flags = &.{ "-nostdlibinc", "-isystem", "/libc" } };
    const got = try rewriteArgs(a, &.{ "/opt/zig/zig", "cc", "-target", "x86_64-linux-musl", "-O0", "-c", "a.c" }, probe);
    const expected = [_][]const u8{ "clang", "--target=x86_64-unknown-linux-musl", "-nostdlibinc", "-isystem", "/libc", "-O0", "-c", "a.c" };
    try std.testing.expectEqual(expected.len, got.len);
    for (expected, got) |e, g| try std.testing.expectEqualStrings(e, g);
    try std.testing.expectEqualStrings("clang++", (try rewriteArgs(a, &.{ "zig", "c++", "-c", "a.cpp" }, probe))[0]);
    const launched = try rewriteArgs(a, &.{ "/usr/bin/ccache", "/opt/zig/zig", "cc", "-target", "x86_64-linux-musl", "-O0", "-c", "a.c" }, probe);
    try std.testing.expectEqual(expected.len, launched.len);
    for (expected, launched) |e, g| try std.testing.expectEqualStrings(e, g);
    // CMake's own --target= and zig's -mcpu, as an i386 build writes them.
    const x86_32: Probe = .{ .triple = "i386-unknown-linux5.10.0-musl", .flags = &.{} };
    const cmake = try rewriteArgs(a, &.{ "zig", "cc", "-target", "x86-linux-musl", "-mcpu=i686", "--target=x86-linux-musl", "-c", "a.c" }, x86_32);
    const cmake_expected = [_][]const u8{ "clang", "--target=i386-unknown-linux5.10.0-musl", "-march=i686", "-c", "a.c" };
    try std.testing.expectEqual(cmake_expected.len, cmake.len);
    for (cmake_expected, cmake) |e, g| try std.testing.expectEqualStrings(e, g);
    // Elsewhere -mcpu means the same to clang and stays.
    const arm: Probe = .{ .triple = "arm-unknown-linux-musleabihf", .flags = &.{} };
    const arm_args = try rewriteArgs(a, &.{ "zig", "cc", "--target=arm-linux-musleabihf", "-mcpu=cortex_a7", "a.c" }, arm);
    try std.testing.expectEqual(@as(usize, 4), arm_args.len);
    try std.testing.expectEqualStrings("-mcpu=cortex_a7", arm_args[2]);
    const rc = [_][]const u8{ "zig", "rc", "/fo", "app.res", "app.rc" };
    try std.testing.expectEqual(@as(usize, rc.len), (try rewriteArgs(a, &rc, probe)).len);
    try std.testing.expectEqualStrings("gcc", (try rewriteArgs(a, &.{ "gcc", "-c", "a.c" }, probe))[0]);
}
