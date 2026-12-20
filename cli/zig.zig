//! The Zig dino compiles with: the one `dino update` fetched for this dino,
//! else `zig` on PATH.
const std = @import("std");
const builtin = @import("builtin");
const Ctx = @import("Ctx.zig");

/// The Zig that built dino, which it is developed and tested with
/// (minimum_zig_version in build.zig.zon).
pub const version = builtin.zig_version_string;
const tested = builtin.zig_version;
const exe_name = if (builtin.os.tag == .windows) "zig.exe" else "zig";

/// Where `dino update` keeps Zigs, one folder per version. It is installed
/// data, not cache, so `dino cache` leaves it alone: $DINO_HOME/zig, else
/// ~/.local/share/dino/zig and the platform's equivalent.
pub fn root(ctx: *Ctx) ?[]const u8 {
    if (nonEmpty(ctx.env.get("DINO_HOME"))) |home| return ctx.join(&.{ home, "zig" });
    const base = switch (builtin.os.tag) {
        .windows => nonEmpty(ctx.env.get("LOCALAPPDATA")),
        .macos => if (nonEmpty(ctx.env.get("HOME"))) |h| ctx.join(&.{ h, "Library", "Application Support" }) else null,
        else => nonEmpty(ctx.env.get("XDG_DATA_HOME")) orelse
            if (nonEmpty(ctx.env.get("HOME"))) |h| ctx.join(&.{ h, ".local", "share" }) else null,
    } orelse return null;
    return ctx.join(&.{ base, "dino", "zig" });
}

/// Where `dino update` puts this dino's Zig: <root>/0.17.1.
pub fn dir(ctx: *Ctx) Ctx.Error![]const u8 {
    const r = root(ctx) orelse return ctx.fail("cannot locate a data directory; set DINO_HOME", .{});
    return ctx.join(&.{ r, version });
}

/// The zig to run, or null when there is none.
pub fn find(ctx: *Ctx) ?[]const u8 {
    if (root(ctx)) |r| {
        const own = ctx.join(&.{ r, version, exe_name });
        if (ctx.exists(own)) return own;
    }
    return ctx.findProgram("zig");
}

fn nonEmpty(value: ?[]const u8) ?[]const u8 {
    const v = value orelse return null;
    return if (v.len == 0) null else v;
}

/// What `zig version` printed, or "" without a zig that answers.
pub fn foundVersion(ctx: *Ctx) []const u8 {
    const exe = find(ctx) orelse return "";
    const result = std.process.run(ctx.arena, ctx.io, .{
        .argv = &.{ exe, "version" },
        .stdout_limit = .limited(4096),
        .stderr_limit = .limited(4096),
    }) catch return "";
    if (Ctx.exitCode(result.term) != 0) return "";
    return std.mem.trim(u8, result.stdout, " \r\n");
}

/// `zig version` prints "0.17.1", or "0.18.0-dev.123+abcdef" for a development
/// build. Zig changes its language and build system between minor versions,
/// so another minor version is not expected to work; a patch release is.
pub fn versionOk(line: []const u8) bool {
    const v = std.SemanticVersion.parse(line) catch return false;
    return v.major == tested.major and v.minor == tested.minor and v.pre == null;
}

/// "0.17", the versions `versionOk` takes.
pub const wanted = std.fmt.comptimePrint("{d}.{d}", .{ tested.major, tested.minor });

test versionOk {
    var buffer: [32]u8 = undefined;
    try std.testing.expect(versionOk(version));
    const patched = try std.fmt.bufPrint(&buffer, "{d}.{d}.{d}", .{ tested.major, tested.minor, tested.patch + 1 });
    try std.testing.expect(versionOk(patched));
    const next = try std.fmt.bufPrint(&buffer, "{d}.{d}.0", .{ tested.major, tested.minor + 1 });
    try std.testing.expect(!versionOk(next));
    const dev = try std.fmt.bufPrint(&buffer, "{d}.{d}.0-dev.12+abcdef123", .{ tested.major, tested.minor });
    try std.testing.expect(!versionOk(dev));
    try std.testing.expect(!versionOk(""));
    try std.testing.expect(!versionOk("zig: command failed"));
}
