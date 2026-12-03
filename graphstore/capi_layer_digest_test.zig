//! layer_digest_equals_zig_writer_on_fixture: the rows of the golden fixtures written with the format's default options (tbl_1, tbl_16 and
//! tbl_17: entries 0..n-1 of testkit.zig's list), put through the C ABI's table builder into an empty directory store, become a layer whose
//! digest is the SHA-256 of the fixture file and whose object, `cas/l/<digest>`, holds exactly the fixture's bytes; the rows of the trunk 2
//! delta of capi_testkit.zig (a tombstone among them) give the digest and the bytes `table.TableWriter` gives them; and the same rows
//! written twice give the one object. Red if the C ABI writes a table any other way than the package's one table writer (a second
//! encoding), or names its object other than by the hash of its bytes.
const std = @import("std");
const T = @import("table.zig");
const K = @import("testkit.zig");
const os = @import("object_store.zig");
const wr = @import("writer.zig");
const capi = @import("capi.zig");
const C = @import("capi_testkit.zig");
const t = std.testing;

/// The bytes of the layer object `d` in the store at `dir`.
fn layerBytes(dir: std.fs.Dir, d: [32]u8) ![]u8 {
    var kb: [wr.layer_key_len]u8 = undefined;
    return dir.readFileAlloc(t.allocator, wr.layerKey(&kb, d), std.math.maxInt(usize));
}

test "layer_digest_equals_zig_writer_on_fixture: the fixtures' rows give the fixtures' bytes and digests" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const path = try tmp.dir.realpathAlloc(t.allocator, ".");
    defer t.allocator.free(path);
    var api = capi.Api{ .gpa = t.allocator };
    defer api.deinit();
    const store = try C.openDir(&api, path);
    defer C.close(&api, store) catch unreachable;

    // tbl_multi_block.tbl (fixtures[0]) is written with 1 KiB blocks; the C ABI writes the format's default 64 KiB ones, as the others are.
    for (C.fixtures[1..]) |f| {
        const b = try C.tableBegin(&api, store);
        for (0..f.n) |i| {
            var kb: [8]u8 = undefined;
            var vb: [7]u8 = undefined;
            try C.expectCode(.ok, C.put(&api, b, K.key(&kb, i), K.value(&vb, i)));
        }
        const d = try C.finish(&api, b);
        try t.expectEqualSlices(u8, &os.tagOf(f.bytes), &d);
        const got = try layerBytes(tmp.dir, d);
        defer t.allocator.free(got);
        try t.expectEqualSlices(u8, f.bytes, got);
    }
    try t.expectEqual(@as(usize, 1), api.handles.live);
}

test "layer_digest_equals_zig_writer_on_fixture: a delta with a tombstone gives the Zig writer's bytes, and the same rows one object" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const path = try tmp.dir.realpathAlloc(t.allocator, ".");
    defer t.allocator.free(path);
    var api = capi.Api{ .gpa = t.allocator };
    defer api.deinit();
    const store = try C.openDir(&api, path);
    defer C.close(&api, store) catch unreachable;

    const want = try K.buildFrom(&C.delta_rows, .{});
    defer t.allocator.free(want);
    const d = try C.writeLayer(&api, store, &C.delta_rows);
    try t.expectEqualSlices(u8, &os.tagOf(want), &d);
    const got = try layerBytes(tmp.dir, d);
    defer t.allocator.free(got);
    try t.expectEqualSlices(u8, want, got);
    try t.expectEqualSlices(u8, &T.tombstone, C.delta_rows[0].value);

    // Written again: the same digest, the object already there (create-only, whose Exists is the same bytes), nothing else in the store.
    try t.expectEqualSlices(u8, &d, &try C.writeLayer(&api, store, &C.delta_rows));
    var snap = try C.Snapshot.take(tmp.dir);
    defer snap.deinit();
    try t.expectEqual(@as(usize, 1), snap.files.items.len);
}
