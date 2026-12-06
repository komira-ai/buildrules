// SPDX-License-Identifier: Apache-2.0
//! reference.zig, with a table for a runner (no process): discovery depth first in the order each help lists its commands, an explicit
//! list run as given and never read for commands, each refusal code with its exact message, every refusal of one command in order, a
//! refused command whose commands are not run, the bounds of depth and count, a program that cannot be run, and allocations that fail.

const std = @import("std");
const reference = @import("reference.zig");
const t = std.testing;
const Ran = reference.Ran;

/// A command's words, one space apart ("" for the program), and what its first and second runs give (the second is the first when null).
const Row = struct { words: []const u8, first: Ran, second: ?Ran = null };

const Table = struct {
    rows: []const Row,
    calls: usize = 0,

    fn runner(self: *Table) reference.Runner {
        return .{ .ctx = self, .run = run };
    }

    fn run(ctx: *anyopaque, alloc: std.mem.Allocator, words: []const []const u8) reference.RunError!Ran {
        const self: *Table = @ptrCast(@alignCast(ctx));
        self.calls += 1;
        const key = try std.mem.join(alloc, " ", words);
        for (self.rows) |r| {
            if (std.mem.eql(u8, r.words, key)) return if (self.calls % 2 == 1) r.first else r.second orelse r.first;
        }
        return error.CannotRun;
    }
};

fn ok(stdout: []const u8) Ran {
    return .{ .end = .exited, .stdout = stdout };
}

/// The outcome of `rows` as text: `page:` and each entry's words, or `refused:` and each refusal as `<command>: <code>: <message>`.
fn collect(a: std.mem.Allocator, rows: []const Row, explicit: ?[]const []const []const u8) ![]const u8 {
    var table = Table{ .rows = rows };
    var out: std.ArrayList(u8) = .empty;
    switch (try reference.collect(a, table.runner(), "demo", explicit)) {
        .entries => |entries| {
            try out.appendSlice(a, "page:");
            for (entries) |e| try out.print(a, " [{s}]", .{try std.mem.join(a, " ", e.words)});
            try out.appendSlice(a, "\n");
        },
        .refused => |refusals| {
            try out.appendSlice(a, "refused:\n");
            for (refusals) |r| try out.print(a, "{s}: {s}: {s}\n", .{ r.command, r.code, r.message });
        },
    }
    return out.items;
}

fn expectCollect(rows: []const Row, explicit: ?[]const []const []const u8, want: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    try t.expectEqualStrings(want, try collect(arena.allocator(), rows, explicit));
}

const tree = [_]Row{
    .{ .words = "", .first = ok("Usage: demo\n\nCommands:\n  b  B\n  a  A\n  help  Help\n\nOptions:\n  -h  Help\n") },
    .{ .words = "b", .first = ok("Usage: demo b\n\nCommands:\n  y  Y\n  x  X\n") },
    .{ .words = "b y", .first = ok("Usage: demo b y\n") },
    .{ .words = "b x", .first = ok("Usage: demo b x\n") },
    .{ .words = "a", .first = ok("Usage: demo a\n") },
};

test "discovery runs the program's help, then each command it lists, depth first in the order listed, without clap's help" {
    try expectCollect(&tree, null, "page: [] [b] [b y] [b x] [a]\n");
    var table = Table{ .rows = &tree };
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const got = try reference.collect(arena.allocator(), table.runner(), "demo", null);
    // Each help twice.
    try t.expectEqual(@as(usize, 10), table.calls);
    try t.expectEqualStrings("Usage: demo b y\n", got.entries[2].help);
}

test "an explicit list is run as given, in its order, and no help is read for commands" {
    const b: []const []const u8 = &.{"b"};
    const a: []const []const u8 = &.{"a"};
    const root: []const []const u8 = &.{};
    try expectCollect(&tree, &.{ b, a, root }, "page: [b] [a] []\n");
}

