//! removed_target_has_tombstone_and_reads_missing: a target gone at trunk 2 has a tombstone (the value 0xFF) under its key in the delta's
//! `targets` table, and so do its edges in `edges` and `edges_rev` and its node row in `attrs`; a reader at trunk 2 finds no row for it and no edge to it, while a reader
//! at trunk 1 still does. Red if a removed row is left out of the delta (the base's row would show through) or written as a live row.
const std = @import("std");
const T = @import("table.zig");
const keys = @import("keys.zig");
const mf = @import("manifest.zig");
const R = @import("reader.zig");
const gt = @import("graph_tables.zig");
const at = @import("attrs_table.zig");
const fb = @import("from_buck2.zig");
const G = @import("graph_testkit.zig");
const B = @import("buck2_testkit.zig");
const t = std.testing;

const gone = "buildrules//cli:main.zig";
const site = "buildrules//site:test";

/// The value of `key` in the delta table `name` of the manifest `d`, read from the table's bytes.
fn inDelta(ms: *G.MemStore, d: mf.Digest, name: []const u8, key: []const u8) !?[]const u8 {
    var m = try mf.read(t.allocator, ms.store(), B.space, d);
    defer m.deinit();
    for (m.manifest.tables) |tr| {
        if (tr.kind != .delta or !std.mem.eql(u8, tr.name, name)) continue;
        const src = T.MemorySource{ .bytes = ms.objects.get(tr.key).? };
        var tb = try T.Table.open(t.allocator, src.reader());
        defer tb.deinit();
        const v = (try tb.get(key)) orelse return null;
        return try t.allocator.dupe(u8, v);
    }
    return error.NoDelta;
}

fn expectTombstone(ms: *G.MemStore, d: mf.Digest, name: []const u8, key: []const u8) !void {
    const v = (try inDelta(ms, d, name, key)).?;
    defer t.allocator.free(v);
    try t.expectEqualSlices(u8, &T.tombstone, v);
}

/// The other ends of the edges of `label` in table `name`.
fn edgesOf(r: *R.GraphReader, name: []const u8, label: []const u8) !usize {
    const p = gt.edgePrefix(gt.edge_dep, keys.h64(label));
    var buf: [gt.edge_prefix_len]u8 = undefined;
    var s = try r.scan(name, &p, gt.prefixEnd(&buf, &p));
    defer s.deinit();
    var n: usize = 0;
    while (try s.next()) |_| n += 1;
    return n;
}

test "removed_target_has_tombstone_and_reads_missing" {
    var x = try B.Tmp.init(1);
    defer x.deinit();
    var ms: G.MemStore = .{};
    defer ms.deinit();
    var g1 = try B.build(t.allocator, B.subset, x.repo);
    defer g1.deinit();
    const base = try fb.writeBase(t.allocator, ms.store(), B.space, 1, &g1);
    try x.at(2);
    var g2 = try B.build(t.allocator, B.next, x.repo);
    defer g2.deinit();
    const delta = try fb.writeDelta(t.allocator, ms.store(), B.space, 2, &g2, base.digest);

    try expectTombstone(&ms, delta.digest, "targets", &keys.h64(gone));
    try expectTombstone(&ms, delta.digest, "edges", &gt.edgeKey(gt.edge_dep, keys.h64(site), keys.h64(gone)));
    try expectTombstone(&ms, delta.digest, "edges_rev", &gt.edgeKey(gt.edge_dep, keys.h64(gone), keys.h64(site)));
    try expectTombstone(&ms, delta.digest, "attrs", &at.key(at.node_row, keys.h64(gone)));
    try expectTombstone(&ms, delta.digest, "files", &keys.h64("graphstore/gone.zig"));
    // An unchanged row is not in the delta.
    try t.expectEqual(@as(?[]const u8, null), try inDelta(&ms, delta.digest, "targets", &keys.h64("buildrules//:VERSION")));

    var r2 = try R.GraphReader.open(t.allocator, ms.store(), B.space, .{ .manifest = delta.digest });
    defer r2.deinit();
    try t.expectEqual(@as(?[]const u8, null), try r2.get("targets", &keys.h64(gone)));
    try t.expectEqual(@as(usize, 0), try edgesOf(&r2, "edges_rev", gone));
    try t.expectEqual(@as(usize, 1), try edgesOf(&r2, "edges", site));
    const main_row = (try r2.get("files", &keys.h64("cli/src/main.zig"))).?;
    const f = try gt.decodeFile(t.allocator, main_row);
    defer t.allocator.free(f.owners);
    try t.expectEqual(@as(usize, 1), f.owners.len);
    try t.expectEqualStrings("buildrules//cli:buildrules", f.owners[0]);

    var r1 = try R.GraphReader.open(t.allocator, ms.store(), B.space, .{ .manifest = base.digest });
    defer r1.deinit();
    const row = (try r1.get("targets", &keys.h64(gone))).?;
    const tg = try gt.decodeTarget(t.allocator, row);
    defer gt.freeTarget(t.allocator, tg);
    try t.expectEqualStrings(gone, tg.label);
    try t.expectEqualStrings("export_file", tg.kind);
    try t.expectEqual(@as(usize, 1), try edgesOf(&r1, "edges_rev", gone));
    try t.expectEqual(@as(usize, 2), try edgesOf(&r1, "edges", site));
}
