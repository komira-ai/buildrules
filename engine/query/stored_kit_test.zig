//! The helpers of the tests of the stored graph and the commands: an object store in memory that panics on any write once it is frozen,
//! fails its k-th read when asked, and logs the key of every read; and `rows` and `write` (write_graph.zig, with the testing allocator),
//! which store packages of `Node`s as the build graph tables, so a `Stored` view and a `Memory` view hold the same data.

const std = @import("std");
const labels = @import("labels");
const bg = @import("buck2_graph");
const query = @import("query.zig");
const wg = @import("write_graph.zig");
const graph = query.graph;
const Allocator = std.mem.Allocator;
const Node = graph.Node;
const Value = graph.Value;
const gs = bg.graph;
const gt = bg.tables;
const at = bg.attrs;
const fb = bg.from_buck2;
const h64 = gs.table.keys.h64;
const t = std.testing;

pub const space = "main";

/// An object store in memory. Once `frozen`, a put panics: a query must never write. `fail_at` = k fails the k-th read (1-based) with
/// `error.InjectedStoreFailure`. Every read's key is logged.
pub const MemStore = struct {
    objects: std.StringArrayHashMapUnmanaged([]u8) = .empty,
    log: std.ArrayList([]const u8) = .empty,
    frozen: bool = false,
    reads: usize = 0,
    fail_at: usize = 0,

    pub fn deinit(s: *MemStore) void {
        for (s.objects.keys(), s.objects.values()) |k, v| {
            t.allocator.free(k);
            t.allocator.free(v);
        }
        s.objects.deinit(t.allocator);
        s.clearLog();
        s.log.deinit(t.allocator);
    }

    pub fn clearLog(s: *MemStore) void {
        for (s.log.items) |k| t.allocator.free(k);
        s.log.clearRetainingCapacity();
    }

    pub fn store(s: *MemStore) gs.ObjectStore {
        return .{ .ctx = s, .vtable = &vtable };
    }

    const vtable = gs.ObjectStore.VTable{ .get = get, .get_range = getRange, .put_create_only = putCreateOnly, .put_replace = putReplace };

    fn self(ctx: *anyopaque) *MemStore {
        return @ptrCast(@alignCast(ctx));
    }

    fn read(s: *MemStore, key: []const u8) ![]const u8 {
        s.reads += 1;
        if (s.reads == s.fail_at) return error.InjectedStoreFailure;
        try s.log.append(t.allocator, try t.allocator.dupe(u8, key));
        return s.objects.get(key) orelse error.NotFound;
    }

    fn get(ctx: *anyopaque, gpa: Allocator, key: []const u8) anyerror![]u8 {
        return gpa.dupe(u8, try self(ctx).read(key));
    }

    fn getRange(ctx: *anyopaque, key: []const u8, offset: u64, out: []u8) anyerror!void {
        const v = try self(ctx).read(key);
        if (offset +| out.len > v.len) return error.ShortRead;
        @memcpy(out, v[@intCast(offset)..][0..out.len]);
    }

    /// Stores `bytes` under `key`, replacing what is there.
    pub fn set(s: *MemStore, key: []const u8, bytes: []const u8) !void {
        const v = try t.allocator.dupe(u8, bytes);
        const gop = try s.objects.getOrPut(t.allocator, key);
        if (gop.found_existing) {
            t.allocator.free(gop.value_ptr.*);
        } else {
            gop.key_ptr.* = try t.allocator.dupe(u8, key);
        }
        gop.value_ptr.* = v;
    }

    fn putCreateOnly(ctx: *anyopaque, key: []const u8, bytes: []const u8) anyerror!void {
        const s = self(ctx);
        if (s.frozen) @panic("a query wrote to the store");
        if (s.objects.contains(key)) return error.Exists;
        try s.set(key, bytes);
    }

    fn putReplace(ctx: *anyopaque, key: []const u8, bytes: []const u8, if_match: gs.object_store.Tag) anyerror!void {
        const s = self(ctx);
        if (s.frozen) @panic("a query wrote to the store");
        const cur = s.objects.get(key) orelse return error.NotFound;
        if (!std.mem.eql(u8, &gs.object_store.tagOf(cur), &if_match)) return error.Conflict;
        try s.set(key, bytes);
    }
};

/// What `write_graph.rows` stores of a node.
pub const Kinds = wg.Kinds;

/// `write_graph.rows`, its graph's arena in the testing allocator.
pub fn rows(a: Allocator, packages: []const query.memory.Package, resolver: *const labels.Resolver, kinds: Kinds) !fb.Graph {
    return wg.rows(t.allocator, a, packages, resolver, kinds);
}

/// `write_graph.write` with the testing allocator, kinds kept.
pub fn write(store: gs.ObjectStore, packages: []const query.memory.Package, resolver: *const labels.Resolver, trunk: u64, base: ?gs.Digest) !gs.Digest {
    return wg.write(t.allocator, store, space, packages, resolver, trunk, base, null);
}
