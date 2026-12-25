//! What the tests of the events module share: an object store in memory that counts its calls and can fail them from one on, a clock
//! that is a list of times (no time is read), and builders of ids and digests.
const std = @import("std");
const Allocator = std.mem.Allocator;
const Sha256 = std.crypto.hash.sha2.Sha256;
const graph = @import("buck2_graph").graph;
const record = @import("record.zig");
const writer = @import("writer.zig");
const t = std.testing;

pub const Digest = record.Digest;

pub fn sha(bytes: []const u8) Digest {
    var d: Digest = undefined;
    Sha256.hash(bytes, &d, .{});
    return d;
}

pub fn hex(d: Digest) [64]u8 {
    return std.fmt.bytesToHex(d, .lower);
}

/// An id `init` accepts.
pub fn id(name: []const u8) writer.Id {
    return writer.Id.init(name) catch unreachable;
}

/// Objects in memory. `calls` counts every call; with `fail_at`, the call of that number (counted from 0) and every call after it fail with
/// `error.Transport` and change nothing.
pub const MemStore = struct {
    a: Allocator,
    objects: std.StringArrayHashMapUnmanaged([]const u8) = .empty,
    calls: usize = 0,
    fail_at: ?usize = null,

    pub fn store(m: *MemStore) graph.ObjectStore {
        return .{ .ctx = m, .vtable = &vtable };
    }

    const vtable = graph.ObjectStore.VTable{ .get = get, .get_range = getRange, .put_create_only = putCreateOnly, .put_replace = putReplace };

    fn of(ctx: *anyopaque) *MemStore {
        return @ptrCast(@alignCast(ctx));
    }

    fn call(m: *MemStore) error{Transport}!void {
        defer m.calls += 1;
        if (m.fail_at) |n| if (m.calls >= n) return error.Transport;
    }

    fn get(ctx: *anyopaque, gpa: Allocator, key: []const u8) anyerror![]u8 {
        const m = of(ctx);
        try m.call();
        return gpa.dupe(u8, m.objects.get(key) orelse return error.NotFound);
    }

    fn getRange(ctx: *anyopaque, key: []const u8, offset: u64, buf: []u8) anyerror!void {
        const m = of(ctx);
        try m.call();
        const bytes = m.objects.get(key) orelse return error.NotFound;
        if (offset > bytes.len or buf.len > bytes.len - offset) return error.ShortRead;
        @memcpy(buf, bytes[@intCast(offset)..][0..buf.len]);
    }

    fn putCreateOnly(ctx: *anyopaque, key: []const u8, bytes: []const u8) anyerror!void {
        const m = of(ctx);
        try m.call();
        if (m.objects.contains(key)) return error.Exists;
        try m.objects.put(m.a, try m.a.dupe(u8, key), try m.a.dupe(u8, bytes));
    }

    fn putReplace(_: *anyopaque, _: []const u8, _: []const u8, _: graph.object_store.Tag) anyerror!void {
        return error.Unsupported;
    }

    /// Puts `bytes` at `key` behind every writer's back.
    pub fn put(m: *MemStore, key: []const u8, bytes: []const u8) !void {
        try m.objects.put(m.a, try m.a.dupe(u8, key), try m.a.dupe(u8, bytes));
    }

    /// The bytes at `key`, or null.
    pub fn at(m: *MemStore, key: []const u8) ?[]const u8 {
        return m.objects.get(key);
    }

    /// The number of keys held that start with `prefix`.
    pub fn count(m: *MemStore, prefix: []const u8) usize {
        var n: usize = 0;
        for (m.objects.keys()) |k| {
            if (std.mem.startsWith(u8, k, prefix)) n += 1;
        }
        return n;
    }
};

/// A clock that gives `times` in turn, then the last one again; each read counted.
pub const Times = struct {
    times: []const u64,
    reads: usize = 0,

    pub fn clock(c: *Times) writer.Clock {
        return .{ .ctx = c, .now_us = now };
    }

    fn now(ctx: *anyopaque) u64 {
        const c: *Times = @ptrCast(@alignCast(ctx));
        defer c.reads += 1;
        return c.times[@min(c.reads, c.times.len - 1)];
    }
};

/// A clock at 0 for the tests that do not look at times.
pub fn zero() writer.Clock {
    return .{ .ctx = @constCast(&no_ctx), .now_us = nowZero };
}

const no_ctx: u8 = 0;

fn nowZero(_: *anyopaque) u64 {
    return 0;
}

/// A coverage build counts how often each block ran in one byte that wraps: a counter that is not zero is set to one after each run of a
/// sweep (as engine/job/kit_test.zig does). In a build without the counters this does nothing.
pub fn saturateCounters() void {
    @disableInstrumentation();
    if (!@import("builtin").fuzz) return;
    const cs = @extern([*]u8, .{ .name = "__start___sancov_cntrs", .linkage = .weak }) orelse return;
    const ce = @extern([*]u8, .{ .name = "__stop___sancov_cntrs", .linkage = .weak }) orelse return;
    for (cs[0 .. ce - cs]) |*b| {
        if (b.* != 0) b.* = 1;
    }
}

/// Runs `ctx.run(allocator, store)` over a fresh store `ctx.setup` filled, with the allocator failing at its first allocation, then the
/// second, and so on until a run meets no failure: each run that meets one must give `error.OutOfMemory`, and the last must succeed.
pub fn everyAllocationFails(ctx: anytype) !void {
    var index: usize = 0;
    while (true) : (index += 1) {
        defer saturateCounters();
        var backing = std.heap.ArenaAllocator.init(t.allocator);
        defer backing.deinit();
        var m: MemStore = .{ .a = backing.allocator() };
        try ctx.setup(backing.allocator(), &m);
        var failing = t.FailingAllocator.init(backing.allocator(), .{ .fail_index = index });
        ctx.run(failing.allocator(), &m) catch |e| {
            try t.expectEqual(error.OutOfMemory, e);
            try t.expect(failing.has_induced_failure);
            continue;
        };
        try t.expect(!failing.has_induced_failure);
        return;
    }
}

/// Runs `ctx.run(allocator, store)` over a fresh store `ctx.setup` filled, with the store failing from its first call on, then from its
/// second, and so on until a run makes no call that fails: each run that meets one must give the store's error, unchanged.
pub fn everyStoreCallFails(ctx: anytype) !void {
    var n: usize = 0;
    while (true) : (n += 1) {
        defer saturateCounters();
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        var m: MemStore = .{ .a = arena.allocator() };
        try ctx.setup(arena.allocator(), &m);
        m.calls = 0;
        m.fail_at = n;
        ctx.run(arena.allocator(), &m) catch |e| {
            try t.expectEqual(error.Transport, e);
            continue;
        };
        try t.expect(m.calls < n + 1);
        return;
    }
}
