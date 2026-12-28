//! The packages of a graph held in memory (memory.zig's `Package`s) written as the build graph tables of an object store
//! (graphstore/docs/build-graph-tables.md), through graphstore's producer (`from_buck2.writeBase` and `writeDelta`): the rows a producer
//! writes for an evaluated graph, so a `Stored` view of the store and a `Memory` view of the packages hold the same graph. And `MemoryStore`,
//! an object store held in memory.
//!
//! The rows of a node: its `targets` row (label, rule type, dependencies and source paths, sorted), one `edges` and one `edges_rev` row
//! per dependency, its node row in `attrs` (everything a `Node` holds, the kinds of its dependencies kept or left unknown: `Kinds`), and
//! per package a package row in `attrs` (its targets in its order); per source path, a `files` row naming its owners (no digest: the
//! content of a file is not read here).

const std = @import("std");
const labels = @import("labels");
const bg = @import("buck2_graph");
const graph = @import("graph.zig");
const memory = @import("memory.zig");
const Allocator = std.mem.Allocator;
const Value = graph.Value;
const gs = bg.graph;
const gt = bg.tables;
const at = bg.attrs;
const fb = bg.from_buck2;
const h64 = gs.table.keys.h64;

/// An object store held in memory, its keys and objects in an arena that outlives it (a replaced object is not freed): the four operations
/// of graphstore's `ObjectStore`, a create-only put refusing a key that holds an object (`error.Exists`), a replace refusing a missing key
/// (`error.NotFound`) or a stale tag (`error.Conflict`), and a range read refusing a range that does not end inside the object
/// (`error.ShortRead`).
pub const MemoryStore = struct {
    a: Allocator,
    objects: std.StringArrayHashMapUnmanaged([]const u8) = .empty,

    pub fn store(s: *MemoryStore) gs.ObjectStore {
        return .{ .ctx = s, .vtable = &vtable };
    }

    const vtable = gs.ObjectStore.VTable{ .get = get, .get_range = getRange, .put_create_only = putCreateOnly, .put_replace = putReplace };

    fn cast(ctx: *anyopaque) *MemoryStore {
        return @ptrCast(@alignCast(ctx));
    }

    fn read(s: *MemoryStore, key: []const u8) error{NotFound}![]const u8 {
        return s.objects.get(key) orelse error.NotFound;
    }

    fn get(ctx: *anyopaque, gpa: Allocator, key: []const u8) anyerror![]u8 {
        return gpa.dupe(u8, try cast(ctx).read(key));
    }

    fn getRange(ctx: *anyopaque, key: []const u8, offset: u64, out: []u8) anyerror!void {
        const v = try cast(ctx).read(key);
        if (offset +| out.len > v.len) return error.ShortRead;
        @memcpy(out, v[@intCast(offset)..][0..out.len]);
    }

    /// Stores a copy of `bytes` under `key`, replacing what is there.
    fn set(s: *MemoryStore, key: []const u8, bytes: []const u8) Allocator.Error!void {
        const value = try s.a.dupe(u8, bytes);
        try s.objects.put(s.a, try s.a.dupe(u8, key), value);
    }

    fn putCreateOnly(ctx: *anyopaque, key: []const u8, bytes: []const u8) anyerror!void {
        const s = cast(ctx);
        if (s.objects.contains(key)) return error.Exists;
        try s.set(key, bytes);
    }

    fn putReplace(ctx: *anyopaque, key: []const u8, bytes: []const u8, if_match: gs.object_store.Tag) anyerror!void {
        const s = cast(ctx);
        const cur = try s.read(key);
        if (!std.mem.eql(u8, &gs.object_store.tagOf(cur), &if_match)) return error.Conflict;
        try s.set(key, bytes);
    }
};

