//! graph_errors_propagate: every failure under the manifest, head and reader code reaches the caller as that error, with nothing leaked: a
//! writer with no room at each write of the encoding, an allocation failure at each allocation (std.testing.checkAllAllocationFailures), and a
//! store failure at each store call of an open, a point read and a scan. Red if an error is swallowed or turned into an answer.
const std = @import("std");
const Allocator = std.mem.Allocator;
const mf = @import("manifest.zig");
const hd = @import("head.zig");
const R = @import("reader.zig");
const os = @import("object_store.zig");
const G = @import("graph_testkit.zig");
const t = std.testing;

const two_names = [_]mf.SchemaEntry{ .{ .table = "deps", .version = 1 }, .{ .table = "targets", .version = 7 } };

fn ref(name: []const u8, kind: mf.TableKind) mf.TableRef {
    return .{ .name = name, .level = 2, .key = "cas/l/t", .sha256 = @splat(0x5a), .size = 77, .first_key = "\x00\x01", .last_key = "\xff", .kind = kind };
}

const with_parents = mf.Manifest{
    .trunk = 12,
    .parent_trunk = 11,
    .parent_manifest = @splat(0x0f),
    .tables = &.{ ref("deps", .delta), ref("deps", .base), ref("targets", .base) },
    .schema = &two_names,
};
const without_parents = mf.Manifest{ .trunk = 1, .tables = &.{ref("deps", .base)}, .schema = &two_names };

test "graph_errors_propagate: the encoding fails at each write that has no room" {
    for ([_]*const mf.Manifest{ &with_parents, &without_parents }) |m| {
        const full = try mf.encode(t.allocator, m);
        defer t.allocator.free(full);
        for (0..full.len) |n| {
            const buf = try t.allocator.alloc(u8, n);
            defer t.allocator.free(buf);
            var w = std.Io.Writer.fixed(buf);
            try t.expectError(error.WriteFailed, mf.encodeTo(m, &w));
        }
        var exact: [1024]u8 = undefined;
        var w = std.Io.Writer.fixed(exact[0..full.len]);
        try mf.encodeTo(m, &w);
        try t.expectEqualStrings(full, w.buffered());
    }
}

fn encodeDecode(gpa: Allocator) !void {
    const bytes = try mf.encode(gpa, &with_parents);
    defer gpa.free(bytes);
    var d = try mf.decode(gpa, bytes);
    defer d.deinit();
    _ = try hd.decode(gpa, "{\"manifest\":\"" ++ "ab" ** 32 ++ "\",\"trunk\":3,\"v\":1}");
}

test "graph_errors_propagate: an allocation failure in encode or decode is OutOfMemory" {
    try t.checkAllAllocationFailures(t.allocator, encodeDecode, .{});
}

const Graph = struct {
    arena: std.heap.ArenaAllocator,
    ms: G.MemStore = .{},
    digest: mf.Digest = undefined,

    /// A layer of `deps` over a base of three data blocks, and the head at their manifest.
    fn init(g: *Graph) !void {
        g.* = .{ .arena = std.heap.ArenaAllocator.init(t.allocator) };
        const a = g.arena.allocator();
        const st = g.ms.store();
        // One entry per data block, so a scan reads the store again as it goes.
        const base = try G.putTableOpts(a, st, "deps", .base, 1, &.{
            .{ .key = "k1", .value = "\x00a1" },
            .{ .key = "k2", .value = "\x00a2" },
            .{ .key = "k3", .value = "\x00a3" },
        }, .{ .block_size = 1 });
        const delta = try G.putTable(a, st, "deps", .delta, 0, &.{
            .{ .key = "k2", .value = "\x00b2" },
            .{ .key = "k3", .value = "\xff" },
        });
        const schema = [_]mf.SchemaEntry{.{ .table = "deps", .version = 1 }};
        g.digest = try mf.put(t.allocator, st, "main", &.{ .trunk = 1, .tables = &.{ delta, base }, .schema = &schema });
        _ = try hd.advance(t.allocator, st, "main", .{ .trunk = 1, .manifest = g.digest });
        g.ms.read_only = true;
    }

    fn deinit(g: *Graph) void {
        g.ms.deinit();
        g.arena.deinit();
    }
};

