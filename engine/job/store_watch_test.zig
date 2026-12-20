//! The store watch: each call reaches the inner store and gives back its answer; `NotFound` and `Exists` leave it clear, any other error
//! of any call is remembered.
const std = @import("std");
const t = std.testing;
const kit = @import("kit_test.zig");
const StoreWatch = @import("store_watch.zig").StoreWatch;
const graph = @import("buck2_graph").graph;
const ObjectStore = graph.ObjectStore;

test "store watch: calls reach the inner store, and a lookup that misses or a write that finds the key leaves it clear (defect: an answer taken for a failure of the store)" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    var m: kit.MemStore = .{ .a = ar.allocator() };
    var w: StoreWatch = .{ .inner = m.store() };
    const s = w.store();
    try s.put_create_only("k", "bytes");
    try t.expectEqualStrings("bytes", try s.get(ar.allocator(), "k"));
    var buf: [3]u8 = undefined;
    try s.get_range("k", 2, &buf);
    try t.expectEqualStrings("tes", &buf);
    try t.expectError(error.NotFound, s.get(ar.allocator(), "absent"));
    try t.expectError(error.NotFound, s.get_range("absent", 0, &buf));
    try t.expectError(error.Exists, s.put_create_only("k", "other"));
    try t.expectEqual(@as(?anyerror, null), w.err);
    try t.expectEqual(@as(usize, 6), m.calls);
}

test "store watch: any other error of each call is given back and remembered (defect: a failure of the store taken for the executor's refusal)" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    var m: kit.MemStore = .{ .a = ar.allocator(), .fail_at = 0 };
    var buf: [1]u8 = undefined;
    inline for (.{ "get", "get_range", "put_create_only" }) |call| {
        var w: StoreWatch = .{ .inner = m.store() };
        const s = w.store();
        const r = if (comptime std.mem.eql(u8, call, "get"))
            s.get(ar.allocator(), "k")
        else if (comptime std.mem.eql(u8, call, "get_range"))
            s.get_range("k", 0, &buf)
        else
            s.put_create_only("k", "x");
        try t.expectError(error.Transport, r);
        try t.expectEqual(@as(?anyerror, error.Transport), w.err);
    }
    // The job kit's store does not replace: its refusal is an error like any other.
    var w: StoreWatch = .{ .inner = m.store() };
    try t.expectError(error.Unsupported, w.store().put_replace("k", "x", @splat(0)));
    try t.expectEqual(@as(?anyerror, error.Unsupported), w.err);
}

/// A store whose replace always succeeds, and answers nothing else.
const Replaces = struct {
    replaced: usize = 0,

    fn store(x: *Replaces) ObjectStore {
        return .{ .ctx = x, .vtable = &vtable };
    }

    const vtable = ObjectStore.VTable{ .get = get, .get_range = getRange, .put_create_only = put, .put_replace = putReplace };

    fn get(_: *anyopaque, _: std.mem.Allocator, _: []const u8) anyerror![]u8 {
        return error.NotFound;
    }

    fn getRange(_: *anyopaque, _: []const u8, _: u64, _: []u8) anyerror!void {
        return error.NotFound;
    }

    fn put(_: *anyopaque, _: []const u8, _: []const u8) anyerror!void {
        return error.Exists;
    }

    fn putReplace(ctx: *anyopaque, _: []const u8, _: []const u8, _: graph.object_store.Tag) anyerror!void {
        const x: *Replaces = @ptrCast(@alignCast(ctx));
        x.replaced += 1;
    }
};

test "store watch: a replace the inner store makes reaches it and leaves the watch clear (defect: a replace dropped or taken for a failure)" {
    var inner: Replaces = .{};
    var w: StoreWatch = .{ .inner = inner.store() };
    try w.store().put_replace("k", "x", @splat(0));
    try t.expectEqual(@as(usize, 1), inner.replaced);
    try t.expectEqual(@as(?anyerror, null), w.err);
}
