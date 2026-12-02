//! producer_is_deterministic: the producer writes the same bytes for the same inputs. Two runs of a base and a delta on it write the same
//! objects under the same keys, and an input whose targets, attributes and lists come in another order writes the same tables. Red if a table
//! or the manifest depends on time, on a hash map's order or on the order of the uquery output.
const std = @import("std");
const mf = @import("manifest.zig");
const fb = @import("from_buck2.zig");
const G = @import("graph_testkit.zig");
const B = @import("buck2_testkit.zig");
const t = std.testing;

test "producer_is_deterministic: two runs of a base and a delta write the same objects" {
    var x = try B.Tmp.init(1);
    defer x.deinit();
    var stores: [2]G.MemStore = .{ .{}, .{} };
    defer for (&stores) |*s| s.deinit();
    var digests: [2][2]mf.Digest = undefined;
    for (&stores, &digests) |*s, *d| {
        try x.at(1);
        var g1 = try B.build(t.allocator, B.subset, x.repo);
        defer g1.deinit();
        d[0] = (try fb.writeBase(t.allocator, s.store(), B.space, 1, &g1)).digest;
        try x.at(2);
        var g2 = try B.build(t.allocator, B.next, x.repo);
        defer g2.deinit();
        d[1] = (try fb.writeDelta(t.allocator, s.store(), B.space, 2, &g2, d[0])).digest;
    }
    try t.expectEqualSlices(u8, &digests[0][0], &digests[1][0]);
    try t.expectEqualSlices(u8, &digests[0][1], &digests[1][1]);
    const l0 = try B.listing(t.allocator, stores[0].objects);
    defer t.allocator.free(l0);
    const l1 = try B.listing(t.allocator, stores[1].objects);
    defer t.allocator.free(l1);
    try t.expectEqualStrings(l0, l1);
    // For each of the two trunks a manifest and one table per name, and the head.
    try t.expectEqual(@as(usize, 2 + 1 + 4 + 4), stores[0].objects.count());
}

/// `v` with the order of every object's members and every list's items reversed, at every depth.
fn reversed(a: std.mem.Allocator, v: std.json.Value) !std.json.Value {
    switch (v) {
        .object => |o| {
            var m = std.json.ObjectMap.init(a);
            var i = o.count();
            while (i > 0) {
                i -= 1;
                try m.put(o.keys()[i], try reversed(a, o.values()[i]));
            }
            return .{ .object = m };
        },
        .array => |arr| {
            var out = std.json.Array.init(a);
            var i = arr.items.len;
            while (i > 0) {
                i -= 1;
                try out.append(try reversed(a, arr.items[i]));
            }
            return .{ .array = out };
        },
        else => return v,
    }
}

test "producer_is_deterministic: the order of the uquery output does not change a byte" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const parsed = try std.json.parseFromSliceLeaky(std.json.Value, a, B.subset, .{});
    const other = try std.json.Stringify.valueAlloc(a, try reversed(a, parsed), .{});
    try t.expect(!std.mem.eql(u8, other, B.subset));

    var x = try B.Tmp.init(1);
    defer x.deinit();
    var digests: [2]mf.Digest = undefined;
    for ([_][]const u8{ B.subset, other }, &digests) |json, *d| {
        var s: G.MemStore = .{};
        defer s.deinit();
        var g = try B.build(t.allocator, json, x.repo);
        defer g.deinit();
        d.* = (try fb.writeBase(t.allocator, s.store(), B.space, 1, &g)).digest;
    }
    try t.expectEqualSlices(u8, &digests[0], &digests[1]);
}
