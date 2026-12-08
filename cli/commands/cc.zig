//! `dino cc` and `dino c++`: zig cc with the SDK, for build systems dino
//! doesn't drive (#278). The flags come from CMake itself: once per target,
//! build type and language, dino configures a reference program in its cache
//! through the SDK's own toolchain and keeps the commands CMake generated for
//! it, with the program's source and output cut out. flags.cmake,
//! interface.cmake and toolchain.cmake stay the only places flags live.
const std = @import("std");
const builtin = @import("builtin");
const Io = std.Io;
const Ctx = @import("../Ctx.zig");
const Args = @import("../Args.zig");
const cmake = @import("../cmake.zig");
const compdb = @import("../compdb.zig");
const build = @import("build.zig");
const prebuilt = @import("../prebuilt.zig");
const sdk_cache = @import("../sdk_cache.zig");
const targets = @import("../targets.zig");
const Target = targets.Target;

pub const usage =
    \\Usage: dino cc [options] <compiler arguments...>
    \\       dino c++ [options] <compiler arguments...>
    \\
    \\zig cc (or zig c++) with the dino SDK, for build systems dino doesn't
    \\drive: Makefiles, scripts, `make CC="dino cc -target arm64"`. It adds the
    \\SDK's include paths, definitions and build flags, and when linking, its
    \\libraries, startup code and (for Windows) the UTF-8 manifest, exactly as
    \\a dino project gets them.
    \\
    \\    dino cc day01.c -o day01                        # this machine, release
    \\    dino cc -target win64 -O2 day01.c -o day01.exe  # target names or triples
    \\    dino cc --debug -target arm64 -c a.c            # compile only
    \\    dino cc --test day01_test.c -o t                # a utest.h test
    \\
    \\Every other argument goes to zig cc as it is, after dino's own flags, so
    \\your -O2, -g or -UNDEBUG win. -c, -S, -E, or -M/-MM alone only compile;
    \\anything else links. The output is named exactly as -o says, .exe or not.
    \\The first use of a target and build type sets up its flags (and the
    \\prebuilt SDK) in dino's cache, which takes a few seconds.
    \\
    \\Options (dino's own; the rest are the compiler's):
    \\    -target <target>    A dino target (see `dino targets`) or a zig triple
    \\                        (default: this machine); --target=<target> too
    \\    --debug             The debug flags and debug SDK (-O0 -g)
    \\    --release           The release flags and release SDK (default)
    \\    --test              Build a utest.h test: links the test runner and,
    \\                        on Linux targets, the leak check
    \\    -h, --help          Show this message (as the only argument)
    \\
;

pub const Language = enum {
    c,
    cxx,

    fn driver(l: Language) []const u8 {
        return switch (l) {
            .c => "cc",
            .cxx => "c++",
        };
    }
};

pub fn main(ctx: *Ctx, raw: []const []const u8) Ctx.Error!u8 {
    return run(ctx, raw, .c);
}

pub fn mainCxx(ctx: *Ctx, raw: []const []const u8) Ctx.Error!u8 {
    return run(ctx, raw, .cxx);
}

