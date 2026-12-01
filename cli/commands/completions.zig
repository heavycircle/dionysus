//! `dino completions`: tab completion for bash, fish and zsh. The scripts are
//! generated from each command's own help text, so an option is completed as
//! soon as `--help` lists it, and can't drift from it.
const std = @import("std");
const builtin = @import("builtin");
const Io = std.Io;
const Ctx = @import("../Ctx.zig");
const build_options = @import("build_options");
const targets = @import("../targets.zig");

pub const usage =
    \\Usage: dino completions [shell]
    \\
    \\Tab completion for dino's commands, options, targets and source files.
    \\
    \\    dino completions          Install it for your shell (from $SHELL)
    \\    dino completions <shell>  Print the script for bash, fish or zsh
    \\
    \\Installing writes one file where the shell looks, and edits no
    \\configuration file:
    \\    fish  ~/.config/fish/completions/dino.fish
    \\    bash  ~/.local/share/bash-completion/completions/dino (needs bash-completion)
    \\    zsh   ~/.zfunc/_dino (add ~/.zfunc to fpath in ~/.zshrc, as dino prints)
    \\
    \\Run it again after upgrading dino, for new commands and options.
    \\
    \\Options:
    \\    -h, --help          Show this message
    \\
;

pub const Shell = enum { bash, fish, zsh };

/// What dino reports about completions, for `dino doctor`.
pub const Status = union(enum) {
    /// $SHELL is missing or names a shell dino has no script for.
    unsupported: []const u8,
    missing: []const u8,
    /// A file there that dino didn't write.
    foreign: []const u8,
    outdated: []const u8,
    installed: []const u8,
};

/// A command as the scripts see it: its help text, and what its arguments are.
pub const Command = struct {
    name: []const u8,
    summary: []const u8,
    usage: []const u8,
};

pub fn main(ctx: *Ctx, args: []const []const u8) Ctx.Error!u8 {
    if (args.len > 0 and (std.mem.eql(u8, args[0], "-h") or std.mem.eql(u8, args[0], "--help"))) {
        ctx.print("{s}", .{usage});
        return 0;
    }
    if (args.len > 1) return ctx.usage("too many arguments\n\n{s}", .{usage});
    const commands = @import("../main.zig").completed;
    if (args.len == 1) {
        if (std.mem.startsWith(u8, args[0], "-")) return ctx.usage("unknown option '{s}'\n\n{s}", .{ args[0], usage });
        const shell = std.meta.stringToEnum(Shell, args[0]) orelse
            return ctx.usage("no completions for '{s}'; dino has them for bash, fish and zsh", .{args[0]});
        ctx.print("{s}", .{script(ctx.arena, shell, &commands)});
        return 0;
    }

    const shell = try loginShell(ctx);
    const path = try installPath(ctx, shell);
    const text = script(ctx.arena, shell, &commands);
    const cwd = Io.Dir.cwd();
    if (cwd.readFileAlloc(ctx.io, path, ctx.arena, .limited(1 << 20))) |existing| {
        if (!isOurs(existing)) return ctx.fail("{s} exists and wasn't written by dino; remove it, or print the script with `dino completions {t}`", .{ path, shell });
    } else |_| {}
    if (std.fs.path.dirname(path)) |dir| cwd.createDirPath(ctx.io, dir) catch |e| return ctx.fail("creating {s}: {t}", .{ dir, e });
    cwd.writeFile(ctx.io, .{ .sub_path = path, .data = text }) catch |e| return ctx.fail("writing {s}: {t}", .{ path, e });
    ctx.print("wrote {s}\n", .{path});
    switch (shell) {
        .fish => ctx.print("New fish shells load it.\n", .{}),
        .bash => ctx.print("New bash shells load it through bash-completion, which must be installed (a package of that name).\n", .{}),
        .zsh => ctx.print(
            \\zsh loads it from a folder on its fpath. If ~/.zfunc isn't on it yet, add
            \\this to ~/.zshrc, before any compinit already there:
            \\    fpath=(~/.zfunc $fpath)
            \\    autoload -Uz compinit && compinit
            \\
        , .{}),
    }
    return 0;
}

