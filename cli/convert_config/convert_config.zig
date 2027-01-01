//! `buildrules convert-config`: the RULES.toml of a repository (docs/rules-toml.md) from its `.buckconfig`, for running Buck2 and the
//! build engine side by side.
//!
//! It reads `.buckconfig` at the root of the working directory (buckconfig.zig), maps each section RULES.toml has an equivalent of
//! (map.zig, whose table lists the mapping), declares a `[config]` key for each key a `read_config` of the repository reads (scan.zig
//! finds the reads, keys.zig types them), and prints the result on standard output: first, as comments, what to review (each config key
//! declared and how it was typed, each section, key or read that did not map with the reason, what mapped with a change of meaning, each
//! file whose reads are not known), then the tables, as engine/toml writes canonical TOML. Nothing is written to the tree.
//!
//! A line of the listing names a section and a key, never its value, so no endpoint or worker property of `.buckconfig` reaches the
//! output. Each value the mapping writes is one the engine's reader of RULES.toml takes (map.zig lists the others); the tests load every
//! result they print with that reader.

const std = @import("std");
const toml = @import("toml");
const tree = @import("tree");
const buckconfig = @import("buckconfig.zig");
const map = @import("map.zig");
const Allocator = std.mem.Allocator;

pub const exit_ok: u8 = 0;
pub const exit_fail: u8 = 1;
pub const exit_usage: u8 = 2;

pub const usage_text =
    \\usage: buildrules convert-config
    \\
    \\Prints the RULES.toml of the repository at the working directory, mapped from its .buckconfig: cells, cell aliases, the bundled
    \\prelude as a pinned external cell, [buildfile] includes as globals, platform detectors, ignored paths, execution platforms, and a
    \\[config] key for each key a read_config of the repository's build files (and the .bzl files they load) reads. Comments at the top
    \\list what to review: each config key with the type it was given and why, each section, key or read that did not map with the
    \\reason (never its value), and each file whose reads are not known. [buck2], [http], [buck2_re_client] and [buildrules_re] are
    \\never copied. Writes nothing; redirect the output to RULES.toml.
    \\Exit codes: 0 ok, 1 .buckconfig missing or malformed, 2 usage.
    \\
;

pub const Io = struct {
    /// Everything the command allocates; an arena suits it (nothing is freed before the command ends).
    arena: Allocator,
    /// The working directory: the root of the repository.
    dir: std.fs.Dir,
    out: *std.Io.Writer,
    err: *std.Io.Writer,
    /// The tree read in place of `dir`'s, for the tests.
    tree: ?tree.Tree = null,
};

pub fn run(io: Io, argv: []const []const u8) u8 {
    return runOrOom(io, argv) catch {
        write(io, "buildrules: convert-config: out of memory\n");
        return exit_fail;
    };
}

fn runOrOom(io: Io, argv: []const []const u8) Allocator.Error!u8 {
    if (argv.len > 0) {
        try say(io, "convert-config takes no argument; `{s}` is one", .{argv[0]});
        io.err.writeAll(usage_text) catch {};
        return exit_usage;
    }
    var dir_tree = tree.DirTree.init(io.dir);
    const t = io.tree orelse dir_tree.tree();
    var failure: tree.Failure = .{};
    const src = t.read(io.arena, ".buckconfig", &failure) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.TreeFailed => {
            try say(io, ".buckconfig: cannot be read: {s}", .{failure.message});
            return exit_fail;
        },
    };
    const cfg = switch (try buckconfig.parse(io.arena, src)) {
        .config => |c| c,
        .fault => |f| {
            try say(io, ".buckconfig:{d}: {s}", .{ f.line, f.message });
            return exit_fail;
        },
    };
    const mapped = try map.map(io.arena, cfg, t);
    const text = try render(io.arena, mapped);
    // As every command of the CLI, the exit code does not depend on whether the streams can be written (cli/src/testkit.zig holds it).
    io.out.writeAll(text) catch {};
    return exit_ok;
}

/// The output: the listing, as comments, then the tables.
pub fn render(a: Allocator, mapped: map.Mapped) Allocator.Error![]const u8 {
    const r = mapped.review;
    const declared = try a.alloc(map.Line, r.declared.len);
    for (r.declared, declared) |d, *l| l.* = .{ .what = d.name, .why = d.why };
    const groups = [_]struct { title: []const u8, lines: []const map.Line }{
        .{ .title = "#\n# Config keys declared from the read_config calls of the repository, each typed as it says:\n", .lines = declared },
        .{ .title = "#\n# Not mapped, and left out of this file:\n", .lines = r.unmapped },
        .{ .title = "#\n# Mapped with a change to look at:\n", .lines = r.notes },
        .{ .title = "#\n# Files whose read_config calls are not known:\n", .lines = r.unread },
    };
    var w = std.Io.Writer.Allocating.init(a);
    toml.emit(&w.writer, a, mapped.root) catch |e| switch (e) {
        error.OutOfMemory, error.WriteFailed => return error.OutOfMemory,
    };
    // The head, each group's title and lines, the blank line and the tables.
    var count: usize = 3;
    for (groups) |g| count += if (g.lines.len > 0) 1 + g.lines.len else 0;
    var pieces: std.ArrayList([]const u8) = .empty;
    try pieces.ensureTotalCapacityPrecise(a, count);
    pieces.appendAssumeCapacity("# RULES.toml mapped from .buckconfig by `buildrules convert-config` (docs/rules-toml.md). Review the lines below.\n");
    for (groups) |g| {
        if (g.lines.len == 0) continue;
        pieces.appendAssumeCapacity(g.title);
        for (g.lines) |l| pieces.appendAssumeCapacity(try comment(a, l));
    }
    pieces.appendAssumeCapacity("\n");
    pieces.appendAssumeCapacity(w.written());
    return std.mem.concat(a, u8, pieces.items);
}

/// `#   WHAT: WHY` on one line, each byte that would end a comment or is not printable written `\xNN`.
fn comment(a: Allocator, l: map.Line) Allocator.Error![]const u8 {
    return std.fmt.allocPrint(a, "#   {s}\n", .{try escaped(a, try std.fmt.allocPrint(a, "{s}: {s}", .{ l.what, l.why }))});
}

/// `s` with each control byte written `\xNN`; `s` itself when it has none.
fn escaped(a: Allocator, s: []const u8) Allocator.Error![]const u8 {
    var controls: usize = 0;
    for (s) |c| controls += @intFromBool(std.ascii.isControl(c));
    if (controls == 0) return s;
    const out = try a.alloc(u8, s.len + 3 * controls);
    const hex = "0123456789abcdef";
    var i: usize = 0;
    for (s) |c| {
        if (std.ascii.isControl(c)) {
            out[i..][0..4].* = .{ '\\', 'x', hex[c >> 4], hex[c & 15] };
            i += 4;
        } else {
            out[i] = c;
            i += 1;
        }
    }
    return out;
}

/// A line to standard error, made first and written in one piece.
fn say(io: Io, comptime fmt: []const u8, values: anytype) Allocator.Error!void {
    write(io, try std.fmt.allocPrint(io.arena, "buildrules: convert-config: " ++ fmt ++ "\n", values));
}

/// `text` to standard error; a standard error that cannot be written is not a failure of the command.
fn write(io: Io, text: []const u8) void {
    io.err.writeAll(text) catch {};
}