fn run(ctx: *Ctx, raw: []const []const u8, language: Language) Ctx.Error!u8 {
    if (raw.len == 0) return ctx.usage("no input files\n\n{s}", .{usage});
    if (raw.len == 1 and Args.isHelp(raw[0])) {
        ctx.print("{s}", .{usage});
        return 0;
    }
    var target_name: ?[]const u8 = null;
    var mode: cmake.Mode = .release;
    var is_test = false;
    var user: std.ArrayList([]const u8) = .empty;
    var i: usize = 0;
    while (i < raw.len) : (i += 1) {
        const arg = raw[i];
        if (std.mem.eql(u8, arg, "-target")) {
            i += 1;
            if (i == raw.len) return ctx.usage("-target needs a target", .{});
            target_name = raw[i];
        } else if (std.mem.startsWith(u8, arg, "--target=")) {
            target_name = arg["--target=".len..];
        } else if (std.mem.eql(u8, arg, "--debug")) {
            mode = .debug;
        } else if (std.mem.eql(u8, arg, "--release")) {
            mode = .release;
        } else if (std.mem.eql(u8, arg, "--test")) {
            is_test = true;
        } else {
            user.append(ctx.arena, arg) catch @panic("OOM");
        }
    }
    const target = if (target_name) |n|
        targets.resolve(n) catch return ctx.usage("unknown target '{s}' (see `dino targets`)", .{n})
    else
        targets.host() orelse return ctx.fail("no default target for this host; pass -target (see `dino targets`)", .{});
    for ([_][]const u8{ "cmake", "zig" }) |tool| {
        if (ctx.findProgram(tool) == null) return ctx.fail("{s} was not found on PATH (run `dino doctor`)", .{tool});
    }

    // Nothing to compile (--version, -dumpmachine, --help=...): zig answers
    // for the target alone.
    if (!hasInputs(user.items)) {
        var argv: std.ArrayList([]const u8) = .empty;
        argv.appendSlice(ctx.arena, &.{ "zig", language.driver(), "-target", target.triple }) catch @panic("OOM");
        argv.appendSlice(ctx.arena, user.items) catch @panic("OOM");
        return ctx.exitWithLastStatus(try ctx.exec(argv.items, .{}));
    }

    const flags = try ensure(ctx, target, mode, language);
    const kind = if (is_test) flags.@"test" else flags.program;
    const linking = !compileOnly(user.items);
    var argv: std.ArrayList([]const u8) = .empty;
    argv.appendSlice(ctx.arena, &.{ flags.compiler, language.driver() }) catch @panic("OOM");
    argv.appendSlice(ctx.arena, kind.compile) catch @panic("OOM");
    if (linking) argv.appendSlice(ctx.arena, kind.link_before) catch @panic("OOM");
    // clang reads neither NO_COLOR nor CLICOLOR_FORCE; left alone, it colors
    // when stderr is a terminal.
    if (Ctx.colorChoice(ctx.env)) |color| {
        argv.append(ctx.arena, if (color) "-fdiagnostics-color=always" else "-fdiagnostics-color=never") catch @panic("OOM");
    }
    argv.appendSlice(ctx.arena, user.items) catch @panic("OOM");
    // The SDK's libraries after the user's objects, which use them.
    if (linking) argv.appendSlice(ctx.arena, kind.link_after) catch @panic("OOM");
    return ctx.exitWithLastStatus(try ctx.exec(argv.items, .{}));
}

/// An input file: anything that isn't an option or an option's value.
fn hasInputs(args: []const []const u8) bool {
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        const arg = args[i];
        if (takesValue(arg)) {
            i += 1;
            continue;
        }
        if (arg.len != 0 and arg[0] != '-') return true;
        if (std.mem.eql(u8, arg, "-")) return true; // stdin, with -x
    }
    return false;
}

/// Options whose value is the next argument, so it isn't an input file.
fn takesValue(arg: []const u8) bool {
    const options = [_][]const u8{
        "-o",          "-I",             "-D",        "-U",         "-MF",     "-MT", "-MQ",      "-x",
        "-include",    "-imacros",       "-isystem",  "-idirafter", "-iquote", "-L",  "-Xlinker", "-Xclang",
        "-Xassembler", "-Xpreprocessor", "-isysroot", "--sysroot",  "-arch",   "-l",  "-T",       "-z",
        "-u",          "-e",
    };
    for (options) |o| {
        if (std.mem.eql(u8, arg, o)) return true;
    }
    return false;
}

/// -c, -S and -E stop before linking, and so do -M and -MM, which only write
/// dependencies; -MD and -MMD write them as a side effect of compiling.
fn compileOnly(args: []const []const u8) bool {
    for (args) |arg| {
        for ([_][]const u8{ "-c", "-S", "-E", "-M", "-MM", "-fsyntax-only" }) |o| {
            if (std.mem.eql(u8, arg, o)) return true;
        }
    }
    return false;
}

test hasInputs {
    try std.testing.expect(hasInputs(&.{ "-O2", "a.c" }));
    try std.testing.expect(hasInputs(&.{ "-o", "out", "a.o", "b.o" }));
    try std.testing.expect(!hasInputs(&.{"--version"}));
    try std.testing.expect(!hasInputs(&.{ "-o", "out" }));
    try std.testing.expect(!hasInputs(&.{ "-I", "include", "-D", "X" }));
    try std.testing.expect(hasInputs(&.{ "-x", "c", "-" }));
}

test compileOnly {
    try std.testing.expect(compileOnly(&.{ "-c", "a.c" }));
    try std.testing.expect(compileOnly(&.{ "-MM", "a.c" }));
    try std.testing.expect(!compileOnly(&.{ "-MD", "-MF", "a.d", "a.o", "-o", "a" }));
    try std.testing.expect(!compileOnly(&.{ "a.c", "-o", "a" }));
}

/// The commands of one kind of reference program, with its source, object and
/// output cut out.
pub const Kind = struct {
    compile: []const []const u8,
    link_before: []const []const u8,
    link_after: []const []const u8,
};

