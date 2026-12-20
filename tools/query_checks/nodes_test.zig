//! The query output (nodes.zig): what is read as one, and the branch a value takes on a platform, for each shape Buck2 prints.

const std = @import("std");
const t = std.testing;
const nodes = @import("nodes.zig");
const kit = @import("testkit.zig");

fn parse(a: std.mem.Allocator, text: []const u8) !nodes.Value {
    return (try nodes.parseJson(a, text)).?;
}

test "an object of objects is a query output; anything else is not" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const n = (try nodes.Nodes.parse(a, "{\"buildrules//a:b\": {\"x\": 1}, \"buildrules//a:c\": {}}")).?;
    try t.expectEqual(@as(i64, 1), n.attrs("buildrules//a:b").?.get("x").?.integer);
    try t.expectEqual(@as(usize, 0), n.attrs("buildrules//a:c").?.count());
    try t.expect(n.attrs("buildrules//a:d") == null);
    try t.expect((try nodes.Nodes.parse(a, "{}")) != null);
    try t.expect((try nodes.Nodes.parse(a, "not json")) == null);
    try t.expect((try nodes.Nodes.parse(a, "[\"buildrules//a:b\"]")) == null);
    try t.expect((try nodes.Nodes.parse(a, "{\"buildrules//a:b\": []}")) == null);
}

test "a select takes the entry of the setting, else DEFAULT; no setting takes DEFAULT; a select with neither has no branch" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const v = try parse(a, "{\"__type\": \"selector\", \"entries\": {\"DEFAULT\": \"d\", \"s//:one\": \"1\"}}");
    try t.expectEqualStrings("1", (try nodes.branch(a, v, "s//:one")).?.string);
    try t.expectEqualStrings("d", (try nodes.branch(a, v, "s//:two")).?.string);
    try t.expectEqualStrings("d", (try nodes.branch(a, v, null)).?.string);
    const no_default = try parse(a, "{\"__type\": \"selector\", \"entries\": {\"s//:one\": \"1\"}}");
    try t.expect((try nodes.branch(a, no_default, "s//:two")) == null);
    try t.expect((try nodes.branch(a, no_default, null)) == null);
}

test "a branch that is a select is resolved too, and a string holding a select is read as one" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const nested = try parse(a, "{\"__type\": \"selector\", \"entries\": {\"DEFAULT\": {\"__type\": \"selector\", \"entries\": {\"DEFAULT\": \"inner\"}}}}");
    try t.expectEqualStrings("inner", (try nodes.branch(a, nested, null)).?.string);
    const in_string: nodes.Value = .{ .string = "{\"__type\":\"selector\",\"entries\":{\"DEFAULT\":\"{\\\"mojo\\\":\\\"1.0.0\\\"}\"}}" };
    try t.expectEqualStrings("{\"mojo\":\"1.0.0\"}", (try nodes.branch(a, in_string, "s//:x")).?.string);
}

test "a value that is no select is its value on every platform" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    for ([_][]const u8{
        "\"plain\"",
        // a string that starts as a selector and is no JSON, or no object
        "\"{\\\"__type\\\":\\\"selector\\\" broken\"",
        "\"{\\\"__type\\\":\\\"selector\\\"]\"",
        // objects without the marks of a selector
        "{\"x\": 1}",
        "{\"__type\": 1, \"entries\": {}}",
        "{\"__type\": \"other\", \"entries\": {}}",
        "{\"__type\": \"selector\"}",
        "{\"__type\": \"selector\", \"entries\": []}",
        "[1]",
        "7",
    }) |text| {
        const v = try parse(a, text);
        const b = (try nodes.branch(a, v, "s//:x")).?;
        try t.expectEqualStrings(try nodes.show(a, v), try nodes.show(a, b));
    }
}

test "strings, lists of strings, labels and JSON text" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    try t.expectEqualStrings("x", nodes.string(.{ .string = "x" }).?);
    try t.expect(nodes.string(.{ .integer = 1 }) == null);
    try t.expect(nodes.string(null) == null);
    const got = (try nodes.strings(a, try parse(a, "[\"a\", \"b\"]"))).?;
    try t.expectEqual(@as(usize, 2), got.len);
    try t.expectEqualStrings("b", got[1]);
    try t.expect((try nodes.strings(a, try parse(a, "[\"a\", 1]"))) == null);
    try t.expect((try nodes.strings(a, try parse(a, "\"a\""))) == null);
    try t.expect((try nodes.strings(a, null)) == null);
    try t.expectEqualStrings("lib", nodes.targetName("buildrules//a/b:lib"));
    try t.expectEqualStrings("mojo_1_0_0", nodes.targetName("toolchains//:mojo_1_0_0"));
    try t.expectEqualStrings("plain", nodes.targetName("plain"));
    try t.expectEqualStrings("{\"b\":[1,\"x\"]}", try nodes.show(a, try parse(a, "{\"b\": [1, \"x\"]}")));
}

test "text and field read a value that may be missing or of another type as nothing" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const v = try parse(a, "{\"kind\": \"prebuilt\", \"n\": 1}");
    try t.expectEqualStrings("prebuilt", nodes.text(nodes.field(v, "kind")));
    try t.expectEqualStrings("", nodes.text(nodes.field(v, "n")));
    try t.expectEqualStrings("", nodes.text(nodes.field(v, "missing")));
    try t.expect(nodes.field(try parse(a, "[1]"), "kind") == null);
    try t.expect(nodes.field(null, "kind") == null);
}

test "problems are kept in the order they were added" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    var p = nodes.Problems{ .a = ar.allocator() };
    try t.expectEqual(@as(usize, 0), (try p.items()).len);
    const got = try three(&p);
    try t.expectEqual(@as(usize, 3), got.len);
    try t.expectEqualStrings("first 1", got[0]);
    try t.expectEqualStrings("second x", got[1]);
    try t.expectEqualStrings("third", got[2]);
    // with each allocation failing in turn
    try kit.sweepLib({}, threeWith);
}

fn three(p: *nodes.Problems) ![]const []const u8 {
    try p.add("first {d}", .{1});
    try p.add("second {s}", .{"x"});
    try p.add("third", .{});
    return p.items();
}

fn threeWith(_: void, a: std.mem.Allocator) anyerror!void {
    var p = nodes.Problems{ .a = a };
    _ = try three(&p);
}
