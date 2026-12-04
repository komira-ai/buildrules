//! handle_use_after_close_returns_error_not_crash: every function given a closed handle, a handle of another kind, 0 or a number that was
//! never a handle answers `GS_E_INVALID_HANDLE` and touches nothing, for the builders as for the readers (a builder's handle is closed by
//! `gs_close`, by the `gs_table_finish` or the `gs_manifest_commit` that succeeds, and refused after); a slot used again after a close gives
//! a new handle, and the old one stays refused; a store with open readers and a reader with open scans are not closed (`GS_E_IN_USE`) until
//! their children are. The handle
//! table retires a slot at its last generation and refuses a handle past its limit. Red if a closed handle reaches freed memory, a reused slot
//! answers to its old handle, or a parent is freed under an open child.
const std = @import("std");
const capi = @import("capi.zig");
const hn = @import("handles.zig");
const C = @import("capi_testkit.zig");
const t = std.testing;

/// Every function that takes a handle, given `h`: each must answer `want`.
fn expectAllRefuse(api: *capi.Api, h: u64) !void {
    var out: u64 = 7;
    var d: [32]u8 = @splat(0);
    var v: ?[*]const u8 = null;
    var n: usize = 0;
    var k: ?[*]const u8 = null;
    var kn: usize = 0;
    try C.expectCode(.invalid_handle, api.openHead(h, C.space.ptr, C.space.len, &out));
    try C.expectCode(.invalid_handle, api.openAtDigest(h, C.space.ptr, C.space.len, &d, &out));
    try C.expectCode(.invalid_handle, api.readerDigest(h, &d));
    try C.expectCode(.invalid_handle, api.get(h, "multi", 5, "key00001", 8, &v, &n));
    try C.expectCode(.invalid_handle, api.scan(h, "multi", 5, "", 0, null, 0, &out));
    try C.expectCode(.invalid_handle, api.scanNext(h, &k, &kn, &v, &n));
    try C.expectCode(.invalid_handle, api.tableBegin(h, &out));
    try C.expectCode(.invalid_handle, api.tablePut(h, "k", 1, "\x00v", 2));
    try C.expectCode(.invalid_handle, api.tableFinish(h, &d));
    try C.expectCode(.invalid_handle, api.manifestBegin(h, C.space.ptr, C.space.len, 1, &out));
    try C.expectCode(.invalid_handle, api.manifestBeginFrom(h, C.space.ptr, C.space.len, &d, &out));
    try C.expectCode(.invalid_handle, api.manifestSetTable(h, "t1", 2, 1));
    try C.expectCode(.invalid_handle, api.manifestPushLayer(h, "t1", 2, &d, 0, capi.layer_delta));
    try C.expectCode(.invalid_handle, api.manifestCommit(h, &d));
    try C.expectCode(.invalid_handle, api.close(h));
    // Nothing was written through the out pointers.
    try t.expectEqual(@as(u64, 7), out);
    try t.expectEqual(@as(?[*]const u8, null), v);
    try t.expectEqual(@as(?[*]const u8, null), k);
    try t.expectEqualSlices(u8, &@as([32]u8, @splat(0)), &d);
    try t.expectEqualStrings("InvalidHandle", std.mem.span(capi.lastError()));
}

test "handle_use_after_close_returns_error_not_crash: closed handles of each kind are refused by every function" {
    var s = try C.Scratch.init();
    defer s.deinit();
    var api = capi.Api{ .gpa = t.allocator };
    defer api.deinit();
    const store = try C.openDir(&api, s.path);
    const reader = try C.openHead(&api, store);
    const rows = try C.scan(&api, reader, "multi", "", null);

    try C.close(&api, rows);
    try expectAllRefuse(&api, rows);
    try C.close(&api, reader);
    try expectAllRefuse(&api, reader);
    try C.close(&api, store);
    try expectAllRefuse(&api, store);
    try t.expectEqual(@as(usize, 0), api.handles.live);
}

