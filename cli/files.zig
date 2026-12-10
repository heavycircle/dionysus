//! Single-file mode (#278): a folder without a CMakeLists.txt, where every C or
//! C++ file is a program of its own, as for an Advent of Code day. dino keeps a
//! CMake project for the folder in its cache (files/ under DINO_HOME) that
//! names each file, so the rest of dino builds it like any project: build/
//! and compile_commands.json land in the folder itself.
const std = @import("std");
const builtin = @import("builtin");
const Io = std.Io;
const Ctx = @import("Ctx.zig");
const cmake = @import("cmake.zig");
const sdk_cache = @import("sdk_cache.zig");

pub const extensions = [_][]const u8{ ".c", ".cc", ".cpp", ".cxx" };

pub fn isSource(path: []const u8) bool {
    const ext = std.fs.path.extension(path);
    for (extensions) |e| {
        if (std.mem.eql(u8, ext, e)) return true;
    }
    return false;
}

pub const Program = struct {
    /// The CMake target, and the program's file name: the file's name without
    /// its extension, with anything a target name can't hold made `_`.
    name: []const u8,
    /// The file's name in the folder.
    file: []const u8,
    /// test_*.c and *_test.c are tests (utest.h), run by `dino test`.
    is_test: bool,
    cxx: bool,
};

pub fn names(ctx: *Ctx, programs: []const Program) []const []const u8 {
    const out = ctx.arena.alloc([]const u8, programs.len) catch @panic("OOM");
    for (programs, out) |p, *o| o.* = p.name;
    return out;
}

/// The files, for messages: "a.c, b.c".
pub fn fileList(ctx: *Ctx, programs: []const Program) []const u8 {
    var list: std.ArrayList(u8) = .empty;
    for (programs, 0..) |p, i| {
        if (i != 0) list.appendSlice(ctx.arena, ", ") catch @panic("OOM");
        list.appendSlice(ctx.arena, p.file) catch @panic("OOM");
    }
    return list.items;
}

/// A source file that can't be a program, and why.
pub const Skipped = struct { file: []const u8, reason: []const u8 };

pub const Found = union(enum) { program: Program, skipped: Skipped };

pub const Folder = struct {
    /// As the user named it: build/ and compile_commands.json go here.
    dir: []const u8,
    abs: []const u8,
    programs: []const Program,
    skipped: []const Skipped,
    /// The generated project in dino's cache (writeProject).
    project: []const u8 = "",

    /// The program or skipped file `file` names. An exact match comes first:
    /// a case-sensitive folder on macOS or Windows can hold names that differ
    /// only by case.
    pub fn find(f: Folder, file: []const u8) ?Found {
        for ([_]bool{ false, ignores_case }) |caseless| {
            for (f.programs) |p| if (sameName(p.file, file, caseless)) return .{ .program = p };
            for (f.skipped) |s| if (sameName(s.file, file, caseless)) return .{ .skipped = s };
        }
        return null;
    }

    pub fn tests(f: Folder, ctx: *Ctx) []const Program {
        var list: std.ArrayList(Program) = .empty;
        for (f.programs) |p| {
            if (p.is_test) list.append(ctx.arena, p) catch @panic("OOM");
        }
        return list.items;
    }

    pub fn nonTests(f: Folder, ctx: *Ctx) []const Program {
        var list: std.ArrayList(Program) = .empty;
        for (f.programs) |p| {
            if (!p.is_test) list.append(ctx.arena, p) catch @panic("OOM");
        }
        return list.items;
    }
};

/// What a command works on when it isn't a CMake project.
pub const Selection = struct {
    folder: Folder,
    /// The programs named on the command line; empty when none were.
    chosen: []const Program,
};