/// The stored form of a query value.
pub fn storedValue(a: Allocator, v: Value) Allocator.Error!at.Value {
    return switch (v) {
        .none => .none,
        .bool => |b| .{ .bool = b },
        .int => |n| .{ .int = n },
        .string => |s| .{ .string = s },
        .text => |s| .{ .text = s },
        .select_fail => |s| .{ .select_fail = s },
        .select_incompatible => |s| .{ .select_incompatible = s },
        .list => |items| .{ .list = try storedValues(a, items) },
        .tuple => |items| .{ .tuple = try storedValues(a, items) },
        .concat => |items| .{ .concat = try storedValues(a, items) },
        .dict => |entries| blk: {
            const out = try a.alloc(at.Entry, entries.len);
            for (entries, out) |x, *y| y.* = .{ .key = try storedValue(a, x.key), .value = try storedValue(a, x.value) };
            break :blk .{ .dict = out };
        },
        .select => |s| blk: {
            const out = try a.alloc(at.Condition, s.entries.len);
            for (s.entries, out) |x, *y| y.* = .{ .key = x.key, .value = try storedValue(a, x.value) };
            var default: ?*const at.Value = null;
            if (s.default) |d| {
                const p = try a.create(at.Value);
                p.* = try storedValue(a, d.*);
                default = p;
            }
            break :blk .{ .select = .{ .entries = out, .default = default } };
        },
    };
}

fn storedValues(a: Allocator, items: []const Value) Allocator.Error![]const at.Value {
    const out = try a.alloc(at.Value, items.len);
    for (items, out) |x, *y| y.* = try storedValue(a, x);
    return out;
}

fn texts(a: Allocator, ls: []const graph.Id) Allocator.Error![]const []const u8 {
    const out = try a.alloc([]const u8, ls.len);
    for (ls, out) |l, *s| s.* = try l.text(a);
    return out;
}

fn lessStr(_: void, x: []const u8, y: []const u8) bool {
    return std.mem.lessThan(u8, x, y);
}

/// `items` sorted, each once.
fn sortUnique(a: Allocator, items: []const []const u8) Allocator.Error![]const []const u8 {
    const out = try a.dupe([]const u8, items);
    std.mem.sort([]const u8, out, {}, lessStr);
    var n: usize = 0;
    for (out) |s| {
        if (n > 0 and std.mem.eql(u8, out[n - 1], s)) continue;
        out[n] = s;
        n += 1;
    }
    return out[0..n];
}

fn lessEntry(_: void, x: gs.table.Entry, y: gs.table.Entry) bool {
    return std.mem.lessThan(u8, x.key, y.key);
}

/// What `write` stores of a node: everything, or the node with no kinds of dependencies (as graphstore's producer writes a node from
/// Buck2's uquery output).
pub const Kinds = enum { kept, unknown };

