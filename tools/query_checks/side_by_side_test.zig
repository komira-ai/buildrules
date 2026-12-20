//! side-by-side (side_by_side.zig): the exclusions list as it is read and refused, and the comparison of each pair: the same text, a
//! difference the list names, a difference it does not name, and an entry no pair used.

const std = @import("std");
const t = std.testing;
const sbs = @import("side_by_side.zig");
const kit = @import("testkit.zig");

fn expectBad(text: []const u8, want: []const u8) !void {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    switch (try sbs.parseExclusions(ar.allocator(), text)) {
        .ok => return error.TestExpectedRefusal,
        .bad => |why| try t.expectEqualStrings(want, why),
    }
    try kit.sweepLib(text, parseOnce);
}

fn parseOnce(text: []const u8, a: std.mem.Allocator) anyerror!void {
    _ = try sbs.parseExclusions(a, text);
}

test "the committed list parses, and comments and blank lines are not read" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const list = (try sbs.parseExclusions(ar.allocator(), @embedFile("exclusions.txt"))).ok;
    try t.expectEqual(@as(usize, 1), list.len);
    try t.expectEqualStrings("mojo_versions", list[0].name);
    const two = (try sbs.parseExclusions(ar.allocator(), "# a\n\na\n  old: o\n  new: n\n  why: w\nb\n old: \n new: x\n why: y")).ok;
    try t.expectEqual(@as(usize, 2), two.len);
    try t.expectEqualStrings("o", two[0].old);
    try t.expectEqualStrings("n", two[0].new);
    try t.expectEqualStrings("w", two[0].why);
    try t.expectEqualStrings("", two[1].old);
}

test "an entry that lacks a field, has them out of order, is given twice, or a field with no entry, is refused with its line" {
    try expectBad("  old: o\n", "line 1: a field before the name of an entry");
    try expectBad("a\n  new: n\n", "line 2: the entry a needs `old:` here");
    try expectBad("a\n  old: o\n  why: w\n", "line 3: the entry a needs `new:` here");
    try expectBad("a\n  old: o\nb\n", "line 3: the entry a has no `new:` line");
    try expectBad("a\n  old: o\n  new: n\n", "the entry a has no `why:` line");
    try expectBad("a\n", "the entry a has no `old:` line");
    try expectBad("a\n  old: o\n  new: n\n  why: w\na\n", "line 5: the entry a is given twice");
}

fn expectCompare(pairs: []const sbs.Pair, exclusions: []const sbs.Exclusion, ok: bool, want: []const u8) !void {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    var out: std.Io.Writer.Allocating = .init(ar.allocator());
    try t.expectEqual(ok, try sbs.compare(ar.allocator(), pairs, exclusions, &out.writer));
    try t.expectEqualStrings(want, out.written());
    // a stream that cannot take the first line, nor any after it
    var room: [256]u8 = undefined;
    var end: usize = 0;
    while (end <= want.len) : (end += 1) {
        var w = std.Io.Writer.fixed(room[0..@min(end, room.len)]);
        if (end == want.len) {
            try t.expectEqual(ok, try sbs.compare(ar.allocator(), pairs, exclusions, &w));
        } else {
            try t.expectError(error.WriteFailed, sbs.compare(ar.allocator(), pairs, exclusions, &w));
        }
    }
    if (exclusions.len > 0) {
        var failing = std.testing.FailingAllocator.init(ar.allocator(), .{ .fail_index = 0 });
        try t.expectError(error.OutOfMemory, sbs.compare(failing.allocator(), pairs, exclusions, &out.writer));
    }
}