/// Single-file mode, or null for a CMake project (or a folder with nothing to
/// build, which the project path then reports). `file_args` are the source
/// files named on the command line; they name the folder too, so `-C` can't
/// be given with them.
pub fn resolve(ctx: *Ctx, project: []const u8, project_given: bool, file_args: []const []const u8) Ctx.Error!?Selection {
    if (file_args.len == 0) {
        if (ctx.exists(ctx.join(&.{ project, "CMakeLists.txt" }))) return null;
        const folder = try scan(ctx, project);
        if (folder.programs.len == 0 and folder.skipped.len == 0) return null;
        if (enclosingProject(ctx, folder.abs)) |root| {
            return ctx.fail("{s} is inside the project in {s}: run dino there, or with -C", .{ where(folder), root });
        }
        warnSkipped(ctx, folder);
        return .{ .folder = try writeProject(ctx, folder), .chosen = &.{} };
    }
    if (project_given) return ctx.usage("-C can't be combined with a file: the file's path names its folder", .{});

    const dir = std.fs.path.dirname(file_args[0]) orelse ".";
    const abs = try absolute(ctx, dir);
    for (file_args) |file| {
        const stat = Io.Dir.cwd().statFile(ctx.io, file, .{}) catch return ctx.fail("{s}: no such file", .{file});
        if (stat.kind == .directory) return ctx.fail("{s} is a directory", .{file});
        if (!std.mem.eql(u8, try absolute(ctx, std.fs.path.dirname(file) orelse "."), abs)) {
            return ctx.usage("the files must be in one folder ({s} isn't in {s})", .{ file, dir });
        }
    }
    if (ctx.exists(ctx.join(&.{ dir, "CMakeLists.txt" }))) {
        return ctx.fail("{s} has a CMakeLists.txt, so it's a project: leave out the file", .{if (std.mem.eql(u8, dir, ".")) "this folder" else dir});
    }
    if (enclosingProject(ctx, abs)) |root| {
        return ctx.fail("{s} is inside the project in {s}: build that project, or move the file out of it", .{ file_args[0], root });
    }
    const folder = try scan(ctx, dir);
    var chosen: std.ArrayList(Program) = .empty;
    next: for (file_args) |file| {
        // Neither a regular file nor a link to one: a FIFO, a device.
        const found = folder.find(std.fs.path.basename(file)) orelse
            return ctx.fail("{s}: not a source file in {s}", .{ file, dir });
        switch (found) {
            .skipped => |s| return ctx.fail("{s}: {s}", .{ file, s.reason }),
            .program => |p| {
                for (chosen.items) |c| {
                    if (std.mem.eql(u8, c.file, p.file)) continue :next;
                }
                chosen.append(ctx.arena, p) catch @panic("OOM");
            },
        }
    }
    return .{ .folder = try writeProject(ctx, folder), .chosen = chosen.items };
}

/// The nearest folder above `abs` with a CMakeLists.txt: a project's src/
/// is part of that project, not a folder of single files.
pub fn enclosingProject(ctx: *Ctx, abs: []const u8) ?[]const u8 {
    var current = std.fs.path.dirname(abs);
    while (current) |d| : (current = std.fs.path.dirname(d)) {
        if (ctx.exists(ctx.join(&.{ d, "CMakeLists.txt" }))) return d;
    }
    return null;
}

fn absolute(ctx: *Ctx, dir: []const u8) Ctx.Error![]const u8 {
    return Io.Dir.cwd().realPathFileAlloc(ctx.io, dir, ctx.arena) catch |e|
        ctx.fail("resolving {s}: {t}", .{ dir, e });
}

/// Each skipped file once per command, so a stray one doesn't go unnoticed.
fn warnSkipped(ctx: *Ctx, folder: Folder) void {
    for (folder.skipped) |s| ctx.warn("skipping {s}: {s}", .{ shown(ctx, folder, s.file), s.reason });
}

/// The folder in a message: "this folder" for the current one.
pub fn where(folder: Folder) []const u8 {
    return if (std.mem.eql(u8, folder.dir, ".")) "this folder" else folder.dir;
}

