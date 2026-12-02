//! reader_makes_no_other_calls: the reader reaches the store only, and only as docs/manifest-and-head.md ("Reading") says. A store that counts
//! its calls, logs each key and panics on any write: opening at the head costs one `get` of the head and one of the manifest; at a digest, the
//! manifest's `get` alone. A point read costs, for each table of the name whose key range holds the key (newest first, until one has it), its
//! footer and index once (two `get_range`s, the first time the table is used) and one data block; tables whose range misses the key, and
//! tables of other names, cost nothing. A scan costs one data block per table whose range meets it. Red if open reads every table, if a read
//! looks in tables whose range misses the key, or if anything but the four store operations is reached.
const std = @import("std");
const T = @import("table.zig");
const mf = @import("manifest.zig");
const hd = @import("head.zig");
const R = @import("reader.zig");
const G = @import("graph_testkit.zig");
const t = std.testing;

const schema = [_]mf.SchemaEntry{ .{ .table = "deps", .version = 1 }, .{ .table = "targets", .version = 1 } };

test "reader_makes_no_other_calls: the store calls of open, get and scan, counted" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var ms: G.MemStore = .{};
    defer ms.deinit();
    const st = ms.store();
    const base = try G.putTable(a, st, "deps", .base, 1, &.{
        .{ .key = "k1", .value = "\x00A1" },
        .{ .key = "k4", .value = "\x00A4" },
        .{ .key = "k9", .value = "\x00A9" },
    });
    // B holds k3 and k6 but not k4, which is inside its range.
    const b = try G.putTable(a, st, "deps", .delta, 0, &.{
        .{ .key = "k3", .value = "\x00B3" },
        .{ .key = "k6", .value = "\x00B6" },
    });
    // C's range, [k5, k6], misses k4.
    const c = try G.putTable(a, st, "deps", .delta, 0, &.{
        .{ .key = "k5", .value = "\x00C5" },
        .{ .key = "k6", .value = "\x00C6" },
    });
    const targets = try G.putTable(a, st, "targets", .base, 1, &.{.{ .key = "k4", .value = "\x00T4" }});
    const d = try mf.put(t.allocator, st, "main", &.{ .trunk = 3, .tables = &.{ c, b, targets, base }, .schema = &schema });
    _ = try hd.advance(t.allocator, st, "main", .{ .trunk = 3, .manifest = d });

    ms.read_only = true;
    ms.calls = 0;
    ms.gets = 0;
    ms.ranges = 0;
    ms.clearLog();

    // Open at the head: the head and the manifest, and no table.
    var r = try R.GraphReader.open(t.allocator, st, "main", .head);
    defer r.deinit();
    try t.expectEqual(@as(usize, 2), ms.gets);
    try t.expectEqual(@as(usize, 0), ms.ranges);
    try t.expectEqual(@as(usize, 1), ms.readsOf("graph/main/head"));

    // k4: C is skipped by its range; B is opened (footer, index) and its block read, and has no k4; the base is opened and its block holds k4.
    try t.expectEqualSlices(u8, "\x00A4", (try r.get("deps", "k4")).?);
    try t.expectEqual(@as(usize, 6), ms.ranges);
    try t.expectEqual(@as(usize, 0), ms.readsOf(c.key));
    try t.expectEqual(@as(usize, 3), ms.readsOf(b.key));
    try t.expectEqual(@as(usize, 3), ms.readsOf(base.key));
    try t.expectEqual(@as(usize, 0), ms.readsOf(targets.key));

    // Again: the tables are open and each keeps the block it read last, so nothing is read.
    try t.expectEqualSlices(u8, "\x00A4", (try r.get("deps", "k4")).?);
    try t.expectEqual(@as(usize, 6), ms.ranges);

    // A key below every range reads nothing; one in B's range is found in B after one block read (B's block is the one already held).
    try t.expectEqual(@as(?[]const u8, null), try r.get("deps", "k0"));
    try t.expectEqualSlices(u8, "\x00B3", (try r.get("deps", "k3")).?);
    try t.expectEqual(@as(usize, 6), ms.ranges);

    // The other name's table, once: footer, index, block.
    try t.expectEqualSlices(u8, "\x00T4", (try r.get("targets", "k4")).?);
    try t.expectEqual(@as(usize, 9), ms.ranges);
    try t.expectEqual(@as(usize, 3), ms.readsOf(targets.key));

    // A scan of [k5, k7): C is opened (two reads) and each of C, B and the base starts with one block read.
    {
        var s = try r.scan("deps", "k5", "k7");
        defer s.deinit();
        try t.expectEqualSlices(u8, "\x00C5", (try s.next()).?.value);
        try t.expectEqualSlices(u8, "\x00C6", (try s.next()).?.value);
        try t.expectEqual(@as(?T.Entry, null), try s.next());
    }
    try t.expectEqual(@as(usize, 9 + 2 + 3), ms.ranges);
    try t.expectEqual(@as(usize, 3), ms.readsOf(c.key));

    // Nothing but gets and ranges, and only of the head, the manifest and the tables.
    try t.expectEqual(ms.gets + ms.ranges, ms.calls);
    for (ms.log.items) |k| {
        const known = std.mem.eql(u8, k, "graph/main/head") or std.mem.startsWith(u8, k, "graph/main/m/") or std.mem.startsWith(u8, k, "cas/l/");
        try t.expect(known);
    }
}

test "reader_makes_no_other_calls: opened at a digest, the head is not read" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var ms: G.MemStore = .{};
    defer ms.deinit();
    const st = ms.store();
    const base = try G.putTable(arena.allocator(), st, "deps", .base, 1, &.{.{ .key = "k1", .value = "\x00A1" }});
    const d = try mf.put(t.allocator, st, "main", &.{ .trunk = 1, .tables = &.{base}, .schema = schema[0..1] });
    ms.read_only = true;
    ms.calls = 0;
    ms.clearLog();
    var r = try R.GraphReader.open(t.allocator, st, "main", .{ .manifest = d });
    defer r.deinit();
    try t.expectEqual(@as(usize, 1), ms.calls);
    try t.expectEqual(@as(usize, 0), ms.readsOf("graph/main/head"));
    try t.expectEqualSlices(u8, "\x00A1", (try r.get("deps", "k1")).?);
    try t.expectEqual(@as(usize, 4), ms.calls);
}