/// The rows of the five tables for `packages`, allocated with `a` (an arena), sorted by key, as a producer's graph (the graph's own arena,
/// which holds nothing, from `gpa`). `resolver` gives the path of each input from the root of the repository (an input of a cell it does not
/// know has no `files` row).
pub fn rows(gpa: Allocator, a: Allocator, packages: []const memory.Package, resolver: *const labels.Resolver, kinds: Kinds) !fb.Graph {
    var tables: [gt.names.len]std.ArrayList(gs.table.Entry) = @splat(.empty);
    var owners: std.StringArrayHashMapUnmanaged(std.ArrayList([]const u8)) = .empty;
    for (packages) |p| {
        const names = try a.alloc([]const u8, p.nodes.len);
        for (p.nodes, names) |n, *name| name.* = n.label.name;
        const dir = try p.dir.text(a);
        const package = try at.encodePackage(a, .{ .cell = p.dir.cell, .path = p.dir.path, .names = names });
        try tables[@intFromEnum(gt.Id.attrs)].append(a, .{ .key = try a.dupe(u8, &at.key(at.package_row, h64(dir))), .value = package });
        for (p.nodes) |n| {
            const label = try n.label.text(a);
            const h = h64(label);
            var srcs: std.ArrayList([]const u8) = .empty;
            const inputs = try a.alloc([]const u8, n.inputs.len);
            for (n.inputs, inputs) |i, *s| {
                s.* = try i.text(a);
                var lf: labels.Failure = .{};
                const path = resolver.projectPath(a, i, &lf) catch continue;
                try srcs.append(a, path);
                const gop = try owners.getOrPut(a, path);
                if (!gop.found_existing) gop.value_ptr.* = .empty;
                try gop.value_ptr.append(a, label);
            }
            const attrs = try a.alloc(at.Attr, n.attrs.len);
            for (n.attrs, attrs) |x, *y| y.* = .{ .name = x.name, .value = try storedValue(a, x.value) };
            const node: at.Node = .{
                .label = label,
                .buildfile = n.buildfile,
                .deps = try texts(a, n.deps),
                .kinds = switch (kinds) {
                    .kept => .{ .target = try texts(a, n.target_deps), .exec = try texts(a, n.exec_deps), .toolchain = try texts(a, n.toolchain_deps) },
                    .unknown => null,
                },
                .configuration_deps = try texts(a, n.configuration_deps),
                .tests = try texts(a, n.tests),
                .inputs = inputs,
                .oncall = n.oncall,
                .tree_modifiers = if (n.tree_modifiers) |v| try storedValue(a, v) else null,
                .attrs = attrs,
            };
            try tables[@intFromEnum(gt.Id.attrs)].append(a, .{ .key = try a.dupe(u8, &at.key(at.node_row, h)), .value = try at.encodeNode(a, node) });
            const deps = try sortUnique(a, node.deps);
            const target: gt.Target = .{ .label = label, .kind = n.rule_type, .deps = deps, .srcs = try sortUnique(a, srcs.items) };
            try tables[@intFromEnum(gt.Id.targets)].append(a, .{ .key = try a.dupe(u8, &h), .value = try gt.encodeTarget(a, target) });
            for (deps) |d| {
                const dh = h64(d);
                try tables[@intFromEnum(gt.Id.edges)].append(a, .{ .key = try a.dupe(u8, &gt.edgeKey(gt.edge_dep, h, dh)), .value = try gt.encodeEdge(a, d) });
                try tables[@intFromEnum(gt.Id.edges_rev)].append(a, .{ .key = try a.dupe(u8, &gt.edgeKey(gt.edge_dep, dh, h)), .value = try gt.encodeEdge(a, label) });
            }
        }
    }
    for (owners.keys(), owners.values()) |path, by| {
        const f: gt.File = .{ .path = path, .owners = try sortUnique(a, by.items), .language = gt.language(path), .state = .file, .sha256 = @splat(0), .symbols = 0 };
        try tables[@intFromEnum(gt.Id.files)].append(a, .{ .key = try a.dupe(u8, &h64(path)), .value = try gt.encodeFile(a, f) });
    }
    var g: fb.Graph = .{ .arena = .init(gpa), .rows = undefined };
    for (&tables, &g.rows) |*r, *out| {
        std.mem.sort(gs.table.Entry, r.items, {}, lessEntry);
        out.* = r.items;
    }
    return g;
}

/// Writes `packages` to `store` in `space` as the base set of trunk `trunk` (`base` null) or as a delta on the manifest `base` for the trunk
/// after it, the kinds of the dependencies kept, and moves the head. With `configured`, the rows of table `configured` (sorted by key; a
/// producer that configures its targets makes them, engine/client's configured_rows.zig) are written too, and the table is listed. Returns
/// the manifest's digest; an error is the store's or the producer's (graphstore's `from_buck2`).
pub fn write(gpa: Allocator, store: gs.ObjectStore, space: []const u8, packages: []const memory.Package, resolver: *const labels.Resolver, trunk: u64, base: ?gs.Digest, configured: ?[]const gs.table.Entry) anyerror!gs.Digest {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var g = try rows(gpa, arena.allocator(), packages, resolver, .kept);
    g.configured = configured;
    const w = if (base) |b| try fb.writeDelta(gpa, store, space, trunk, &g, b) else try fb.writeBase(gpa, store, space, trunk, &g);
    return w.digest;
}