test "handle_use_after_close_returns_error_not_crash: builders closed, finished or committed are refused by every function" {
    var s = try C.Scratch.init();
    defer s.deinit();
    var api = capi.Api{ .gpa = t.allocator };
    defer api.deinit();
    const store = try C.openDir(&api, s.path);
    defer C.close(&api, store) catch unreachable;

    const closed_table = try C.tableBegin(&api, store);
    try C.expectCode(.ok, C.put(&api, closed_table, "k", "\x00v"));
    try C.close(&api, closed_table);
    try expectAllRefuse(&api, closed_table);
    const closed_manifest = try C.manifestFrom(&api, store, C.space, s.graph.trunk2);
    try C.close(&api, closed_manifest);
    try expectAllRefuse(&api, closed_manifest);

    const finished = try C.tableBegin(&api, store);
    try C.expectCode(.ok, C.put(&api, finished, "key00001", "\x00new"));
    const d = try C.finish(&api, finished);
    try expectAllRefuse(&api, finished);
    const committed = try C.manifestFrom(&api, store, C.space, s.graph.trunk2);
    try C.expectCode(.ok, C.push(&api, committed, "multi", d, 0, capi.layer_delta));
    var m: [32]u8 = undefined;
    try C.expectCode(.ok, C.commit(&api, committed, &m));
    try expectAllRefuse(&api, committed);
    try t.expectEqual(@as(usize, 1), api.handles.live);
}

test "handle_use_after_close_returns_error_not_crash: the writing functions refuse a live handle of the wrong kind" {
    var s = try C.Scratch.init();
    defer s.deinit();
    var api = capi.Api{ .gpa = t.allocator };
    defer api.deinit();
    const store = try C.openDir(&api, s.path);
    const reader = try C.openHead(&api, store);
    const table = try C.tableBegin(&api, store);
    const m = try C.manifestFrom(&api, store, C.space, s.graph.trunk2);
    var out: u64 = 7;
    var d: [32]u8 = s.graph.trunk2;
    for ([_]u64{ reader, table, m }) |h| {
        try C.expectCode(.invalid_handle, api.tableBegin(h, &out));
        try C.expectCode(.invalid_handle, api.manifestBegin(h, C.space.ptr, C.space.len, 1, &out));
        try C.expectCode(.invalid_handle, api.manifestBeginFrom(h, C.space.ptr, C.space.len, &d, &out));
    }
    for ([_]u64{ store, reader, m }) |h| {
        try C.expectCode(.invalid_handle, api.tablePut(h, "k", 1, "\x00v", 2));
        try C.expectCode(.invalid_handle, api.tableFinish(h, &d));
    }
    for ([_]u64{ store, reader, table }) |h| {
        try C.expectCode(.invalid_handle, api.manifestSetTable(h, "t1", 2, 1));
        try C.expectCode(.invalid_handle, api.manifestPushLayer(h, "t1", 2, &d, 0, capi.layer_delta));
        try C.expectCode(.invalid_handle, api.manifestCommit(h, &d));
    }
    var v: ?[*]const u8 = null;
    var n: usize = 0;
    for ([_]u64{ table, m }) |h| {
        try C.expectCode(.invalid_handle, api.get(h, "t16", 3, "key00001", 8, &v, &n));
        try C.expectCode(.invalid_handle, api.openHead(h, C.space.ptr, C.space.len, &out));
    }
    try t.expectEqual(@as(?[*]const u8, null), v);
    try t.expectEqual(@as(u64, 7), out);
    try t.expectEqualSlices(u8, &s.graph.trunk2, &d);
    // The handles still work as what they are.
    try C.expectCode(.ok, C.put(&api, table, "k", "\x00v"));
    try C.setTable(&api, m, "t1", 2);
    try C.close(&api, m);
    try C.close(&api, table);
    try C.close(&api, reader);
    try C.close(&api, store);
}