/// Open at the head, a point read through both layers (unless `scan_only`), a scan of both; the number of rows seen. With `scan_only` the scan
/// opens both tables itself, so a failure can come after it has started on the first.
fn readAll(gpa: Allocator, st: os.ObjectStore, at: R.At, scan_only: bool) !usize {
    var r = try R.GraphReader.open(gpa, st, "main", at);
    defer r.deinit();
    if (!scan_only) _ = try r.get("deps", "k1");
    var s = try r.scan("deps", "", null);
    defer s.deinit();
    var n: usize = 0;
    while (try s.next()) |_| n += 1;
    return n;
}

fn readAllOom(gpa: Allocator, st: os.ObjectStore, at: R.At, scan_only: bool) !void {
    try t.expectEqual(@as(usize, 2), try readAll(gpa, st, at, scan_only));
}

test "graph_errors_propagate: an allocation failure anywhere in open, get or scan is OutOfMemory" {
    var g: Graph = undefined;
    try g.init();
    defer g.deinit();
    for ([_]bool{ false, true }) |scan_only| {
        try t.checkAllAllocationFailures(t.allocator, readAllOom, .{ g.ms.store(), @as(R.At, .head), scan_only });
        try t.checkAllAllocationFailures(t.allocator, readAllOom, .{ g.ms.store(), R.At{ .manifest = g.digest }, scan_only });
    }
}

/// The number of store calls of `readAll` that, failed one at a time, fail it; each failure reaches the caller as the store's error.
fn storeFailures(g: *Graph, scan_only: bool) !usize {
    var failed: usize = 0;
    var k: usize = 1;
    while (true) : (k += 1) {
        g.ms.calls = 0;
        g.ms.fail_at = k;
        if (readAll(t.allocator, g.ms.store(), .head, scan_only)) |n| {
            try t.expectEqual(@as(usize, 2), n);
            return failed;
        } else |e| {
            try t.expectEqual(error.InjectedStoreFailure, e);
            failed += 1;
        }
    }
}

test "graph_errors_propagate: a store failure at each call of open, get and scan reaches the caller" {
    var g: Graph = undefined;
    try g.init();
    defer g.deinit();
    // The head, the manifest, both tables' footer and index, the get's one block (k1 is below the delta's range), the scan's first block in
    // each, and the base's next two blocks as the scan goes on.
    try t.expectEqual(@as(usize, 2 + 4 + 1 + 2 + 2), try storeFailures(&g, false));
    // The same without the get: the scan opens the delta, then fails opening the base, and lets go of what it opened.
    try t.expectEqual(@as(usize, 2 + 4 + 2 + 2), try storeFailures(&g, true));
}

fn advanceOom(gpa: Allocator) !void {
    var ms: G.MemStore = .{};
    defer ms.deinit();
    _ = try hd.advance(gpa, ms.store(), "main", .{ .trunk = 1, .manifest = @splat(1) });
    _ = try hd.advance(gpa, ms.store(), "main", .{ .trunk = 2, .manifest = @splat(2) });
    var cache: hd.HeadCache = .{};
    _ = try cache.get(gpa, ms.store(), "main");
    _ = try mf.put(gpa, ms.store(), "main", &without_parents);
}

test "graph_errors_propagate: an allocation failure in advance, the cache or a manifest put is OutOfMemory" {
    try t.checkAllAllocationFailures(t.allocator, advanceOom, .{});
}

test "graph_errors_propagate: a store failure in a manifest put or read reaches the caller" {
    var ms: G.MemStore = .{};
    defer ms.deinit();
    ms.fail_at = 1;
    try t.expectError(error.InjectedStoreFailure, mf.put(t.allocator, ms.store(), "main", &without_parents));
    ms.calls = 0;
    try t.expectError(error.InjectedStoreFailure, mf.read(t.allocator, ms.store(), "main", @splat(0)));
}
