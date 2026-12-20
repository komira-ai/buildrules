//! A store that passes every call to another and remembers whether one failed with an error that is not an answer: `NotFound` and
//! `Exists` answer a lookup and a create-only write, any other error is a failure of the store. The target job runs the executor through
//! it, so that an error the executor gives back is told apart: one of the store's is passed on, any other is the executor's refusal.
const std = @import("std");
const Allocator = std.mem.Allocator;
const graph = @import("buck2_graph").graph;
const ObjectStore = graph.ObjectStore;

pub const StoreWatch = struct {
    inner: ObjectStore,
    /// The last error of `inner` that was not an answer.
    err: ?anyerror = null,

    pub fn store(w: *StoreWatch) ObjectStore {
        return .{ .ctx = w, .vtable = &vtable };
    }

    const vtable = ObjectStore.VTable{ .get = get, .get_range = getRange, .put_create_only = put, .put_replace = putReplace };

    fn of(ctx: *anyopaque) *StoreWatch {
        return @ptrCast(@alignCast(ctx));
    }

    fn seen(w: *StoreWatch, e: anyerror) anyerror {
        if (e != error.NotFound and e != error.Exists) w.err = e;
        return e;
    }

    fn get(ctx: *anyopaque, a: Allocator, k: []const u8) anyerror![]u8 {
        const w = of(ctx);
        return w.inner.get(a, k) catch |e| w.seen(e);
    }

    fn getRange(ctx: *anyopaque, k: []const u8, offset: u64, buf: []u8) anyerror!void {
        const w = of(ctx);
        return w.inner.get_range(k, offset, buf) catch |e| w.seen(e);
    }

    fn put(ctx: *anyopaque, k: []const u8, bytes: []const u8) anyerror!void {
        const w = of(ctx);
        return w.inner.put_create_only(k, bytes) catch |e| w.seen(e);
    }

    fn putReplace(ctx: *anyopaque, k: []const u8, bytes: []const u8, tag: graph.object_store.Tag) anyerror!void {
        const w = of(ctx);
        return w.inner.put_replace(k, bytes, tag) catch |e| w.seen(e);
    }
};
