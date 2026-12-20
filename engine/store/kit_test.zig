//! What the tests of the store module share: an object store in memory that logs every read and can fail them, a writer of folder records
//! (the canonical form tstr.zig reads; the golden records of vectors_test.zig check it) to fill it with trees, and a reader of the entries of
//! a version 2 list.
const std = @import("std");
const Allocator = std.mem.Allocator;
const graph = @import("buck2_graph").graph;
const tstr = @import("tstr.zig");

pub const Digest = tstr.Digest;

/// Objects in memory. `gets` is every key read whole, in order, a key read twice listed twice; `ranges` every part of an object read.
/// `fail` makes every read fail with that error.
pub const MemStore = struct {
    a: Allocator,
    objects: std.StringHashMapUnmanaged([]const u8) = .empty,
    gets: std.ArrayList([]const u8) = .empty,
    ranges: std.ArrayList([]const u8) = .empty,
    fail: ?anyerror = null,

    pub fn store(m: *MemStore) graph.ObjectStore {
        return .{ .ctx = m, .vtable = &vtable };
    }

    const vtable = graph.ObjectStore.VTable{ .get = get, .get_range = getRange, .put_create_only = putCreateOnly, .put_replace = putReplace };

    fn of(ctx: *anyopaque) *MemStore {
        return @ptrCast(@alignCast(ctx));
    }

    fn get(ctx: *anyopaque, gpa: Allocator, key: []const u8) anyerror![]u8 {
        const m = of(ctx);
        try m.gets.append(m.a, try m.a.dupe(u8, key));
        if (m.fail) |e| return e;
        const bytes = m.objects.get(key) orelse return error.NotFound;
        return gpa.dupe(u8, bytes);
    }

    /// Logged in `ranges` as `<key>@<offset>+<length>`; fails with `fail` as `get` does.
    fn getRange(ctx: *anyopaque, key: []const u8, offset: u64, out: []u8) anyerror!void {
        const m = of(ctx);
        try m.ranges.append(m.a, try std.fmt.allocPrint(m.a, "{s}@{d}+{d}", .{ key, offset, out.len }));
        if (m.fail) |e| return e;
        const bytes = m.objects.get(key) orelse return error.NotFound;
        if (offset > bytes.len or out.len > bytes.len - offset) return error.ShortRead;
        @memcpy(out, bytes[@intCast(offset)..][0..out.len]);
    }

    fn putCreateOnly(ctx: *anyopaque, key: []const u8, bytes: []const u8) anyerror!void {
        const m = of(ctx);
        try m.objects.put(m.a, try m.a.dupe(u8, key), try m.a.dupe(u8, bytes));
    }

    fn putReplace(_: *anyopaque, _: []const u8, _: []const u8, _: graph.object_store.Tag) anyerror!void {
        return error.Unsupported;
    }

    /// Stores the record `bytes` under `trees/<its digest>` and returns the digest.
    pub fn putRecord(m: *MemStore, bytes: []const u8) !Digest {
        const d = tstr.digestOf(bytes);
        const key = tstr.keyOf(d);
        try m.store().put_create_only(&key, bytes);
        return d;
    }

    /// The keys read, sorted.
    pub fn sortedGets(m: *MemStore) ![]const []const u8 {
        const keys = try m.a.dupe([]const u8, m.gets.items);
        std.mem.sort([]const u8, keys, {}, struct {
            fn less(_: void, x: []const u8, y: []const u8) bool {
                return std.mem.order(u8, x, y) == .lt;
            }
        }.less);
        return keys;
    }
};

/// A child of a record being written.
pub const Kid = union(enum) {
    file: struct { name: []const u8, mode: tstr.Mode, size: u64, sha256: Digest },
    dir: struct { name: []const u8, digest: Digest },
    symlink: struct { name: []const u8, target: []const u8 },
};

/// The canonical bytes of the record of a directory of `mode` with `kids`, which the caller hands sorted by name.
pub fn record(a: Allocator, mode: tstr.Mode, kids: []const Kid) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(a, "TSTR\x01");
    try be16(a, &out, mode);
    try uvarint(a, &out, kids.len);
    for (kids) |k| switch (k) {
        .file => |f| {
            try out.append(a, 1);
            try text(a, &out, f.name);
            try be16(a, &out, f.mode);
            try uvarint(a, &out, f.size);
            try out.appendSlice(a, &f.sha256);
        },
        .dir => |d| {
            try out.append(a, 2);
            try text(a, &out, d.name);
            try out.appendSlice(a, &d.digest);
        },
        .symlink => |l| {
            try out.append(a, 3);
            try text(a, &out, l.name);
            try text(a, &out, l.target);
        },
    };
    return out.items;
}

