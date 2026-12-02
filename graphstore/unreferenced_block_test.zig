//! reader_ignores_unreferenced_block: `tbl_newer.tbl` is `tbl_1.tbl` with one more block between its data block and its index block, a block no
//! handle points at (standing for a block kind a later writer may add). It reads to the same entries as `tbl_1.tbl`, by scan and by `get`.
//! Proves additive compatibility (docs/table-format.md, "What a reader ignores"): the reader goes only where the footer and the index point,
//! and does not assume the data blocks end where the index block begins.
const std = @import("std");
const T = @import("table.zig");
const K = @import("testkit.zig");
const t = std.testing;

const tbl_1 = @embedFile("testdata/tbl_1.tbl");
const tbl_newer = @embedFile("testdata/tbl_newer.tbl");

test "reader_ignores_unreferenced_block: tbl_newer.tbl reads to tbl_1.tbl's entries" {
    try t.expect(tbl_newer.len > tbl_1.len);
    try K.expectTable(tbl_newer, 1);
    const src = T.MemorySource{ .bytes = tbl_newer };
    var tbl = try T.Table.open(t.allocator, src.reader());
    defer tbl.deinit();
    try t.expectEqualSlices(u8, "\x00v00000", (try tbl.get("key00000")).?);
    try t.expectEqual(@as(?[]const u8, null), try tbl.get("meta"));
}

test "reader_ignores_unreferenced_block: tbl_newer.tbl is tbl_1.tbl with one block inserted before the index block" {
    // tbl_1: data block at 0 (26 + 5 bytes), index block at 31 (21 + 5 bytes), footer. tbl_newer: the same data block, the extra block, the
    // same index block (its handle to the data block is unchanged), and a footer pointing at the index block's new place.
    const extra_len = tbl_newer.len - tbl_1.len;
    try t.expectEqualSlices(u8, tbl_1[0..31], tbl_newer[0..31]);
    try t.expectEqualSlices(u8, tbl_1[31 .. 31 + 26], tbl_newer[31 + extra_len ..][0..26]);
    var p: usize = 0;
    const h = T.decodeHandle(tbl_newer[tbl_newer.len - T.footer_len ..], &p).?;
    try t.expectEqual(T.Handle{ .offset = 31 + extra_len, .size = 21 }, h);
    // The extra block is a well-formed block of its own: one entry, "meta" -> "x", with its CRC.
    var r = K.Raw{};
    defer r.deinit();
    var cb: std.ArrayList(u8) = .empty;
    defer cb.deinit(t.allocator);
    var eb: std.ArrayList(u8) = .empty;
    defer eb.deinit(t.allocator);
    try K.entry(&eb, 0, "meta", "x");
    _ = try r.block(try K.contents(&cb, eb.items, &.{0}), 0);
    try t.expectEqualSlices(u8, r.bytes.items, tbl_newer[31..][0..extra_len]);
}
