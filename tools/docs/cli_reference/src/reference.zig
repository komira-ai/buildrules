// SPDX-License-Identifier: Apache-2.0
//! The commands of a program and their helps, or the refusals that keep them off the reference page.
//!
//! Each command's `--help` is run twice through a `Runner` (sandbox.zig runs it as a process; the tests give a table). A help is
//! refused, by code, when:
//!
//! | code | the help |
//! |---|---|
//! | `help-long` | printed more than `max_output` bytes to stdout or to stderr |
//! | `help-exit` | exited with a status other than 0, or was ended by a signal |
//! | `help-stderr` | wrote anything to stderr |
//! | `help-differs` | the second run ended otherwise, or printed or wrote other bytes, than the first |
//! | `help-empty` | printed nothing |
//! | `help-utf8`, `help-escape`, `help-hex`, `help-path` | holds what scan.zig refuses |
//! | `commands-layout` | (discovery) has a `Commands:` block help.zig cannot read |
//! | `commands-deep` | (discovery) lists a command more than `max_depth` words deep |
//! | `commands-many` | (discovery) lists a command past the `max_commands`-th |
//!
//! Every refusal of a command is reported, in the order of the table; a command refused is not on the page and its commands are not
//! read. With `explicit` commands, those are run, in their order, and no help is read for commands. Without, the program's own help is
//! run first, and each command it lists after it (and the commands of each, depth first, in the order the help lists them).

const std = @import("std");
const help = @import("help.zig");
const page = @import("page.zig");
const scan = @import("scan.zig");
const Allocator = std.mem.Allocator;

/// The most bytes a help may print to stdout, and to stderr.
pub const max_output = 1 << 20;
/// The most words a command found by discovery may have.
pub const max_depth = 8;
/// The most commands discovery runs, the program's own help included.
pub const max_commands = 256;

/// How a run ended: it exited, a signal ended it (a stopped or unknown end is counted as one), or it printed more than `max_output`
/// (the process is then killed, and nothing of its output is kept).
pub const End = enum { exited, signal, too_long };

/// One run of `<program> <words> --help`: how it ended, its exit status or signal number (`status`), and what it printed.
pub const Ran = struct { end: End, status: u32 = 0, stdout: []const u8 = "", stderr: []const u8 = "" };

/// The program could not be run at all (the runner says why); not a refusal of a help, and exit 2 for the tool.
pub const RunError = Allocator.Error || error{CannotRun};

/// What runs `<program> <words> --help` once.
pub const Runner = struct {
    ctx: *anyopaque,
    run: *const fn (ctx: *anyopaque, alloc: Allocator, words: []const []const u8) RunError!Ran,
};

/// A help refused: the command (the program's name and its words), the code of the table above, and why.
pub const Refusal = struct { command: []const u8, code: []const u8, message: []const u8 };

/// The page's entries, in order, or the refusals (in order).
pub const Result = union(enum) { entries: []const page.Entry, refused: []const Refusal };

/// The entries of the program called `name` that `runner` runs: of `explicit`, or found from its own help when that is null.
pub fn collect(alloc: Allocator, runner: Runner, name: []const u8, explicit: ?[]const []const []const u8) RunError!Result {
    var s = State{ .alloc = alloc, .runner = runner, .name = name };
    if (explicit) |list| {
        for (list) |words| try s.visit(words, false);
    } else {
        s.seen = 1;
        try s.visit(&.{}, true);
    }
    if (s.oom) return error.OutOfMemory;
    if (s.refusals.items.len != 0) return .{ .refused = s.refusals.items };
    return .{ .entries = s.entries.items };
}