/// Whether completions are installed for the login shell, and current.
pub fn status(ctx: *Ctx) Status {
    const shell = shellFromEnv(ctx) orelse return .{ .unsupported = ctx.env.get("SHELL") orelse "" };
    const path = installPath(ctx, shell) catch return .{ .unsupported = ctx.env.get("SHELL") orelse "" };
    const existing = Io.Dir.cwd().readFileAlloc(ctx.io, path, ctx.arena, .limited(1 << 20)) catch return .{ .missing = path };
    if (!isOurs(existing)) return .{ .foreign = path };
    const commands = @import("../main.zig").completed;
    if (!std.mem.eql(u8, existing, script(ctx.arena, shell, &commands))) return .{ .outdated = path };
    return .{ .installed = path };
}

fn shellFromEnv(ctx: *Ctx) ?Shell {
    var name = std.fs.path.basename(ctx.env.get("SHELL") orelse return null);
    if (std.ascii.endsWithIgnoreCase(name, ".exe")) name = name[0 .. name.len - 4];
    return std.meta.stringToEnum(Shell, name);
}

fn loginShell(ctx: *Ctx) Ctx.Error!Shell {
    return shellFromEnv(ctx) orelse {
        const value = ctx.env.get("SHELL") orelse "";
        if (value.len == 0) return ctx.fail("SHELL isn't set, so dino can't tell your shell; name it: `dino completions bash`, `fish` or `zsh` prints the script", .{});
        return ctx.fail("dino has no completions for {s} (from SHELL); it has them for bash, fish and zsh: `dino completions <shell>` prints one", .{value});
    };
}

/// Where the shell looks for a user's completions, without any setup for
/// fish and bash (with bash-completion); zsh needs the folder on its fpath.
fn installPath(ctx: *Ctx, shell: Shell) Ctx.Error![]const u8 {
    const home = nonEmpty(ctx.env.get("HOME")) orelse
        (if (builtin.os.tag == .windows) nonEmpty(ctx.env.get("USERPROFILE")) else null) orelse
        return ctx.fail("HOME isn't set, so dino can't tell where to install completions", .{});
    return switch (shell) {
        .fish => ctx.join(&.{ nonEmpty(ctx.env.get("XDG_CONFIG_HOME")) orelse ctx.join(&.{ home, ".config" }), "fish", "completions", "dino.fish" }),
        .bash => ctx.join(&.{ nonEmpty(ctx.env.get("XDG_DATA_HOME")) orelse ctx.join(&.{ home, ".local", "share" }), "bash-completion", "completions", "dino" }),
        .zsh => ctx.join(&.{ home, ".zfunc", "_dino" }),
    };
}

fn nonEmpty(value: ?[]const u8) ?[]const u8 {
    const v = value orelse return null;
    return if (v.len == 0) null else v;
}

const marker = "Generated by `dino completions";

/// dino replaces only a file it wrote, whose header names the command.
fn isOurs(text: []const u8) bool {
    var lines = std.mem.splitScalar(u8, text, '\n');
    for (0..3) |_| {
        const line = lines.next() orelse return false;
        if (std.mem.indexOf(u8, line, marker) != null) return true;
    }
    return false;
}

// What a command's arguments complete to.

/// What an option's value completes to, from its placeholder in the help.
const Value = enum { none, dir, target };

const Option = struct {
    names: []const []const u8,
    value: ?Value,
    description: []const u8,
};

const Spec = struct {
    name: []const u8,
    summary: []const u8,
    options: []const Option,
    /// Fixed words: `cache clean`, the shells, command names after `help`.
    words: []const []const u8 = &.{},
    targets: bool = false,
    sources: bool = false,
    /// Any file or folder: init's directory or file, the compiler's inputs.
    paths: bool = false,
    /// Whether `--` ends dino's arguments: after it, they belong to CMake,
    /// ctest or the program, and nothing is completed.
    dashdash: bool = true,
};

