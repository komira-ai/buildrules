//! abandoned_builder_leaves_no_head_change: a builder closed before its last step writes nothing. A table builder given rows and closed
//! without `gs_table_finish`, and a manifest builder from the head given a table and a layer and closed without `gs_manifest_commit`, leave
//! the store holding the same files with the same bytes, and the head where it was; a reader opened afterwards reads what it read before.
//! While a builder is open its store is not closed (`GS_E_IN_USE`), as with a reader. Red if a builder writes before its last step, or a
//! store is freed under an open builder.
const std = @import("std");
const os = @import("object_store.zig");
const mf = @import("manifest.zig");
const hd = @import("head.zig");
const capi = @import("capi.zig");
const C = @import("capi_testkit.zig");
const t = std.testing;

test "abandoned_builder_leaves_no_head_change: builders closed before their last step write nothing" {
    var s = try C.Scratch.init();
    defer s.deinit();
    var api = capi.Api{ .gpa = t.allocator };
    defer api.deinit();
    const store = try C.openDir(&api, s.path);
    var before = try C.Snapshot.take(s.tmp.dir);
    defer before.deinit();

    const rows = try C.tableBegin(&api, store);
    try C.putAll(&api, rows, &C.delta_rows);
    const m = try C.manifestFrom(&api, store, C.space, s.graph.trunk2);
    try C.setTable(&api, m, "t1", 2);
    try C.setTable(&api, m, "added", 1);
    // A layer already in the store (the delta of trunk 2), put on top of `added`: read, not written.
    var ds = os.DirStore.init(t.allocator, s.tmp.dir);
    var decoded = try mf.read(t.allocator, ds.store(), C.space, s.graph.trunk2);
    defer decoded.deinit();
    try C.expectCode(.ok, C.push(&api, m, "added", decoded.manifest.tables[0].sha256, 0, capi.layer_delta));

    // The store is the parent of both builders.
    try C.expectCode(.in_use, api.close(store));
    try C.close(&api, rows);
    try C.expectCode(.in_use, api.close(store));
    try C.close(&api, m);

    var after = try C.Snapshot.take(s.tmp.dir);
    defer after.deinit();
    try before.expectSame(&after);
    try t.expectEqual(hd.Head{ .trunk = 2, .manifest = s.graph.trunk2 }, try C.headOf(s.tmp.dir, C.space));
    const reader = try C.openHead(&api, store);
    try t.expectEqualSlices(u8, "\x00w00020", C.get(&api, reader, "multi", "key00020").value);
    try C.expectCode(.unknown_table, C.get(&api, reader, "added", "key00010").code);
    try C.close(&api, reader);
    try C.close(&api, store);
    try t.expectEqual(@as(usize, 0), api.handles.live);
}

test "abandoned_builder_leaves_no_head_change: a finished layer with an abandoned manifest leaves the head where it was" {
    var s = try C.Scratch.init();
    defer s.deinit();
    var api = capi.Api{ .gpa = t.allocator };
    defer api.deinit();
    const store = try C.openDir(&api, s.path);
    defer C.close(&api, store) catch unreachable;

    // The layer is written (an object no manifest names, as a compaction's unused output); the manifest that lists it is never committed.
    const d = try C.writeLayer(&api, store, &.{.{ .key = "key00001", .value = "\x00x" }});
    const m = try C.manifestFrom(&api, store, C.space, s.graph.trunk2);
    try C.expectCode(.ok, C.push(&api, m, "multi", d, 0, capi.layer_delta));
    try C.close(&api, m);
    try t.expectEqual(hd.Head{ .trunk = 2, .manifest = s.graph.trunk2 }, try C.headOf(s.tmp.dir, C.space));
    const reader = try C.openHead(&api, store);
    defer C.close(&api, reader) catch unreachable;
    try t.expectEqualSlices(u8, "\x00v00001", C.get(&api, reader, "multi", "key00001").value);
}
