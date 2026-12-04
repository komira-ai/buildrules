//! uquery_refusals: uquery output the producer cannot read is refused by name, with what was refused, and nothing is written: not JSON, not an
//! object of targets, a label without `//` or `:`, attributes that are not an object, no `buck.type` or `buck.deps`, a dependency that is not a
//! label. Targets of another cell are left out without a look at their attributes; an empty graph is a graph.
const std = @import("std");
const fb = @import("from_buck2.zig");
const G = @import("graph_testkit.zig");
const B = @import("buck2_testkit.zig");
const t = std.testing;

const Case = struct { json: []const u8, err: anyerror, says: []const u8 };

const cases = [_]Case{
    .{ .json = "nope", .err = error.BadUquery, .says = "the uquery output is not JSON (SyntaxError)" },
    .{ .json = "[]", .err = error.BadUquery, .says = "the uquery output is not an object of targets" },
    .{ .json = "{\"x\":{}}", .err = error.BadLabel, .says = "x is not a label" },
    .{ .json = "{\"//a:b\":{}}", .err = error.BadLabel, .says = "//a:b is not a label" },
    .{ .json = "{\"c//a\":{}}", .err = error.BadLabel, .says = "c//a is not a label" },
    .{ .json = "{\"c//a:\":{}}", .err = error.BadLabel, .says = "c//a: is not a label" },
    .{ .json = "{\"buildrules//a:b\":3}", .err = error.BadUquery, .says = "the attributes of buildrules//a:b are not an object" },
    .{ .json = "{\"buildrules//a:b\":{\"buck.deps\":[]}}", .err = error.MissingAttribute, .says = "buildrules//a:b has no buck.type string" },
    .{ .json = "{\"buildrules//a:b\":{\"buck.type\":1,\"buck.deps\":[]}}", .err = error.MissingAttribute, .says = "buildrules//a:b has no buck.type string" },
    .{ .json = "{\"buildrules//a:b\":{\"buck.type\":\"x\"}}", .err = error.MissingAttribute, .says = "buildrules//a:b has no buck.deps list" },
    .{ .json = "{\"buildrules//a:b\":{\"buck.type\":\"x\",\"buck.deps\":{}}}", .err = error.MissingAttribute, .says = "buildrules//a:b has no buck.deps list" },
    .{ .json = "{\"buildrules//a:b\":{\"buck.type\":\"x\",\"buck.deps\":[1]}}", .err = error.BadUquery, .says = "a buck.deps entry of buildrules//a:b is not a string" },
    .{ .json = "{\"buildrules//a:b\":{\"buck.type\":\"x\",\"buck.deps\":[\"nolabel\"]}}", .err = error.BadLabel, .says = "nolabel (a buck.deps entry of buildrules//a:b) is not a label" },
};

test "uquery_refusals: each malformed input is refused by name, saying what was refused" {
    var x = try B.Tmp.init(1);
    defer x.deinit();
    for (cases) |c| {
        var p = fb.Problem{};
        try t.expectError(c.err, fb.build(t.allocator, c.json, x.repo, .{ .cell = B.cell }, &p));
        try t.expectEqualStrings(c.says, p.text());
        // Without a place for the text, the error alone.
        try t.expectError(c.err, fb.build(t.allocator, c.json, x.repo, .{ .cell = B.cell }, null));
    }
}

test "uquery_refusals: a refusal too long to say is the error alone" {
    var x = try B.Tmp.init(1);
    defer x.deinit();
    const long = "x" ** 1100;
    var p = fb.Problem{};
    try t.expectError(error.BadLabel, fb.build(t.allocator, "{\"" ++ long ++ "\":{}}", x.repo, .{ .cell = B.cell }, &p));
    try t.expectEqualStrings("", p.text());
}

test "uquery_refusals: targets of another cell are left out unread, and an empty graph writes a manifest with no table" {
    var x = try B.Tmp.init(1);
    defer x.deinit();
    var g = try fb.build(t.allocator, "{\"other//a:b\":3,\"other//c:d\":{}}", x.repo, .{ .cell = B.cell }, null);
    defer g.deinit();
    for (g.rows) |r| try t.expectEqual(@as(usize, 0), r.len);
    var ms: G.MemStore = .{};
    defer ms.deinit();
    const w = try fb.writeBase(t.allocator, ms.store(), B.space, 1, &g);
    try t.expectEqual([_]fb.Count{.{}} ** 5, w.counts);
    // The manifest and the head.
    try t.expectEqual(@as(usize, 2), ms.objects.count());
}