fn specs(arena: std.mem.Allocator, commands: []const Command) []const Spec {
    var names: std.ArrayList([]const u8) = .empty;
    for (commands) |c| names.append(arena, c.name) catch @panic("OOM");
    var list: std.ArrayList(Spec) = .empty;
    for (commands) |c| {
        var s: Spec = .{ .name = c.name, .summary = c.summary, .options = parseOptions(arena, c.usage) };
        const is = struct {
            fn f(name: []const u8, comptime options: []const []const u8) bool {
                inline for (options) |o| {
                    if (std.mem.eql(u8, name, o)) return true;
                }
                return false;
            }
        }.f;
        if (is(c.name, &.{ "build", "run", "test" })) {
            s.targets = true;
            s.sources = true;
        } else if (is(c.name, &.{"clean"})) {
            s.targets = true;
        } else if (is(c.name, &.{"init"})) {
            s.paths = true;
        } else if (is(c.name, &.{ "cc", "c++" })) {
            s.paths = true;
            s.dashdash = false;
        } else if (is(c.name, &.{"cache"})) {
            s.words = &.{"clean"};
        } else if (is(c.name, &.{"completions"})) {
            s.words = std.meta.fieldNames(Shell);
        } else if (is(c.name, &.{"help"})) {
            s.words = names.items;
        }
        list.append(arena, s) catch @panic("OOM");
    }
    return list.items;
}

/// The options a help text lists, one per line indented by four spaces:
/// `    -j, --jobs <n>      Parallel compile jobs`.
fn parseOptions(arena: std.mem.Allocator, text: []const u8) []const Option {
    var list: std.ArrayList(Option) = .empty;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        if (!std.mem.startsWith(u8, line, "    -")) continue;
        var names: std.ArrayList([]const u8) = .empty;
        var value: ?Value = null;
        var tokens = std.mem.tokenizeScalar(u8, line, ' ');
        while (tokens.peek()) |t| {
            if (t[0] == '-') {
                names.append(arena, std.mem.trimEnd(u8, t, ",")) catch @panic("OOM");
            } else if (t[0] == '<') {
                const end = std.mem.indexOfScalar(u8, t, '>') orelse t.len;
                value = if (std.mem.eql(u8, t[1..end], "dir")) .dir else if (std.mem.eql(u8, t[1..end], "target")) .target else .none;
            } else break;
            _ = tokens.next();
        }
        const description = std.mem.trim(u8, tokens.rest(), " ");
        list.append(arena, .{ .names = names.items, .value = value, .description = description }) catch @panic("OOM");
    }
    return list.items;
}

const Target = struct { name: []const u8, description: []const u8 };

fn targetList(arena: std.mem.Allocator) []const Target {
    var list: std.ArrayList(Target) = .empty;
    for (targets.known) |t| list.append(arena, .{ .name = t.name, .description = t.description }) catch @panic("OOM");
    for (targets.aliases) |a| list.append(arena, .{ .name = a[0], .description = std.fmt.allocPrint(arena, "Same as {s}", .{a[1]}) catch @panic("OOM") }) catch @panic("OOM");
    return list.items;
}

pub fn script(arena: std.mem.Allocator, shell: Shell, commands: []const Command) []const u8 {
    var out: Io.Writer.Allocating = .init(arena);
    const w = &out.writer;
    const s = specs(arena, commands);
    const t = targetList(arena);
    (switch (shell) {
        .bash => bash(w, s, t),
        .fish => fish(w, s, t),
        .zsh => zsh(w, s, t),
    }) catch @panic("OOM");
    return out.written();
}

fn header(w: *Io.Writer, comptime shell: []const u8) !void {
    try w.print("# " ++ shell ++ " completion for dino {s}. " ++ marker ++ " " ++ shell ++ "`;\n", .{build_options.version});
    try w.writeAll("# run it again after upgrading dino.\n");
}

/// `text` in single quotes for bash and zsh.
fn quoted(w: *Io.Writer, text: []const u8) !void {
    try w.writeByte('\'');
    for (text) |c| {
        if (c == '\'') try w.writeAll("'\\''") else try w.writeByte(c);
    }
    try w.writeByte('\'');
}

fn words(w: *Io.Writer, list: []const []const u8) !void {
    for (list, 0..) |word, i| {
        if (i != 0) try w.writeByte(' ');
        try w.writeAll(word);
    }
}

fn optionNames(w: *Io.Writer, options: []const Option) !void {
    var first = true;
    for (options) |o| {
        for (o.names) |n| {
            if (!first) try w.writeByte(' ');
            first = false;
            try w.writeAll(n);
        }
    }
}

