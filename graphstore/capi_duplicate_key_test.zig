//! duplicate_key_refused: a `gs_table_put` of the key put just before it is `GS_E_DUPLICATE_KEY` (`gs_last_error` "DuplicateKey"), with the
//! same value or another, and for the empty key as for any other; the refusal keeps the first row's value, leaves the builder taking keys
//! above it, and writes nothing to the store. Red if a duplicate is taken (two rows of one key, or the later value winning), reported as
//! another code, or written.
const std = @import("std");
const K = @import("testkit.zig");
const os = @import("object_store.zig");
const capi = @import("capi.zig");
const C = @import("capi_testkit.zig");
const t = std.testing;

test "duplicate_key_refused: the same key again is refused, and the first value stays" {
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
    try C.expectCode(.ok, C.put(&api, b, "", "\x00empty"));
    try C.expectCode(.duplicate_key, C.put(&api, b, "", "\x00empty"));
    try C.expectCode(.ok, C.put(&api, b, "a", "\x00first"));
    try C.expectCode(.duplicate_key, C.put(&api, b, "a", "\x00second"));
    try t.expectEqualStrings("DuplicateKey", std.mem.span(capi.lastError()));
    try C.expectCode(.duplicate_key, C.put(&api, b, "a", "\x00first"));
    var after = try C.Snapshot.take(tmp.dir);
    defer after.deinit();
    try before.expectSame(&after);

    try C.expectCode(.ok, C.put(&api, b, "b", "\x00third"));
    const d = try C.finish(&api, b);
    const want = try K.buildFrom(&.{
        .{ .key = "", .value = "\x00empty" },
        .{ .key = "a", .value = "\x00first" },
        .{ .key = "b", .value = "\x00third" },
    }, .{});
    defer t.allocator.free(want);
    try t.expectEqualSlices(u8, &os.tagOf(want), &d);
}