fn be16(a: Allocator, out: *std.ArrayList(u8), v: u16) !void {
    var b: [2]u8 = undefined;
    std.mem.writeInt(u16, &b, v, .big);
    try out.appendSlice(a, &b);
}

pub fn uvarint(a: Allocator, out: *std.ArrayList(u8), value: u64) !void {
    var v = value;
    while (v >= 0x80) : (v >>= 7) try out.append(a, @as(u8, @truncate(v)) | 0x80);
    try out.append(a, @truncate(v));
}

fn text(a: Allocator, out: *std.ArrayList(u8), t: []const u8) !void {
    try uvarint(a, out, t.len);
    try out.appendSlice(a, t);
}

/// 32 bytes of `b`.
pub fn fill(b: u8) Digest {
    return [_]u8{b} ** 32;
}

pub fn file(name: []const u8, mode: tstr.Mode, content: []const u8) Kid {
    return .{ .file = .{ .name = name, .mode = mode, .size = content.len, .sha256 = tstr.digestOf(content) } };
}

pub fn dir(name: []const u8, digest: Digest) Kid {
    return .{ .dir = .{ .name = name, .digest = digest } };
}

pub fn link(name: []const u8, target: []const u8) Kid {
    return .{ .symlink = .{ .name = name, .target = target } };
}

/// One entry of a version 2 list, read back field by field, with its path made from its parents' names.
pub const Row = struct { path: []const u8, kind: u4, mode: u12, x: u32, a: u64, b: u64, sha256: Digest };

/// The entries of the list `bytes`, in the order of the object. Only for lists `encode` wrote.
pub fn rows(a: Allocator, bytes: []const u8) ![]Row {
    const entries_at = std.mem.readInt(u32, bytes[16..20], .little);
    const count = std.mem.readInt(u32, bytes[20..24], .little);
    const digests_at = std.mem.readInt(u32, bytes[24..28], .little);
    const names_at = std.mem.readInt(u32, bytes[48..52], .little);
    const out = try a.alloc(Row, count);
    for (out, 0..) |*r, i| {
        const rec = bytes[entries_at + 32 * i ..][0..32];
        const parent = std.mem.readInt(u32, rec[0..4], .little);
        const name_at = names_at + std.mem.readInt(u32, rec[4..8], .little);
        const name = bytes[name_at..][0..rec[14]];
        const km = std.mem.readInt(u16, rec[12..14], .little);
        r.* = .{
            .path = if (i == 0) "" else if (parent == 0) name else try std.fmt.allocPrint(a, "{s}/{s}", .{ out[parent].path, name }),
            .kind = @intCast(km >> 12),
            .mode = @truncate(km),
            .x = std.mem.readInt(u32, rec[8..12], .little),
            .a = std.mem.readInt(u64, rec[16..24], .little),
            .b = std.mem.readInt(u64, rec[24..32], .little),
            .sha256 = bytes[digests_at + 32 * i ..][0..32].*,
        };
    }
    return out;
}

/// The paths of `rows`, sorted, the root left out.
pub fn paths(a: Allocator, all: []const Row) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    for (all[1..]) |r| try out.append(a, r.path);
    std.mem.sort([]const u8, out.items, {}, struct {
        fn less(_: void, x: []const u8, y: []const u8) bool {
            return std.mem.order(u8, x, y) == .lt;
        }
    }.less);
    return out.items;
}

/// The row of `path`.
pub fn row(all: []const Row, path: []const u8) ?Row {
    for (all) |r| if (std.mem.eql(u8, r.path, path)) return r;
    return null;
}

/// Runs `ctx.run(allocator)` with its allocator failing at the first allocation, then the second, and so on until a run makes no allocation
/// that fails: each failing run must give `error.OutOfMemory`, and the last must succeed. The allocator is an arena's, so nothing is freed.
pub fn everyAllocationFails(ctx: anytype) !void {
    var index: usize = 0;
    while (true) : (index += 1) {
        var backing = std.heap.ArenaAllocator.init(std.testing.allocator);
        defer backing.deinit();
        var failing = std.testing.FailingAllocator.init(backing.allocator(), .{ .fail_index = index });
        ctx.run(failing.allocator()) catch |e| {
            try std.testing.expect(e == error.OutOfMemory);
            try std.testing.expect(failing.has_induced_failure);
            continue;
        };
        try std.testing.expect(!failing.has_induced_failure);
        return;
    }
}
