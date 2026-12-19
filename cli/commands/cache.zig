const std = @import("std");
const Io = std.Io;
const Ctx = @import("../Ctx.zig");
const Args = @import("../Args.zig");
const build = @import("build.zig");
const files = @import("../files.zig");
const prebuilt = @import("../prebuilt.zig");
const sdk_cache = @import("../sdk_cache.zig");
const zig = @import("../zig.zig");

pub const usage =
    \\Usage: dino cache [clean [--all]]
    \\
    \\Show where dino keeps its cache (DINO_HOME, or the platform's cache
    \\folder) and what takes space in it, or clean it. It holds the SDK, unpacked
    \\once per dino version; the prebuilt SDK, built once per zig version, target
    \\and build type; the Zig `dino update` fetched; and the generated projects
    \\of single-file folders.
    \\
    \\    dino cache              Where the cache is, and the size of each part
    \\    dino cache clean        Remove what nothing uses any more: other dino
    \\                            versions' SDKs, other zig versions' prebuilt SDKs,
    \\                            Zigs another dino fetched,
    \\                            projects of folders that are gone, and what
    \\                            interrupted commands left behind
    \\    dino cache clean --all  Remove everything of dino's, but what another
    \\                            dino may be using; the next command unpacks the
    \\                            SDK again, the next `dino cc` sets up its flags
    \\                            again, and `dino update` fetches Zig again
    \\
    \\Options:
    \\    -h, --help          Show this message
    \\
;

pub fn main(ctx: *Ctx, raw: []const []const u8) Ctx.Error!u8 {
    var args: Args = .{ .items = raw };
    var clean = false;
    var all = false;
    while (args.next()) |arg| {
        if (Args.isHelp(arg)) {
            ctx.print("{s}", .{usage});
            return 0;
        } else if (std.mem.eql(u8, arg, "clean") and !clean) {
            clean = true;
        } else if (std.mem.eql(u8, arg, "--all") and clean) {
            all = true;
        } else if (std.mem.startsWith(u8, arg, "-")) {
            return ctx.usage("unknown option '{s}'\n\n{s}", .{ arg, usage });
        } else {
            return ctx.usage("unknown argument '{s}'\n\n{s}", .{ arg, usage });
        }
    }
    const home = try sdk_cache.home(ctx);
    if (!ctx.exists(home)) {
        ctx.print("{s} doesn't exist yet: nothing is cached\n", .{home});
        return 0;
    }
    if (all) return removeAll(ctx, home);
    const items = try survey(ctx, home);
    return if (clean) removeUnused(ctx, items) else show(ctx, home, items);
}

const Item = struct {
    kind: []const u8,
    label: []const u8,
    path: []const u8,
    size: u64,
    unused: bool,
};