pub const Flags = struct {
    /// What the flags were made from (cmake.stamp, the SDK, zig): a change
    /// makes them again.
    key: []const u8,
    compiler: []const u8,
    program: Kind,
    @"test": Kind,
};

const flags_file = "dino-cc.json";

/// The flags for a target, build type and language, made first if they're
/// missing or out of date. Messages of the setup go to stderr: stdout is the
/// compiler's.
fn ensure(ctx: *Ctx, target: Target, mode: cmake.Mode, language: Language) Ctx.Error!Flags {
    const stdout = ctx.outToStderr();
    defer ctx.restoreOut(stdout);

    const sdk = try sdk_cache.path(ctx);
    const zig = build.zigVersion(ctx);
    const set = try prebuilt.dir(ctx, sdk, zig, target, mode, true);
    const name = ctx.sprint("{s}-{s}.{s}", .{ target.triple, @tagName(mode), @tagName(language) });
    // Next to the prebuilt set it links, so `dino cache clean` treats both
    // alike; without one (DINO_SDK_PATH), in the cache by the SDK's path.
    const dir = if (set.len != 0)
        ctx.join(&.{ std.fs.path.dirname(set).?, name })
    else
        ctx.join(&.{ try sdk_cache.home(ctx), "cc", ctx.sprint("{x:0>16}", .{std.hash.Wyhash.hash(0, ctx.sprint("{s}\x00{s}", .{ sdk, zig }))}), name });
    const src = ctx.join(&.{ dir, "src" });
    const build_dir = ctx.join(&.{ dir, "build" });
    const cfg: cmake.Config = .{
        .source_dir = src,
        .build_dir = build_dir,
        .sdk = sdk,
        .zig = zig,
        .prebuilt = set,
        .target = target,
        .mode = mode,
    };
    const key = ctx.sprint("{s} {s} {s}", .{ cmake.stamp(ctx, cfg), cmake.sdkIdentity(ctx, cfg), zig });

    const cwd = Io.Dir.cwd();
    if (saved(ctx, dir, key)) |f| return f;
    // `make -j` starts many at once: one sets up, the others wait and read
    // its flags. Not a temporary directory renamed into place, as for the
    // SDK, since the flags may name files in the build directory.
    cwd.createDirPath(ctx.io, dir) catch |e| return ctx.fail("creating {s}: {t}", .{ dir, e });
    const lock_path = ctx.join(&.{ dir, ".lock" });
    const lock = cwd.createFile(ctx.io, lock_path, .{ .lock = .exclusive }) catch |e|
        return ctx.fail("locking {s}: {t}", .{ lock_path, e });
    defer lock.close(ctx.io);
    if (saved(ctx, dir, key)) |f| return f;

    // Made from scratch each time: it's a few seconds, once per key.
    cwd.deleteTree(ctx.io, build_dir) catch |e| return ctx.fail("removing {s}: {t}", .{ build_dir, e });
    cwd.createDirPath(ctx.io, src) catch |e| return ctx.fail("creating {s}: {t}", .{ src, e });
    const ext = if (language == .cxx) "cpp" else "c";
    const files = [_]struct { []const u8, []const u8 }{
        .{
            "CMakeLists.txt",
            ctx.sprint(
                \\# The reference program `dino {s}` takes its flags from (cli/commands/cc.zig).
                \\cmake_minimum_required(VERSION 3.20)
                \\project(dino_cc {s})
                \\dino_executable(probe probe.{s})
                \\dino_test(probe_test probe_test.{s})
                \\
            , .{ language.driver(), if (language == .cxx) "C CXX" else "C", ext, ext }),
        },
        .{ ctx.sprint("probe.{s}", .{ext}), "int main(void) { return 0; }\n" },
        .{ ctx.sprint("probe_test.{s}", .{ext}), "#include <utest.h>\nUTEST(probe, runs) { ASSERT_TRUE(1); }\nUTEST_MAIN()\n" },
    };
    for (files) |f| {
        const path = ctx.join(&.{ src, f[0] });
        cwd.writeFile(ctx.io, .{ .sub_path = path, .data = f[1] }) catch |e| return ctx.fail("writing {s}: {t}", .{ path, e });
    }

    ctx.print("    setting up dino {s} for {s} ({t}) once\n", .{ language.driver(), target.triple, mode });
    var configure: std.ArrayList([]const u8) = .empty;
    configure.appendSlice(ctx.arena, &.{ "cmake", "-S", src, "-B", build_dir, "--log-level=WARNING" }) catch @panic("OOM");
    if (try cmake.generator(ctx)) |g| configure.appendSlice(ctx.arena, &.{ "-G", g }) catch @panic("OOM");
    configure.appendSlice(ctx.arena, cmake.defines(ctx, cfg)) catch @panic("OOM");
    try quiet(ctx, configure.items, "configuring the reference program");
    try quiet(ctx, &.{ "cmake", "--build", build_dir, "--target", "probe", "probe_test" }, "building the reference program");

    const program = try extract(ctx, build_dir, "probe", ext);
    const tests = try extract(ctx, build_dir, "probe_test", ext);
    const flags: Flags = .{ .key = key, .compiler = program.compiler, .program = program.kind, .@"test" = tests.kind };
    const json = std.json.Stringify.valueAlloc(ctx.arena, flags, .{ .whitespace = .indent_2 }) catch @panic("OOM");
    cwd.writeFile(ctx.io, .{ .sub_path = ctx.join(&.{ dir, flags_file }), .data = json }) catch |e|
        return ctx.fail("writing {s}: {t}", .{ flags_file, e });
    return flags;
}

