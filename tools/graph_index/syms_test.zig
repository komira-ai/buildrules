//! public.syms (syms.zig): the file written for a set of ids, and every way a file is refused, with the exact line said.

const std = @import("std");
const t = std.testing;
const kit = @import("testkit.zig");
const common = @import("common.zig");
const syms = @import("syms.zig");

const id_a = "buildrules . p . a/f().";
const id_b = "buildrules . p . a/g().";
const id_c = "buildrules . p . b/T#";

/// The refusal of `text`, as the line the driver would print.
fn refusal(c: *kit.Case, text: []const u8) ![]const u8 {
    var d = common.Diag{ .a = c.a(), .prefix = "graph_index" };
    if (syms.parse(&d, "f.syms", text)) |_| {
        return error.NotRefused;
    } else |e| {
        try t.expectEqual(error.Refused, e);
        return d.message;
    }
}

test "the file is the header, then the ids in order, each with a newline" {
    var c = kit.Case.init();
    defer c.deinit();
    try t.expectEqualStrings("public.syms 1\n", try syms.format(c.a(), &.{}));
    try t.expectEqualStrings("public.syms 1\n" ++ id_a ++ "\n" ++ id_b ++ "\n", try syms.format(c.a(), &.{ id_a, id_b }));
}

test "sorting drops repeats and orders bytewise" {
    var ids = [_][]const u8{ id_c, id_a, id_b, id_a, id_c, id_c };
    const got = syms.sortedUnique(&ids);
    try t.expectEqual(@as(usize, 3), got.len);
    try t.expectEqualStrings(id_a, got[0]);
    try t.expectEqualStrings(id_b, got[1]);
    try t.expectEqualStrings(id_c, got[2]);
    var none = [_][]const u8{};
    try t.expectEqual(@as(usize, 0), syms.sortedUnique(&none).len);
}

test "a file that was written parses back to its ids" {
    var c = kit.Case.init();
    defer c.deinit();
    var d = common.Diag{ .a = c.a(), .prefix = "graph_index" };
    const text = try syms.format(c.a(), &.{ id_a, id_b, id_c });
    const ids = try syms.parse(&d, "f.syms", text);
    try t.expectEqual(@as(usize, 3), ids.len);
    try t.expectEqualStrings(id_a, ids[0]);
    try t.expectEqualStrings(id_c, ids[2]);
    try t.expectEqual(@as(usize, 0), (try syms.parse(&d, "f.syms", "public.syms 1\n")).len);
}

test "a file whose first line is not the header is refused at line 1" {
    var c = kit.Case.init();
    defer c.deinit();
    const want = "graph_index: f.syms: line 1: the first line must be `public.syms 1`";
    try t.expectEqualStrings(want, try refusal(&c, ""));
    try t.expectEqualStrings(want, try refusal(&c, "public.syms 2\n"));
    try t.expectEqualStrings(want, try refusal(&c, "public.syms 12\n"));
    try t.expectEqualStrings(want, try refusal(&c, id_a ++ "\n"));
}

test "a file that does not end with a newline is refused at its last line" {
    var c = kit.Case.init();
    defer c.deinit();
    try t.expectEqualStrings("graph_index: f.syms: line 1: the file does not end with a newline", try refusal(&c, "public.syms 1"));
    try t.expectEqualStrings("graph_index: f.syms: line 2: the file does not end with a newline", try refusal(&c, "public.syms 1\n" ++ id_a));
    try t.expectEqualStrings("graph_index: f.syms: line 3: the file does not end with a newline", try refusal(&c, "public.syms 1\n" ++ id_a ++ "\n" ++ id_b));
}

test "an empty line is refused at its line" {
    var c = kit.Case.init();
    defer c.deinit();
    try t.expectEqualStrings("graph_index: f.syms: line 2: the line is empty", try refusal(&c, "public.syms 1\n\n"));
    try t.expectEqualStrings("graph_index: f.syms: line 3: the line is empty", try refusal(&c, "public.syms 1\n" ++ id_a ++ "\n\n" ++ id_b ++ "\n"));
}

test "a line that is not a symbol id is refused with the part that is wrong" {
    var c = kit.Case.init();
    defer c.deinit();
    try t.expectEqualStrings("graph_index: f.syms: line 2: not a symbol id (bad scheme): nonsense", try refusal(&c, "public.syms 1\nnonsense\n"));
    try t.expectEqualStrings("graph_index: f.syms: line 3: not a symbol id (bad descriptor_suffix): buildrules . p . a", try refusal(&c, "public.syms 1\n" ++ id_a ++ "\nbuildrules . p . a\n"));
}

test "ids that repeat or are out of order are refused" {
    var c = kit.Case.init();
    defer c.deinit();
    try t.expectEqualStrings("graph_index: f.syms: line 3: the id is listed twice: " ++ id_a, try refusal(&c, "public.syms 1\n" ++ id_a ++ "\n" ++ id_a ++ "\n"));
    try t.expectEqualStrings(
        "graph_index: f.syms: line 3: the ids are not sorted: " ++ id_a ++ " comes after " ++ id_b,
        try refusal(&c, "public.syms 1\n" ++ id_b ++ "\n" ++ id_a ++ "\n"),
    );
}

test "a failed allocation ends the parse as out of memory" {
    var c = kit.Case.init();
    defer c.deinit();
    const text = "public.syms 1\n" ++ id_a ++ "\n" ++ id_b ++ "\n";
    var index: usize = 0;
    while (true) : (index += 1) {
        var failing = t.FailingAllocator.init(c.a(), .{ .fail_index = index, .resize_fail_index = 0 });
        var d = common.Diag{ .a = failing.allocator(), .prefix = "x" };
        if (syms.parse(&d, "f.syms", text)) |ids| {
            try t.expect(!failing.has_induced_failure);
            try t.expectEqual(@as(usize, 2), ids.len);
            break;
        } else |e| try t.expectEqual(error.OutOfMemory, e);
        if (index > 100) return error.NeverSucceeded;
    }
    try t.expect(index > 0);
}
