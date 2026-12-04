// SPDX-License-Identifier: Apache-2.0
//! page.zig: the exact bytes of a page (the H1, the sentence, a heading and a text fence per command, in order), a help without a final
//! newline, a help holding a fence (the page's fence is one backtick longer), a page with no command, and allocations that fail.

const std = @import("std");
const page = @import("page.zig");
const t = std.testing;

test "the page: an H1, a sentence, and per command a heading and its help in a text fence, in the order given" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const entries = [_]page.Entry{
        .{ .words = &.{}, .help = "Usage: demo <COMMAND>\n" },
        .{ .words = &.{ "remote", "add" }, .help = "Usage: demo remote add <NAME>" },
    };
    const want =
        \\# demo command reference
        \\
        \\Each command of `demo` and the help it prints with `--help`.
        \\
        \\## demo
        \\
        \\```text
        \\Usage: demo <COMMAND>
        \\```
        \\
        \\## demo remote add
        \\
        \\```text
        \\Usage: demo remote add <NAME>
        \\```
        \\
    ;
    try t.expectEqualStrings(want, try page.render(arena.allocator(), "demo", &entries));
}

test "a help that holds a fence is set in a longer one" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const entries = [_]page.Entry{.{ .words = &.{"fence"}, .help = "Example:\n````sh\ndemo\n````\n" }};
    const got = try page.render(arena.allocator(), "demo", &entries);
    try t.expect(std.mem.endsWith(u8, got, "## demo fence\n\n`````text\nExample:\n````sh\ndemo\n````\n`````\n"));
}

test "a page of no command is its H1 and sentence" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    try t.expectEqualStrings("# x command reference\n\nEach command of `x` and the help it prints with `--help`.\n", try page.render(arena.allocator(), "x", &.{}));
}

test "the longest run of backticks" {
    try t.expectEqual(@as(usize, 0), page.longestBackticks(""));
    try t.expectEqual(@as(usize, 1), page.longestBackticks("a `b` c"));
    try t.expectEqual(@as(usize, 4), page.longestBackticks("``` ```` `"));
}

test "every allocation that fails is returned as OutOfMemory" {
    const entries = [_]page.Entry{
        .{ .words = &.{}, .help = "Usage: demo\n" },
        .{ .words = &.{ "a", "b" }, .help = "```\n" },
    };
    var n: usize = 0;
    while (true) : (n += 1) {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        var failing = t.FailingAllocator.init(arena.allocator(), .{ .fail_index = n, .resize_fail_index = 0 });
        if (page.render(failing.allocator(), "demo", &entries)) |_| break else |e| try t.expectEqual(error.OutOfMemory, e);
    }
}
