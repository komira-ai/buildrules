//! Shared helpers of the manifest, head and reader tests: an in-memory store that counts its calls (and can refuse writes, fail a call, or let
//! another writer in just before a replace), and tables written to a store with the manifest entry that names them.
const std = @import("std");
const Allocator = std.mem.Allocator;
const T = @import("table.zig");
const K = @import("testkit.zig");
const os = @import("object_store.zig");
const mf = @import("manifest.zig");
const t = std.testing;

/// An object store in memory. Every call is counted. `read_only` panics on a put: a reader must never write. `fail_at` = k fails the k-th call
/// (1-based, any operation) with `error.InjectedStoreFailure`. `before_write`, when set, runs once at the start of the next put (create or
/// replace): another writer that gets there first.
pub const MemStore = struct {
    objects: std.StringArrayHashMapUnmanaged([]u8) = .empty,
    calls: usize = 0,
    gets: usize = 0,
    ranges: usize = 0,
    creates: usize = 0,
    replaces: usize = 0,
    /// The key of every `get` and `get_range`, in order (copies, freed by `clearLog` and `deinit`).
    log: std.ArrayList([]const u8) = .empty,
    read_only: bool = false,
    fail_at: usize = 0,
    before_write: ?*const fn (*MemStore) void = null,

    pub fn deinit(s: *MemStore) void {
        for (s.objects.keys(), s.objects.values()) |k, v| {
            t.allocator.free(k);
            t.allocator.free(v);
        }
        s.objects.deinit(t.allocator);
        s.clearLog();
        s.log.deinit(t.allocator);
    }

    pub fn store(s: *MemStore) os.ObjectStore {
        return .{ .ctx = s, .vtable = &vtable };
    }

    const vtable = os.ObjectStore.VTable{ .get = get, .get_range = getRange, .put_create_only = putCreateOnly, .put_replace = putReplace };

    fn self(ctx: *anyopaque) *MemStore {
        return @ptrCast(@alignCast(ctx));
    }

    fn tick(s: *MemStore) !void {
        s.calls += 1;
        if (s.calls == s.fail_at) return error.InjectedStoreFailure;
    }

    /// The number of `get` and `get_range` calls of `key`.
    pub fn readsOf(s: *const MemStore, key: []const u8) usize {
        var n: usize = 0;
        for (s.log.items) |k| {
            if (std.mem.eql(u8, k, key)) n += 1;
        }
        return n;
    }

    fn logKey(s: *MemStore, key: []const u8) !void {
        const k = try t.allocator.dupe(u8, key);
        errdefer t.allocator.free(k);
        try s.log.append(t.allocator, k);
    }

    pub fn clearLog(s: *MemStore) void {
        for (s.log.items) |k| t.allocator.free(k);
        s.log.clearRetainingCapacity();
    }

    fn get(ctx: *anyopaque, gpa: Allocator, key: []const u8) anyerror![]u8 {
        const s = self(ctx);
        try s.tick();
        s.gets += 1;
        try s.logKey(key);
        const v = s.objects.get(key) orelse return error.NotFound;
        return gpa.dupe(u8, v);
    }

    fn getRange(ctx: *anyopaque, key: []const u8, offset: u64, out: []u8) anyerror!void {
        const s = self(ctx);
        try s.tick();
        s.ranges += 1;
        try s.logKey(key);
        const v = s.objects.get(key) orelse return error.NotFound;
        if (offset +| out.len > v.len) return error.ShortRead;
        @memcpy(out, v[@intCast(offset)..][0..out.len]);
    }

    /// Stores `bytes` under `key`, replacing what is there: the test's own hand, not an operation of the store.
    pub fn set(s: *MemStore, key: []const u8, bytes: []const u8) !void {
        const v = try t.allocator.dupe(u8, bytes);
        errdefer t.allocator.free(v);
        const gop = try s.objects.getOrPut(t.allocator, key);
        if (gop.found_existing) {
            t.allocator.free(gop.value_ptr.*);
        } else {
            gop.key_ptr.* = t.allocator.dupe(u8, key) catch |e| {
                _ = s.objects.pop();
                return e;
            };
        }
        gop.value_ptr.* = v;
    }

    fn racer(s: *MemStore) void {
        if (s.before_write) |f| {
            s.before_write = null;
            f(s);
        }
    }

    fn putCreateOnly(ctx: *anyopaque, key: []const u8, bytes: []const u8) anyerror!void {
        const s = self(ctx);
        if (s.read_only) @panic("a reader wrote to the store");
        s.racer();
        try s.tick();
        s.creates += 1;
        if (s.objects.contains(key)) return error.Exists;
        try s.set(key, bytes);
    }

    fn putReplace(ctx: *anyopaque, key: []const u8, bytes: []const u8, if_match: os.Tag) anyerror!void {
        const s = self(ctx);
        if (s.read_only) @panic("a reader wrote to the store");
        s.racer();
        try s.tick();
        s.replaces += 1;
        const cur = s.objects.get(key) orelse return error.NotFound;
        if (!std.mem.eql(u8, &os.tagOf(cur), &if_match)) return error.Conflict;
        try s.set(key, bytes);
    }
};

/// Writes the table of `entries` (keys ascending) to `store` under `cas/l/<sha256>` and returns its manifest entry, whose strings are
/// allocated with `a` (an arena the test frees).
pub fn putTable(a: Allocator, store: os.ObjectStore, name: []const u8, kind: mf.TableKind, level: u32, entries: []const T.Entry) !mf.TableRef {
    return putTableOpts(a, store, name, kind, level, entries, .{});
}

/// `putTable` with the writer's options (a small `block_size` gives a table of many data blocks).
pub fn putTableOpts(a: Allocator, store: os.ObjectStore, name: []const u8, kind: mf.TableKind, level: u32, entries: []const T.Entry, opts: T.Options) !mf.TableRef {
    const bytes = try K.buildFrom(entries, opts);
    defer t.allocator.free(bytes);
    const d = os.tagOf(bytes);
    const key = try std.fmt.allocPrint(a, "cas/l/{x}", .{d[0..]});
    store.put_create_only(key, bytes) catch |e| if (e != error.Exists) return e;
    return .{
        .name = name,
        .level = level,
        .key = key,
        .sha256 = d,
        .size = bytes.len,
        .first_key = try a.dupe(u8, entries[0].key),
        .last_key = try a.dupe(u8, entries[entries.len - 1].key),
        .kind = kind,
    };
}

/// The digest whose hex is `hex` (64 lowercase digits).
pub fn digestOf(hex: *const [64]u8) mf.Digest {
    var d: mf.Digest = undefined;
    _ = std.fmt.hexToBytes(&d, hex) catch unreachable;
    return d;
}

/// A manifest of one trunk over `tables`, newest first, with schema version 1 for each name in `names` (sorted).
pub fn manifestOf(trunk: u64, names: []const mf.SchemaEntry, tables: []const mf.TableRef) mf.Manifest {
    return .{ .trunk = trunk, .tables = tables, .schema = names };
}
