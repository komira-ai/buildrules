// SPDX-License-Identifier: Apache-2.0
//! help.zig: golden_discovery_of_clap_help (the commands of helps written by hand as clap 4 prints them, its short help and its long one,
//! against the lists in testdata/*.commands, also written by hand), a help with no Commands: block, and each layout refused at its line.

const std = @import("std");
const help = @import("help.zig");
const t = std.testing;

/// The names `text` lists, one per line.
fn listed(a: std.mem.Allocator, text: []const u8) ![]const u8 {
    const names = switch (try help.commands(a, text)) {
        .names => |names| names,
        .bad => |b| {
            std.debug.print("refused at line {d}: {s}\n", .{ b.line, b.why });
            return error.Refused;
        },
    };
    var out: std.ArrayList(u8) = .empty;
    for (names) |name| try out.print(a, "{s}\n", .{name});
    return out.items;
}

test "golden_discovery_of_clap_help" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings(@embedFile("testdata/clap_help.commands"), try listed(a, @embedFile("testdata/clap_help.txt")));
    try t.expectEqualStrings(@embedFile("testdata/clap_long_help.commands"), try listed(a, @embedFile("testdata/clap_long_help.txt")));
}

test "a help with no Commands: block lists no command" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings("", try listed(a, "Usage: demo build [TARGET]...\n\nOptions:\n  -h, --help  Print help\n"));
    try t.expectEqualStrings("", try listed(a, ""));
    // `Commands:` must be the whole line, at the start of it.
    try t.expectEqualStrings("", try listed(a, "Usage: demo\n  Commands:\n  build  Build\n"));
    try t.expectEqualStrings("", try listed(a, "Commands: none\n  build  Build\n"));
    // A block of nothing but clap's own `help` lists no command of the program.
    try t.expectEqualStrings("", try listed(a, "Commands:\n  help  Print this message\n"));
}

test "the block ends at the next unindented line, skips lines of spaces, and only the first block is read" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings("a\nb\n", try listed(a, "Commands:\n  a  A\n    \n\n  b  B\nMore text\n  c  C\nCommands:\n  d  D\n"));
    try t.expectEqualStrings("a\n", try listed(a, "Commands:\n  a, -A  A short flag clap shows beside the name\n"));
    try t.expectEqualStrings("a\n", try listed(a, "Commands:\n  a"));
}

fn expectBad(text: []const u8, line: usize, why: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    switch (try help.commands(arena.allocator(), text)) {
        .names => return error.NotRefused,
        .bad => |b| {
            try t.expectEqual(line, b.line);
            try t.expectEqualStrings(why, b.why);
        },
    }
}

test "each layout the reading does not know is refused at its line" {
    try expectBad("Usage: demo\n\nCommands:\n\nOptions:\n", 3, "a Commands: block with no command");
    try expectBad("Commands:\n", 1, "a Commands: block with no command");
    try expectBad("Commands:\n          Build\n  build\n", 2, "a continuation line before the first command");
    try expectBad("Commands:\n  build  Build\n test  Test\n", 3, "a line of the Commands: block indented by one space");
    try expectBad("Commands:\n  build  Build\n  build  Again\n", 3, "a command listed twice");
    const bad_names = [_][]const u8{ ",x", "-x", "_x", "a.b", "a/b", "é", "a" ** 65 };
    for (bad_names) |name| {
        var buf: [128]u8 = undefined;
        const text = try std.fmt.bufPrint(&buf, "Commands:\n  {s}  Something\n", .{name});
        try expectBad(text, 2, "a command name that is not 1 to 64 letters, digits, - and _");
    }
}

test "a name is 1 to 64 letters, digits, - and _, the first a letter or a digit" {
    const good = [_][]const u8{ "a", "A", "0", "self_update", "release-notes", "x" ** 64 };
    for (good) |name| try t.expect(help.isName(name));
    const bad = [_][]const u8{ "", "-a", "_a", "a b", "a.b", "x" ** 65 };
    for (bad) |name| try t.expect(!help.isName(name));
}

test "every allocation that fails is returned as OutOfMemory" {
    const texts = [_][]const u8{ @embedFile("testdata/clap_long_help.txt"), "Commands:\n  a  A\n  a  A\n" };
    for (texts) |text| {
        var n: usize = 0;
        while (true) : (n += 1) {
            var arena = std.heap.ArenaAllocator.init(t.allocator);
            defer arena.deinit();
            var failing = t.FailingAllocator.init(arena.allocator(), .{ .fail_index = n, .resize_fail_index = 0 });
            if (help.commands(failing.allocator(), text)) |_| break else |e| try t.expectEqual(error.OutOfMemory, e);
        }
    }
}
