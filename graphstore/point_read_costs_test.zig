//! point_read_costs_two_reads: the read count of a point lookup, counted by a source that counts its range reads (not timed). On a 10,000-entry
//! table, `open` reads twice (the footer, the index block) and a `get` once more (its data block): 3 in all. A second `get` in the same block
//! reads at most once more (this reader keeps the block, so it reads none); a `get` in another block reads once; a `get` above every key reads
//! nothing. Red if open scans the table or a get reads more than its block.
const std = @import("std");
const T = @import("table.zig");
const K = @import("testkit.zig");
const t = std.testing;

test "point_read_costs_two_reads: open + get reads at most 3 ranges; another get in the same block at most 1" {
    const bytes = try K.build(10_000, .{});
    defer t.allocator.free(bytes);
    var src = K.Counting{ .mem = .{ .bytes = bytes } };
    var tbl = try T.Table.open(t.allocator, src.reader());
    defer tbl.deinit();
    try t.expectEqual(@as(usize, 2), src.reads);
    try t.expectEqual(@as(usize, 2), tbl.index_count);

    try t.expectEqualSlices(u8, "\x00v00100", (try tbl.get("key00100")).?);
    try t.expectEqual(@as(usize, 3), src.reads);

    try t.expectEqualSlices(u8, "\x00v00101", (try tbl.get("key00101")).?);
    try t.expect(src.reads <= 4);
    try t.expectEqual(@as(usize, 3), src.reads);

    // A key of the other block.
    try t.expectEqualSlices(u8, "\x00v09999", (try tbl.get("key09999")).?);
    try t.expectEqual(@as(usize, 4), src.reads);

    // Missing in a block: still one block at most.
    try t.expectEqual(@as(?[]const u8, null), try tbl.get("key00100x"));
    try t.expectEqual(@as(usize, 5), src.reads);

    // Above every key: the index alone answers.
    try t.expectEqual(@as(?[]const u8, null), try tbl.get("z"));
    try t.expectEqual(@as(usize, 5), src.reads);
}