test "each refusal of a help, with its message" {
    const cases = [_]struct { first: Ran, second: ?Ran = null, want: []const u8 }{
        .{ .first = .{ .end = .too_long }, .want = "demo x: help-long: printed more than 1048576 bytes to stdout or stderr\n" },
        .{ .first = .{ .end = .exited, .status = 3, .stdout = "Usage\n" }, .want = "demo x: help-exit: exited 3; a help exits 0\n" },
        .{ .first = .{ .end = .signal, .status = 9, .stdout = "Usage\n" }, .want = "demo x: help-exit: was ended by signal 9; a help exits 0\n" },
        .{
            .first = .{ .end = .exited, .stdout = "Usage\n", .stderr = "warn\n" },
            .want = "demo x: help-stderr: wrote 5 bytes to stderr; a help writes only to stdout\n",
        },
        .{
            .first = ok("Usage\n"),
            .second = .{ .end = .signal, .stdout = "Usage\n" },
            .want = "demo x: help-differs: the second run ended otherwise than the first\n",
        },
        .{
            .first = ok("Usage\n"),
            .second = .{ .end = .exited, .status = 1, .stdout = "Usage\n" },
            .want = "demo x: help-differs: the second run ended otherwise than the first\n",
        },
        .{ .first = ok("a\nb\nc\n"), .second = ok("a\nb\nd\n"), .want = "demo x: help-differs: the second run printed other bytes than the first, from line 3\n" },
        .{ .first = ok("a\nb\n"), .second = ok("a\nb\nmore\n"), .want = "demo x: help-differs: the second run printed other bytes than the first, from line 3\n" },
        .{ .first = ok("a\n"), .second = ok(""), .want = "demo x: help-differs: the second run printed other bytes than the first, from line 1\n" },
        .{
            .first = .{ .end = .exited, .stdout = "a\n", .stderr = "w" },
            .second = .{ .end = .exited, .stdout = "a\n", .stderr = "v" },
            .want = "demo x: help-stderr: wrote 1 bytes to stderr; a help writes only to stdout\n" ++
                "demo x: help-differs: the second run wrote other bytes to stderr than the first\n",
        },
        .{ .first = ok(""), .want = "demo x: help-empty: printed nothing\n" },
        .{ .first = ok("\x1b[1m"), .want = "demo x: help-escape: line 1, column 1: an escape byte (a colour or a cursor move of a terminal)\n" },
        .{ .first = ok("x\n" ++ "f" ** 40), .want = "demo x: help-hex: line 2, column 1: 40 hex digits or more (a commit or a hash)\n" },
        .{ .first = ok("Usage: /bin/demo\n"), .want = "demo x: help-path: line 1, column 8: an absolute path\n" },
        .{ .first = ok("\xfe"), .want = "demo x: help-utf8: line 1, column 1: the help is not UTF-8\n" },
    };
    const x: []const []const u8 = &.{"x"};
    for (cases) |c| {
        const rows = [_]Row{.{ .words = "x", .first = c.first, .second = c.second }};
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        const got = try collect(arena.allocator(), &rows, &.{x});
        try t.expectEqualStrings("refused:\n", got[0..9]);
        try t.expectEqualStrings(c.want, got[9..]);
    }
}

test "every refusal of a command is reported, in order, and those of every command" {
    const rows = [_]Row{
        .{ .words = "x", .first = .{ .end = .exited, .status = 1, .stderr = "e" }, .second = .{ .end = .exited, .status = 2, .stderr = "e" } },
        .{ .words = "y", .first = ok("/p \x1b") },
        .{ .words = "z", .first = ok("fine\n") },
    };
    const x: []const []const u8 = &.{"x"};
    const y: []const []const u8 = &.{"y"};
    const z: []const []const u8 = &.{"z"};
    try expectCollect(&rows, &.{ x, y, z },
        \\refused:
        \\demo x: help-exit: exited 1; a help exits 0
        \\demo x: help-stderr: wrote 1 bytes to stderr; a help writes only to stdout
        \\demo x: help-differs: the second run ended otherwise than the first
        \\demo x: help-empty: printed nothing
        \\demo y: help-escape: line 1, column 4: an escape byte (a colour or a cursor move of a terminal)
        \\demo y: help-path: line 1, column 1: an absolute path
        \\
    );
}

