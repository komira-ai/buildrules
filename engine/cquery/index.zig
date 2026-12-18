//! The configured nodes a graph view holds: each configured target of a closure once, by the text of its configured label, in the
//! order it was met, with its query node made the first time it is asked for (nodes.zig). The answers of `GraphView` that read only
//! the nodes are here: `rdeps` and `owner`; `universe.zig` and `closure.zig` answer the others as each graph does.
//!
//! `owner` is Buck2's `CqueryUniverse::owners` (app/buck2_node/src/configured_universe.rs at the commit engine/query/query.zig names): for
//! each directory above the file, the file's own directory first, the nodes of the package there whose inputs hold the file, each
//! package's nodes by target name, then configured label.

const std = @import("std");
const labels = @import("labels");
const config = @import("config");
const query = @import("query");
const nodes = @import("nodes.zig");
const configured = config.configured;
const graph = query.graph;
const Allocator = std.mem.Allocator;
const Id = graph.Id;

pub const Entry = struct {
    configured: *const configured.Node,
    /// The text of its configured label.
    key: []const u8,
    node: ?*const graph.Node = null,

    pub fn id(e: *const Entry) Id {
        return nodes.idOf(e.configured);
    }
};

pub const Index = struct {
    /// What the entries and their nodes are made in: an arena that outlives every view of the index.
    a: Allocator,
    entries: std.StringArrayHashMapUnmanaged(*Entry) = .empty,

    pub fn init(a: Allocator) Index {
        return .{ .a = a };
    }

    /// Adds `root` and every target it reaches through its dependencies, each once.
    pub fn add(ix: *Index, root: *const configured.Node) Allocator.Error!void {
        var queue: std.ArrayList(*const configured.Node) = .empty;
        try queue.append(ix.a, root);
        var i: usize = 0;
        while (i < queue.items.len) : (i += 1) {
            const c = queue.items[i];
            const key = try nodes.idOf(c).text(ix.a);
            const slot = try ix.entries.getOrPut(ix.a, key);
            if (slot.found_existing) continue;
            const e = try ix.a.create(Entry);
            e.* = .{ .configured = c, .key = key };
            slot.value_ptr.* = e;
            try queue.appendSlice(ix.a, c.deps);
        }
    }

    /// The entry of `id`, or null when the index holds none.
    pub fn find(ix: *const Index, a: Allocator, id: Id) Allocator.Error!?*Entry {
        return ix.entries.get(try id.text(a));
    }

    /// The node of `e`.
    pub fn node(ix: *Index, e: *Entry) Allocator.Error!*const graph.Node {
        if (e.node) |n| return n;
        const n = try ix.a.create(graph.Node);
        n.* = try nodes.convert(ix.a, e.configured);
        e.node = n;
        return n;
    }

    /// Every node that depends on `id`, each once.
    pub fn rdeps(ix: *const Index, a: Allocator, id: Id) Allocator.Error![]const Id {
        var out: std.ArrayList(Id) = .empty;
        for (ix.entries.values()) |e| {
            for (e.configured.deps) |d| {
                if (!nodes.idOf(d).eql(id)) continue;
                try out.append(a, e.id());
                break;
            }
        }
        return out.items;
    }

    /// The nodes whose inputs hold `path` (the file comment).
    pub fn owner(ix: *Index, a: Allocator, path: labels.CellPath) Allocator.Error![]const Id {
        var out: std.ArrayList(Id) = .empty;
        var dir: []const u8 = path.path;
        while (true) {
            dir = if (std.mem.lastIndexOfScalar(u8, dir, '/')) |i| dir[0..i] else "";
            for (try ix.matching(a, .{ .package = .{ .cell = path.cell, .path = dir } })) |e| {
                for ((try ix.node(e)).inputs) |p| {
                    if (!p.eql(path)) continue;
                    try out.append(a, e.id());
                    break;
                }
            }
            if (dir.len == 0) return out.items;
        }
    }

    /// The entries whose target `pattern` names, by cell, package, name and then configured label.
    pub fn matching(ix: *const Index, a: Allocator, pattern: labels.Pattern) Allocator.Error![]const *Entry {
        var out: std.ArrayList(*Entry) = .empty;
        for (ix.entries.values()) |e| {
            if (pattern.matches(e.configured.label.label)) try out.append(a, e);
        }
        std.mem.sort(*Entry, out.items, {}, less);
        return out.items;
    }
};

/// Buck2's order of configured targets: by cell, package and name, each byte for byte, then by configured label.
fn less(_: void, x: *Entry, y: *Entry) bool {
    const l = x.configured.label.label;
    const r = y.configured.label.label;
    for ([_][2][]const u8{ .{ l.cell, r.cell }, .{ l.package, r.package }, .{ l.name, r.name } }) |p| {
        switch (std.mem.order(u8, p[0], p[1])) {
            .lt => return true,
            .gt => return false,
            .eq => {},
        }
    }
    return std.mem.lessThan(u8, x.key, y.key);
}
