//! `MemoryStore` (write_graph.zig), the object store held in memory that a graph is written to and read back from: each of the four
//! operations and each refusal; and `write` with each of its allocations refused. What `write` writes is held by stored_graph_test.zig (a
//! `Stored` view answering as a `Memory` one).

const std = @import("std");
const bg = @import("buck2_graph");
const wg = @import("write_graph.zig");
const fx = @import("fixture_kit_test.zig");
const gs = bg.graph;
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
    const base: ?gs.Digest = if (delta) try wg.write(backing.allocator(), ms.store(), "main", fx.packages[0..2], &fx.resolver, 1, null, null) else null;
    var failing = std.testing.FailingAllocator.init(backing.allocator(), .{ .fail_index = fail_index });
    const trunk: u64 = if (delta) 2 else 1;
    if (wg.write(failing.allocator(), ms.store(), "main", &fx.packages, &fx.resolver, trunk, base, null)) |_| {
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
            if (wg.rows(backing.allocator(), failing.allocator(), &fx.packages, &fx.resolver, kinds)) |g| {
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
