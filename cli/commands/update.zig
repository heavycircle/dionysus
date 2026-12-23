const std = @import("std");
const builtin = @import("builtin");
const Io = std.Io;
const build_options = @import("build_options");
const Ctx = @import("../Ctx.zig");
const Args = @import("../Args.zig");
const minisign = @import("../minisign.zig");
const sdk_cache = @import("../sdk_cache.zig");
const zig = @import("../zig.zig");

pub const usage =
    \\Usage: dino update [--check] [--version <version>] [--source]
    \\
    \\Replace this dino with the newest release, then remove the SDK the old
    \\version unpacked (`dino cache clean`). A release is installed only if its
    \\SHA256SUMS is signed with dino's release key and the archive matches it, so
    \\a mirror can serve releases but not forge them. The new dino must run
    \\before it replaces this one.
    \\
    \\A nightly dino (a version such as 1.7.0-dev.12+gabcdef0) updates to the
    \\newest nightly build of main instead, signed the same way, until
    \\`--version latest` switches it back to releases.
    \\
    \\Each dino builds with the Zig it was built with. When the zig it would run
    \\(see `dino doctor`) is another version, `dino update` downloads that Zig
    \\from DINO_ZIG_URL into ~/.local/share/dino/zig, checked against Zig's
    \\signature, whether or not there is a newer dino, and removes the other
    \\Zigs there. A new dino fetches its own Zig before it replaces this one.
    \\
    \\Releases come from DINO_UPDATE_URL, laid out like GitHub's: the newest in
    \\latest/download/, the others in download/v<version>/. A file:// URL reads a
    \\folder, such as a share on a network without internet access.
    \\
    \\With --source, or when DINO_UPDATE_GIT is set, the newest vX.Y.Z tag of a
    \\git repository is built with zig instead, for a mirror of the repository
    \\that has no releases. It needs git on PATH and a zig; the git server is
    \\trusted as it is for a clone.
    \\
    \\Options:
    \\    --check             Only say whether there is a newer version
    \\    --version <v>       Install this version, an older one included;
    \\                        `nightly` switches to nightly builds, `latest`
    \\                        (or `stable`) back to releases
    \\    --source            Build a tag from git rather than download a release
    \\    -h, --help          Show this message
    \\
    \\Environment:
    \\    DINO_UPDATE_URL         Where releases are (default:
    \\                            https://github.com/heavycircle/dionysus/releases)
    \\    DINO_UPDATE_GIT         The repository --source builds from, implying it
    \\                            (default: https://github.com/heavycircle/dionysus.git)
    \\    DINO_UPDATE_PUBLIC_KEY  The minisign public key releases are signed with,
    \\                            for an organization that signs its own builds
    \\    DINO_ZIG_URL            Where Zig releases are, laid out like the default:
    \\                            https://ziglang.org/download
    \\    HTTPS_PROXY, SSL_CERT_FILE  A proxy, and CA certificates in place of the system's
    \\
;

const default_url = "https://github.com/heavycircle/dionysus/releases";
const default_git = "https://github.com/heavycircle/dionysus.git";
const default_zig_url = "https://ziglang.org/download";
/// What Zig's releases are signed with, as https://ziglang.org/download shows it.
const zig_key = "RWSGOq2NVecA2UPNdBUZykf1CCb147pkmdtYxgb3Ti+JO/wCYvhbAb/U";
/// The public half of the key release.yml signs SHA256SUMS with.
const release_key = @embedFile("../update.pub");
const exe_suffix = if (builtin.os.tag == .windows) ".exe" else "";
/// Release archives are named dino-<version>-<platform>, as scripts/dist.sh does.
const platform = @tagName(builtin.cpu.arch) ++ "-" ++ @tagName(builtin.os.tag);
const archive_ext = if (builtin.os.tag == .windows) ".zip" else ".tar.xz";
const archive_suffix = "-" ++ platform ++ archive_ext;

const Channel = enum { release, nightly };

/// A prerelease dino (1.7.0-dev.12+gabcdef0: a nightly, or a build of main) follows nightly.
fn channelOf(version: []const u8) Channel {
    const v = std.SemanticVersion.parse(version) catch return .release;
    return if (v.pre != null) .nightly else .release;
}

test channelOf {
    try std.testing.expectEqual(Channel.nightly, channelOf("1.7.0-dev.12+gabcdef0"));
    try std.testing.expectEqual(Channel.release, channelOf("1.6.0"));
}

pub fn main(ctx: *Ctx, argv: []const []const u8) Ctx.Error!u8 {
    var args: Args = .{ .items = argv };
    var check = false;
    var source = ctx.env.get("DINO_UPDATE_GIT") != null;
    var wanted: ?[]const u8 = null;
    // Asked for by name: switched to even when it isn't newer.
    var channel: ?Channel = null;
    while (args.next()) |arg| {
        if (Args.isHelp(arg)) {
            ctx.print("{s}", .{usage});
            return 0;
        } else if (std.mem.eql(u8, arg, "--check")) {
            check = true;
        } else if (std.mem.eql(u8, arg, "--source")) {
            source = true;
        } else if (try args.value(ctx, arg, &.{"--version"})) |v| {
            wanted = null;
            channel = null;
            if (std.mem.eql(u8, v, "nightly")) {
                channel = .nightly;
            } else if (std.mem.eql(u8, v, "latest") or std.mem.eql(u8, v, "stable")) {
                channel = .release;
            } else {
                const bare = if (std.mem.startsWith(u8, v, "v")) v[1..] else v;
                _ = std.SemanticVersion.parse(bare) catch return ctx.usage("--version {s}: not a version such as 1.6.0, nor nightly or latest", .{v});
                wanted = bare;
            }
        } else {
            return ctx.usage("unknown argument '{s}'\n\n{s}", .{ arg, usage });
        }
    }

    const current = build_options.version;
    const exe = std.process.executablePathAlloc(ctx.io, ctx.arena) catch |e| return ctx.fail("finding this dino's path: {t}", .{e});
    if (!check) try checkReplaceable(ctx, exe);

    const stderr = Io.File.stderr();
    var fetcher: Fetcher = .{ .ctx = ctx, .live = if (stderr.enableAnsiEscapeCodes(ctx.io)) |_| true else |_| false };
    // Asked for itself, as `install` asks a new dino: nothing to look up.
    if (!check and wanted != null and std.mem.eql(u8, wanted.?, current)) {
        try ensureZig(ctx, &fetcher);
        ctx.print("dino {s} is installed already\n", .{current});
        return 0;
    }
    if (source and channel == .nightly) return ctx.usage("--source builds release tags, not nightly", .{});
    const follows = channel orelse channelOf(current);
    const found: Found = if (source)
        try newestTag(ctx, wanted)
    else if (wanted == null and follows == .nightly)
        try newestNightly(ctx, &fetcher)
    else
        try newestRelease(ctx, &fetcher, wanted);
    const installed = if (channel != null) std.mem.eql(u8, found.version, current) else !isNewer(found.version, current);
    if (wanted == null and installed) {
        if (!check) try ensureZig(ctx, &fetcher);
        const kind = if (source) "tag" else if (follows == .nightly) "nightly" else "release";
        ctx.print("dino {s} is up to date (the newest {s} is {s})\n", .{ current, kind, found.version });
        return 0;
    }
    if (check) {
        ctx.print("dino {s} is available (this is {s}); `dino update` installs it\n", .{ found.version, current });
        return 0;
    }

    const work = ctx.join(&.{ try sdk_cache.home(ctx), "update", found.version });
    const cwd = Io.Dir.cwd();
    cwd.deleteTree(ctx.io, work) catch {};
    defer cwd.deleteTree(ctx.io, work) catch {};
    cwd.createDirPath(ctx.io, work) catch |e| return ctx.fail("creating {s}: {t}", .{ work, e });
    if (source) try ensureZig(ctx, &fetcher);
    const new = if (source) try buildTag(ctx, found, work) else try download(ctx, &fetcher, found, work);

    try install(ctx, exe, new, found.version);
    ctx.print("dino {s} -> {s} ({s})\n", .{ current, found.version, exe });
    // The new dino's, which knows its own SDK from the old version's, now unused.
    if (ctx.exec(&.{ exe, "cache", "clean" }, .{}) catch null) |code| {
        if (code != 0) ctx.warn("`dino cache clean` failed; run it again to remove the old SDK", .{});
    }
    return 0;
}

const Found = struct {
    version: []const u8,
    /// The archive's URL and SHA-256 for a release; the repository for a source build.
    url: []const u8 = "",
    sha256: [32]u8 = undefined,
};

/// A dino that a package manager installed is that manager's to update, and
/// one in a directory this user can't write to can't be replaced: both are
/// refused before anything is downloaded.
fn checkReplaceable(ctx: *Ctx, exe: []const u8) Ctx.Error!void {
    for ([_][]const u8{ "/nix/store/", "/Cellar/", "/homebrew/" }) |managed| {
        if (std.mem.indexOf(u8, exe, managed) != null)
            return ctx.fail("{s} belongs to a package manager: update it with that", .{exe});
    }
    const probe = ctx.sprint("{s}.update-probe", .{exe});
    const cwd = Io.Dir.cwd();
    cwd.writeFile(ctx.io, .{ .sub_path = probe, .data = "" }) catch |e|
        return ctx.fail("can't write next to {s} ({t}): update it the way it was installed, or with the rights to that directory", .{ exe, e });
    cwd.deleteFile(ctx.io, probe) catch {};
    // What a previous update on Windows renamed aside.
    if (builtin.os.tag == .windows) cwd.deleteFile(ctx.io, ctx.sprint("{s}.old", .{exe})) catch {};
}

/// Fetches the Zig this dino needs into zig.dir, unless the zig it would run
/// is that version already, then removes the other Zigs in zig.root.
fn ensureZig(ctx: *Ctx, fetcher: *Fetcher) Ctx.Error!void {
    if (!zig.versionOk(zig.foundVersion(ctx))) try fetchZig(ctx, fetcher);
    const root = zig.root(ctx) orelse return;
    var dir = Io.Dir.cwd().openDir(ctx.io, root, .{ .iterate = true }) catch return;
    defer dir.close(ctx.io);
    // Named first: deleting while iterating may skip entries.
    var others: std.ArrayList([]const u8) = .empty;
    var it = dir.iterate();
    while (it.next(ctx.io) catch null) |entry| {
        if (std.mem.eql(u8, entry.name, zig.version)) continue;
        others.append(ctx.arena, ctx.arena.dupe(u8, entry.name) catch @panic("OOM")) catch @panic("OOM");
    }
    for (others.items) |name| dir.deleteTree(ctx.io, name) catch |e| ctx.warn("removing {s}: {t}", .{ ctx.join(&.{ root, name }), e });
}

fn fetchZig(ctx: *Ctx, fetcher: *Fetcher) Ctx.Error!void {
    const folder = "zig-" ++ platform ++ "-" ++ zig.version;
    const name = folder ++ if (builtin.os.tag == .windows) ".zip" else ".tar.xz";
    const base = std.mem.trimEnd(u8, nonEmpty(ctx.env.get("DINO_ZIG_URL")) orelse default_zig_url, "/");
    const url = ctx.sprint("{s}/{s}/{s}", .{ base, zig.version, name });
    ctx.step("downloading {s}", .{url});
    const bytes = try fetcher.get(url);
    const sig = try fetcher.get(ctx.sprint("{s}.minisig", .{url}));
    const key = minisign.PublicKey.parse(zig_key) catch unreachable;
    const trusted = minisign.verify(key, sig, bytes) catch |e|
        return ctx.fail("{s} isn't signed with Zig's key ({t}): not installing it", .{ url, e });
    // The file name is signed too, so a mirror can't pass another Zig off as this one.
    if (!std.mem.eql(u8, field(trusted, "file:") orelse "", name)) return ctx.fail("{s}'s signature is for another file: not installing it", .{url});

    const dest = try zig.dir(ctx);
    const cwd = Io.Dir.cwd();
    var suffix: [8]u8 = undefined;
    ctx.io.random(&suffix);
    const tmp = ctx.sprint("{s}.tmp-{x}", .{ dest, &suffix });
    defer cwd.deleteTree(ctx.io, tmp) catch {};
    cwd.createDirPath(ctx.io, tmp) catch |e| return ctx.fail("creating {s}: {t}", .{ tmp, e });
    var out = cwd.openDir(ctx.io, tmp, .{}) catch |e| return ctx.fail("opening {s}: {t}", .{ tmp, e });
    defer out.close(ctx.io);
    unpack(fetcher, bytes, out, tmp) catch |e| return ctx.fail("unpacking {s}: {t}", .{ url, e });
    // Only one that doesn't answer `zig version` can be there already.
    cwd.deleteTree(ctx.io, dest) catch {};
    Io.Dir.rename(cwd, ctx.join(&.{ tmp, folder }), cwd, dest, ctx.io) catch |e|
        return ctx.fail("installing Zig to {s}: {t}", .{ dest, e });
}

/// The value of `key` in a minisign trusted comment (`timestamp:…<tab>file:<name><tab>hashed`).
fn field(trusted: []const u8, key: []const u8) ?[]const u8 {
    var fields = std.mem.splitScalar(u8, trusted, '\t');
    while (fields.next()) |f| {
        if (std.mem.startsWith(u8, f, key)) return f[key.len..];
    }
    return null;
}

test field {
    const trusted = "timestamp:1793729090\tfile:zig-x86_64-linux-0.17.1.tar.xz\thashed";
    try std.testing.expectEqualStrings("zig-x86_64-linux-0.17.1.tar.xz", field(trusted, "file:").?);
    try std.testing.expectEqualStrings("1.7.0-dev.3+gabc", field("version:1.7.0-dev.3+gabc", "version:").?);
    try std.testing.expectEqual(null, field("timestamp:1", "file:"));
    _ = try minisign.PublicKey.parse(zig_key);
}

fn newestRelease(ctx: *Ctx, fetcher: *Fetcher, wanted: ?[]const u8) Ctx.Error!Found {
    const base = releasesUrl(ctx);
    const dir = if (wanted) |v| ctx.sprint("{s}/download/v{s}", .{ base, v }) else ctx.sprint("{s}/latest/download", .{base});
    const signed = try signedSums(ctx, fetcher, dir) orelse
        return ctx.fail("{s} has no SHA256SUMS.minisig: releases before dino 1.6.0 aren't signed, so `dino update` can't install them", .{dir});
    const entry = archiveEntry(signed.sums) orelse return ctx.fail("{s}/SHA256SUMS lists no dino for {s}", .{ dir, platform });
    _ = std.SemanticVersion.parse(entry.version) catch return ctx.fail("{s}/SHA256SUMS lists no dino release for {s}", .{ dir, platform });
    if (wanted) |v| if (!std.mem.eql(u8, entry.version, v))
        return ctx.fail("{s}/SHA256SUMS is for {s}, not {s}", .{ dir, entry.version, v });
    return .{ .version = entry.version, .url = ctx.sprint("{s}/{s}", .{ dir, entry.name }), .sha256 = entry.sha256 };
}

/// The nightly build of main. Its archives are dino-nightly-<platform>, so its
/// version is in its signature's trusted comment (`version:1.7.0-dev.12+gabcdef0`).
fn newestNightly(ctx: *Ctx, fetcher: *Fetcher) Ctx.Error!Found {
    const dir = ctx.sprint("{s}/download/nightly", .{releasesUrl(ctx)});
    const signed = try signedSums(ctx, fetcher, dir);
    const version = if (signed) |sig| field(sig.trusted, "version:") orelse "" else "";
    _ = std.SemanticVersion.parse(version) catch
        return ctx.fail("{s}/SHA256SUMS isn't signed with its version: nightlies built before dino 1.7.0 can't be installed by `dino update`", .{dir});
    const entry = archiveEntry(signed.?.sums) orelse return ctx.fail("{s}/SHA256SUMS lists no dino for {s}", .{ dir, platform });
    if (!std.mem.eql(u8, entry.version, "nightly")) return ctx.fail("{s}/SHA256SUMS lists no nightly dino for {s}", .{ dir, platform });
    return .{ .version = version, .url = ctx.sprint("{s}/{s}", .{ dir, entry.name }), .sha256 = entry.sha256 };
}

fn releasesUrl(ctx: *Ctx) []const u8 {
    return std.mem.trimEnd(u8, nonEmpty(ctx.env.get("DINO_UPDATE_URL")) orelse default_url, "/");
}

const Signed = struct { sums: []const u8, trusted: []const u8 };

/// `dir`'s SHA256SUMS, checked against dino's release key; null when it has no signature.
fn signedSums(ctx: *Ctx, fetcher: *Fetcher, dir: []const u8) Ctx.Error!?Signed {
    const key_text = nonEmpty(ctx.env.get("DINO_UPDATE_PUBLIC_KEY")) orelse lastLine(release_key);
    if (key_text.len == 0) return ctx.fail("this dino was built without a release key: set DINO_UPDATE_PUBLIC_KEY, or use --source", .{});
    const key = minisign.PublicKey.parse(key_text) catch |e| return ctx.fail("the release public key isn't a minisign key ({t})", .{e});
    const sums = try fetcher.get(ctx.sprint("{s}/SHA256SUMS", .{dir}));
    const sig = try fetcher.getOptional(ctx.sprint("{s}/SHA256SUMS.minisig", .{dir})) orelse return null;
    const trusted = minisign.verify(key, sig, sums) catch |e|
        return ctx.fail("{s}/SHA256SUMS isn't signed with dino's release key ({t}): not installing anything from it", .{ dir, e });
    return .{ .sums = sums, .trusted = trusted };
}

const Entry = struct { name: []const u8, version: []const u8, sha256: [32]u8 };

/// This platform's archive in a SHA256SUMS (`<hex>  <name>`, as sha256sum
/// writes it, `*` for binary mode included).
fn archiveEntry(sums: []const u8) ?Entry {
    var lines = std.mem.tokenizeAny(u8, sums, "\r\n");
    while (lines.next()) |line| {
        if (line.len < 66) continue;
        const name = std.mem.trimStart(u8, std.mem.trimStart(u8, line[64..], " "), "*");
        if (!std.mem.startsWith(u8, name, "dino-") or !std.mem.endsWith(u8, name, archive_suffix)) continue;
        var sha: [32]u8 = undefined;
        _ = std.fmt.hexToBytes(&sha, line[0..64]) catch continue;
        return .{ .name = name, .version = name["dino-".len .. name.len - archive_suffix.len], .sha256 = sha };
    }
    return null;
}

test archiveEntry {
    const hash = "9a599b48ba6eb7b1e80f12f36b94ceca7c00b7a5173c95c3efc88d9822957e73";
    const sums = hash ++ "  dino-1.6.0-other-platform.tar.xz\n" ++ hash ++ " *dino-1.6.0" ++ archive_suffix ++ "\r\n";
    const got = archiveEntry(sums).?;
    try std.testing.expectEqualStrings("1.6.0", got.version);
    try std.testing.expectEqualStrings("dino-1.6.0" ++ archive_suffix, got.name);
    try std.testing.expectEqual(0x9a, got.sha256[0]);
    try std.testing.expectEqualStrings("nightly", archiveEntry(hash ++ "  dino-nightly" ++ archive_suffix ++ "\n").?.version);
}

fn download(ctx: *Ctx, fetcher: *Fetcher, found: Found, work: []const u8) Ctx.Error![]const u8 {
    ctx.step("downloading {s}", .{found.url});
    const bytes = try fetcher.get(found.url);
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(bytes, &digest, .{});
    if (!std.mem.eql(u8, &digest, &found.sha256))
        return ctx.fail("{s} doesn't match its SHA256SUMS entry: not installing it", .{found.url});

    const out_path = ctx.join(&.{ work, "release" });
    const cwd = Io.Dir.cwd();
    cwd.createDirPath(ctx.io, out_path) catch |e| return ctx.fail("creating {s}: {t}", .{ out_path, e });
    var out = cwd.openDir(ctx.io, out_path, .{}) catch |e| return ctx.fail("opening {s}: {t}", .{ out_path, e });
    defer out.close(ctx.io);
    unpack(fetcher, bytes, out, work) catch |e| return ctx.fail("unpacking {s}: {t}", .{ found.url, e });
    // Every archive holds one folder named as it is: dino-1.6.0-x86_64-linux/, dino-nightly-x86_64-linux/.
    const name = std.fs.path.basenamePosix(found.url);
    return ctx.join(&.{ out_path, name[0 .. name.len - archive_ext.len], "dino" ++ exe_suffix });
}

fn unpack(fetcher: *Fetcher, bytes: []const u8, out: Io.Dir, work: []const u8) !void {
    const ctx = fetcher.ctx;
    fetcher.status("unpacking", .{});
    defer fetcher.clear();
    if (builtin.os.tag != .windows) {
        var in: Io.Reader = .fixed(bytes);
        var xz = try std.compress.xz.Decompress.init(&in, std.heap.smp_allocator, &.{});
        defer xz.deinit();
        return std.tar.extract(ctx.io, out, &xz.reader, .{});
    }
    // std.zip reads from a file, which it seeks in.
    const zip_path = ctx.join(&.{ work, "release.zip" });
    try Io.Dir.cwd().writeFile(ctx.io, .{ .sub_path = zip_path, .data = bytes });
    var file = try Io.Dir.cwd().openFile(ctx.io, zip_path, .{});
    defer file.close(ctx.io);
    var buffer: [4096]u8 = undefined;
    var reader = file.reader(ctx.io, &buffer);
    return std.zip.extract(out, &reader, .{ .allow_backslashes = true });
}

/// The newest vX.Y.Z tag of DINO_UPDATE_GIT (no prerelease), or `wanted`'s.
fn newestTag(ctx: *Ctx, wanted: ?[]const u8) Ctx.Error!Found {
    const git = ctx.findProgram("git") orelse return ctx.fail("--source needs git on PATH", .{});
    const repo = nonEmpty(ctx.env.get("DINO_UPDATE_GIT")) orelse default_git;
    const listed = try ctx.capture(&.{ git, "ls-remote", "--tags", "--refs", repo });
    if (listed.code != 0) return ctx.fail("listing the tags of {s}:\n{s}", .{ repo, listed.stderr });
    const tag = pickTag(listed.stdout, wanted) orelse
        return if (wanted) |v| ctx.fail("{s} has no tag v{s}", .{ repo, v }) else ctx.fail("{s} has no vX.Y.Z tag", .{repo});
    return .{ .version = tag, .url = repo };
}

/// From `git ls-remote --tags` output: `wanted` if listed, else the newest
/// release version.
fn pickTag(listed: []const u8, wanted: ?[]const u8) ?[]const u8 {
    var best: ?[]const u8 = null;
    var lines = std.mem.tokenizeAny(u8, listed, "\r\n");
    while (lines.next()) |line| {
        const at = std.mem.indexOf(u8, line, "refs/tags/v") orelse continue;
        const version = line[at + "refs/tags/v".len ..];
        if (wanted) |v| {
            if (std.mem.eql(u8, version, v)) return version;
            continue;
        }
        const parsed = std.SemanticVersion.parse(version) catch continue;
        if (parsed.pre != null) continue;
        if (best == null or isNewer(version, best.?)) best = version;
    }
    return best;
}

test pickTag {
    const listed = "a1\trefs/tags/v1.2.0\na2\trefs/tags/v1.10.0\na3\trefs/tags/v2.0.0-rc1\na4\trefs/tags/stable\na5\trefs/tags/v1.9.3\n";
    try std.testing.expectEqualStrings("1.10.0", pickTag(listed, null).?);
    try std.testing.expectEqualStrings("2.0.0-rc1", pickTag(listed, "2.0.0-rc1").?);
    try std.testing.expectEqual(null, pickTag(listed, "3.0.0"));
    try std.testing.expectEqual(null, pickTag("", null));
}

fn buildTag(ctx: *Ctx, found: Found, work: []const u8) Ctx.Error![]const u8 {
    const git = ctx.findProgram("git") orelse return ctx.fail("--source needs git on PATH", .{});
    const zig_exe = zig.find(ctx) orelse return ctx.fail("--source needs zig", .{});
    const src = ctx.join(&.{ work, "src" });
    ctx.step("cloning v{s} of {s}", .{ found.version, found.url });
    const tag = ctx.sprint("v{s}", .{found.version});
    if (try ctx.exec(&.{ git, "-c", "advice.detachedHead=false", "clone", "--quiet", "--depth", "1", "--branch", tag, found.url, src }, .{}) != 0)
        return ctx.fail("cloning {s} of {s} failed", .{ tag, found.url });
    ctx.step("building dino {s}", .{found.version});
    const prefix = ctx.join(&.{ work, "out" });
    if (try ctx.exec(&.{ zig_exe, "build", "-Drelease", "--prefix", prefix }, .{ .cwd = src }) != 0)
        return ctx.fail("building {s} failed", .{tag});
    return ctx.join(&.{ prefix, "bin", "dino" ++ exe_suffix });
}

/// Puts `new` in `exe`'s place once it runs and reports `version`: written
/// next to it first, so the rename is atomic and an interrupted update
/// leaves the old dino in place.
fn install(ctx: *Ctx, exe: []const u8, new: []const u8, version: []const u8) Ctx.Error!void {
    const ran = try ctx.capture(&.{ new, "version" });
    const said = std.mem.trim(u8, ran.stdout, " \r\n");
    if (ran.code != 0 or !std.mem.eql(u8, said, ctx.sprint("dino {s}", .{version})))
        return ctx.fail("the new dino doesn't run here or isn't {s} (it says '{s}'); this one is unchanged", .{ version, said });
    // Only the new dino knows which Zig it needs.
    ctx.step("fetching the Zig dino {s} needs", .{version});
    // Its progress and errors are on stderr; its stdout would say it "is installed already".
    if (try ctx.exec(&.{ new, "update", "--version", version }, .{ .discard_stdout = true }) != 0)
        return ctx.fail("the new dino couldn't fetch its Zig; this one is unchanged", .{});

    const cwd = Io.Dir.cwd();
    const staged = ctx.sprint("{s}.new", .{exe});
    cwd.copyFile(new, cwd, staged, ctx.io, .{}) catch |e| return ctx.fail("writing {s}: {t}", .{ staged, e });
    // The old dino's mode: chmod skips the umask, so .executable_file would be 0o777.
    const mode = (cwd.statFile(ctx.io, exe, .{}) catch |e| return ctx.fail("reading {s}: {t}", .{ exe, e })).permissions;
    cwd.setFilePermissions(ctx.io, staged, mode, .{}) catch |e| return ctx.fail("making {s} executable: {t}", .{ staged, e });
    // Windows can't replace a running program, but can rename it.
    if (builtin.os.tag == .windows) {
        const old = ctx.sprint("{s}.old", .{exe});
        Io.Dir.rename(cwd, exe, cwd, old, ctx.io) catch |e| return ctx.fail("moving {s} aside: {t}", .{ exe, e });
        Io.Dir.rename(cwd, staged, cwd, exe, ctx.io) catch |e| {
            Io.Dir.rename(cwd, old, cwd, exe, ctx.io) catch {};
            return ctx.fail("replacing {s}: {t}", .{ exe, e });
        };
        return;
    }
    Io.Dir.rename(cwd, staged, cwd, exe, ctx.io) catch |e| {
        cwd.deleteFile(ctx.io, staged) catch {};
        return ctx.fail("replacing {s}: {t}", .{ exe, e });
    };
}

/// Reads https:// and http:// URLs, and file:// ones from disk.
const Fetcher = struct {
    ctx: *Ctx,
    client: ?std.http.Client = null,
    /// Whether stderr is a terminal, which gets a status line.
    live: bool,

    fn get(f: *Fetcher, url: []const u8) Ctx.Error![]const u8 {
        return try f.getOptional(url) orelse f.ctx.fail("{s} doesn't exist", .{url});
    }

    /// Null for a file that doesn't exist (HTTP 404).
    fn getOptional(f: *Fetcher, url: []const u8) Ctx.Error!?[]const u8 {
        const ctx = f.ctx;
        if (std.mem.startsWith(u8, url, "file://")) {
            const path = filePath(ctx.arena, url);
            return Io.Dir.cwd().readFileAlloc(ctx.io, path, ctx.arena, .limited(256 << 20)) catch |e| switch (e) {
                error.FileNotFound => null,
                else => ctx.fail("reading {s}: {t}", .{ path, e }),
            };
        }
        const client = try f.http();
        var body: Io.Writer.Allocating = .init(ctx.arena);
        const code = f.stream(client, url, &body.writer) catch |e| return ctx.fail("downloading {s}: {t}", .{ url, e });
        if (code == .not_found) return null;
        if (code != .ok)
            return ctx.fail("downloading {s}: HTTP {d} {s}", .{ url, @backingInt(code), code.phrase() orelse "" });
        return body.written();
    }

    /// `std.http.Client.fetch`, with a status line for each stage that can hang.
    fn stream(f: *Fetcher, client: *std.http.Client, url: []const u8, body: *Io.Writer) !std.http.Status {
        const io = f.ctx.io;
        const uri = try std.Uri.parse(url);
        const host = (uri.host orelse return error.UriMissingHost).percent_encoded;
        defer f.clear();
        f.status("connecting to {s}", .{host});
        var req = try client.request(.GET, uri, .{});
        defer req.deinit();
        // Redirects are followed in here, GitHub's to its download host included.
        f.status("waiting for {s}", .{host});
        try req.sendBodiless();
        var redirect_buffer: [8 * 1024]u8 = undefined;
        var response = try req.receiveHead(&redirect_buffer);

        const code = response.head.status;
        const total = response.head.content_length;
        const window: []u8 = if (response.head.content_encoding == .identity) &.{} else try f.ctx.arena.alloc(u8, std.compress.flate.max_window_len);
        var transfer_buffer: [64]u8 = undefined;
        var decompress: std.http.Decompress = undefined;
        const reader = response.readerDecompressing(&transfer_buffer, &decompress, window);

        const name = std.fs.path.basenamePosix(url);
        const start = Io.Clock.awake.now(io);
        var drawn: i64 = 0;
        var got: u64 = 0;
        // The speed of the last second or so: an average would hide a download that slowed down.
        var rate: u64 = 0;
        var since: i64 = 0;
        var before: u64 = 0;
        while (true) {
            got += reader.stream(body, .unlimited) catch |e| switch (e) {
                error.EndOfStream => return code,
                error.ReadFailed => return response.bodyErr().?,
                else => |other| return other,
            };
            const ms = start.durationTo(Io.Clock.awake.now(io)).toMilliseconds();
            if (ms - drawn < 100) continue;
            drawn = ms;
            if (since == 0 or ms - since >= 1000) rate = (got - before) * 1000 / @as(u64, @intCast(ms - since));
            if (ms - since >= 1000) {
                since = ms;
                before = got;
            }
            var buffer: [bar_width]u8 = undefined;
            if (total) |t| {
                f.status("{s} [{s}] {Bi:.1}/{Bi:.1} {Bi:.1}/s", .{ name, bar(&buffer, got, t), got, t, rate });
            } else {
                f.status("{s} {Bi:.1} {Bi:.1}/s", .{ name, got, rate });
            }
        }
    }

    /// Replaces the status line, cut rather than wrapped at the terminal's edge.
    fn status(f: *Fetcher, comptime fmt: []const u8, args: anytype) void {
        if (!f.live) return;
        f.ctx.err.print("\r\x1b[K\x1b[?7l" ++ fmt ++ "\x1b[?7h", args) catch {};
        f.ctx.err.flush() catch {};
    }

    fn clear(f: *Fetcher) void {
        f.status("", .{});
    }

    fn http(f: *Fetcher) Ctx.Error!*std.http.Client {
        if (f.client) |*c| return c;
        const ctx = f.ctx;
        f.client = .{ .allocator = std.heap.smp_allocator, .io = ctx.io };
        const c = &f.client.?;
        c.initDefaultProxies(ctx.arena, ctx.env) catch |e| return ctx.fail("reading the proxy variables: {t}", .{e});
        // As OpenSSL takes it: these certificates instead of the system's.
        if (nonEmpty(ctx.env.get("SSL_CERT_FILE"))) |file| {
            const now = Io.Clock.real.now(ctx.io);
            const abs = std.fs.path.resolve(ctx.arena, &.{file}) catch @panic("OOM");
            c.ca_bundle.addCertsFromFilePathAbsolute(c.allocator, ctx.io, now, abs) catch |e|
                return ctx.fail("reading SSL_CERT_FILE {s}: {t}", .{ file, e });
            c.now = now;
        }
        return c;
    }
};

const bar_width = 20;

fn bar(buffer: *[bar_width]u8, got: u64, total: u64) []const u8 {
    const filled: usize = @intCast(@min(got, total) * bar_width / @max(total, 1));
    @memset(buffer[0..filled], '#');
    @memset(buffer[filled..], '-');
    return buffer;
}

test bar {
    var buffer: [bar_width]u8 = undefined;
    try std.testing.expectEqualStrings("--------------------", bar(&buffer, 0, 0));
    try std.testing.expectEqualStrings("##########----------", bar(&buffer, 50, 100));
    // More than Content-Length says: a compressed response.
    try std.testing.expectEqualStrings("####################", bar(&buffer, 300, 100));
}

/// file:///srv/dino or, on Windows, file:///C:/dino, percent-escapes decoded.
fn filePath(arena: std.mem.Allocator, url: []const u8) []const u8 {
    const raw = arena.dupe(u8, url["file://".len..]) catch @panic("OOM");
    const path = std.Uri.percentDecodeInPlace(raw);
    if (path.len >= 3 and path[0] == '/' and path[2] == ':') return path[1..];
    return path;
}

test filePath {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    try std.testing.expectEqualStrings("/srv/dino mirror/x", filePath(a, "file:///srv/dino%20mirror/x"));
    try std.testing.expectEqualStrings("C:/dino", filePath(a, "file:///C:/dino"));
}

/// Whether `a` is a newer version than `b`; an unparsable `b` is older.
fn isNewer(a: []const u8, b: []const u8) bool {
    const va = std.SemanticVersion.parse(a) catch return false;
    const vb = std.SemanticVersion.parse(b) catch return true;
    return va.order(vb) == .gt;
}

test isNewer {
    try std.testing.expect(isNewer("1.6.0", "1.6.0-dev.3+g1234567"));
    try std.testing.expect(isNewer("1.10.0", "1.9.9"));
    try std.testing.expect(!isNewer("1.5.2", "1.6.0-dev.3+g1234567"));
    try std.testing.expect(!isNewer("1.6.0", "1.6.0"));
}

/// The key of a minisign .pub file: its last line.
fn lastLine(text: []const u8) []const u8 {
    const trimmed = std.mem.trim(u8, text, " \r\n");
    const start = if (std.mem.lastIndexOfScalar(u8, trimmed, '\n')) |i| i + 1 else 0;
    return std.mem.trim(u8, trimmed[start..], " \r");
}

fn nonEmpty(value: ?[]const u8) ?[]const u8 {
    const v = value orelse return null;
    return if (v.len == 0) null else v;
}
