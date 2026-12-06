//! producer_is_deterministic: the producer writes the same bytes for the same inputs. Two runs of a base and a delta on it write the same
//! objects under the same keys; an input whose targets and attributes (the members of every JSON object) come in another order writes the
//! same tables; an input whose lists come in another order writes the same `targets`, `edges`, `edges_rev` and `files` (sets), and in
//! `attrs` other node rows for exactly the targets with an ordered list (a list's order is part of an attribute's value). Red if a table or the manifest depends on time, on a hash map's order or
//! on the order of the members of the uquery output's objects.
const std = @import("std");
const mf = @import("manifest.zig");
const fb = @import("from_buck2.zig");
const gt = @import("graph_tables.zig");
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
    try t.expectEqual(@as(usize, 2 + 1 + 5 + 5), stores[0].objects.count());
}

/// `v` with the order of every object's members reversed, and with `lists` every list's items too, at every depth.
fn reversed(a: std.mem.Allocator, v: std.json.Value, lists: bool) !std.json.Value {
    switch (v) {
        .object => |o| {
            var m = std.json.ObjectMap.init(a);
            var i = o.count();
            while (i > 0) {
                i -= 1;
                try m.put(o.keys()[i], try reversed(a, o.values()[i], lists));
            }
            return .{ .object = m };
        },
        .array => |arr| {
            var out = std.json.Array.init(a);
            var i = arr.items.len;
            while (i > 0) {
                i -= 1;
                try out.append(try reversed(a, arr.items[if (lists) i else arr.items.len - 1 - i], lists));
            }
            return .{ .array = out };
        },
        else => return v,
    }
}

test "producer_is_deterministic: the order of the members of the uquery output's objects does not change a byte" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const parsed = try std.json.parseFromSliceLeaky(std.json.Value, a, B.subset, .{});
    const other = try std.json.Stringify.valueAlloc(a, try reversed(a, parsed, false), .{});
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

test "producer_is_deterministic: the order of a list changes the `attrs` table alone, whose node rows keep it" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const parsed = try std.json.parseFromSliceLeaky(std.json.Value, a, B.subset, .{});
    const other = try std.json.Stringify.valueAlloc(a, try reversed(a, parsed, true), .{});

    var x = try B.Tmp.init(1);
    defer x.deinit();
    var g0 = try B.build(t.allocator, B.subset, x.repo);
    defer g0.deinit();
    var g1 = try B.build(t.allocator, other, x.repo);
    defer g1.deinit();
    // The other four tables hold sets (each list sorted), so the order of the uquery output's lists changes none of their bytes.
    for ([_]gt.Id{ .edges, .edges_rev, .files, .targets }) |id| {
        const r0 = g0.of(id);
        const r1 = g1.of(id);
        try t.expectEqual(r0.len, r1.len);
        for (r0, r1) |p, q| {
            try t.expectEqualSlices(u8, p.key, q.key);
            try t.expectEqualSlices(u8, p.value, q.value);
        }
    }
    // A node row keeps a target's dependencies and its attributes' lists in their order: the reversed ones are other rows.
    const n0 = g0.of(.attrs);
    const n1 = g1.of(.attrs);
    try t.expectEqual(n0.len, n1.len);
    var differ: usize = 0;
    for (n0, n1) |p, q| {
        try t.expectEqualSlices(u8, p.key, q.key);
        if (!std.mem.eql(u8, p.value, q.value)) differ += 1;
    }
    // The node rows of the six targets whose dependencies or attribute lists hold two or more items that read differently backwards.
    try t.expectEqual(@as(usize, 6), differ);
}
