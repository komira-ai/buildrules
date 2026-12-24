//! The waves of a build: the targets a pattern names, every target they depend on, and the order they are built in. Wave 0 holds the
//! targets that depend on no other target of the plan; wave k the targets whose longest chain of dependencies within the plan has k
//! edges, so each target's dependencies are in earlier waves and a wave's targets can be built at once. Within a wave the targets are
//! sorted by label. A runner builds a wave once every target of the waves before it has its result.
//!
//! The graph is read through the query module's `GraphView` (a graph in memory, or the build graph a store holds at the tree), its
//! `deps` followed: a target's dependencies of every kind.

const std = @import("std");
const labels = @import("labels");
const query = @import("query");
const Allocator = std.mem.Allocator;
const Id = query.graph.Id;
const GraphView = query.GraphView;
const Failure = query.graph.Failure;
const Error = query.graph.Error;

/// One target of a plan.
pub const Target = struct {
    /// Its node's id, without sub-targets.
    id: Id,
    /// `cell//package:name`.
    label: []const u8,
    wave: u32,
    /// The indexes in `Plan.targets` of its dependencies, each in an earlier wave, in the order its node lists them.
    deps: []const u32,
};

/// The targets of a pattern and the order they are built in.
pub const Plan = struct {
    /// Wave by wave, each wave sorted by label.
    targets: []const Target,
    /// The indexes in `targets` of the targets the pattern names, in the order the graph gives them.
    named: []const u32,
    /// The number of waves.
    waves: u32,
};

/// The plan of `pattern` over `view`, allocated from `a`. A pattern the graph refuses, or a cycle of dependencies (which leaves no order),
/// fails with `error.QueryFailed` and `failure` saying why.
pub fn plan(a: Allocator, view: GraphView, pattern: labels.Pattern, failure: *Failure) Error!Plan {
    const roots = try view.byPattern(a, pattern, failure);
    var p: Planner = .{ .a = a, .view = view, .failure = failure };
    // `first[k]` is the old index of the k-th root.
    const first = try a.alloc(u32, roots.len);
    for (roots, first) |id, *x| x.* = try p.visit(id);

    // The order: by wave, then by label. `order[k]` is the old index of the k-th target, `at[i]` the new index of the old one i.
    const n = p.found.items.len;
    const order = try a.alloc(u32, n);
    for (order, 0..) |*o, i| o.* = @intCast(i);
    const found: []const Found = p.found.items;
    std.mem.sort(u32, order, found, before);
    const at = try a.alloc(u32, n);
    for (order, 0..) |old, k| at[old] = @intCast(k);

    const targets = try a.alloc(Target, n);
    var waves: u32 = 0;
    for (order, 0..) |old, k| {
        const f = found[old];
        const deps = try a.alloc(u32, f.deps.len);
        for (f.deps, deps) |d, *x| x.* = at[d];
        targets[k] = .{ .id = f.id, .label = f.label, .wave = f.wave, .deps = deps };
        waves = @max(waves, f.wave + 1);
    }
    const named = try a.alloc(u32, roots.len);
    for (first, named) |old, *x| x.* = at[old];
    return .{ .targets = targets, .named = named, .waves = waves };
}

/// `id` without the sub-targets of its label.
fn plain(id: Id) Id {
    var x = id;
    x.label.sub = &.{};
    return x;
}

const Found = struct {
    id: Id,
    label: []const u8,
    wave: u32 = 0,
    deps: []const u32 = &.{},
    done: bool = false,
};

fn before(found: []const Found, x: u32, y: u32) bool {
    const l = found[x];
    const r = found[y];
    if (l.wave != r.wave) return l.wave < r.wave;
    return std.mem.order(u8, l.label, r.label) == .lt;
}

const Planner = struct {
    a: Allocator,
    view: GraphView,
    failure: *Failure,
    found: std.ArrayList(Found) = .empty,
    by_label: std.StringHashMapUnmanaged(u32) = .empty,

    fn index(p: *const Planner, key: []const u8) ?u32 {
        return p.by_label.get(key);
    }

    /// The text `id` is found by: its label without sub-targets and, in a configured graph, its configuration.
    fn keyOf(p: *const Planner, id: Id) Allocator.Error![]const u8 {
        return plain(id).text(p.a);
    }

    /// The index of `id`, its dependencies visited first and its wave set. A target met again before its visit ended is on a cycle.
    fn visit(p: *Planner, given: Id) Error!u32 {
        const a = p.a;
        const id = plain(given);
        const key = try p.keyOf(id);
        if (p.index(key)) |i| {
            if (!p.found.items[i].done) return query.graph.fail(a, p.failure, .graph, &.{ "a dependency cycle through ", key, " leaves no order to build in" });
            return i;
        }
        const i: u32 = @intCast(p.found.items.len);
        try p.found.append(a, .{ .id = id, .label = try id.label.text(a) });
        try p.by_label.put(a, key, i);
        const ids = try p.view.deps(a, id, p.failure);
        const deps = try a.alloc(u32, ids.len);
        var wave: u32 = 0;
        for (ids, deps) |d, *x| {
            x.* = try p.visit(d);
            wave = @max(wave, p.found.items[x.*].wave + 1);
        }
        p.found.items[i].deps = deps;
        p.found.items[i].wave = wave;
        p.found.items[i].done = true;
        return i;
    }
};
