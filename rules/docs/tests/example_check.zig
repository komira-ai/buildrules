// SPDX-License-Identifier: Apache-2.0
//! The test program the doc_examples fixtures run (rules/docs/tests/BUCK): an ordinary test binary, exit 0 a pass. For each example it is
//! given (a path, read from the working directory) it reads `name = "<text>"` lines (blank lines and `#` comments aside), refuses any
//! other key, and compares what the example prints, `hello, <text>` and a newline, with the hand-written `<example>.expected` beside it,
//! which must be there. Every failure is one line on stderr and exit 1; no example given is exit 2. It writes no file.

const std = @import("std");

const Fail = error{Failed};

fn say(comptime fmt: []const u8, args: anytype) void {
    var buf: [1024]u8 = undefined;
    const line = std.fmt.bufPrint(&buf, "example_check: " ++ fmt ++ "\n", args) catch "example_check: a message too long to print\n";
    std.fs.File.stderr().writeAll(line) catch {};
}

/// Says the failure and returns it.
fn fail(comptime fmt: []const u8, args: anytype) Fail {
    say(fmt, args);
    return error.Failed;
}

/// The text of `name` in the example `path`, or the failure said.
fn nameOf(path: []const u8, text: []const u8) Fail![]const u8 {
    var name: ?[]const u8 = null;
    var it = std.mem.splitScalar(u8, text, '\n');
    var line: usize = 0;
    while (it.next()) |raw| {
        line += 1;
        const l = std.mem.trim(u8, raw, " \t\r");
        if (l.len == 0 or l[0] == '#') continue;
        const eq = std.mem.indexOfScalar(u8, l, '=') orelse return fail("{s}:{d}: not `key = value`", .{ path, line });
        const key = std.mem.trim(u8, l[0..eq], " \t");
        if (!std.mem.eql(u8, key, "name")) return fail("{s}:{d}: unknown key `{s}`; an example has only `name`", .{ path, line, key });
        const value = std.mem.trim(u8, l[eq + 1 ..], " \t");
        if (value.len < 2 or value[0] != '"' or value[value.len - 1] != '"') return fail("{s}:{d}: `name` is not a quoted string", .{ path, line });
        name = value[1 .. value.len - 1];
    }
    return name orelse fail("{s}: no `name`", .{path});
}

fn example(alloc: std.mem.Allocator, path: []const u8) Fail!void {
    const cwd = std.fs.cwd();
    const text = cwd.readFileAlloc(alloc, path, 1 << 20) catch |e| return fail("cannot read {s}: {s}", .{ path, @errorName(e) });
    const name = try nameOf(path, text);
    const got = std.fmt.allocPrint(alloc, "hello, {s}\n", .{name}) catch return fail("out of memory", .{});
    const expected_path = std.fmt.allocPrint(alloc, "{s}.expected", .{path}) catch return fail("out of memory", .{});
    const want = cwd.readFileAlloc(alloc, expected_path, 1 << 20) catch |e| {
        return fail("{s}: cannot read: {s}; the expected output of an example is a file written by hand, never by the build", .{ expected_path, @errorName(e) });
    };
    if (!std.mem.eql(u8, got, want)) return fail("{s} prints other text than {s} holds", .{ path, expected_path });
}

pub fn main() u8 {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const args = std.process.argsAlloc(alloc) catch return 2;
    if (args.len < 2) {
        say("no example given", .{});
        return 2;
    }
    for (args[1..]) |path| example(alloc, path) catch return 1;
    return 0;
}
