//! T22_sizes_and_seeks: tables of 1, 16, 17 and 10,000 entries (the last also in 1 KiB blocks, so seeks cross many blocks and restarts). For each:
//! a full scan; a seek to every key (every restart key among them: entries 0, 16, 32, ...), between every two keys, before the first key and after
//! the last; `get` of every key and of keys that are missing between, before and after; and ranges `[start, end)`. Proves no off-by-one at a restart
//! point or a block boundary: the binary search over restarts and over the index lands on the right entry on both sides of every boundary.
const std = @import("std");
const T = @import("table.zig");
const K = @import("testkit.zig");
const t = std.testing;

fn checkTable(n: usize, opts: T.Options) !void {
    const bytes = try K.build(n, opts);
    defer t.allocator.free(bytes);
    const src = T.MemorySource{ .bytes = bytes };
    var tbl = try T.Table.open(t.allocator, src.reader());
    defer tbl.deinit();
    var it = tbl.iterator();
    defer it.deinit();

    // The whole table, in order.
    try K.expectRun(&it, 0, n);

    // Before the first key.
    try it.seek("");
    try K.expectRun(&it, 0, n);
    try it.seek("a");
    try K.expectRun(&it, 0, n);
    try t.expectEqual(@as(?[]const u8, null), try tbl.get(""));
    try t.expectEqual(@as(?[]const u8, null), try tbl.get("key"));

    var i: usize = 0;
    while (i < n) : (i += 1) {
        var kb: [8]u8 = undefined;
        var vb: [7]u8 = undefined;
        const k = K.key(&kb, i);
        // Exactly on the key (a restart key when i is a multiple of 16); then on to the next two.
        try it.seek(k);
        try K.expectEntries(&it, i, @min(i + 3, n));
        // Between this key and the next: the next is first.
        var between: [9]u8 = undefined;
        @memcpy(between[0..8], k);
        between[8] = 0;
        try it.seek(&between);
        try K.expectEntries(&it, i + 1, @min(i + 2, n));
        try t.expectEqualSlices(u8, K.value(&vb, i), (try tbl.get(k)).?);
        try t.expectEqual(@as(?[]const u8, null), try tbl.get(&between));
    }

    // After the last key.
    try it.seek("z");
    try t.expectEqual(@as(?T.Entry, null), try it.next());
    try t.expectEqual(@as(?[]const u8, null), try tbl.get("z"));
}

fn expectRange(tbl: *const T.Table, start: usize, end: usize, n: usize) !void {
    var it = tbl.iterator();
    defer it.deinit();
    var sb: [8]u8 = undefined;
    var eb: [8]u8 = undefined;
    try it.range(K.key(&sb, start), K.key(&eb, end));
    try K.expectRun(&it, @min(start, n), @max(@min(end, n), @min(start, n)));
}

test "T22_sizes_and_seeks: 1 entry" {
    try checkTable(1, .{});
}

test "T22_sizes_and_seeks: 16 entries (one full restart run)" {
    try checkTable(16, .{});
}

test "T22_sizes_and_seeks: 17 entries (the 17th is the second restart)" {
    try checkTable(17, .{});
}

test "T22_sizes_and_seeks: 10,000 entries in 64 KiB blocks" {
    try checkTable(10_000, .{});
}

test "T22_sizes_and_seeks: 10,000 entries in 1 KiB blocks" {
    try checkTable(10_000, .{ .block_size = 1024 });
}

test "T22_sizes_and_seeks: a range [start, end) stops before end, across restarts and blocks" {
    const n = 10_000;
    const bytes = try K.build(n, .{ .block_size = 1024 });
    defer t.allocator.free(bytes);
    const src = T.MemorySource{ .bytes = bytes };
    var tbl = try T.Table.open(t.allocator, src.reader());
    defer tbl.deinit();
    try expectRange(&tbl, 15, 17, n); // across the first restart point
    try expectRange(&tbl, 0, 1, n);
    try expectRange(&tbl, 100, 2000, n); // across many blocks
    try expectRange(&tbl, 9990, 20000, n); // an end past the last key
    try expectRange(&tbl, 50, 50, n); // empty: end == start
    try expectRange(&tbl, 60, 40, n); // empty: end below start
    // A range whose start is past the last key is empty; then a seek clears the end bound.
    var it = tbl.iterator();
    defer it.deinit();
    try it.range("z", "zz");
    try t.expectEqual(@as(?T.Entry, null), try it.next());
    try it.range("key00010", "key00011");
    try K.expectRun(&it, 10, 11);
    try t.expectEqual(@as(?T.Entry, null), try it.next());
    try it.seek("key09998");
    try K.expectRun(&it, 9998, n);
}
