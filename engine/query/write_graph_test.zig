//! `MemoryStore` (write_graph.zig), the object store held in memory that a graph is written to and read back from: each of the four
//! operations and each refusal. What `write` writes is held by stored_graph_test.zig (a `Stored` view answering as a `Memory` one).

const std = @import("std");
const bg = @import("buck2_graph");
const wg = @import("write_graph.zig");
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
