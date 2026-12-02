//! tombstone_hides_older_row: a delta that holds a tombstone (the value 0xFF) for a key hides the older table's row of that key from `get` and
//! `scan`; a newer delta that writes the key again shows it again; a reader at the manifest before the tombstone still sees the row. Red if a
//! tombstone is returned as a value or the search goes on past it to the older row.
const std = @import("std");
const T = @import("table.zig");
const mf = @import("manifest.zig");
const R = @import("reader.zig");
const G = @import("graph_testkit.zig");
const t = std.testing;

const schema = [_]mf.SchemaEntry{.{ .table = "deps", .version = 1 }};

fn scanKeys(r: *R.GraphReader, out: *std.ArrayList(u8)) !void {
    var s = try r.scan("deps", "", null);
    defer s.deinit();
    while (try s.next()) |e| {
        try out.appendSlice(t.allocator, e.key);
        try out.append(t.allocator, ' ');
    }
}

test "tombstone_hides_older_row: get and scan hide the row under a tombstone; a newer write shows it again" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var ms: G.MemStore = .{};
    defer ms.deinit();
    const st = ms.store();
    const base = try G.putTable(a, st, "deps", .base, 1, &.{
        .{ .key = "k1", .value = "\x00old1" },
        .{ .key = "k2", .value = "\x00old2" },
        .{ .key = "k3", .value = "\x00old3" },
    });
    const del = try G.putTable(a, st, "deps", .delta, 0, &.{
        .{ .key = "k1", .value = &T.tombstone },
        .{ .key = "k3", .value = &T.tombstone },
    });
    const again = try G.putTable(a, st, "deps", .delta, 0, &.{.{ .key = "k3", .value = "\x00new3" }});
    const d1 = try mf.put(t.allocator, st, "main", &.{ .trunk = 1, .tables = &.{base}, .schema = &schema });
    const d2 = try mf.put(t.allocator, st, "main", &.{ .trunk = 2, .parent_trunk = 1, .parent_manifest = d1, .tables = &.{ del, base }, .schema = &schema });
    const d3 = try mf.put(t.allocator, st, "main", &.{ .trunk = 3, .parent_trunk = 2, .parent_manifest = d2, .tables = &.{ again, del, base }, .schema = &schema });

    var keys: std.ArrayList(u8) = .empty;
    defer keys.deinit(t.allocator);

    var r1 = try R.GraphReader.open(t.allocator, st, "main", .{ .manifest = d1 });
    defer r1.deinit();
    try t.expectEqualSlices(u8, "\x00old1", (try r1.get("deps", "k1")).?);
    try scanKeys(&r1, &keys);
    try t.expectEqualStrings("k1 k2 k3 ", keys.items);

    var r2 = try R.GraphReader.open(t.allocator, st, "main", .{ .manifest = d2 });
    defer r2.deinit();
    try t.expectEqual(@as(?[]const u8, null), try r2.get("deps", "k1"));
    try t.expectEqual(@as(?[]const u8, null), try r2.get("deps", "k3"));
    try t.expectEqualSlices(u8, "\x00old2", (try r2.get("deps", "k2")).?);
    keys.clearRetainingCapacity();
    try scanKeys(&r2, &keys);
    try t.expectEqualStrings("k2 ", keys.items);

    var r3 = try R.GraphReader.open(t.allocator, st, "main", .{ .manifest = d3 });
    defer r3.deinit();
    try t.expectEqual(@as(?[]const u8, null), try r3.get("deps", "k1"));
    try t.expectEqualSlices(u8, "\x00new3", (try r3.get("deps", "k3")).?);
    keys.clearRetainingCapacity();
    try scanKeys(&r3, &keys);
    try t.expectEqualStrings("k2 k3 ", keys.items);
}
