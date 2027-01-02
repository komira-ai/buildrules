//! Shared helpers of the graph diff tests: a graph of chosen targets, edges and files written to a store as a space's base set, with the rows
//! of the three compared tables made as a producer makes them (keys are h64s, values the encodings of graph_tables.zig), and rows written as
//! they are for the bytes a producer never makes.
const std = @import("std");
const Allocator = std.mem.Allocator;
const os = @import("object_store.zig");
const fb = @import("from_buck2.zig");
const gt = @import("graph_tables.zig");
const keys = @import("keys.zig");
const table = @import("table.zig");
const Bulk = @import("bulk.zig").Bulk;

/// A dependency, by the labels of its two ends.
pub const Edge = struct { src: []const u8, dst: []const u8 };

/// The rows of one space. `edges` null: one edge for each dependency of each target; `extra_edges` are written besides. The `raw_*` rows are
/// written as they are (their keys and values), besides the rows made of the others.
pub const Graph = struct {
    targets: []const gt.Target = &.{},
    edges: ?[]const Edge = null,
    extra_edges: []const Edge = &.{},
    files: []const gt.File = &.{},
    raw_targets: []const table.Entry = &.{},
    raw_edges: []const table.Entry = &.{},
    raw_files: []const table.Entry = &.{},
};

fn lessKey(_: void, x: table.Entry, y: table.Entry) bool {
    return std.mem.lessThan(u8, x.key, y.key);
}

fn edgeRow(a: Allocator, e: Edge) !table.Entry {
    const key = gt.edgeKey(gt.edge_dep, keys.h64(e.src), keys.h64(e.dst));
    return .{ .key = try a.dupe(u8, &key), .value = try gt.encodeEdge(a, e.dst) };
}

/// Writes `g` as the base set of trunk 1 of `space` in `store`, and moves the head of `space` to it.
pub fn write(gpa: Allocator, store: os.ObjectStore, space: []const u8, g: Graph) !void {
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var targets: std.ArrayList(table.Entry) = .empty;
    var edges: std.ArrayList(table.Entry) = .empty;
    var files: std.ArrayList(table.Entry) = .empty;
    const none: std.ArrayList(table.Entry) = .empty;
    for (g.targets) |x| {
        try targets.append(a, .{ .key = try a.dupe(u8, &keys.h64(x.label)), .value = try gt.encodeTarget(a, x) });
        if (g.edges == null) {
            for (x.deps) |d| try edges.append(a, try edgeRow(a, .{ .src = x.label, .dst = d }));
        }
    }
    for (g.edges orelse &.{}) |e| try edges.append(a, try edgeRow(a, e));
    for (g.extra_edges) |e| try edges.append(a, try edgeRow(a, e));
    for (g.files) |f| try files.append(a, .{ .key = try a.dupe(u8, &keys.h64(f.path)), .value = try gt.encodeFile(a, f) });
    try targets.appendSlice(a, g.raw_targets);
    try edges.appendSlice(a, g.raw_edges);
    try files.appendSlice(a, g.raw_files);
    for ([_]*std.ArrayList(table.Entry){ &targets, &edges, &files }) |list| std.mem.sort(table.Entry, list.items, {}, lessKey);
    // The order of graph_tables.zig `names`: attrs, edges, edges_rev, files, targets.
    const built = fb.Graph{ .arena = Bulk.init(gpa), .rows = .{ none.items, edges.items, none.items, files.items, targets.items } };
    _ = try fb.writeBase(gpa, store, space, 1, &built);
}