test "a refused command's commands are not run" {
    const rows = [_]Row{
        .{ .words = "", .first = ok("Commands:\n  a  A\n") },
        .{ .words = "a", .first = .{ .end = .exited, .status = 2, .stdout = "Commands:\n  x  X\n" } },
        .{ .words = "a x", .first = ok("never\n") },
    };
    var table = Table{ .rows = &rows };
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const got = try reference.collect(arena.allocator(), table.runner(), "demo", null);
    try t.expectEqual(@as(usize, 1), got.refused.len);
    try t.expectEqual(@as(usize, 4), table.calls);
}

test "a Commands: block that cannot be read is refused with its line" {
    const rows = [_]Row{.{ .words = "", .first = ok("Commands:\n  a  A\n  a  A\n") }};
    try expectCollect(&rows, null, "refused:\ndemo: commands-layout: line 3 of the help: a command listed twice\n");
}

test "discovery reads commands up to 8 words deep" {
    var rows: [10]Row = undefined;
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for (&rows, 0..) |*r, depth| {
        const words = try a.alloc([]const u8, depth);
        @memset(words, "w");
        r.* = .{ .words = try std.mem.join(a, " ", words), .first = ok("Commands:\n  w  W\n") };
    }
    try t.expectEqualStrings("refused:\ndemo w w w w w w w w: commands-deep: lists `w`, a command more than 8 words deep\n", try collect(a, &rows, null));
    // The same tree stopped at 8 words is read whole.
    rows[8].first = ok("Usage: demo w w w w w w w w\n");
    try t.expectEqualStrings("page: [] [w] [w w] [w w w] [w w w w] [w w w w w] [w w w w w w] [w w w w w w w] [w w w w w w w w]\n", try collect(a, &rows, null));
}

test "discovery runs at most 256 commands, the program's own help included" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var help: std.ArrayList(u8) = .empty;
    try help.appendSlice(a, "Commands:\n");
    var rows: std.ArrayList(Row) = .empty;
    try rows.append(a, .{ .words = "", .first = undefined });
    for (0..256) |i| {
        const name = try std.fmt.allocPrint(a, "c{d}", .{i});
        try help.print(a, "  {s}  C\n", .{name});
        try rows.append(a, .{ .words = name, .first = ok("Usage\n") });
    }
    rows.items[0].first = ok(help.items);
    try t.expectEqualStrings("refused:\ndemo: commands-many: lists `c255`, past the 256 commands a reference is read for\n", try collect(a, rows.items, null));
    // 255 commands and the program's own help are read whole.
    rows.items[0].first = ok(help.items[0 .. help.items.len - "  c255  C\n".len]);
    const got = try collect(a, rows.items, null);
    try t.expect(std.mem.startsWith(u8, got, "page: [] [c0] [c1] "));
    try t.expect(std.mem.endsWith(u8, got, " [c254]\n"));
}

test "a program that cannot be run is error.CannotRun, not a refusal" {
    var table = Table{ .rows = &.{} };
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    try t.expectError(error.CannotRun, reference.collect(arena.allocator(), table.runner(), "demo", null));
}

test "every allocation that fails is returned as OutOfMemory" {
    const refusing = [_]Row{
        .{ .words = "", .first = ok("Commands:\n  a  A\n  b  B\n") },
        .{ .words = "a", .first = .{ .end = .exited, .status = 1, .stdout = "/x \x1b", .stderr = "e" }, .second = ok("") },
        .{ .words = "b", .first = ok("Commands:\n  c  C\n  c  C\n") },
    };
    const a: []const []const u8 = &.{"a"};
    const b: []const []const u8 = &.{"b"};
    const runs = [_]struct { rows: []const Row, explicit: ?[]const []const []const u8 }{
        .{ .rows = &tree, .explicit = null },
        .{ .rows = &refusing, .explicit = null },
        .{ .rows = &refusing, .explicit = &.{ a, b } },
    };
    for (runs) |r| {
        var n: usize = 0;
        while (true) : (n += 1) {
            var arena = std.heap.ArenaAllocator.init(t.allocator);
            defer arena.deinit();
            var failing = t.FailingAllocator.init(arena.allocator(), .{ .fail_index = n, .resize_fail_index = 0 });
            var table = Table{ .rows = r.rows };
            if (reference.collect(failing.allocator(), table.runner(), "demo", r.explicit)) |_| break else |e| try t.expectEqual(error.OutOfMemory, e);
        }
    }
}
