//! `MemoryStore` (write_graph.zig), the object store held in memory that a graph is written to and read back from: each of the four
//! operations and each refusal; `nodeOf` and `packageOf`, the rows of one node and one package; the `files` rows `rows` makes; and `rows` and
//! `write` with each of their allocations refused. What `write` writes is held by stored_graph_test.zig (a `Stored` view answering as a
//! `Memory` one).

const std = @import("std");
const bg = @import("buck2_graph");
const query = @import("query.zig");
const wg = @import("write_graph.zig");
const fx = @import("fixture_kit_test.zig");
const gs = bg.graph;
const gt = bg.tables;
const at = bg.attrs;
const h64 = gs.table.keys.h64;
const t = std.testing;

test "MemoryStore: a create-only put refuses a key that holds an object, a read gives back what was put" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var ms: wg.MemoryStore = .{ .a = arena.allocator() };
    const s = ms.store();
    try t.expectError(error.NotFound, s.get(arena.allocator(), "k"));
    try s.put_create_only("k", "first");
    try t.expectError(error.Exists, s.put_create_only("k", "second"));
    try t.expectEqualStrings("first", try s.get(arena.allocator(), "k"));
}

test "MemoryStore: a replace needs the key to hold an object whose tag it names" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var ms: wg.MemoryStore = .{ .a = arena.allocator() };
    const s = ms.store();
    try t.expectError(error.NotFound, s.put_replace("k", "x", gs.object_store.tagOf("")));
    try s.put_create_only("k", "old");
    try t.expectError(error.Conflict, s.put_replace("k", "new", gs.object_store.tagOf("other")));
    try s.put_replace("k", "new", gs.object_store.tagOf("old"));
    try t.expectEqualStrings("new", try s.get(arena.allocator(), "k"));
}

test "MemoryStore: a range read gives the bytes of a range inside the object, and refuses one that ends past it" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var ms: wg.MemoryStore = .{ .a = arena.allocator() };
    const s = ms.store();
    try s.put_create_only("k", "abcdef");
    var out: [3]u8 = undefined;
    try s.get_range("k", 2, &out);
    try t.expectEqualStrings("cde", &out);
    try s.get_range("k", 3, &out);
    try t.expectEqualStrings("def", &out);
    try t.expectError(error.ShortRead, s.get_range("k", 4, &out));
    try t.expectError(error.ShortRead, s.get_range("k", std.math.maxInt(u64), &out));
    try t.expectError(error.NotFound, s.get_range("missing", 0, &out));
}

test "MemoryStore: a put whose copy cannot be allocated is OutOfMemory, and the store holds what it held" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    for (0..2) |i| {
        var failing = std.testing.FailingAllocator.init(arena.allocator(), .{ .fail_index = i });
        var ms: wg.MemoryStore = .{ .a = failing.allocator() };
        const s = ms.store();
        try t.expectError(error.OutOfMemory, s.put_create_only("k", "v"));
        try t.expectError(error.NotFound, s.get(arena.allocator(), "k"));
    }
    for (0..2) |i| {
        var ms: wg.MemoryStore = .{ .a = arena.allocator() };
        const s = ms.store();
        try s.put_create_only("k", "old");
        var failing = std.testing.FailingAllocator.init(arena.allocator(), .{ .fail_index = i });
        ms.a = failing.allocator();
        try t.expectError(error.OutOfMemory, s.put_replace("k", "new", gs.object_store.tagOf("old")));
        try t.expectEqualStrings("old", try s.get(arena.allocator(), "k"));
    }
}

/// Writes the fixture's graph with every allocation from the `fail_index`th on refused: as a base set, or (`delta`) as a delta on a base
/// set written first with nothing refused. Answers whether the write succeeded, and expects a write that failed to have met a refusal.
fn writeRefusing(fail_index: usize, delta: bool) !bool {
    var backing = std.heap.ArenaAllocator.init(t.allocator);
    defer backing.deinit();
    var ms: wg.MemoryStore = .{ .a = backing.allocator() };
    const base: ?gs.Digest = if (delta) try wg.write(backing.allocator(), ms.store(), "main", fx.packages[0..2], &fx.resolver, 1, null) else null;
    var failing = std.testing.FailingAllocator.init(backing.allocator(), .{ .fail_index = fail_index });
    const trunk: u64 = if (delta) 2 else 1;
    if (wg.write(failing.allocator(), ms.store(), "main", &fx.packages, &fx.resolver, trunk, base)) |_| {
        try t.expect(!failing.has_induced_failure);
        return true;
    } else |_| {
        try t.expect(failing.has_induced_failure);
        return false;
    }
}

