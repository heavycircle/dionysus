//! Process-wide state shared by every command.
const std = @import("std");
const builtin = @import("builtin");
const Io = std.Io;
const signals = @import("signals.zig");

const Ctx = @This();

io: Io,
/// Everything dino allocates lives until exit, so one arena is enough.
arena: std.mem.Allocator,
env: *std.process.Environ.Map,
out: *Io.Writer,
err: *Io.Writer,
/// The signal that interrupted a child: commands stop instead of going on
/// to the next target, and exit 128 + this.
interrupted: ?u8 = null,
/// Children write their stdout to stderr: `dino run` keeps its stdout for
/// the program alone.
child_stdout_to_stderr: bool = false,
/// The last child's exit code in full: on Windows it is 32 bits, which the
/// u8 that exec returns can't hold (a crash is 0xC0000005).
last_status: u32 = 0,
/// Whether `out` and `err` take ANSI colors (detectColor), each followed
/// when `out` is pointed at stderr (outToStderr).
out_color: bool = false,
err_color: bool = false,

/// Returned after a message has already been shown to the user. Usage is a
/// mistake on the command line (exit 2), Reported any other failure (exit 1).
pub const Error = error{ Reported, Usage };

pub fn print(ctx: *Ctx, comptime fmt: []const u8, args: anytype) void {
    ctx.out.print(fmt, args) catch {};
    ctx.out.flush() catch {};
}

pub fn step(ctx: *Ctx, comptime fmt: []const u8, args: anytype) void {
    const s = Style.step;
    ctx.print("{s}==>{s} {s}" ++ fmt ++ "{s}\n", .{ s.on(ctx.out_color), s.off(ctx.out_color), Style.bold.on(ctx.out_color) } ++ args ++ .{s.off(ctx.out_color)});
}

pub fn warn(ctx: *Ctx, comptime fmt: []const u8, args: anytype) void {
    ctx.labeled(.warning, "warning:", fmt, args);
}

pub fn errorMessage(ctx: *Ctx, comptime fmt: []const u8, args: anytype) void {
    ctx.labeled(.failure, "error:", fmt, args);
}

fn labeled(ctx: *Ctx, style: Style, comptime label: []const u8, comptime fmt: []const u8, args: anytype) void {
    ctx.out.flush() catch {};
    ctx.err.print("{s}" ++ label ++ "{s} " ++ fmt ++ "\n", .{ style.on(ctx.err_color), style.off(ctx.err_color) } ++ args) catch {};
    ctx.err.flush() catch {};
}

/// What dino's own lines are colored with: status words as CMake and clang
/// color them, warnings yellow as in CMake.
pub const Style = enum {
    bold,
    step,
    success,
    failure,
    warning,

    pub fn on(style: Style, color: bool) []const u8 {
        if (!color) return "";
        return switch (style) {
            .bold => "\x1b[1m",
            .step => "\x1b[1;34m",
            .success => "\x1b[32m",
            .failure => "\x1b[1;31m",
            .warning => "\x1b[1;33m",
        };
    }

    pub fn off(_: Style, color: bool) []const u8 {
        return if (color) "\x1b[0m" else "";
    }
};

/// `text` in a style for stdout, padded to `width` columns: the escape codes
/// take no room on the screen, so `{s:<8}` would pad too little.
pub fn paint(ctx: *Ctx, style: Style, text: []const u8, width: usize) []const u8 {
    return ctx.sprint("{s}{s}{s}{s}", .{ style.on(ctx.out_color), text, style.off(ctx.out_color), ctx.spaces(width -| text.len) });
}

pub fn spaces(ctx: *Ctx, n: usize) []const u8 {
    const buf = ctx.arena.alloc(u8, n) catch @panic("OOM");
    @memset(buf, ' ');
    return buf;
}

/// Colors for a stream: only a terminal that takes ANSI codes (on Windows,
/// a console that virtual terminal processing could be turned on for).
/// NO_COLOR (https://no-color.org) turns them off; CLICOLOR_FORCE turns them
/// on for logs that render them, such as GitHub Actions'.
pub fn detectColor(ctx: *Ctx, file: Io.File) bool {
    return colorChoice(ctx.env) orelse if (file.enableAnsiEscapeCodes(ctx.io)) |_| true else |_| false;
}