/// The flags last made in `dir`, if they were made for `key`.
fn saved(ctx: *Ctx, dir: []const u8, key: []const u8) ?Flags {
    const bytes = Io.Dir.cwd().readFileAlloc(ctx.io, ctx.join(&.{ dir, flags_file }), ctx.arena, .limited(1 << 20)) catch return null;
    const f = std.json.parseFromSliceLeaky(Flags, ctx.arena, bytes, .{ .ignore_unknown_fields = true }) catch return null;
    return if (std.mem.eql(u8, f.key, key)) f else null;
}

/// Runs a step, showing its output only when it fails.
fn quiet(ctx: *Ctx, argv: []const []const u8, what: []const u8) Ctx.Error!void {
    const r = try ctx.capture(argv);
    if (r.code == 0) return;
    ctx.err.print("{s}{s}", .{ r.stdout, r.stderr }) catch {};
    return ctx.fail("{s} failed (see above)", .{what});
}

const Extracted = struct { compiler: []const u8, kind: Kind };

/// One reference program's compile command (from compile_commands.json) and
/// link command (ninja's own listing, or link.txt from make), without its
/// source, object and output.
fn extract(ctx: *Ctx, build_dir: []const u8, target_name: []const u8, ext: []const u8) Ctx.Error!Extracted {
    const source = ctx.sprint("{s}.{s}", .{ target_name, ext });
    const compile = try compileCommand(ctx, build_dir, source);
    const link = try linkCommand(ctx, build_dir, target_name);
    if (compile.len < 2 or link.len < 2) return ctx.fail("unexpected commands for the reference program in {s}", .{build_dir});

    var c: std.ArrayList([]const u8) = .empty;
    var i: usize = 2; // zig cc
    while (i < compile.len) : (i += 1) {
        const arg = compile[i];
        if (std.mem.eql(u8, arg, "-o") or std.mem.eql(u8, arg, "-MT") or std.mem.eql(u8, arg, "-MF")) {
            i += 1;
            continue;
        }
        if (std.mem.eql(u8, arg, "-c") or std.mem.eql(u8, arg, "-MD")) continue;
        if (std.mem.endsWith(u8, arg, source)) continue;
        c.append(ctx.arena, absolute(ctx, build_dir, arg)) catch @panic("OOM");
    }

    // [zig cc] <flags and objects before> <the program's object> -o <output> <libraries>
    const object = for (link, 0..) |arg, j| {
        if (isObjectOf(arg, source)) break j;
    } else return ctx.fail("no object for {s} in its link command in {s}", .{ source, build_dir });
    var before: std.ArrayList([]const u8) = .empty;
    for (link[2..object]) |arg| before.append(ctx.arena, absolute(ctx, build_dir, arg)) catch @panic("OOM");
    var after: std.ArrayList([]const u8) = .empty;
    var j = object + 1;
    while (j < link.len) : (j += 1) {
        const arg = link[j];
        if (std.mem.eql(u8, arg, "-o")) {
            j += 1;
            continue;
        }
        // What CMake adds for a Windows executable of its own, which would
        // name files after the reference program.
        if (std.mem.startsWith(u8, arg, "-Wl,--out-implib,") or std.mem.startsWith(u8, arg, "-Wl,--major-image-version,")) continue;
        after.append(ctx.arena, absolute(ctx, build_dir, arg)) catch @panic("OOM");
    }
    return .{ .compiler = compile[0], .kind = .{ .compile = c.items, .link_before = before.items, .link_after = after.items } };
}