test "write_graph: each allocation of the rows and of a base or a delta refused in turn fails the write, and with none refused it is written" {
    for ([_]bool{ false, true }) |delta| {
        var i: usize = 0;
        while (!try writeRefusing(i, delta)) : (i += 1) {}
        try t.expect(i > 0);
    }
}

test "write_graph: each allocation of the rows refused in turn is OutOfMemory, the kinds of the dependencies kept or not" {
    for ([_]wg.Kinds{ .kept, .unknown }) |kinds| {
        var i: usize = 0;
        while (true) : (i += 1) {
            var backing = std.heap.ArenaAllocator.init(t.allocator);
            defer backing.deinit();
            var failing = std.testing.FailingAllocator.init(backing.allocator(), .{ .fail_index = i });
            if (wg.rows(failing.allocator(), failing.allocator(), &fx.packages, &fx.resolver, kinds)) |g| {
                try t.expect(!failing.has_induced_failure);
                try t.expect(g.rows[0].len > 0);
                break;
            } else |e| {
                try t.expectEqual(error.OutOfMemory, e);
                try t.expect(failing.has_induced_failure);
            }
        }
        try t.expect(i > 0);
    }
}

test "nodeOf: a node is its targets row and its attrs node row, an input of a cell the resolver does not know only in the node row" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const n = try wg.nodeOf(a, fx.odd[0], &fx.resolver, .unknown);
    try t.expectEqualStrings("root//odd:odd", n.target.label);
    try t.expectEqualStrings("odd_rule", n.target.kind);
    try t.expectEqualDeep(@as([]const []const u8, &.{"root//odd:gone"}), n.target.deps);
    try t.expectEqual(0, n.target.srcs.len);
    const node = try at.decodeNode(a, n.attrs);
    try t.expectEqualStrings("TARGETS", node.buildfile);
    try t.expectEqualDeep(@as([]const []const u8, &.{"gone//x"}), node.inputs);
    try t.expect(node.kinds == null);

    const lib = try wg.nodeOf(a, fx.lib[2], &fx.resolver, .kept);
    try t.expectEqualDeep(@as([]const []const u8, &.{ "lib/c.c", "lib/b.c" }), lib.target.srcs);
    const expected = try at.encodeNode(a, .{
        .label = "root//lib:c",
        .buildfile = "BUCK",
        .kinds = .{ .target = &.{}, .exec = &.{}, .toolchain = &.{} },
        .inputs = &.{ "root//lib/c.c", "root//lib/b.c" },
    });
    try t.expectEqualStrings(expected, lib.attrs);
}

test "nodeOf: the dependencies are as the node lists them, and the kinds of the dependencies are kept or left unknown" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const kept = try wg.nodeOf(a, fx.lib[0], &fx.resolver, .kept);
    const unknown = try wg.nodeOf(a, fx.lib[0], &fx.resolver, .unknown);
    try t.expectEqualDeep(@as([]const []const u8, &.{"root//lib:c"}), kept.target.deps);
    const k = (try at.decodeNode(a, kept.attrs)).kinds.?;
    try t.expectEqual(0, k.target.len);
    try t.expectEqualDeep(@as([]const []const u8, &.{"root//lib:c"}), k.exec);
    try t.expectEqualDeep(@as([]const []const u8, &.{"root//lib:b"}), k.toolchain);
    try t.expect((try at.decodeNode(a, unknown.attrs)).kinds == null);
}