/// A file of the folder as the user would type it: `main.c` here, `aoc/main.c`
/// elsewhere.
pub fn shown(ctx: *Ctx, folder: Folder, file: []const u8) []const u8 {
    if (std.mem.eql(u8, folder.dir, ".")) return file;
    return ctx.join(&.{ folder.dir, file });
}

/// macOS and Windows ignore case by default, so `Day01.c` names `day01.c`
/// there.
const ignores_case = switch (builtin.os.tag) {
    .macos, .windows => true,
    else => false,
};

fn sameName(a: []const u8, b: []const u8, caseless: bool) bool {
    return if (caseless) std.ascii.eqlIgnoreCase(a, b) else std.mem.eql(u8, a, b);
}

/// The folder's source files, sorted, as programs.
pub fn scan(ctx: *Ctx, dir: []const u8) Ctx.Error!Folder {
    const abs = try absolute(ctx, dir);
    var handle = Io.Dir.cwd().openDir(ctx.io, dir, .{ .iterate = true }) catch |e|
        return ctx.fail("reading {s}: {t}", .{ dir, e });
    defer handle.close(ctx.io);
    var found: std.ArrayList([]const u8) = .empty;
    var it = handle.iterate();
    while (it.next(ctx.io) catch |e| return ctx.fail("reading {s}: {t}", .{ dir, e })) |entry| {
        if (!isSource(entry.name)) continue;
        // Some file systems don't say what an entry is in the listing.
        const kind = if (entry.kind == .unknown) (handle.statFile(ctx.io, entry.name, .{}) catch continue).kind else entry.kind;
        if (kind != .file and kind != .sym_link) continue;
        found.append(ctx.arena, ctx.arena.dupe(u8, entry.name) catch @panic("OOM")) catch @panic("OOM");
    }
    std.mem.sort([]const u8, found.items, {}, lessThan);
    const sorted = classify(ctx.arena, found.items);
    return .{ .dir = dir, .abs = abs, .programs = sorted.programs, .skipped = sorted.skipped };
}

fn lessThan(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.order(u8, a, b) == .lt;
}

const Classified = struct { programs: []const Program, skipped: []const Skipped };

/// Names the programs; a name CMake or dino already uses, or one two files
/// would share (main.c and main.cpp), leaves those files out.
fn classify(arena: std.mem.Allocator, sorted: []const []const u8) Classified {
    var programs: std.ArrayList(Program) = .empty;
    var skipped: std.ArrayList(Skipped) = .empty;
    for (sorted) |file| {
        const stem = file[0 .. file.len - std.fs.path.extension(file).len];
        const name = targetName(arena, stem);
        if (isReserved(name)) {
            skipped.append(arena, .{ .file = file, .reason = std.fmt.allocPrint(arena, "'{s}' is a name CMake or dino uses itself; rename the file", .{name}) catch @panic("OOM") }) catch @panic("OOM");
            continue;
        }
        const ext = std.fs.path.extension(file);
        programs.append(arena, .{
            .name = name,
            .file = file,
            .is_test = std.mem.startsWith(u8, stem, "test_") or std.mem.endsWith(u8, stem, "_test"),
            .cxx = !std.mem.eql(u8, ext, ".c"),
        }) catch @panic("OOM");
    }
    // Shared names: every file with the name is left out, not all but the first.
    var kept: std.ArrayList(Program) = .empty;
    for (programs.items) |p| {
        var other: ?[]const u8 = null;
        for (programs.items) |q| {
            if (!std.mem.eql(u8, p.file, q.file) and std.mem.eql(u8, p.name, q.name)) other = q.file;
        }
        if (other) |o| {
            skipped.append(arena, .{ .file = p.file, .reason = std.fmt.allocPrint(arena, "{s} would also be the program '{s}'; rename one", .{ o, p.name }) catch @panic("OOM") }) catch @panic("OOM");
        } else {
            kept.append(arena, p) catch @panic("OOM");
        }
    }
    return .{ .programs = kept.items, .skipped = skipped.items };
}

