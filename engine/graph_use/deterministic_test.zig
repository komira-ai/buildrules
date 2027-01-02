//! The graph of a checkout does not depend on how the run got to it: two runs write the same objects, byte for byte, whatever order the files
//! were made in, with and without table `configured`, and a delta does the same.

const std = @import("std");
const Allocator = std.mem.Allocator;
const bg = @import("buck2_graph");
const query = @import("query");
const kit = @import("kit_test.zig");
const produce = @import("produce.zig");
const t = std.testing;

/// Passes when the stores hold the same objects, key and bytes each.
fn expectSameObjects(x: *const query.write_graph.MemoryStore, y: *const query.write_graph.MemoryStore) !void {
    try t.expectEqual(x.objects.count(), y.objects.count());
    try t.expect(x.objects.count() > 0);
    for (x.objects.keys(), x.objects.values()) |key, value| {
        const other = y.objects.get(key) orelse {
            std.debug.print("the second store holds no object `{s}`\n", .{key});
            return error.TestUnexpectedResult;
        };
        try t.expectEqualSlices(u8, value, other);
    }
}

/// The objects a full run over `files` writes at trunk 1.
fn objectsOf(a: Allocator, files: []const kit.File, cfg: ?produce.Configure) !query.write_graph.MemoryStore {
    var store: query.write_graph.MemoryStore = .{ .a = a };
    var f: kit.Fixture = undefined;
    try f.init(a, files);
    _ = try kit.writeFull(a, &f, store.store(), "main", 1, cfg);
    return store;
}

fn reversed(a: Allocator, files: []const kit.File) ![]const kit.File {
    const out = try a.dupe(kit.File, files);
    std.mem.reverse(kit.File, out);
    return out;
}

test "deterministic: two full runs write the same objects, whatever order the checkout's files were made in" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const files = try kit.world(a);
    for ([_]?produce.Configure{ null, kit.configure }) |cfg| {
        const first = try objectsOf(a, files, cfg);
        const second = try objectsOf(a, files, cfg);
        try expectSameObjects(&first, &second);
        const backwards = try objectsOf(a, try reversed(a, files), cfg);
        try expectSameObjects(&first, &backwards);
    }
}

test "deterministic: a run with another allocator for its sessions writes the same objects" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const files = try kit.world(a);
    const first = try objectsOf(a, files, kit.configure);
    var store: query.write_graph.MemoryStore = .{ .a = a };
    var f: kit.Fixture = undefined;
    try f.init(a, files);
    var why: []const u8 = "";
    // The sessions of the packages are in an arena of their own, the graph in another: where the memory is does not matter.
    var sessions = std.heap.ArenaAllocator.init(t.allocator);
    defer sessions.deinit();
    var made = try produce.full(a, f.options(sessions.allocator(), kit.configure), &why);
    defer made.graph.deinit();
    _ = try bg.from_buck2.writeBase(t.allocator, store.store(), "main", 1, &made.graph);
    try expectSameObjects(&first, &store);
}

test "deterministic: two deltas on one base write the same objects, and the edits' order does not matter" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const before = try kit.world(a);
    var after = try kit.replacing(a, before, "p/BUCK", try std.mem.concat(a, u8, &.{ kit.p_build, "lib(name = \"more\", deps = [\":lib\"], visibility = [\"PUBLIC\"])\n" }));
    after = try kit.adding(a, after, "n/BUCK", "load(\"//:defs.bzl\", \"lib\")\nlib(name = \"fresh\", deps = [\"//p:more\"])\n");
    after = try kit.replacing(a, after, "p/base.c", "int bass;\n");
    const forward = [_][]const u8{ "p/BUCK", "n/BUCK", "p/base.c" };
    const backward = [_][]const u8{ "p/base.c", "n/BUCK", "p/BUCK", "p/BUCK" };
    var stores: [2]query.write_graph.MemoryStore = .{ .{ .a = a }, .{ .a = a } };
    for (&stores, [_][]const []const u8{ &forward, &backward }) |*store, edited| {
        var old: kit.Fixture = undefined;
        try old.init(a, before);
        const first = try kit.writeFull(a, &old, store.store(), "main", 1, kit.configure);
        var new: kit.Fixture = undefined;
        try new.init(a, after);
        _ = try kit.writeDelta(a, &new, store.store(), "main", 2, first.digest, edited, kit.configure);
    }
    try expectSameObjects(&stores[0], &stores[1]);
}
