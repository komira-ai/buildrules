// SPDX-License-Identifier: Apache-2.0
//! The tests of compare.zig: the exact compare, and the whole text of each kind of difference.

const std = @import("std");
const compare = @import("compare.zig");
const t = std.testing;

fn diffOf(expected: []const u8, actual: []const u8) !?[]const u8 {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    const got = try compare.diff(arena.allocator(), "README.md", 30, expected, actual);
    const owned: ?[]const u8 = if (got) |d| try t.allocator.dupe(u8, d) else null;
    arena.deinit();
    return owned;
}

fn expectDiff(expected: []const u8, actual: []const u8, want: []const u8) !void {
    const got = (try diffOf(expected, actual)).?;
    defer t.allocator.free(got);
    try t.expectEqualStrings(want, got);
}

test "equal bytes are no difference, the empty fence and no output among them" {
    try t.expect(try diffOf("hello\nworld\n", "hello\nworld\n") == null);
    try t.expect(try diffOf("", "") == null);
}

test "one_byte_more_or_less_fails_output_compare" {
    // A byte more at the end, a byte less at the end, a byte more and a byte less inside a line, and a changed byte.
    try expectDiff("hello\n", "hello\n\n", "README.md:32: the first line that differs\n- (the fence ends here)\n+\n" ++
        "the whole output, 7 bytes:\nhello\n\n");
    try expectDiff("hello\n", "hello", "README.md:31: the first line that differs\n-hello\n+hello (no newline at the end)\n" ++
        "the whole output, 5 bytes:\nhello\n");
    try expectDiff("hello\n", "helllo\n", "README.md:31: the first line that differs\n-hello\n+helllo\n" ++
        "the whole output, 7 bytes:\nhelllo\n");
    try expectDiff("hello\n", "helo\n", "README.md:31: the first line that differs\n-hello\n+helo\n" ++
        "the whole output, 5 bytes:\nhelo\n");
    try expectDiff("hello\n", "Hello\n", "README.md:31: the first line that differs\n-hello\n+Hello\n" ++
        "the whole output, 6 bytes:\nHello\n");
    // White space counts: no trim.
    try expectDiff("a\n", "a \n", "README.md:31: the first line that differs\n-a\n+a \n" ++
        "the whole output, 3 bytes:\na \n");
}

test "the first line that differs is named by its page line, past the lines that are equal" {
    try expectDiff("one\ntwo\nthree\n", "one\ntwo\nfour\n", "README.md:33: the first line that differs\n-three\n+four\n" ++
        "the whole output, 13 bytes:\none\ntwo\nfour\n");
}

test "an empty fence means no output: any output differs, and output the fence does not have differs" {
    try expectDiff("", "x\n", "README.md:31: the first line that differs\n- (the fence ends here)\n+x\nthe whole output, 2 bytes:\nx\n");
    try expectDiff("x\n", "", "README.md:31: the first line that differs\n-x\n+ (the output ends here)\nthe whole output, 0 bytes:\n");
    try expectDiff("a\nb\n", "a\n", "README.md:32: the first line that differs\n-b\n+ (the output ends here)\nthe whole output, 2 bytes:\na\n");
}

test "a fence line without its newline says so (compare takes any expected bytes)" {
    try expectDiff("a", "a\n", "README.md:31: the first line that differs\n-a (no newline at the end)\n+a\nthe whole output, 2 bytes:\na\n");
}

test "bytes that are not UTF-8 are written \\xNN; UTF-8 text is kept as it is" {
    // A lone continuation byte, a lead byte with too few bytes after it at the end, a lead byte followed by a byte that does not continue
    // it, and 0xff, which leads nothing.
    try expectDiff("é\n", "é\x80\n", "README.md:31: the first line that differs\n-é\n+é\\x80\nthe whole output, 4 bytes:\né\\x80\n");
    try expectDiff("a\n", "\xe2\x82", "README.md:31: the first line that differs\n-a\n+\\xe2\\x82 (no newline at the end)\n" ++
        "the whole output, 2 bytes:\n\\xe2\\x82\n");
    try expectDiff("a\n", "\xe2(\xff\n", "README.md:31: the first line that differs\n-a\n+\\xe2(\\xff\nthe whole output, 4 bytes:\n\\xe2(\\xff\n");
}

test "every allocation failing is OutOfMemory, never a wrong answer" {
    var i: usize = 0;
    while (true) : (i += 1) {
        var failing = t.FailingAllocator.init(t.allocator, .{ .fail_index = i });
        var arena = std.heap.ArenaAllocator.init(failing.allocator());
        defer arena.deinit();
        if (compare.diff(arena.allocator(), "p.md", 1, "a\nb\n", "a\nc\xff")) |got| {
            try t.expect(got != null);
            break;
        } else |e| try t.expectEqual(error.OutOfMemory, e);
    }
}

test "printable keeps UTF-8 text, writes each other byte \\xNN, and makes its text in one allocation" {
    const got = try compare.printable(t.allocator, "é\x80a\xff\xe2\x82");
    defer t.allocator.free(got);
    try t.expectEqualStrings("é\\x80a\\xff\\xe2\\x82", got);
    const empty = try compare.printable(t.allocator, "");
    try t.expectEqualStrings("", empty);
    try t.expectError(error.OutOfMemory, compare.printable(t.failing_allocator, "x"));
}

test "an output of no line with a newline, against a fence of many, differs at its first line" {
    try expectDiff("a\nb\n", "z", "README.md:31: the first line that differs\n-a\n+z (no newline at the end)\nthe whole output, 1 bytes:\nz\n");
}
