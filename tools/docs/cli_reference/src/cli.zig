// SPDX-License-Identifier: Apache-2.0
//! The flags of cli_reference (main.zig), the page it writes, what it prints and its exit status.
//!
//!     cli_reference --exe FILE --name NAME --scratch DIR --out FILE [--command WORDS]...
//!
//! Runs `FILE <words> --help` for each command, twice, in the sandbox of sandbox.zig (a new empty directory under DIR for each run), and
//! writes the reference page (page.zig) to --out when no help is refused (reference.zig). With --command, the commands are those given,
//! in that order (`--command ""` or `--command=` is the program itself, `--command "remote add"` a command of two words); with none, they
//! are found from the program's own help (help.zig). NAME is the program's name on the page.
//!
//! A flag is `--name value` or `--name=value`. --exe, --name, --scratch and --out are each required, given once and not empty; --command
//! may be given any number of times. NAME and each word of a command are 1 to 64 letters, digits, `-` and `_`, the first a letter or a
//! digit, the words of a command one space apart.
//!
//! Everything goes to stdout. Exit status: 0 and nothing printed when the page is written; 1 when a help is refused, each refusal printed
//! as `<command> --help: <code>: <message>` and no page written; 2 on bad usage, a command given twice, a program that cannot be found
//! or run, a scratch directory that cannot be made, or a page that cannot be written.

const std = @import("std");
const help = @import("help.zig");
const page = @import("page.zig");
const reference = @import("reference.zig");
const sandbox = @import("sandbox.zig");
const Allocator = std.mem.Allocator;

/// What the process does: its exit status and the bytes it prints (main.zig writes them to stdout and exits, nothing more).
pub const Outcome = struct { code: u8, stdout: []const u8 };

pub const usage_text = "usage: cli_reference --exe FILE --name NAME --scratch DIR --out FILE [--command WORDS]...\n";

fn fail(alloc: Allocator, comptime fmt: []const u8, args: anytype) Allocator.Error!Outcome {
    return exit2(std.fmt.allocPrint(alloc, "cli_reference: " ++ fmt ++ "\n", args));
}

/// The outcome of exit 2 with `text` printed (not generic, so every format meets here).
fn exit2(text: Allocator.Error![]u8) Allocator.Error!Outcome {
    return .{ .code = 2, .stdout = try text };
}

fn usage(alloc: Allocator, comptime fmt: []const u8, args: anytype) Allocator.Error!Outcome {
    return fail(alloc, fmt ++ "\n" ++ usage_text[0 .. usage_text.len - 1], args);
}

const Args = struct {
    exe: []const u8,
    name: []const u8,
    scratch: []const u8,
    out: []const u8,
    commands: ?[]const []const []const u8,
};

const Parsed = union(enum) { args: Args, refused: Outcome };

/// The words of a --command value: none for "", else the words one space apart; null when a word is not a name.
fn words(alloc: Allocator, value: []const u8) Allocator.Error!?[]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    if (value.len == 0) return out.items;
    var it = std.mem.splitScalar(u8, value, ' ');
    while (it.next()) |w| {
        if (!help.isName(w)) return null;
        try out.append(alloc, w);
    }
    return out.items;
}