/// Letters, digits, `_` and `-` are kept; anything else becomes `_`, and so
/// does a leading `-`, which `cmake --build --target` would take for an
/// option. The name is the program's file name too.
pub fn targetName(arena: std.mem.Allocator, base: []const u8) []const u8 {
    if (base.len == 0) return "app";
    const name = arena.dupe(u8, base) catch @panic("OOM");
    for (name) |*c| {
        if (!std.ascii.isAlphanumeric(c.*) and c.* != '_' and c.* != '-') c.* = '_';
    }
    if (name[0] == '-') name[0] = '_';
    return name;
}

/// Targets CMake defines itself (see policy CMP0037), the SDK's dino_
/// namespace, and the directories CMake, CTest and Dino.cmake make in
/// build/<target>/, where the program of the same name would have to go.
pub const reserved = [_][]const u8{
    "all",        "clean",          "help",       "install",       "test",
    "package",    "package_source", "edit_cache", "rebuild_cache", "ALL_BUILD",
    "ZERO_CHECK", "RUN_TESTS",      "INSTALL",    "PACKAGE",       "list_install_components",
    "preinstall", "CMakeFiles",     "Testing",    "_dino",         "_dino_libs",
};

pub fn isReserved(name: []const u8) bool {
    if (std.mem.startsWith(u8, name, "dino_")) return true;
    for (reserved) |r| {
        if (std.mem.eql(u8, name, r)) return true;
    }
    return false;
}

/// The folder a generated project belongs to, read by `dino cache clean`.
pub const folder_file = "folder";

/// Writes the folder's project into dino's cache, under files/, and returns
/// the folder with its path. The file is rewritten only when the folder's
/// programs change, so CMake reconfigures only then.
pub fn writeProject(ctx: *Ctx, folder: Folder) Ctx.Error!Folder {
    // A line break would end the comment the folder goes in, and `]==]` the
    // bracket argument a file goes in: either would put the rest of the name
    // into the project as CMake code.
    try plainName(ctx, folder.abs);
    for (folder.programs) |p| try plainName(ctx, p.file);
    var hasher = std.hash.Wyhash.init(0);
    hasher.update(folder.abs);
    const dir = ctx.join(&.{ try sdk_cache.home(ctx), "files", ctx.sprint("{s}-{x:0>16}", .{ targetName(ctx.arena, std.fs.path.basename(folder.abs)), hasher.final() }) });
    const cwd = Io.Dir.cwd();
    cwd.createDirPath(ctx.io, dir) catch |e| return ctx.fail("creating {s}: {t}", .{ dir, e });
    try writeIfChanged(ctx, ctx.join(&.{ dir, "CMakeLists.txt" }), projectText(ctx, folder));
    try writeIfChanged(ctx, ctx.join(&.{ dir, folder_file }), ctx.sprint("{s}\n", .{folder.abs}));
    var out = folder;
    out.project = try absolute(ctx, dir);
    return out;
}

fn plainName(ctx: *Ctx, name: []const u8) Ctx.Error!void {
    if (std.mem.indexOfAny(u8, name, "\r\n") != null or std.mem.indexOf(u8, name, "]==]") != null)
        return ctx.fail("{s}: a line break or ']==]' in a path can't go into the generated project; rename it", .{name});
}

fn writeIfChanged(ctx: *Ctx, path: []const u8, data: []const u8) Ctx.Error!void {
    const cwd = Io.Dir.cwd();
    const old = cwd.readFileAlloc(ctx.io, path, ctx.arena, .limited(1 << 20)) catch "";
    if (std.mem.eql(u8, old, data)) return;
    cwd.writeFile(ctx.io, .{ .sub_path = path, .data = data }) catch |e| return ctx.fail("writing {s}: {t}", .{ path, e });
}