/// What the cache holds, part by part. A leftover of an interrupted command
/// counts as unused only once it's an hour old: a younger one may be another
/// dino's, still at work.
fn survey(ctx: *Ctx, home: []const u8) Ctx.Error![]const Item {
    const now = try clock(ctx, home);
    const zig_version = zig.foundVersion(ctx);
    const current = sdk_cache.currentName(ctx);
    var items: std.ArrayList(Item) = .empty;

    const sdk_root = ctx.join(&.{ home, "sdk" });
    for (try list(ctx, sdk_root)) |name| {
        const path = ctx.join(&.{ sdk_root, name });
        if (isLeftover(name)) {
            if (!try old(ctx, path, now)) continue;
            items.append(ctx.arena, .{ .kind = "leftover", .label = name, .path = path, .size = size(ctx, path), .unused = true }) catch @panic("OOM");
        } else if (!std.mem.eql(u8, name, current)) {
            if (!isSdk(ctx, path)) continue;
            items.append(ctx.arena, .{ .kind = "sdk", .label = name, .path = path, .size = size(ctx, path), .unused = true }) catch @panic("OOM");
        } else {
            // This dino's: its prebuilt sets, by zig version, are parts of their own.
            const lib = ctx.join(&.{ path, "lib" });
            var prebuilt_size: u64 = 0;
            for (try list(ctx, lib)) |zig_dir| {
                if (!std.mem.startsWith(u8, zig_dir, "zig-")) continue;
                const dir = ctx.join(&.{ lib, zig_dir });
                const s = size(ctx, dir);
                prebuilt_size += s;
                // With no zig to ask, every set may still be the one in use.
                const in_use = zig_version.len == 0 or std.mem.eql(u8, zig_dir["zig-".len..], prebuilt.safe(ctx, zig_version));
                // An unused set goes as a whole, leftovers included.
                var leftovers: u64 = 0;
                if (in_use) for (try list(ctx, dir)) |set| {
                    if (!isLeftover(set)) continue;
                    const set_path = ctx.join(&.{ dir, set });
                    if (!try old(ctx, set_path, now)) continue;
                    const set_size = size(ctx, set_path);
                    leftovers += set_size;
                    items.append(ctx.arena, .{ .kind = "leftover", .label = set, .path = set_path, .size = set_size, .unused = true }) catch @panic("OOM");
                };
                items.append(ctx.arena, .{ .kind = "prebuilt", .label = ctx.sprint("zig {s}", .{zig_dir["zig-".len..]}), .path = dir, .size = s - leftovers, .unused = !in_use }) catch @panic("OOM");
            }
            items.append(ctx.arena, .{ .kind = "sdk", .label = name, .path = path, .size = size(ctx, path) - prebuilt_size, .unused = false }) catch @panic("OOM");
        }
    }

    const zig_root = ctx.join(&.{ home, "zig" });
    for (try list(ctx, zig_root)) |name| {
        const path = ctx.join(&.{ zig_root, name });
        if (isLeftover(name)) {
            if (!try old(ctx, path, now)) continue;
            items.append(ctx.arena, .{ .kind = "leftover", .label = name, .path = path, .size = size(ctx, path), .unused = true }) catch @panic("OOM");
            continue;
        }
        _ = std.SemanticVersion.parse(name) catch continue;
        items.append(ctx.arena, .{ .kind = "zig", .label = name, .path = path, .size = size(ctx, path), .unused = !std.mem.eql(u8, name, zig.version) }) catch @panic("OOM");
    }

    // `dino cc`'s flags for SDK checkouts (DINO_SDK_PATH), which have no
    // prebuilt set to sit next to, by a hash of the checkout's path. Cheap to
    // make again, and dino can't tell which checkouts are still around:
    // shown, and left to clean --all.
    const cc_root = ctx.join(&.{ home, "cc" });
    for (try list(ctx, cc_root)) |name| {
        if (!isHash(name)) continue;
        const path = ctx.join(&.{ cc_root, name });
        items.append(ctx.arena, .{ .kind = "cc", .label = "dino cc flags for DINO_SDK_PATH", .path = path, .size = size(ctx, path), .unused = false }) catch @panic("OOM");
    }

    const files_root = ctx.join(&.{ home, "files" });
    for (try list(ctx, files_root)) |name| {
        const path = ctx.join(&.{ files_root, name });
        const folder_path = ctx.join(&.{ path, files.folder_file });
        if (!ctx.exists(folder_path)) continue;
        const recorded = Io.Dir.cwd().readFileAlloc(ctx.io, folder_path, ctx.arena, .limited(64 << 10)) catch "";
        const folder = std.mem.trimEnd(u8, recorded, "\r\n");
        const gone = folder.len == 0 or !ctx.exists(folder);
        items.append(ctx.arena, .{ .kind = "folder", .label = if (folder.len != 0) folder else name, .path = path, .size = size(ctx, path), .unused = gone }) catch @panic("OOM");
    }
    return items.items;
}

/// "Now" by the clock the cache's files are dated by: the time of a file
/// written into it.
fn clock(ctx: *Ctx, home: []const u8) Ctx.Error!i96 {
    const path = ctx.join(&.{ home, ".dino-cache-clock" });
    const cwd = Io.Dir.cwd();
    cwd.writeFile(ctx.io, .{ .sub_path = path, .data = "" }) catch |e| return ctx.fail("writing {s}: {t}", .{ path, e });
    const stat = cwd.statFile(ctx.io, path, .{}) catch |e| return ctx.fail("reading {s}: {t}", .{ path, e });
    return stat.mtime.nanoseconds;
}

fn old(ctx: *Ctx, path: []const u8, now: i96) Ctx.Error!bool {
    const stat = Io.Dir.cwd().statFile(ctx.io, path, .{}) catch return false;
    return now - stat.mtime.nanoseconds >= std.time.ns_per_hour;
}

/// DINO_HOME may name a folder that holds other things too, so only what
/// dino recognizes as its own is listed, and so removed.
fn isSdk(ctx: *Ctx, path: []const u8) bool {
    // Older dinos wrote no marker.
    return ctx.exists(ctx.join(&.{ path, sdk_cache.marker })) or ctx.exists(ctx.join(&.{ path, "cmake", "toolchain.cmake" }));
}

/// The 16 hex digits `dino cc` names its directories under cc/ by.
fn isHash(name: []const u8) bool {
    if (name.len != 16) return false;
    for (name) |c| if (!std.ascii.isHex(c)) return false;
    return true;
}

fn isLeftover(name: []const u8) bool {
    return std.mem.indexOf(u8, name, ".tmp-") != null or std.mem.indexOf(u8, name, ".stale-") != null;
}

/// The directories in `path`, sorted; none if it doesn't exist.
fn list(ctx: *Ctx, path: []const u8) Ctx.Error![]const []const u8 {
    var dir = Io.Dir.cwd().openDir(ctx.io, path, .{ .iterate = true }) catch |e| switch (e) {
        error.FileNotFound => return &.{},
        else => return ctx.fail("reading {s}: {t}", .{ path, e }),
    };
    defer dir.close(ctx.io);
    var names: std.ArrayList([]const u8) = .empty;
    var it = dir.iterate();
    while (it.next(ctx.io) catch |e| return ctx.fail("reading {s}: {t}", .{ path, e })) |entry| {
        if (entry.kind != .directory) continue;
        names.append(ctx.arena, ctx.arena.dupe(u8, entry.name) catch @panic("OOM")) catch @panic("OOM");
    }
    std.mem.sort([]const u8, names.items, {}, struct {
        fn lessThan(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.order(u8, a, b) == .lt;
        }
    }.lessThan);
    return names.items;
}