fn parse(alloc: Allocator, argv: []const []const u8) Allocator.Error!Parsed {
    var exe: ?[]const u8 = null;
    var name: ?[]const u8 = null;
    var scratch: ?[]const u8 = null;
    var out: ?[]const u8 = null;
    var commands: std.ArrayList([]const []const u8) = .empty;
    var given: std.ArrayList([]const u8) = .empty;
    var i: usize = 1;
    while (i < argv.len) : (i += 1) {
        const a = argv[i];
        var flag = a;
        var value: []const u8 = "";
        if (std.mem.indexOfScalar(u8, a, '=')) |eq| {
            flag = a[0..eq];
            value = a[eq + 1 ..];
        } else if (i + 1 < argv.len) {
            i += 1;
            value = argv[i];
        } else {
            return .{ .refused = try usage(alloc, "{s} needs a value", .{a}) };
        }
        if (std.mem.eql(u8, flag, "--command")) {
            for (given.items) |g| {
                if (std.mem.eql(u8, g, value)) return .{ .refused = try usage(alloc, "--command \"{s}\" given twice", .{value}) };
            }
            const ws = (try words(alloc, value)) orelse
                return .{ .refused = try usage(alloc, "--command \"{s}\" is not words of letters, digits, - and _ one space apart", .{value}) };
            try given.append(alloc, value);
            try commands.append(alloc, ws);
            continue;
        }
        const slot: *?[]const u8 = if (std.mem.eql(u8, flag, "--exe"))
            &exe
        else if (std.mem.eql(u8, flag, "--name"))
            &name
        else if (std.mem.eql(u8, flag, "--scratch"))
            &scratch
        else if (std.mem.eql(u8, flag, "--out"))
            &out
        else
            return .{ .refused = try usage(alloc, "unknown flag {s}", .{flag}) };
        if (slot.* != null) return .{ .refused = try usage(alloc, "{s} given twice", .{flag}) };
        if (value.len == 0) return .{ .refused = try usage(alloc, "{s} is empty", .{flag}) };
        slot.* = value;
    }
    const e = exe orelse return .{ .refused = try usage(alloc, "--exe is required", .{}) };
    const n = name orelse return .{ .refused = try usage(alloc, "--name is required", .{}) };
    const s = scratch orelse return .{ .refused = try usage(alloc, "--scratch is required", .{}) };
    const o = out orelse return .{ .refused = try usage(alloc, "--out is required", .{}) };
    if (!help.isName(n)) return .{ .refused = try usage(alloc, "--name {s} is not 1 to 64 letters, digits, - and _", .{n}) };
    return .{ .args = .{ .exe = e, .name = n, .scratch = s, .out = o, .commands = if (commands.items.len == 0) null else commands.items } };
}

/// What the tool does with `argv`, paths read and written relative to `dir`.
pub fn run(alloc: Allocator, dir: std.fs.Dir, argv: []const []const u8) Allocator.Error!Outcome {
    const args = switch (try parse(alloc, argv)) {
        .args => |x| x,
        .refused => |o| return o,
    };
    const exe = dir.realpathAlloc(alloc, args.exe) catch |e| switch (e) {
        error.OutOfMemory => |oom| return oom,
        else => return fail(alloc, "cannot find --exe {s}: {s}", .{ args.exe, @errorName(e) }),
    };
    var scratch = dir.makeOpenPath(args.scratch, .{}) catch |e| {
        return fail(alloc, "cannot make --scratch {s}: {s}", .{ args.scratch, @errorName(e) });
    };
    defer scratch.close();
    var box = sandbox.Sandbox{ .exe = exe, .scratch = scratch };
    const result = reference.collect(alloc, box.runner(), args.name, args.commands) catch |e| switch (e) {
        error.OutOfMemory => |oom| return oom,
        error.CannotRun => return fail(alloc, "cannot run {s}: {s}", .{ args.exe, box.why }),
    };
    switch (result) {
        .refused => |refusals| {
            const lines = try alloc.alloc([]const u8, refusals.len);
            for (refusals, lines) |r, *line| line.* = try std.fmt.allocPrint(alloc, "{s} --help: {s}: {s}\n", .{ r.command, r.code, r.message });
            return .{ .code = 1, .stdout = try std.mem.concat(alloc, u8, lines) };
        },
        .entries => |entries| {
            const bytes = try page.render(alloc, args.name, entries);
            dir.writeFile(.{ .sub_path = args.out, .data = bytes }) catch |e| {
                return fail(alloc, "cannot write --out {s}: {s}", .{ args.out, @errorName(e) });
            };
            return .{ .code = 0, .stdout = "" };
        },
    }
}