const State = struct {
    alloc: Allocator,
    runner: Runner,
    name: []const u8,
    entries: std.ArrayList(page.Entry) = .empty,
    refusals: std.ArrayList(Refusal) = .empty,
    /// The commands discovery has taken on, the program's own help included.
    seen: usize = 0,
    /// An allocation of a refusal failed.
    oom: bool = false,

    /// Records a refusal of `words`. An allocation that fails is kept in `oom` (collect returns it), so no caller has an error to pass on;
    /// the formats of the messages meet in `record`, which is not generic.
    fn refuse(s: *State, words: []const []const u8, code: []const u8, comptime fmt: []const u8, args: anytype) void {
        s.record(words, code, std.fmt.allocPrint(s.alloc, fmt, args));
    }

    fn record(s: *State, words: []const []const u8, code: []const u8, message: Allocator.Error![]u8) void {
        s.add(words, code, message) catch {
            s.oom = true;
        };
    }

    fn add(s: *State, words: []const []const u8, code: []const u8, message: Allocator.Error![]u8) Allocator.Error!void {
        const text = try message;
        const parts = try std.mem.concat(s.alloc, []const u8, &.{ &.{s.name}, words });
        const command = try std.mem.join(s.alloc, " ", parts);
        try s.refusals.append(s.alloc, .{ .command = command, .code = code, .message = text });
    }

    fn visit(s: *State, words: []const []const u8, discover: bool) RunError!void {
        const first = try s.runner.run(s.runner.ctx, s.alloc, words);
        const second = try s.runner.run(s.runner.ctx, s.alloc, words);
        const before = s.refusals.items.len;
        try s.judge(words, first, second);
        if (s.refusals.items.len != before) return;
        try s.entries.append(s.alloc, .{ .words = words, .help = first.stdout });
        if (!discover) return;
        const names = switch (try help.commands(s.alloc, first.stdout)) {
            .names => |names| names,
            .bad => |b| return s.refuse(words, "commands-layout", "line {d} of the help: {s}", .{ b.line, b.why }),
        };
        for (names) |name| {
            if (words.len + 1 > max_depth) {
                return s.refuse(words, "commands-deep", "lists `{s}`, a command more than {d} words deep", .{ name, max_depth });
            }
            if (s.seen == max_commands) {
                return s.refuse(words, "commands-many", "lists `{s}`, past the {d} commands a reference is read for", .{ name, max_commands });
            }
            s.seen += 1;
            const next = try std.mem.concat(s.alloc, []const u8, &.{ words, &.{name} });
            try s.visit(next, true);
        }
    }

    fn judge(s: *State, words: []const []const u8, first: Ran, second: Ran) Allocator.Error!void {
        switch (first.end) {
            .too_long => return s.refuse(words, "help-long", "printed more than {d} bytes to stdout or stderr", .{max_output}),
            .signal => s.refuse(words, "help-exit", "was ended by signal {d}; a help exits 0", .{first.status}),
            .exited => if (first.status != 0) s.refuse(words, "help-exit", "exited {d}; a help exits 0", .{first.status}),
        }
        if (first.stderr.len != 0) {
            s.refuse(words, "help-stderr", "wrote {d} bytes to stderr; a help writes only to stdout", .{first.stderr.len});
        }
        if (first.end != second.end or first.status != second.status) {
            s.refuse(words, "help-differs", "the second run ended otherwise than the first", .{});
        } else if (std.mem.indexOfDiff(u8, first.stdout, second.stdout)) |i| {
            const line = std.mem.count(u8, first.stdout[0..i], "\n") + 1;
            s.refuse(words, "help-differs", "the second run printed other bytes than the first, from line {d}", .{line});
        } else if (!std.mem.eql(u8, first.stderr, second.stderr)) {
            s.refuse(words, "help-differs", "the second run wrote other bytes to stderr than the first", .{});
        }
        if (first.stdout.len == 0) s.refuse(words, "help-empty", "printed nothing", .{});
        for (try scan.scan(s.alloc, first.stdout)) |f| {
            s.refuse(words, f.code, "line {d}, column {d}: {s}", .{ f.line, f.column, f.what });
        }
    }
};