/// The environment's say, or null to ask the terminal.
pub fn colorChoice(env: *const std.process.Environ.Map) ?bool {
    if (nonEmpty(env.get("NO_COLOR")) != null) return false;
    if (nonEmpty(env.get("CLICOLOR_FORCE"))) |v| {
        if (!std.mem.eql(u8, v, "0")) return true;
    }
    if (std.mem.eql(u8, env.get("TERM") orelse "", "dumb")) return false;
    return null;
}

test colorChoice {
    var env: std.process.Environ.Map = .init(std.testing.allocator);
    defer env.deinit();
    try std.testing.expectEqual(@as(?bool, null), colorChoice(&env));
    try env.put("CLICOLOR_FORCE", "1");
    try std.testing.expectEqual(@as(?bool, true), colorChoice(&env));
    try env.put("CLICOLOR_FORCE", "0");
    try std.testing.expectEqual(@as(?bool, null), colorChoice(&env));
    try env.put("CLICOLOR_FORCE", "1");
    try env.put("NO_COLOR", "1");
    try std.testing.expectEqual(@as(?bool, false), colorChoice(&env));
    // An empty NO_COLOR doesn't count (no-color.org).
    try env.put("NO_COLOR", "");
    try std.testing.expectEqual(@as(?bool, true), colorChoice(&env));
    _ = env.swapRemove("CLICOLOR_FORCE");
    try env.put("TERM", "dumb");
    try std.testing.expectEqual(@as(?bool, false), colorChoice(&env));
}

/// The environment for CMake, ninja and ctest, which write to the stream
/// dino's lines go to: colors as those lines have them. Ninja reads
/// CLICOLOR_FORCE but not NO_COLOR; the compiler launcher Dino.cmake sets up
/// reads DINO_COLOR.
pub fn toolEnv(ctx: *Ctx) *std.process.Environ.Map {
    const env = ctx.arena.create(std.process.Environ.Map) catch @panic("OOM");
    env.* = ctx.env.clone(ctx.arena) catch @panic("OOM");
    if (ctx.out_color) {
        env.put("DINO_COLOR", "1") catch @panic("OOM");
    } else {
        _ = env.swapRemove("DINO_COLOR");
        _ = env.swapRemove("CLICOLOR_FORCE");
    }
    return env;
}

pub const SavedOut = struct { out: *Io.Writer, color: bool };

/// dino's own lines go to stderr until restoreOut, when stdout is someone
/// else's: the program's in `dino run`, the compiler's in `dino cc`.
pub fn outToStderr(ctx: *Ctx) SavedOut {
    const saved: SavedOut = .{ .out = ctx.out, .color = ctx.out_color };
    ctx.out = ctx.err;
    ctx.out_color = ctx.err_color;
    return saved;
}

pub fn restoreOut(ctx: *Ctx, saved: SavedOut) void {
    ctx.out = saved.out;
    ctx.out_color = saved.color;
}

pub fn fail(ctx: *Ctx, comptime fmt: []const u8, args: anytype) Error {
    ctx.errorMessage(fmt, args);
    return error.Reported;
}

pub fn usage(ctx: *Ctx, comptime fmt: []const u8, args: anytype) Error {
    ctx.errorMessage(fmt, args);
    return error.Usage;
}

pub fn sprint(ctx: *Ctx, comptime format: []const u8, args: anytype) []u8 {
    return std.fmt.allocPrint(ctx.arena, format, args) catch @panic("OOM");
}

pub fn join(ctx: *Ctx, parts: []const []const u8) []u8 {
    return std.fs.path.join(ctx.arena, parts) catch @panic("OOM");
}

pub fn exists(ctx: *Ctx, path: []const u8) bool {
    Io.Dir.cwd().access(ctx.io, path, .{}) catch return false;
    return true;
}

