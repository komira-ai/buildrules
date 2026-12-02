//! manifest_doc_example: the example manifest of docs/manifest-and-head.md (its first ```json block) decodes to the fields the document
//! describes and encodes back to the same bytes, and its digest is the one the document gives; the example head (the second block) names that
//! digest. Red if the document and the code disagree about the layout.
const std = @import("std");
const mf = @import("manifest.zig");
const hd = @import("head.zig");
const os = @import("object_store.zig");
const t = std.testing;

const doc = @embedFile("docs/manifest-and-head.md");

/// The text of the `n`-th (0-based) ```json block of `text`, without its last newline.
fn jsonBlock(text: []const u8, n: usize) ![]const u8 {
    const open = "```json\n";
    var from: usize = 0;
    var i: usize = 0;
    while (true) : (i += 1) {
        const start = (std.mem.indexOfPos(u8, text, from, open) orelse return error.NoJsonBlock) + open.len;
        const len = std.mem.indexOf(u8, text[start..], "\n```") orelse return error.NoJsonBlock;
        if (i == n) return text[start..][0..len];
        from = start + len;
    }
}

test "manifest_doc_example: the document's manifest decodes, re-encodes to its bytes, and has the digest the document gives" {
    const bytes = try jsonBlock(doc, 0);
    var d = try mf.decode(t.allocator, bytes);
    defer d.deinit();
    const m = &d.manifest;
    try t.expectEqual(@as(u64, 42), m.trunk);
    try t.expectEqual(@as(?u64, 41), m.parent_trunk);
    try t.expectEqual(@as(usize, 3), m.tables.len);
    try t.expectEqualStrings("deps", m.tables[0].name);
    try t.expectEqual(mf.TableKind.delta, m.tables[0].kind);
    try t.expectEqual(mf.TableKind.base, m.tables[1].kind);
    try t.expectEqualStrings("targets", m.tables[2].name);
    try t.expectEqual(@as(u64, 1048977), m.tables[1].size);
    try t.expectEqualSlices(u8, &.{ 0, 0, 0, 0, 0, 0, 0x03, 0xe8 }, m.tables[0].last_key);
    try t.expectEqual(@as(?u32, 2), mf.schemaVersion(m, "targets"));
    const again = try mf.encode(t.allocator, m);
    defer t.allocator.free(again);
    try t.expectEqualStrings(bytes, again);

    const digest = os.tagOf(bytes);
    var kb: [mf.max_name_len + 80]u8 = undefined;
    const key = try mf.manifestKey(&kb, "main", digest);
    try t.expect(std.mem.indexOf(u8, doc, key) != null);

    const h = try hd.decode(t.allocator, try jsonBlock(doc, 1));
    try t.expectEqual(@as(u64, 42), h.trunk);
    try t.expectEqualSlices(u8, &digest, &h.manifest);
    var hb: [hd.max_head_len]u8 = undefined;
    try t.expectEqualStrings(try jsonBlock(doc, 1), hd.encode(&hb, h));
}

test "manifest_doc_example: the block reader finds the n-th block and says when there is none" {
    try t.expectEqualStrings("b", try jsonBlock("```json\na\n```\n```json\nb\n```", 1));
    try t.expectError(error.NoJsonBlock, jsonBlock("```json\na\n```", 1));
    try t.expectError(error.NoJsonBlock, jsonBlock("```json\na", 0));
}
