//! manifest_digest_is_content: a manifest's key is the SHA-256 of its canonical bytes. Changing one field of one table entry changes the bytes
//! and so the key; encoding is deterministic and a second put of the same manifest is the same object. A reader refuses bytes that do not hash
//! to the key they were read under (`error.ManifestDigest`), whether it opens by digest or through the head. Red if the key is not the hash of
//! the bytes or the reader does not check it.
const std = @import("std");
const mf = @import("manifest.zig");
const hd = @import("head.zig");
const R = @import("reader.zig");
const os = @import("object_store.zig");
const G = @import("graph_testkit.zig");
const t = std.testing;

const schema = [_]mf.SchemaEntry{.{ .table = "deps", .version = 1 }};

fn ref(size: u64) mf.TableRef {
    return .{ .name = "deps", .level = 0, .key = "cas/l/t1", .sha256 = @splat(0x11), .size = size, .first_key = "a", .last_key = "z", .kind = .base };
}

test "manifest_digest_is_content: one changed table entry is another object; the same manifest is the same object" {
    var ms: G.MemStore = .{};
    defer ms.deinit();
    const st = ms.store();
    const one = mf.Manifest{ .trunk = 3, .tables = &.{ref(100)}, .schema = &schema };
    const other = mf.Manifest{ .trunk = 3, .tables = &.{ref(101)}, .schema = &schema };
    const d1 = try mf.put(t.allocator, st, "main", &one);
    const d2 = try mf.put(t.allocator, st, "main", &other);
    try t.expect(!std.mem.eql(u8, &d1, &d2));
    // Deterministic: the bytes, their hash, and a second put of the same manifest (Exists is success).
    const b1 = try mf.encode(t.allocator, &one);
    defer t.allocator.free(b1);
    const b1_again = try mf.encode(t.allocator, &one);
    defer t.allocator.free(b1_again);
    try t.expectEqualSlices(u8, b1, b1_again);
    try t.expectEqualSlices(u8, &d1, &os.tagOf(b1));
    try t.expectEqualSlices(u8, &d1, &try mf.put(t.allocator, st, "main", &one));
    try t.expectEqual(@as(usize, 2), ms.objects.count());
    var kb: [mf.max_name_len + 80]u8 = undefined;
    const key = try mf.manifestKey(&kb, "main", d1);
    try t.expectEqualStrings("graph/main/m/", key[0..13]);
    try t.expectEqual(@as(usize, 13 + 64), key.len);
    try t.expectEqualSlices(u8, b1, ms.objects.get(key).?);
    // The same manifest in another space is another key with the same digest.
    try t.expectEqualSlices(u8, &d1, &try mf.put(t.allocator, st, "other", &one));
    try t.expectEqual(@as(usize, 3), ms.objects.count());
}

test "manifest_digest_is_content: bytes that do not hash to their key are refused" {
    var ms: G.MemStore = .{};
    defer ms.deinit();
    const st = ms.store();
    const d1 = try mf.put(t.allocator, st, "main", &.{ .trunk = 3, .tables = &.{ref(100)}, .schema = &schema });
    // The object under d1's key replaced by another valid manifest's bytes.
    const forged = try mf.encode(t.allocator, &.{ .trunk = 3, .tables = &.{ref(999)}, .schema = &schema });
    defer t.allocator.free(forged);
    var kb: [mf.max_name_len + 80]u8 = undefined;
    try ms.set(try mf.manifestKey(&kb, "main", d1), forged);
    try t.expectError(error.ManifestDigest, mf.read(t.allocator, st, "main", d1));
    try t.expectError(error.ManifestDigest, R.GraphReader.open(t.allocator, st, "main", .{ .manifest = d1 }));
    // Through the head too.
    try t.expectEqual(hd.Advanced.advanced, try hd.advance(t.allocator, st, "main", .{ .trunk = 3, .manifest = d1 }));
    try t.expectError(error.ManifestDigest, R.GraphReader.open(t.allocator, st, "main", .head));
}

test "manifest_digest_is_content: a digest with no object is NotFound; a space that is not a name is BadKey" {
    var ms: G.MemStore = .{};
    defer ms.deinit();
    const st = ms.store();
    try t.expectError(error.NotFound, mf.read(t.allocator, st, "main", @splat(0)));
    try t.expectError(error.NotFound, R.GraphReader.open(t.allocator, st, "main", .{ .manifest = @splat(0) }));
    try t.expectError(error.NotFound, R.GraphReader.open(t.allocator, st, "main", .head));
    var kb: [mf.max_name_len + 80]u8 = undefined;
    for ([_][]const u8{ "", ".main", "a/b", "a b", "x" ** (mf.max_name_len + 1) }) |space| {
        try t.expectError(error.BadKey, mf.manifestKey(&kb, space, @splat(0)));
        try t.expectError(error.BadKey, mf.put(t.allocator, st, space, &.{ .trunk = 3, .tables = &.{}, .schema = &.{} }));
        try t.expectError(error.BadKey, mf.read(t.allocator, st, space, @splat(0)));
    }
    try t.expect(mf.validName("x" ** mf.max_name_len));
    try t.expectEqual(@as(usize, 0), ms.objects.count());
}