/// CMakeFiles/<target>.dir/.../<source>.o (.obj for Windows).
fn isObjectOf(arg: []const u8, source: []const u8) bool {
    for ([_][]const u8{ ".o", ".obj" }) |suffix| {
        if (std.mem.endsWith(u8, arg, suffix) and std.mem.endsWith(u8, arg[0 .. arg.len - suffix.len], source)) return true;
    }
    return false;
}

/// A path relative to the build directory, made absolute: the flags are used
/// from wherever `dino cc` runs.
fn absolute(ctx: *Ctx, build_dir: []const u8, arg: []const u8) []const u8 {
    if (arg.len == 0 or arg[0] == '-' or std.fs.path.isAbsolute(arg)) return arg;
    const candidate = ctx.join(&.{ build_dir, arg });
    if (!ctx.exists(candidate)) return arg;
    return Io.Dir.cwd().realPathFileAlloc(ctx.io, candidate, ctx.arena) catch arg;
}

const Entry = struct { file: []const u8, command: ?[]const u8 = null, arguments: ?[]const []const u8 = null };

fn compileCommand(ctx: *Ctx, build_dir: []const u8, source: []const u8) Ctx.Error![]const []const u8 {
    const path = ctx.join(&.{ build_dir, "compile_commands.json" });
    const bytes = Io.Dir.cwd().readFileAlloc(ctx.io, path, ctx.arena, .limited(16 << 20)) catch |e|
        return ctx.fail("reading {s}: {t}", .{ path, e });
    const entries = std.json.parseFromSliceLeaky([]const Entry, ctx.arena, bytes, .{ .ignore_unknown_fields = true }) catch
        return ctx.fail("unexpected data in {s}", .{path});
    for (entries) |e| {
        if (!std.mem.eql(u8, std.fs.path.basename(e.file), source)) continue;
        const args = e.arguments orelse if (e.command) |c|
            compdb.splitCommand(ctx.arena, c) catch return ctx.fail("unexpected command in {s}", .{path})
        else
            continue;
        // From `zig cc` on: launchers (dino's color wrapper, ccache) aren't
        // the compiler.
        const z = compdb.zigCompile(args) orelse return ctx.fail("no zig cc in the compile command for {s} in {s}", .{ source, path });
        return args[z.rest - 2 ..];
    }
    return ctx.fail("no compile command for {s} in {s}", .{ source, path });
}

/// The link command as the generator runs it. Ninja lists every command a
/// target needs, the link last, as `: && <command> && :`.
fn linkCommand(ctx: *Ctx, build_dir: []const u8, target_name: []const u8) Ctx.Error![]const []const u8 {
    const link_txt = ctx.join(&.{ build_dir, "CMakeFiles", ctx.sprint("{s}.dir", .{target_name}), "link.txt" });
    const line = if (ctx.exists(link_txt)) blk: {
        const bytes = Io.Dir.cwd().readFileAlloc(ctx.io, link_txt, ctx.arena, .limited(1 << 20)) catch |e|
            return ctx.fail("reading {s}: {t}", .{ link_txt, e });
        break :blk std.mem.trim(u8, bytes, " \r\n");
    } else blk: {
        const r = try ctx.capture(&.{ "ninja", "-C", build_dir, "-t", "commands", target_name });
        if (r.code != 0) return ctx.fail("ninja couldn't list the commands in {s}: {s}", .{ build_dir, r.stderr });
        var last: []const u8 = "";
        var lines = std.mem.splitScalar(u8, r.stdout, '\n');
        while (lines.next()) |l| {
            if (std.mem.trim(u8, l, " \r").len != 0) last = std.mem.trim(u8, l, " \r");
        }
        break :blk last;
    };
    var command = line;
    if (std.mem.startsWith(u8, command, ": && ")) command = command[": && ".len..];
    if (std.mem.endsWith(u8, command, " && :")) command = command[0 .. command.len - " && :".len];
    return compdb.splitCommand(ctx.arena, command) catch ctx.fail("unexpected link command in {s}", .{build_dir});
}

test isObjectOf {
    try std.testing.expect(isObjectOf("CMakeFiles/probe.dir/probe.c.o", "probe.c"));
    try std.testing.expect(isObjectOf("CMakeFiles/probe.dir/probe.c.obj", "probe.c"));
    try std.testing.expect(!isObjectOf("CMakeFiles/probe_test.dir/probe_test.c.o", "probe.c"));
    try std.testing.expect(!isObjectOf("/sdk/lib/utf8_console.o", "probe.c"));
}