/// The bytes of the files under `path`; what can't be read counts as 0.
pub fn size(ctx: *Ctx, path: []const u8) u64 {
    var dir = Io.Dir.cwd().openDir(ctx.io, path, .{ .iterate = true }) catch return 0;
    defer dir.close(ctx.io);
    var walker = dir.walk(ctx.arena) catch @panic("OOM");
    defer walker.deinit();
    var total: u64 = 0;
    while (walker.next(ctx.io) catch null) |entry| {
        if (entry.kind != .file) continue;
        const stat = entry.dir.statFile(ctx.io, entry.basename, .{}) catch continue;
        total += stat.size;
    }
    return total;
}

fn show(ctx: *Ctx, home: []const u8, items: []const Item) u8 {
    ctx.print("{s}\n", .{home});
    var total: u64 = 0;
    var unused: u64 = 0;
    var folders: usize = 0;
    var folders_size: u64 = 0;
    var gone: usize = 0;
    var gone_size: u64 = 0;
    for (items) |item| {
        total += item.size;
        if (item.unused) unused += item.size;
        // Folders, one line for all: there's one a day in some workflows.
        if (std.mem.eql(u8, item.kind, "folder")) {
            if (item.unused) {
                gone += 1;
                gone_size += item.size;
            } else {
                folders += 1;
                folders_size += item.size;
            }
            continue;
        }
        ctx.print("    {s:<9} {s:<36} {s:>10}  {s}\n", .{ item.kind, item.label, build.formatSize(ctx.arena, item.size), if (item.unused) "unused" else "in use" });
    }
    if (folders != 0) ctx.print("    {s:<9} {s:<36} {s:>10}  in use\n", .{ "folders", ctx.sprint("{d} single-file folder{s}", .{ folders, plural(folders) }), build.formatSize(ctx.arena, folders_size) });
    if (gone != 0) ctx.print("    {s:<9} {s:<36} {s:>10}  unused\n", .{ "folders", ctx.sprint("{d} that no longer exist{s}", .{ gone, if (gone == 1) "s" else "" }), build.formatSize(ctx.arena, gone_size) });
    ctx.print("total {s}", .{build.formatSize(ctx.arena, total)});
    if (unused != 0) {
        ctx.print("; `dino cache clean` frees {s}\n", .{build.formatSize(ctx.arena, unused)});
    } else {
        ctx.print("; nothing unused\n", .{});
    }
    return 0;
}

fn plural(n: usize) []const u8 {
    return if (n == 1) "" else "s";
}

fn removeUnused(ctx: *Ctx, items: []const Item) Ctx.Error!u8 {
    var freed: u64 = 0;
    var removed: usize = 0;
    for (items) |item| {
        if (!item.unused) continue;
        Io.Dir.cwd().deleteTree(ctx.io, item.path) catch |e| return ctx.fail("removing {s}: {t}", .{ item.path, e });
        ctx.print("    removed  {s} {s} ({s})\n", .{ item.kind, item.label, build.formatSize(ctx.arena, item.size) });
        freed += item.size;
        removed += 1;
    }
    if (removed == 0) {
        ctx.print("nothing unused to remove\n", .{});
    } else {
        ctx.print("freed {s}\n", .{build.formatSize(ctx.arena, freed)});
    }
    return 0;
}

/// Only what dino recognizes as its own (survey), and the folders that held
/// it once they are empty.
fn removeAll(ctx: *Ctx, home: []const u8) Ctx.Error!u8 {
    var freed: u64 = 0;
    for (try survey(ctx, home)) |item| {
        Io.Dir.cwd().deleteTree(ctx.io, item.path) catch |e| return ctx.fail("removing {s}: {t}", .{ item.path, e });
        ctx.print("    removed  {s} {s} ({s})\n", .{ item.kind, item.label, build.formatSize(ctx.arena, item.size) });
        freed += item.size;
    }
    for ([_][]const u8{ "sdk", "zig", "files", "cc" }) |part| Io.Dir.cwd().deleteDir(ctx.io, ctx.join(&.{ home, part })) catch {};
    Io.Dir.cwd().deleteFile(ctx.io, ctx.join(&.{ home, ".dino-cache-clock" })) catch {};
    ctx.print("freed {s}\n", .{build.formatSize(ctx.arena, freed)});
    return 0;
}

test isHash {
    try std.testing.expect(isHash("0123456789abcdef"));
    try std.testing.expect(!isHash("mycompiler"));
    try std.testing.expect(!isHash("0123456789abcdeg"));
}

test isLeftover {
    try std.testing.expect(isLeftover("1.0.0-abc.tmp-0123"));
    try std.testing.expect(isLeftover("1.0.0-abc.stale-0123"));
    try std.testing.expect(isLeftover("x86_64-linux-musl-release.tmp-ff"));
    try std.testing.expect(!isLeftover("1.0.0-abc"));
}