test "handle_use_after_close_returns_error_not_crash: 0, numbers never given out, and a handle with another kind's bits are refused" {
    var s = try C.Scratch.init();
    defer s.deinit();
    var api = capi.Api{ .gpa = t.allocator };
    defer api.deinit();
    const store = try C.openDir(&api, s.path);
    defer C.close(&api, store) catch unreachable;
    try expectAllRefuse(&api, 0);
    try expectAllRefuse(&api, std.math.maxInt(u64));
    // The store's slot and generation with the kind bits of a reader, and with no kind.
    try expectAllRefuse(&api, (store & ((1 << 56) - 1)) | (@as(u64, @intFromEnum(hn.Kind.reader)) << 56));
    try expectAllRefuse(&api, store & ((1 << 56) - 1));
    // The store's slot at another generation.
    try expectAllRefuse(&api, store + (1 << 24));
    // A slot past the table.
    try expectAllRefuse(&api, store + 1);
}

test "handle_use_after_close_returns_error_not_crash: each function refuses a live handle of the wrong kind" {
    var s = try C.Scratch.init();
    defer s.deinit();
    var api = capi.Api{ .gpa = t.allocator };
    defer api.deinit();
    const store = try C.openDir(&api, s.path);
    const reader = try C.openHead(&api, store);
    const rows = try C.scan(&api, reader, "t16", "", null);
    var out: u64 = 0;
    var d: [32]u8 = undefined;
    var v: ?[*]const u8 = null;
    var n: usize = 0;
    var k: ?[*]const u8 = null;
    var kn: usize = 0;
    for ([_]u64{ reader, rows }) |h| {
        try C.expectCode(.invalid_handle, api.openHead(h, C.space.ptr, C.space.len, &out));
        try C.expectCode(.invalid_handle, api.openAtDigest(h, C.space.ptr, C.space.len, &s.graph.trunk1, &out));
    }
    for ([_]u64{ store, rows }) |h| {
        try C.expectCode(.invalid_handle, api.readerDigest(h, &d));
        try C.expectCode(.invalid_handle, api.get(h, "t16", 3, "key00001", 8, &v, &n));
        try C.expectCode(.invalid_handle, api.scan(h, "t16", 3, "", 0, null, 0, &out));
    }
    for ([_]u64{ store, reader }) |h| try C.expectCode(.invalid_handle, api.scanNext(h, &k, &kn, &v, &n));
    // The handles still work as what they are.
    var got: std.ArrayList(u8) = .empty;
    defer got.deinit(t.allocator);
    try C.drain(&api, rows, &got);
    try t.expectEqual(@as(usize, 16), std.mem.count(u8, got.items, "\n"));
    try C.close(&api, rows);
    try C.close(&api, reader);
    try C.close(&api, store);
}

test "handle_use_after_close_returns_error_not_crash: a slot used again gives a new handle; the old one stays refused" {
    var s = try C.Scratch.init();
    defer s.deinit();
    var api = capi.Api{ .gpa = t.allocator };
    defer api.deinit();
    const store = try C.openDir(&api, s.path);
    defer C.close(&api, store) catch unreachable;
    const first = try C.openHead(&api, store);
    try C.close(&api, first);
    const second = try C.openAt(&api, store, s.graph.trunk1);
    defer C.close(&api, second) catch unreachable;
    // The same slot (low bits), the next generation.
    try t.expectEqual(first & 0xFFFFFF, second & 0xFFFFFF);
    try t.expect(first != second);
    try expectAllRefuse(&api, first);
    // The new reader is at trunk 1: key00010 is a row there.
    const got = C.get(&api, second, "multi", "key00010");
    try C.expectCode(.ok, got.code);
    try t.expectEqualSlices(u8, "\x00v00010", got.value);
}