fn bash(w: *Io.Writer, specs_: []const Spec, target_list: []const Target) !void {
    try header(w, "bash");
    try w.writeAll(
        \\# COMPREPLY=($(compgen ...)) works in bash 3.2 as well, unlike mapfile.
        \\# shellcheck disable=SC2207
        \\
        \\# C and C++ sources, and folders to look in.
        \\_dino_sources() {
        \\    local f
        \\    while IFS= read -r f; do
        \\        if [[ -d $f ]]; then
        \\            COMPREPLY+=("$f")
        \\        else
        \\            case $f in *.c | *.cc | *.cpp | *.cxx) COMPREPLY+=("$f") ;; esac
        \\        fi
        \\    done < <(compgen -f -- "$1")
        \\}
        \\
        \\_dino() {
        \\    local cur=${COMP_WORDS[COMP_CWORD]} prev=${COMP_WORDS[COMP_CWORD-1]} i
        \\    COMPREPLY=()
        \\    if ((COMP_CWORD == 1)); then
        \\        COMPREPLY=($(compgen -W '
    );
    for (specs_, 0..) |s, i| {
        if (i != 0) try w.writeByte(' ');
        try w.writeAll(s.name);
    }
    try w.writeAll("' -- \"$cur\"))\n        return\n    fi\n    local targets='");
    for (target_list, 0..) |t, i| {
        if (i != 0) try w.writeByte(' ');
        try w.writeAll(t.name);
    }
    try w.writeAll("'\n    case ${COMP_WORDS[1]} in\n");
    for (specs_) |s| {
        try w.print("    {s})\n", .{s.name});
        if (s.dashdash) try w.writeAll("        for ((i = 2; i < COMP_CWORD; i++)); do [[ ${COMP_WORDS[i]} == -- ]] && return; done\n");
        try w.writeAll("        case $prev in\n");
        if (try startCase(w, s.options, .dir)) try w.writeAll(") compopt -o filenames; COMPREPLY=($(compgen -d -- \"$cur\")); return ;;\n");
        if (try startCase(w, s.options, .target)) try w.writeAll(") COMPREPLY=($(compgen -W \"$targets\" -- \"$cur\")); return ;;\n");
        if (try startCase(w, s.options, .none)) try w.writeAll(") return ;;\n");
        try w.writeAll("        esac\n");
        try w.writeAll("        if [[ $cur == -* ]]; then\n            COMPREPLY=($(compgen -W '");
        try optionNames(w, s.options);
        try w.writeAll("' -- \"$cur\"))\n            return\n        fi\n");
        if (s.words.len != 0) {
            try w.writeAll("        COMPREPLY=($(compgen -W '");
            try words(w, s.words);
            try w.writeAll("' -- \"$cur\"))\n");
        }
        if (s.targets) try w.writeAll("        COMPREPLY=($(compgen -W \"$targets\" -- \"$cur\"))\n");
        if (s.sources) try w.writeAll("        compopt -o filenames\n        _dino_sources \"$cur\"\n");
        if (s.paths) try w.writeAll("        compopt -o default\n");
        try w.writeAll("        ;;\n");
    }
    try w.writeAll("    esac\n}\n\ncomplete -F _dino dino\n");
}

/// `        -C | -x` for the options whose value completes to `value`, or
/// nothing when there are none.
fn startCase(w: *Io.Writer, options: []const Option, value: Value) !bool {
    var any = false;
    for (options) |o| {
        if (o.value != value) continue;
        for (o.names) |n| {
            try w.writeAll(if (any) " | " else "        ");
            any = true;
            try w.writeAll(n);
        }
    }
    return any;
}

/// `text` in single quotes for fish, which escapes \ and ' inside them.
fn fishQuoted(w: *Io.Writer, text: []const u8) !void {
    try w.writeByte('\'');
    for (text) |c| {
        if (c == '\'' or c == '\\') try w.writeByte('\\');
        try w.writeByte(c);
    }
    try w.writeByte('\'');
}

fn fish(w: *Io.Writer, specs_: []const Spec, target_list: []const Target) !void {
    try header(w, "fish");
    try w.writeAll(
        \\
        \\# The command is `dino <name> ...`; with "args", not after a `--`.
        \\function __dino_in -a name args
        \\    set -l words (commandline -opc)
        \\    test (count $words) -ge 2; and test "$words[2]" = "$name"; or return 1
        \\    test "$args" = args; and contains -- -- $words[3..-1]; and return 1
        \\    return 0
        \\end
        \\
        \\# C and C++ sources, and folders to look in.
        \\function __dino_sources
        \\    for f in (commandline -ct)*
        \\        if test -d $f
        \\            echo $f/
        \\        else if string match -qr '\.(c|cc|cpp|cxx)$' -- $f
        \\            echo $f
        \\        end
        \\    end
        \\end
        \\
        \\complete -c dino -f
        \\
    );
    for (specs_) |s| {
        try w.print("complete -c dino -n 'test (count (commandline -opc)) -eq 1' -a {s} -d ", .{s.name});
        try fishQuoted(w, s.summary);
        try w.writeByte('\n');
    }
    for (specs_) |s| {
        const cond = if (s.dashdash) "args" else "any";
        try w.print("\n# dino {s}\n", .{s.name});
        for (s.options) |o| {
            try w.print("complete -c dino -n '__dino_in {s} {s}'", .{ s.name, cond });
            for (o.names) |n| {
                if (std.mem.startsWith(u8, n, "--")) {
                    try w.print(" -l {s}", .{n[2..]});
                } else if (n.len == 2) {
                    try w.print(" -s {s}", .{n[1..]});
                } else {
                    try w.print(" -o {s}", .{n[1..]});
                }
            }
            if (o.value) |v| switch (v) {
                .none => try w.writeAll(" -x"),
                .dir => try w.writeAll(" -x -a '(__fish_complete_directories (commandline -ct))'"),
                .target => try w.writeAll(" -x -a '(__dino_targets)'"),
            };
            try w.writeAll(" -d ");
            try fishQuoted(w, o.description);
            try w.writeByte('\n');
        }
        if (s.words.len != 0) {
            try w.print("complete -c dino -n '__dino_in {s} {s}' -a '", .{ s.name, cond });
            try words(w, s.words);
            try w.writeAll("'\n");
        }
        if (s.targets) try w.print("complete -c dino -n '__dino_in {s} {s}' -a '(__dino_targets)'\n", .{ s.name, cond });
        if (s.sources) try w.print("complete -c dino -n '__dino_in {s} {s}' -a '(__dino_sources)'\n", .{ s.name, cond });
        if (s.paths) try w.print("complete -c dino -n '__dino_in {s} {s}' -F\n", .{ s.name, cond });
    }
    try w.writeAll("\nfunction __dino_targets\n");
    for (target_list) |t| {
        try w.writeAll("    printf '%s\\t%s\\n' ");
        try fishQuoted(w, t.name);
        try w.writeByte(' ');
        try fishQuoted(w, t.description);
        try w.writeByte('\n');
    }
    try w.writeAll("end\n");
}

/// A `name:description` entry for _describe, which splits at the first
/// unescaped colon.
fn zshEntry(w: *Io.Writer, name: []const u8, description: []const u8) !void {
    try w.writeByte('\'');
    for (name) |c| {
        if (c == ':') try w.writeByte('\\');
        if (c == '\'') try w.writeAll("'\\''") else try w.writeByte(c);
    }
    try w.writeByte(':');
    for (description) |c| {
        if (c == '\'') try w.writeAll("'\\''") else try w.writeByte(c);
    }
    try w.writeByte('\'');
}

fn zsh(w: *Io.Writer, specs_: []const Spec, target_list: []const Target) !void {
    try w.writeAll("#compdef dino\n");
    try header(w, "zsh");
    try w.writeAll("\n_dino() {\n    local -a commands targets opts\n    commands=(\n");
    for (specs_) |s| {
        try w.writeAll("        ");
        try zshEntry(w, s.name, s.summary);
        try w.writeByte('\n');
    }
    try w.writeAll("    )\n    targets=(\n");
    for (target_list) |t| {
        try w.writeAll("        ");
        try zshEntry(w, t.name, t.description);
        try w.writeByte('\n');
    }
    try w.writeAll(
        \\    )
        \\    if ((CURRENT == 2)); then
        \\        _describe -t commands 'dino command' commands
        \\        return
        \\    fi
        \\    local dashdash=${words[(I)--]}
        \\    case $words[2] in
        \\
    );
    for (specs_) |s| {
        try w.print("    {s})\n", .{zshPattern(s.name)});
        if (s.dashdash) try w.writeAll("        ((dashdash > 2 && dashdash < CURRENT)) && return 1\n");
        try w.writeAll("        case $words[CURRENT-1] in\n");
        if (try startCase(w, s.options, .dir)) try w.writeAll(") _files -/; return ;;\n");
        if (try startCase(w, s.options, .target)) try w.writeAll(") _describe -t targets 'target' targets; return ;;\n");
        if (try startCase(w, s.options, .none)) try w.writeAll(") return 1 ;;\n");
        try w.writeAll("        esac\n        if [[ $PREFIX == -* ]]; then\n            opts=(");
        var first = true;
        for (s.options) |o| {
            for (o.names) |n| {
                if (!first) try w.writeByte(' ');
                first = false;
                try zshEntry(w, n, o.description);
            }
        }
        try w.writeAll(")\n            _describe -t options 'option' opts\n            return\n        fi\n");
        if (s.words.len != 0) {
            try w.writeAll("        compadd -- ");
            try words(w, s.words);
            try w.writeByte('\n');
        }
        if (s.targets) try w.writeAll("        _describe -t targets 'target' targets\n");
        if (s.sources) try w.writeAll("        _files -g '*.(c|cc|cpp|cxx)'\n");
        if (s.paths) try w.writeAll("        _files\n");
        try w.writeAll("        ;;\n");
    }
    try w.writeAll("    esac\n}\n\n_dino \"$@\"\n");
}

/// A case pattern for a command name: `+` is special in zsh patterns.
fn zshPattern(name: []const u8) []const u8 {
    return if (std.mem.eql(u8, name, "c++")) "c\\+\\+" else name;
}

const test_commands = [_]Command{
    .{ .name = "build", .summary = "Build it", .usage =
    \\Usage: dino build
    \\
    \\Options:
    \\    --all               Build every known target
    \\    -j, --jobs <n>      Parallel jobs
    \\    -C <dir>            Use <dir> as the project directory
    \\    --timeout <seconds> Stop a test that runs longer
    \\    dino build arm64 -- -DX=1
    \\
    },
    .{ .name = "cc", .summary = "Compile it", .usage =
    \\    -target <target>    A dino target
    \\    --debug             Debug flags
    \\
    },
};

test parseOptions {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const options = parseOptions(arena.allocator(), test_commands[0].usage);
    try std.testing.expectEqual(@as(usize, 4), options.len);
    try std.testing.expectEqual(@as(?Value, null), options[0].value);
    try std.testing.expectEqualStrings("Build every known target", options[0].description);
    try std.testing.expectEqualStrings("-j", options[1].names[0]);
    try std.testing.expectEqualStrings("--jobs", options[1].names[1]);
    try std.testing.expectEqual(@as(?Value, .none), options[1].value);
    try std.testing.expectEqual(@as(?Value, .dir), options[2].value);
    try std.testing.expectEqualStrings("Stop a test that runs longer", options[3].description);
}

test "every option of dino's commands is in every script" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const commands = @import("../main.zig").completed;
    for (std.enums.values(Shell)) |shell| {
        const text = script(arena, shell, &commands);
        try std.testing.expect(isOurs(text));
        for (commands) |c| {
            try std.testing.expect(std.mem.indexOf(u8, text, c.name) != null);
            for (parseOptions(arena, c.usage)) |o| {
                try std.testing.expect(o.names.len != 0);
                for (o.names) |n| {
                    const bare = std.mem.trimStart(u8, n, "-");
                    std.testing.expect(std.mem.indexOf(u8, text, bare) != null) catch |e| {
                        std.debug.print("{t}: {s} {s} missing\n", .{ shell, c.name, n });
                        return e;
                    };
                }
            }
        }
    }
}

test isOurs {
    try std.testing.expect(isOurs("#compdef dino\n# zsh completion for dino 1.1.0. " ++ marker ++ " zsh`;\n"));
    try std.testing.expect(!isOurs("complete -c dino -f\n"));
}