pub fn projectText(ctx: *Ctx, folder: Folder) []const u8 {
    var text: std.ArrayList(u8) = .empty;
    var cxx = false;
    for (folder.programs) |p| cxx = cxx or p.cxx;
    const w = ctx.sprint(
        \\# Generated by dino for the single files in
        \\#   {s}
        \\# and rewritten when they change. `dino cache clean` removes it once the
        \\# folder is gone.
        \\cmake_minimum_required(VERSION 3.20)
        \\project({s} {s})
        \\
        \\
    , .{ folder.abs, targetName(ctx.arena, std.fs.path.basename(folder.abs)), if (cxx) "C CXX" else "C" });
    text.appendSlice(ctx.arena, w) catch @panic("OOM");
    for (folder.programs) |p| {
        // A bracket argument takes the path as it is, spaces and `;` included.
        const path = cmake.cmakePath(ctx, ctx.join(&.{ folder.abs, p.file }));
        const line = ctx.sprint("{s}({s} [==[{s}]==])\n", .{ if (p.is_test) "dino_test" else "dino_executable", p.name, path });
        text.appendSlice(ctx.arena, line) catch @panic("OOM");
    }
    return text.items;
}

test "find prefers the exact name" {
    const day = Program{ .name = "Day01", .file = "Day01.c", .is_test = false, .cxx = false };
    const lower = Program{ .name = "day01", .file = "day01.c", .is_test = false, .cxx = false };
    const folder = Folder{ .dir = ".", .abs = "/f", .programs = &.{ day, lower }, .skipped = &.{} };
    try std.testing.expectEqualStrings("day01.c", folder.find("day01.c").?.program.file);
    try std.testing.expectEqualStrings("Day01.c", folder.find("Day01.c").?.program.file);
    try std.testing.expectEqual(ignores_case, folder.find("DAY01.c") != null);
}

test targetName {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    try std.testing.expectEqualStrings("_v", targetName(arena.allocator(), "-v"));
    try std.testing.expectEqualStrings("day-01", targetName(arena.allocator(), "day-01"));
}

test isSource {
    try std.testing.expect(isSource("day01.c"));
    try std.testing.expect(isSource("dir/main.cpp"));
    try std.testing.expect(isSource("a.cc"));
    try std.testing.expect(isSource("a.cxx"));
    try std.testing.expect(!isSource("main.h"));
    try std.testing.expect(!isSource("arm64"));
    try std.testing.expect(!isSource("main.py"));
    try std.testing.expect(!isSource("input.txt"));
}

test classify {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const c = classify(a, &.{ "day 01.c", "main.c", "main.cpp", "main_test.c", "test.c", "test_parse.cc" });
    try std.testing.expectEqual(@as(usize, 3), c.programs.len);
    try std.testing.expectEqualStrings("day_01", c.programs[0].name);
    try std.testing.expect(!c.programs[0].is_test and !c.programs[0].cxx);
    try std.testing.expectEqualStrings("main_test", c.programs[1].name);
    try std.testing.expect(c.programs[1].is_test);
    try std.testing.expectEqualStrings("test_parse", c.programs[2].name);
    try std.testing.expect(c.programs[2].is_test and c.programs[2].cxx);
    // test.c is CMake's own target; main.c and main.cpp would share a name.
    try std.testing.expectEqual(@as(usize, 3), c.skipped.len);
    try std.testing.expectEqualStrings("test.c", c.skipped[0].file);
    try std.testing.expectEqualStrings("main.c", c.skipped[1].file);
    try std.testing.expectEqualStrings("main.cpp", c.skipped[2].file);
}

test isReserved {
    try std.testing.expect(isReserved("test"));
    try std.testing.expect(isReserved("dino_core"));
    try std.testing.expect(isReserved("ZERO_CHECK"));
    try std.testing.expect(isReserved("_dino_libs"));
    try std.testing.expect(!isReserved("test_main"));
    try std.testing.expect(!isReserved("main"));
}
