//! manifest_builder_sets_tables_and_layers: a manifest builder from a parent starts as the parent's manifest at the next trunk (its tables,
//! its schema, the parent named); `setTable` keeps the schema sorted by name whatever order names come in, sets the version of a name
//! already listed, and empties that table's layers while the others keep theirs; `pushLayer` puts each layer on top of its table's list,
//! newest first, records the layer's size and first and last keys from the object itself (a one-row table's first key is its last, a table
//! of many blocks ends at its last row), and takes a base only on an empty list. The manifest it makes passes the manifest's rules. Red if
//! a layer lands below older ones, the schema leaves name order, or a layer's facts are not those of its bytes.
const std = @import("std");
const K = @import("testkit.zig");
const os = @import("object_store.zig");
const mf = @import("manifest.zig");
const wr = @import("writer.zig");
const G = @import("graph_testkit.zig");
const t = std.testing;

/// Writes `bytes` as a layer object and returns its digest.
fn putLayer(ms: *G.MemStore, bytes: []const u8) !mf.Digest {
    const d = os.tagOf(bytes);
    var kb: [wr.layer_key_len]u8 = undefined;
    try ms.set(wr.layerKey(&kb, d), bytes);
    return d;
}

test "manifest_builder_sets_tables_and_layers: the schema stays sorted and a set empties only its table" {
    var ms = G.MemStore{};
    defer ms.deinit();
    const st = ms.store();
    const one = try K.buildFrom(&.{.{ .key = "only", .value = "\x00x" }}, .{});
    defer t.allocator.free(one);
    const d1 = try putLayer(&ms, one);

    var m = try wr.ManifestBuilder.first(t.allocator, "main", 1);
    defer m.deinit();
    for ([_][]const u8{ "m", "a", "z", "b" }) |name| try m.setTable(name, 1);
    try t.expectEqual(@as(usize, 4), m.schema.items.len);
    for (m.schema.items, [_][]const u8{ "a", "b", "m", "z" }) |s, want| try t.expectEqualStrings(want, s.table);

    try m.pushLayer(st, "m", d1, 1, .base);
    try m.pushLayer(st, "a", d1, 1, .base);
    try m.setTable("m", 5);
    try t.expectEqual(@as(?u32, 5), mf.schemaVersion(&m.manifest(), "m"));
    try t.expectEqual(@as(usize, 1), m.tables.items.len);
    try t.expectEqualStrings("a", m.tables.items[0].name);
    try mf.check(&m.manifest());
}

test "manifest_builder_sets_tables_and_layers: layers go on top, newest first, with the facts of their bytes" {
    var ms = G.MemStore{};
    defer ms.deinit();
    const st = ms.store();
    const one = try K.buildFrom(&.{.{ .key = "only", .value = "\x00x" }}, .{});
    defer t.allocator.free(one);
    const many = try K.build(300, .{ .block_size = 1024 });
    defer t.allocator.free(many);
    const d1 = try putLayer(&ms, one);
    const dm = try putLayer(&ms, many);

    var m = try wr.ManifestBuilder.first(t.allocator, "main", 1);
    defer m.deinit();
    try m.setTable("deps", 1);
    try m.pushLayer(st, "deps", dm, 1, .base);
    try t.expectError(error.BadManifest, m.pushLayer(st, "deps", d1, 1, .base));
    try m.pushLayer(st, "deps", d1, 0, .delta);
    const top = m.tables.items[0];
    const bottom = m.tables.items[1];
    try t.expectEqualSlices(u8, &d1, &top.sha256);
    try t.expectEqual(mf.TableKind.delta, top.kind);
    try t.expectEqual(@as(u32, 0), top.level);
    try t.expectEqualStrings("only", top.first_key);
    try t.expectEqualStrings("only", top.last_key);
    try t.expectEqual(@as(u64, one.len), top.size);
    try t.expectEqualSlices(u8, &dm, &bottom.sha256);
    try t.expectEqual(mf.TableKind.base, bottom.kind);
    try t.expectEqualStrings("key00000", bottom.first_key);
    try t.expectEqualStrings("key00299", bottom.last_key);
    try t.expectEqual(@as(u64, many.len), bottom.size);
    var kb: [wr.layer_key_len]u8 = undefined;
    try t.expectEqualStrings(wr.layerKey(&kb, dm), bottom.key);
    try mf.check(&m.manifest());
}

test "manifest_builder_sets_tables_and_layers: a builder from a parent starts as the parent at the next trunk" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var ms = G.MemStore{};
    defer ms.deinit();
    const st = ms.store();
    const a = try G.putTable(arena.allocator(), st, "deps", .base, 1, &.{.{ .key = "a", .value = "\x00a" }});
    const b = try G.putTable(arena.allocator(), st, "deps", .delta, 0, &.{.{ .key = "b", .value = "\x00b" }});
    const schema = [_]mf.SchemaEntry{ .{ .table = "deps", .version = 3 }, .{ .table = "files", .version = 1 } };
    const p = try mf.put(t.allocator, st, "main", &.{ .trunk = 41, .tables = &.{ b, a }, .schema = &schema });

    var m = try wr.ManifestBuilder.from(t.allocator, st, "main", p);
    defer m.deinit();
    const got = m.manifest();
    try t.expectEqual(@as(u64, 42), got.trunk);
    try t.expectEqual(@as(?u64, 41), got.parent_trunk);
    try t.expectEqual(@as(?mf.Digest, p), got.parent_manifest);
    try t.expectEqual(@as(usize, 2), got.tables.len);
    for (got.tables, [_]mf.TableRef{ b, a }) |x, y| {
        try t.expectEqualStrings(y.name, x.name);
        try t.expectEqualStrings(y.key, x.key);
        try t.expectEqualSlices(u8, &y.sha256, &x.sha256);
        try t.expectEqualStrings(y.first_key, x.first_key);
        try t.expectEqualStrings(y.last_key, x.last_key);
        try t.expectEqual(y.kind, x.kind);
        try t.expectEqual(y.level, x.level);
        try t.expectEqual(y.size, x.size);
    }
    try t.expectEqual(@as(usize, 2), got.schema.len);
    try t.expectEqual(@as(?u32, 3), mf.schemaVersion(&got, "deps"));
    try t.expectEqual(@as(?u32, 1), mf.schemaVersion(&got, "files"));
    // Unknown tables and bad names are refused by name.
    try t.expectError(error.UnknownTable, m.pushLayer(st, "nosuch", a.sha256, 0, .delta));
    try t.expectError(error.BadKey, m.setTable("a b", 1));
    try t.expectError(error.BadKey, wr.ManifestBuilder.first(t.allocator, ".x", 1));
}