/// Searches PATH like a shell would. Names containing a separator are checked as-is.
pub fn findProgram(ctx: *Ctx, name: []const u8) ?[]const u8 {
    if (std.mem.indexOfAny(u8, name, "/\\") != null) {
        return if (ctx.isExecutable(name)) name else null;
    }
    const path_var = ctx.env.get("PATH") orelse return null;
    var it = std.mem.tokenizeScalar(u8, path_var, std.fs.path.delimiter);
    while (it.next()) |dir| {
        const candidate = ctx.join(&.{ dir, name });
        if (builtin.os.tag != .windows) {
            if (ctx.isExecutable(candidate)) return candidate;
            continue;
        }
        // As Windows looks programs up: by the extensions in PATHEXT, never
        // an extensionless file (an MSYS or Git Bash shell script), which
        // CreateProcess can't start.
        if (std.fs.path.extension(name).len != 0 and ctx.isExecutable(candidate)) return candidate;
        var exts = std.mem.tokenizeScalar(u8, nonEmpty(ctx.env.get("PATHEXT")) orelse ".COM;.EXE;.BAT;.CMD", ';');
        while (exts.next()) |ext| {
            const with_ext = ctx.sprint("{s}{s}", .{ candidate, ext });
            if (ctx.isExecutable(with_ext)) return with_ext;
        }
    }
    return null;
}

fn nonEmpty(value: ?[]const u8) ?[]const u8 {
    const v = value orelse return null;
    return if (v.len == 0) null else v;
}

fn isExecutable(ctx: *Ctx, path: []const u8) bool {
    const stat = Io.Dir.cwd().statFile(ctx.io, path, .{}) catch return false;
    if (stat.kind == .directory) return false;
    if (builtin.os.tag == .windows) return true;
    Io.Dir.cwd().access(ctx.io, path, .{ .execute = true }) catch return false;
    return true;
}

pub const ExecOptions = struct {
    cwd: ?[]const u8 = null,
    env: ?*const std.process.Environ.Map = null,
    /// The program a crash message names, when argv[0] is a runner (qemu, wine).
    program: ?[]const u8 = null,
    discard_stdout: bool = false,
};

/// Runs a child with inherited stdio and returns its exit status,
/// using the shell convention of 128 + signal for signalled children.
/// On Linux and Windows dino waits for it even when interrupted (see
/// signals.zig); elsewhere an interrupt ends dino without waiting.
pub fn exec(ctx: *Ctx, argv: []const []const u8, options: ExecOptions) Error!u8 {
    ctx.out.flush() catch {};
    ctx.err.flush() catch {};
    var guard: signals.Guard = .install();
    defer guard.restore();
    var child = std.process.spawn(ctx.io, .{
        .argv = argv,
        .cwd = if (options.cwd) |p| .{ .path = p } else .inherit,
        .environ_map = options.env,
        .stdout = if (options.discard_stdout) .ignore else if (ctx.child_stdout_to_stderr) .{ .file = Io.File.stderr() } else .inherit,
    }) catch |e| switch (e) {
        error.FileNotFound => return ctx.fail("{s} does not exist", .{argv[0]}),
        else => return ctx.fail("unable to start {s}: {t}", .{ argv[0], e }),
    };
    guard.forwardTo(child.id.?);
    // std reports only the low byte of a Windows exit code, so 256 would pass
    // for success: read the whole code before std's wait closes the handle.
    const full: ?u32 = if (builtin.os.tag == .windows) windowsExitCode(child.id.?) else null;
    const term = child.wait(ctx.io) catch |e| return ctx.fail("waiting for {s}: {t}", .{ argv[0], e });
    if (guard.received()) |sig| ctx.interrupted = sig;
    if (guard.forwarded()) |sig| signals.signalDescendants(ctx.io, ctx.arena, sig);
    const code = exitCode(term);
    ctx.last_status = full orelse code;
    if (ctx.interrupted == null) reportCrash(ctx, options.program orelse argv[0], term, full);
    return statusByte(ctx.last_status);
}