test "handle_use_after_close_returns_error_not_crash: a parent with open children is not closed" {
    var s = try C.Scratch.init();
    defer s.deinit();
    var api = capi.Api{ .gpa = t.allocator };
    defer api.deinit();
    const store = try C.openDir(&api, s.path);
    const r1 = try C.openHead(&api, store);
    const r2 = try C.openAt(&api, store, s.graph.trunk1);
    const rows = try C.scan(&api, r1, "multi", "key00100", "key00103");

    try C.expectCode(.in_use, api.close(store));
    try t.expectEqualStrings("InUse", std.mem.span(capi.lastError()));
    try C.expectCode(.in_use, api.close(r1));
    // Both still work.
    var got: std.ArrayList(u8) = .empty;
    defer got.deinit(t.allocator);
    try C.drain(&api, rows, &got);
    try t.expectEqualStrings("key00100=00763030313030\nkey00101=00763030313031\nkey00102=00763030313032\n", got.items);
    try C.expectCode(.ok, C.get(&api, r2, "t1", "key00000").code);

    try C.close(&api, rows);
    try C.close(&api, r1);
    try C.expectCode(.in_use, api.close(store));
    try C.close(&api, r2);
    try C.close(&api, store);
    try t.expectEqual(@as(usize, 0), api.handles.live);
}

test "handle_use_after_close_returns_error_not_crash: the table retires a slot at its last generation and stops at its limit" {
    var h = hn.Handles{ .limit = 2 };
    defer h.deinit(t.allocator);
    var a: u8 = 0;
    var b: u8 = 0;
    var c: u8 = 0;
    const x = try h.add(t.allocator, .store, &a);
    const y = try h.add(t.allocator, .reader, &b);
    try t.expectError(error.TooManyHandles, h.add(t.allocator, .scan, &c));
    try t.expectEqual(@as(*anyopaque, &b), try h.get(y, .reader));
    try t.expectError(error.InvalidHandle, h.get(y, .store));

    // Slot 0 at its last generation: once emptied it is not used again.
    h.slots.items[0].gen = std.math.maxInt(u32);
    const x_last = (x & ~@as(u64, 0xFFFFFFFF << 24)) | (@as(u64, std.math.maxInt(u32)) << 24);
    try t.expectEqual(@as(*anyopaque, &a), try h.get(x_last, .store));
    h.remove(x_last);
    try t.expectError(error.InvalidHandle, h.lookup(x_last));
    try t.expectError(error.TooManyHandles, h.add(t.allocator, .scan, &c));

    // Slot 1 is reused, at its next generation.
    h.remove(y);
    const z = try h.add(t.allocator, .scan, &c);
    try t.expectEqual(y & 0xFFFFFF, z & 0xFFFFFF);
    try t.expectEqual(((y >> 24) & 0xFFFFFFFF) + 1, (z >> 24) & 0xFFFFFFFF);
    try t.expectEqual(hn.Kind.scan, (try h.lookup(z)).kind);
    try t.expectError(error.InvalidHandle, h.lookup(y));
    try t.expectEqual(@as(usize, 1), h.live);
}

test "handle_use_after_close_returns_error_not_crash: the table hands out handles from several threads at once" {
    // The table grows with the page allocator: the test's allocator is not shared between threads.
    const gpa = std.heap.page_allocator;
    var h = hn.Handles{};
    defer h.deinit(gpa);
    const per_thread = 200;
    var got: [4][per_thread]u64 = undefined;
    var objects: [4]u8 = .{ 0, 1, 2, 3 };
    const Worker = struct {
        fn run(table: *hn.Handles, obj: *u8, out: *[per_thread]u64) void {
            for (out, 0..) |*o, i| {
                o.* = table.add(gpa, .reader, obj) catch 0;
                // Every other handle is closed again at once, so slots are reused while the other threads add.
                if (i % 2 == 0 and o.* != 0) {
                    table.remove(o.*);
                    o.* = 0;
                }
            }
        }
    };
    var threads: [4]std.Thread = undefined;
    for (&threads, &objects, &got) |*th, *obj, *out| th.* = try std.Thread.spawn(.{}, Worker.run, .{ &h, obj, out });
    for (threads) |th| th.join();
    var open: usize = 0;
    for (got, &objects) |out, *obj| for (out) |x| if (x != 0) {
        open += 1;
        try t.expectEqual(@as(*anyopaque, obj), try h.get(x, .reader));
    };
    try t.expectEqual(@as(usize, 4 * per_thread / 2), open);
    try t.expectEqual(open, h.live);
}
