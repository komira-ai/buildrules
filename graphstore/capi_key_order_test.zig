//! out_of_order_put_refused: a `gs_table_put` whose key is below the key put before it, in bytewise order, is `GS_E_KEY_ORDER`
//! (`gs_last_error` "KeyOrder"): a key that sorts before it, a proper prefix of it and the empty key. The refusal leaves the builder as it
//! was (the next key above the last is taken, and the table finished holds exactly the rows taken) and the store unchanged (no object until
//! the finish). A key that extends the last one is above it and taken. Red if a put out of order is taken, written, or breaks the builder.
const std = @import("std");
const T = @import("table.zig");
const K = @import("testkit.zig");
const os = @import("object_store.zig");
const capi = @import("capi.zig");
const C = @import("capi_testkit.zig");
const t = std.testing;

test "out_of_order_put_refused: keys below the last are refused, the builder and the store stay as they were" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const path = try tmp.dir.realpathAlloc(t.allocator, ".");
    defer t.allocator.free(path);
    var api = capi.Api{ .gpa = t.allocator };
    defer api.deinit();
    const store = try C.openDir(&api, path);
    defer C.close(&api, store) catch unreachable;
    var before = try C.Snapshot.take(tmp.dir);
    defer before.deinit();

    const b = try C.tableBegin(&api, store);
    try C.expectCode(.ok, C.put(&api, b, "key00002", "\x00two"));
    try C.expectCode(.ok, C.put(&api, b, "key00005", "\x00five"));
    for ([_][]const u8{ "key00003", "key00001", "key0000", "k", "", "KEY00009" }) |k| {
        try C.expectCode(.key_order, C.put(&api, b, k, "\x00late"));
        try t.expectEqualStrings("KeyOrder", std.mem.span(capi.lastError()));
    }
    var after = try C.Snapshot.take(tmp.dir);
    defer after.deinit();
    try before.expectSame(&after);

    // The last key with one more byte is above it.
    try C.expectCode(.ok, C.put(&api, b, "key00005\x00", "\x00six"));
    try C.expectCode(.key_order, C.put(&api, b, "key00005", "\x00again"));
    const d = try C.finish(&api, b);
    const want = try K.buildFrom(&.{
        .{ .key = "key00002", .value = "\x00two" },
        .{ .key = "key00005", .value = "\x00five" },
        .{ .key = "key00005\x00", .value = "\x00six" },
    }, .{});
    defer t.allocator.free(want);
    try t.expectEqualSlices(u8, &os.tagOf(want), &d);
    // The finish closed the builder: the store's only child is gone.
    try t.expectEqual(@as(usize, 1), api.handles.live);
}