/// Says that a child crashed: dino exits with its status, not its signal, so the shell
/// doesn't ("terminated by signal SIGSEGV").
fn reportCrash(ctx: *Ctx, program: []const u8, term: std.process.Child.Term, full: ?u32) void {
    if (builtin.os.tag == .windows) {
        // NTSTATUS error codes, such as 0xC0000005 for an access violation.
        const status = full orelse return;
        if (status < 0xC0000000) return;
        const name = std.enums.tagName(windows.NTSTATUS, @fromBackingInt(@intCast(status))) orelse "";
        ctx.errorMessage("{s} crashed with 0x{X} ({s})", .{ program, status, name });
        return;
    }
    if (term != .signal) return;
    const sig = term.signal;
    // Quiet as in a shell: Ctrl-C, and `dino run | head` closing the pipe.
    if (sig == .INT or sig == .PIPE) return;
    const name = std.enums.tagName(std.posix.SIG, sig) orelse "?";
    ctx.errorMessage("{s} was killed by signal {d} (SIG{s})", .{ program, @backingInt(sig), name });
}

/// A failure stays a failure in one byte: codes that don't fit become 1.
fn statusByte(status: u32) u8 {
    return std.math.cast(u8, status) orelse 1;
}

test statusByte {
    try std.testing.expectEqual(@as(u8, 0), statusByte(0));
    try std.testing.expectEqual(@as(u8, 3), statusByte(3));
    try std.testing.expectEqual(@as(u8, 1), statusByte(256));
    try std.testing.expectEqual(@as(u8, 1), statusByte(0xC0000005));
}

const windows = std.os.windows;
extern "kernel32" fn WaitForSingleObject(handle: windows.HANDLE, milliseconds: u32) callconv(.winapi) u32;
extern "kernel32" fn GetExitCodeProcess(process: windows.HANDLE, code: *u32) callconv(.winapi) c_int;
extern "kernel32" fn ExitProcess(code: u32) callconv(.winapi) noreturn;

fn windowsExitCode(process: windows.HANDLE) ?u32 {
    const infinite = 0xffffffff;
    if (WaitForSingleObject(process, infinite) != 0) return null;
    var code: u32 = 0;
    if (GetExitCodeProcess(process, &code) == 0) return null;
    return code;
}

/// Exits with the last child's code in full, which on Windows may not fit
/// the u8 a command returns: `dino run` passes a program's 0xC0000005 on.
pub fn exitWithLastStatus(ctx: *Ctx, code: u8) u8 {
    if (builtin.os.tag == .windows and ctx.last_status != code) {
        ctx.out.flush() catch {};
        ctx.err.flush() catch {};
        ExitProcess(ctx.last_status);
    }
    return code;
}

/// The exit code for a command a signal interrupted, if one did.
pub fn interruptedCode(ctx: *Ctx) ?u8 {
    return if (ctx.interrupted) |sig| 128 +| sig else null;
}

pub const Captured = struct {
    code: u8,
    stdout: []const u8,
    stderr: []const u8,
};

pub fn capture(ctx: *Ctx, argv: []const []const u8) Error!Captured {
    const result = std.process.run(ctx.arena, ctx.io, .{
        .argv = argv,
        .stdout_limit = .limited(1 << 20),
        .stderr_limit = .limited(1 << 20),
    }) catch |e| return ctx.fail("unable to run {s}: {t}", .{ argv[0], e });
    return .{ .code = exitCode(result.term), .stdout = result.stdout, .stderr = result.stderr };
}

pub fn exitCode(term: std.process.Child.Term) u8 {
    return switch (term) {
        .exited => |code| code,
        .signal, .stopped => |sig| 128 +| @as(u8, @truncate(@backingInt(sig))),
        .unknown => 1,
    };
}

test exitCode {
    try std.testing.expectEqual(@as(u8, 0), exitCode(.{ .exited = 0 }));
    try std.testing.expectEqual(@as(u8, 42), exitCode(.{ .exited = 42 }));
    try std.testing.expectEqual(@as(u8, 128 + 15), exitCode(.{ .signal = @fromBackingInt(@intCast(15)) }));
    try std.testing.expectEqual(@as(u8, 1), exitCode(.{ .unknown = 0 }));
}

test interruptedCode {
    var ctx: Ctx = undefined;
    ctx.interrupted = null;
    try std.testing.expectEqual(@as(?u8, null), ctx.interruptedCode());
    ctx.interrupted = 2;
    try std.testing.expectEqual(@as(?u8, 130), ctx.interruptedCode());
    ctx.interrupted = 200;
    try std.testing.expectEqual(@as(?u8, 255), ctx.interruptedCode());
}
