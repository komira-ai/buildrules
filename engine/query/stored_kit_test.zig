//! The helpers of the tests of the stored graph and the commands: an object store in memory that panics on any write once it is frozen,
//! fails its k-th read when asked, and logs the key of every read; and `write`, which stores packages of `Node`s as the build graph tables
//! (graphstore/docs/build-graph-tables.md), through graphstore's producer, so a `Stored` view and a `Memory` view hold the same data.

const std = @import("std");
const labels = @import("labels");
const bg = @import("buck2_graph");
const query = @import("query.zig");
const graph = query.graph;
const Allocator = std.mem.Allocator;
const Node = graph.Node;
const Value = graph.Value;
const gs = bg.graph;
const gt = bg.tables;
const at = bg.attrs;
const fb = bg.from_buck2;
const h64 = gs.table.keys.h64;
const t = std.testing;

pub const space = "main";

/// An object store in memory. Once `frozen`, a put panics: a query must never write. `fail_at` = k fails the k-th read (1-based) with
/// `error.InjectedStoreFailure`. Every read's key is logged.
pub const MemStore = struct {
    objects: std.StringArrayHashMapUnmanaged([]u8) = .empty,
    log: std.ArrayList([]const u8) = .empty,
    frozen: bool = false,
    reads: usize = 0,
    fail_at: usize = 0,

    pub fn deinit(s: *MemStore) void {
        for (s.objects.keys(), s.objects.values()) |k, v| {
            t.allocator.free(k);
            t.allocator.free(v);
        }
        s.objects.deinit(t.allocator);
        s.clearLog();
        s.log.deinit(t.allocator);
    }

    pub fn clearLog(s: *MemStore) void {
        for (s.log.items) |k| t.allocator.free(k);
        s.log.clearRetainingCapacity();
    }

    pub fn store(s: *MemStore) gs.ObjectStore {
        return .{ .ctx = s, .vtable = &vtable };
    }

    const vtable = gs.ObjectStore.VTable{ .get = get, .get_range = getRange, .put_create_only = putCreateOnly, .put_replace = putReplace };

    fn self(ctx: *anyopaque) *MemStore {
        return @ptrCast(@alignCast(ctx));
    }

    fn read(s: *MemStore, key: []const u8) ![]const u8 {
        s.reads += 1;
        if (s.reads == s.fail_at) return error.InjectedStoreFailure;
        try s.log.append(t.allocator, try t.allocator.dupe(u8, key));
        return s.objects.get(key) orelse error.NotFound;
    }

    fn get(ctx: *anyopaque, gpa: Allocator, key: []const u8) anyerror![]u8 {
        return gpa.dupe(u8, try self(ctx).read(key));
    }

    fn getRange(ctx: *anyopaque, key: []const u8, offset: u64, out: []u8) anyerror!void {
        const v = try self(ctx).read(key);
        if (offset +| out.len > v.len) return error.ShortRead;
        @memcpy(out, v[@intCast(offset)..][0..out.len]);
    }

    /// Stores `bytes` under `key`, replacing what is there.
    pub fn set(s: *MemStore, key: []const u8, bytes: []const u8) !void {
        const v = try t.allocator.dupe(u8, bytes);
        const gop = try s.objects.getOrPut(t.allocator, key);
        if (gop.found_existing) {
            t.allocator.free(gop.value_ptr.*);
        } else {
            gop.key_ptr.* = try t.allocator.dupe(u8, key);
        }
        gop.value_ptr.* = v;
    }

    fn putCreateOnly(ctx: *anyopaque, key: []const u8, bytes: []const u8) anyerror!void {
        const s = self(ctx);
        if (s.frozen) @panic("a query wrote to the store");
        if (s.objects.contains(key)) return error.Exists;
        try s.set(key, bytes);
    }

    fn putReplace(ctx: *anyopaque, key: []const u8, bytes: []const u8, if_match: gs.object_store.Tag) anyerror!void {
        const s = self(ctx);
        if (s.frozen) @panic("a query wrote to the store");
        const cur = s.objects.get(key) orelse return error.NotFound;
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

fn texts(a: Allocator, ls: []const labels.Label) ![]const []const u8 {
    const out = try a.alloc([]const u8, ls.len);
    for (ls, out) |l, *s| s.* = try l.text(a);
    return out;
}

fn lessStr(_: void, x: []const u8, y: []const u8) bool {
    return std.mem.lessThan(u8, x, y);
}

/// `items` sorted, each once.
fn sortUnique(a: Allocator, items: []const []const u8) ![]const []const u8 {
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

/// The rows of the five tables for `packages`, allocated with `a` (an arena), sorted by key, as a producer's graph. `resolver` gives the
/// path of each input from the root of the repository (an input of a cell it does not know has no `files` row).
pub fn rows(a: Allocator, packages: []const query.memory.Package, resolver: *const labels.Resolver, kinds: Kinds) !fb.Graph {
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
    var g: fb.Graph = .{ .arena = .init(t.allocator), .rows = undefined };
    for (&tables, &g.rows) |*r, *out| {
        std.mem.sort(gs.table.Entry, r.items, {}, lessEntry);
        out.* = r.items;
    }
    return g;
}

/// Writes `packages` to `store` as the base set of trunk `trunk` (`base` null) or as a delta on the manifest `base` for the trunk after it,
/// and moves the head. Returns the manifest's digest.
pub fn write(store: gs.ObjectStore, packages: []const query.memory.Package, resolver: *const labels.Resolver, trunk: u64, base: ?gs.Digest) !gs.Digest {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const g = try rows(arena.allocator(), packages, resolver, .kept);
    const w = if (base) |b| try fb.writeDelta(t.allocator, store, space, trunk, &g, b) else try fb.writeBase(t.allocator, store, space, trunk, &g);
    return w.digest;
}