test "packageOf: the package row names the directory and its targets in the order the build file declares them" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const p = try wg.packageOf(a, fx.packages[1]);
    try t.expectEqualStrings("root//app", p.package);
    try t.expectEqualStrings(try at.encodePackage(a, .{ .cell = "root", .path = "app", .names = &.{ "bin", "test" } }), p.value);
    const other = try wg.packageOf(a, fx.packages[6]);
    try t.expectEqualStrings("other//pkg", other.package);
    const empty = try wg.packageOf(a, fx.packages[4]);
    try t.expectEqualStrings(try at.encodePackage(a, .{ .cell = "root", .path = "empty" }), empty.value);
}

test "packageOf and nodeOf: each allocation refused in turn is OutOfMemory" {
    var i: usize = 0;
    while (true) : (i += 1) {
        var backing = std.heap.ArenaAllocator.init(t.allocator);
        defer backing.deinit();
        var failing = std.testing.FailingAllocator.init(backing.allocator(), .{ .fail_index = i });
        const a = failing.allocator();
        const refused = blk: {
            _ = wg.packageOf(a, fx.packages[1]) catch |e| break :blk try expectRefused(e, &failing);
            for (fx.app) |n| _ = wg.nodeOf(a, n, &fx.resolver, .kept) catch |e| break :blk try expectRefused(e, &failing);
            _ = wg.nodeOf(a, fx.odd[0], &fx.resolver, .unknown) catch |e| break :blk try expectRefused(e, &failing);
            break :blk false;
        };
        if (!refused) {
            try t.expect(!failing.has_induced_failure);
            break;
        }
    }
    try t.expect(i > 0);
}

fn expectRefused(e: anyerror, failing: *std.testing.FailingAllocator) !bool {
    try t.expectEqual(error.OutOfMemory, e);
    try t.expect(failing.has_induced_failure);
    return true;
}

test "rows: a source below a directory a target names has that target among its owners, and a file has no digest" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const nodes = [_]query.graph.Node{
        .{ .label = fx.label("d", "dir"), .rule_type = "filegroup", .buildfile = "BUCK", .inputs = &.{.{ .cell = "root", .path = "d/src" }} },
        .{ .label = fx.label("d", "file"), .rule_type = "filegroup", .buildfile = "BUCK", .inputs = &.{.{ .cell = "root", .path = "d/src/x.c" }} },
    };
    const packages = [_]query.memory.Package{.{ .dir = .{ .cell = "root", .path = "d" }, .nodes = &nodes }};
    var g = try wg.rows(t.allocator, a, &packages, &fx.resolver, .kept);
    defer g.deinit();
    try t.expectEqual(2, g.of(.files).len);
    const file = try gt.decodeFile(a, rowOf(g.of(.files), &h64("d/src/x.c")));
    try t.expectEqualStrings("d/src/x.c", file.path);
    try t.expectEqualDeep(@as([]const []const u8, &.{ "root//d:dir", "root//d:file" }), file.owners);
    try t.expectEqual(gt.FileState.file, file.state);
    try t.expectEqualSlices(u8, &@as([32]u8, @splat(0)), &file.sha256);
    const dir = try gt.decodeFile(a, rowOf(g.of(.files), &h64("d/src")));
    try t.expectEqualDeep(@as([]const []const u8, &.{"root//d:dir"}), dir.owners);
}

test "rows: the rows of a package are its nodes' rows and its package row, the same the functions give" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var g = try wg.rows(t.allocator, a, &fx.packages, &fx.resolver, .kept);
    defer g.deinit();
    for (fx.packages) |p| {
        const pkg = try wg.packageOf(a, p);
        const key = at.key(at.package_row, h64(pkg.package));
        try t.expectEqualStrings(pkg.value, rowOf(g.of(.attrs), &key));
        for (p.nodes) |n| {
            const node = try wg.nodeOf(a, n, &fx.resolver, .kept);
            try t.expectEqualStrings(node.attrs, rowOf(g.of(.attrs), &at.key(at.node_row, h64(node.target.label))));
        }
    }
}

fn rowOf(entries: []const gs.table.Entry, key: []const u8) []const u8 {
    for (entries) |e| if (std.mem.eql(u8, e.key, key)) return e.value;
    unreachable;
}
