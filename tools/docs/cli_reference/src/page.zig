// SPDX-License-Identifier: Apache-2.0
//! The reference page: an H1 on line 1, one sentence, then each command as an H2 of the program's name and the command's words and its
//! help in a `text` fence, in the order given:
//!
//!     # demo command reference
//!
//!     Each command of `demo` and the help it prints with `--help`.
//!
//!     ## demo remote
//!
//!     ```text
//!     Usage: demo remote <COMMAND>
//!     ```
//!
//! The help is written as it is, byte for byte, and ends with a newline (one is added when it has none). A fence is three backticks, or
//! one more than the longest run of backticks in the help, so a help that shows a fence cannot close it.

const std = @import("std");
const Allocator = std.mem.Allocator;

/// A command (its words after the program's name; none for the program itself) and its help.
pub const Entry = struct { words: []const []const u8, help: []const u8 };

/// The page of `entries`, the program called `name`. It is written twice: once to count its bytes, then into one allocation of that size.
pub fn render(alloc: Allocator, name: []const u8, entries: []const Entry) Allocator.Error![]u8 {
    var count = Sink{};
    emit(&count, name, entries);
    var out = try std.ArrayList(u8).initCapacity(alloc, count.len);
    var write = Sink{ .out = &out };
    emit(&write, name, entries);
    return out.items;
}

/// Where emit writes: a list with room for every byte, or nowhere, counting them.
const Sink = struct {
    out: ?*std.ArrayList(u8) = null,
    len: usize = 0,

    fn print(self: *Sink, comptime fmt: []const u8, args: anytype) void {
        if (self.out) |out| out.printAssumeCapacity(fmt, args) else self.len += @intCast(std.fmt.count(fmt, args));
    }
};

fn emit(sink: *Sink, name: []const u8, entries: []const Entry) void {
    sink.print("# {s} command reference\n\nEach command of `{s}` and the help it prints with `--help`.\n", .{ name, name });
    for (entries) |e| {
        sink.print("\n## {s}", .{name});
        for (e.words) |w| sink.print(" {s}", .{w});
        const fence = @max(3, longestBackticks(e.help) + 1);
        sink.print("\n\n", .{});
        for (0..fence) |_| sink.print("`", .{});
        const end = if (std.mem.endsWith(u8, e.help, "\n")) "" else "\n";
        sink.print("text\n{s}{s}", .{ e.help, end });
        for (0..fence) |_| sink.print("`", .{});
        sink.print("\n", .{});
    }
}

/// The length of the longest run of backticks in `text`.
pub fn longestBackticks(text: []const u8) usize {
    var best: usize = 0;
    var run: usize = 0;
    for (text) |c| {
        run = if (c == '`') run + 1 else 0;
        best = @max(best, run);
    }
    return best;
}