test "the same text is the same with or without its final newline; a difference is accepted only by an entry of its name and both texts" {
    const ex = [_]sbs.Exclusion{.{ .name = "m", .old = "ok: old", .new = "ok: new", .why = "the program says less" }};
    try expectCompare(&.{.{ .name = "b", .old = "ok (absent): x\n", .new = "ok (absent): x" }}, &.{}, true, "same: b\n");
    try expectCompare(&.{ .{ .name = "b", .old = "ok\n", .new = "ok\n" }, .{ .name = "m", .old = "ok: old\n", .new = "ok: new\n" } }, &ex, true, "same: b\nexcluded: m: the program says less\n");
    // the entry is of another pair, or of other text
    try expectCompare(&.{.{ .name = "b", .old = "ok: old\n", .new = "ok: new\n" }}, &ex, false, "differs: b\n  old: ok: old\n  new: ok: new\nunused exclusion: m: no pair of that name printed that old and that new text\n");
    try expectCompare(&.{.{ .name = "m", .old = "ok: old\n", .new = "ok: newer\n" }}, &ex, false, "differs: m\n  old: ok: old\n  new: ok: newer\nunused exclusion: m: no pair of that name printed that old and that new text\n");
    try expectCompare(&.{.{ .name = "m", .old = "ok: older\n", .new = "ok: new\n" }}, &ex, false, "differs: m\n  old: ok: older\n  new: ok: new\nunused exclusion: m: no pair of that name printed that old and that new text\n");
    // a script that printed nothing beside a program that printed its line
    // an output that is empty, or only a newline, compares nothing: refused on either side, and when both are
    try expectCompare(&.{.{ .name = "b", .old = "", .new = "ok\n" }}, &.{}, false, "empty: b: the script printed nothing\n");
    try expectCompare(&.{.{ .name = "b", .old = "ok\n", .new = "\n" }}, &.{}, false, "empty: b: the program printed nothing\n");
    try expectCompare(&.{.{ .name = "b", .old = "", .new = "" }}, &.{}, false, "empty: b: the script printed nothing\n");
}

test "the side-by-side command reads the list and the outputs, and fails on a difference, a list that does not parse, or a file it cannot read" {
    var c = kit.Case.init();
    defer c.deinit();
    try c.put("ex", "");
    try c.put("old", "ok\n");
    try c.put("new", "ok\n");
    try c.put("other", "other\n");
    try c.put("bad", "a\n");
    var r = c.run(&.{ "side-by-side", "--exclusions", "ex", "x", "old", "new", "y", "new", "old" });
    try t.expectEqualStrings("same: x\nsame: y\n", r.out);
    try t.expectEqual(@as(u8, 0), r.status);
    r = c.run(&.{ "side-by-side", "--exclusions", "ex", "x", "old", "other" });
    try t.expectEqualStrings("differs: x\n  old: ok\n  new: other\n", r.out);
    try t.expectEqual(@as(u8, 1), r.status);
    r = c.run(&.{ "side-by-side", "--exclusions", "bad", "x", "old", "new" });
    try t.expectEqualStrings("query_checks: bad: the entry a has no `old:` line\n", r.err);
    try t.expectEqual(@as(u8, 1), r.status);
    try t.expectEqual(@as(u8, 1), c.runMute(&.{ "side-by-side", "--exclusions", "bad", "x", "old", "new" }));
    try t.expectEqual(@as(u8, 1), c.runMute(&.{ "side-by-side", "--exclusions", "missing", "x", "old", "new" }));
    r = c.run(&.{ "side-by-side", "--exclusions", "missing", "x", "old", "new" });
    try t.expectEqualStrings("query_checks: cannot read missing: FileNotFound\n", r.err);
    try t.expectEqual(@as(u8, 1), r.status);
    r = c.run(&.{ "side-by-side", "--exclusions", "ex", "x", "missing", "new" });
    try t.expectEqualStrings("query_checks: cannot read missing: FileNotFound\n", r.err);
    try t.expectEqual(@as(u8, 1), r.status);
    r = c.run(&.{ "side-by-side", "--exclusions", "ex", "x", "old", "missing" });
    try t.expectEqualStrings("query_checks: cannot read missing: FileNotFound\n", r.err);
    try t.expectEqual(@as(u8, 1), r.status);
    const swept = try kit.sweep(&c, &.{ "side-by-side", "--exclusions", "ex", "x", "old", "new" });
    try t.expectEqual(@as(u8, 0), swept.status);
    try c.put("ex", @embedFile("exclusions.txt"));
    const unused = try kit.sweep(&c, &.{ "side-by-side", "--exclusions", "ex", "x", "old", "new" });
    try t.expectEqual(@as(u8, 1), unused.status);
}
