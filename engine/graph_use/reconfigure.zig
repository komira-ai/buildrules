//! Table `configured` of a delta: the base graph's rows where they still hold, the rows of the targets an edit can have changed made again
//! (configured.zig), and nothing of a node no target reaches.
//!
//! A configured node's row is made of its target's evaluation (its package, and the packages of the dependencies whose rules and
//! transitions decide its configured dependencies), of the configuration, and of what `gather.parts` reads: its sources and the modules its
//! package loaded. So a row of the base graph holds when none of those changed, and the delta finds what changed from what the graph records:
//!
//! - the targets of each package the edits touch (evaluated again, new, or removed), before and after, and the targets whose node row
//!   read a path an edit affects (edits.zig), are the seeds;
//! - the targets that depend on a seed, and those that depend on them, and so on, are the closure of the seeds over the dependencies
//!   of the new graph's targets and the configured dependencies of the base's node rows (a configured label's text up to its
//!   configuration): the edges a change of a dependency reaches its dependents by;
//! - each base row of a target outside the closure is kept, and each node row whose label is outside it; the targets of the closure that
//!   the new graph holds are configured again, with the nodes they reach that no kept row stands for;
//! - a node row no target row reaches through the node rows' dependencies is dropped: what a target that left the graph, or that is
//!   configured to other nodes now, reached.
//!
//! Everything is configured again (`configured.rows` of every package that evaluated, as `produce.full` does) when
//!
//! - the base lists no `configured` table, or a node row of it was made by another version of the engine (its key's part `engine`);
//! - a package the edits touch holds a target of a rule of kind configuration, before or after: a platform, a constraint or a
//!   `config_setting` changes how every target is configured;
//! - a path is edited and the base has a node row of a package the graph does not hold (another cell's, an ignored directory's, but not an
//!   external cell's: its tree is pinned, and a change of the pin is an edit of RULES.toml): no `validity` row records what that
//!   package read, so no edit can be said not to have changed it.
//!
//! The rows are right when the base's were made with the settings given now (the platform, the engine's version), and when a build file
//! reads the same files whether `read_config` answers Buck2's configuration (the evaluation of each package's `validity` row) or RULES.toml's
//! (the evaluation of this table): the graph keeps no more than the first.

const std = @import("std");
const Allocator = std.mem.Allocator;
const labels = @import("labels");
const bg = @import("buck2_graph");
const base = @import("base.zig");
const configured = @import("configured.zig");
const edit = @import("edits.zig");
const produce = @import("produce.zig");
const ct = bg.configured;
const fb = bg.from_buck2;
const vt = bg.validity;
const table = bg.graph.table;

/// What the edits touched of the packages, before and after: whether one holds a target of a rule of kind configuration, and the labels
/// of the targets of them all.
pub const Touched = struct {
    configuration: bool = false,
    labels: std.StringHashMapUnmanaged(void) = .empty,

    /// Adds the package `v`, a package of the base graph that is removed or evaluated again: what its `validity` row says of it, and the
    /// targets its `attrs` package row names. A package that failed in the base held no target.
    pub fn leaves(t: *Touched, a: Allocator, b: base.Base, v: vt.Package, why: *[]const u8) base.Error!void {
        const evaluated = switch (v.outcome) {
            .evaluated => |e| e,
            .failed => return,
        };
        if (evaluated.configuration) t.configuration = true;
        for ((try base.packageRow(a, b, v.package, why)).labels) |label| try t.labels.put(a, label, {});
    }

    /// Adds the package `e`, evaluated by the delta: whether it holds a configuration target, and its targets.
    pub fn enters(t: *Touched, a: Allocator, e: produce.Evaluation) Allocator.Error!void {
        if (e.configuration) t.configuration = true;
        for (e.nodes) |n| try t.labels.put(a, n.target.label, {});
    }
};

/// What the delta knows of the new graph.
pub const Plan = struct {
    edits: *const edit.Edits,
    /// The paths the edits name.
    edited: []const []const u8,
    /// The packages of the new graph that evaluated, in the order of their paths.
    packages: []const labels.CellPath,
    /// Every target of the new graph, with the dependencies it names.
    nodes: []const fb.Node,
    /// The packages of the base graph, `cell//dir` each.
    known: *const std.StringHashMapUnmanaged(void),
    touched: Touched,
};

/// The rows of table `configured` of the new graph (the file comment), sorted by key, everything made in `a`.
pub fn rows(a: Allocator, o: produce.Options, c: configured.Configure, b: base.Base, plan: Plan, why: *[]const u8) base.Error![]const table.Entry {
    if (try reuse(a, o, c, b, plan, why)) |found| return found;
    return configured.rows(a, o.gpa, produce.repositoryOf(o), plan.packages, c, null, why);
}

/// A row of the base's node rows, decoded, and a row of its target rows.
const OldNode = struct { entry: table.Entry, node: ct.Node };
const OldTarget = struct { entry: table.Entry, target: ct.Target };

/// The rows of the new graph made of the base's (the file comment); null when every row is to be made again.
fn reuse(a: Allocator, o: produce.Options, c: configured.Configure, b: base.Base, plan: Plan, why: *[]const u8) base.Error!?[]const table.Entry {
    const old = b.configured orelse return null;
    if (plan.touched.configuration) return null;
    var nodes: std.ArrayList(OldNode) = .empty;
    var targets: std.ArrayList(OldTarget) = .empty;
    for (old) |e| {
        // A row of another kind, or of a key this table's rows do not have, is a row a later engine added: it is dropped, as this engine's
        // own rebuild would not make it.
        if (e.key.len != ct.key_len) continue;
        switch (e.key[0]) {
            ct.node_row => try nodes.append(a, .{ .entry = e, .node = ct.decodeNode(a, e.value) catch |x| return base.unreadable(a, why, "a node row of the `configured` table of the base graph", x) }),
            ct.target_row => try targets.append(a, .{ .entry = e, .target = ct.decodeTarget(e.value) catch |x| return base.unreadable(a, why, "a target row of the `configured` table of the base graph", x) }),
            else => {},
        }
    }

    // The seeds: the targets of the packages the edits touched, and the targets whose node row read a path an edit affects.
    var seeds: std.StringHashMapUnmanaged(void) = .empty;
    try seeds.ensureTotalCapacity(a, @intCast(plan.touched.labels.count() + nodes.items.len));
    var touched = plan.touched.labels.keyIterator();
    while (touched.next()) |label| seeds.putAssumeCapacity(label.*, {});
    for (nodes.items) |n| {
        if (!std.mem.eql(u8, n.node.engine, c.engine)) return null;
        if (plan.edited.len != 0 and blind(o.resolver, plan.known, n.node.label)) return null;
        if (affected(plan.edits, n.node.sources) or affected(plan.edits, n.node.modules)) seeds.putAssumeCapacity(n.node.label, {});
    }

    // Who depends on each label: the new graph's targets on what they name, the base's configured nodes on their dependencies.
    var dependents: std.StringHashMapUnmanaged(std.ArrayList([]const u8)) = .empty;
    for (plan.nodes) |n| for (n.target.deps) |d| try depend(a, &dependents, d, n.target.label);
    for (nodes.items) |n| for (n.node.deps) |d| try depend(a, &dependents, unconfigured(d), n.node.label);
    // A label of the closure is a seed, or depends on a label of it as a target of the new graph or as a node row: the room is reserved.
    const room = seeds.count() + plan.nodes.len + nodes.items.len;
    var closure: std.StringHashMapUnmanaged(void) = .empty;
    try closure.ensureTotalCapacity(a, @intCast(room));
    var work: std.ArrayList([]const u8) = .empty;
    try work.ensureTotalCapacity(a, room);
    var seed = seeds.keyIterator();
    while (seed.next()) |label| mark(&closure, &work, label.*);
    while (work.pop()) |label| {
        const from = dependents.get(label) orelse continue;
        for (from.items) |d| mark(&closure, &work, d);
    }

    // The base's rows outside the closure are kept.
    var kept: std.StringHashMapUnmanaged(void) = .empty;
    var node_rows: std.ArrayList(configured.Row) = .empty;
    var target_rows: std.ArrayList(configured.Row) = .empty;
    for (nodes.items) |n| {
        if (closure.contains(n.node.label)) continue;
        try node_rows.append(a, .{ .entry = n.entry, .configured = n.node.configured, .deps = n.node.deps });
        try kept.put(a, n.node.configured, {});
    }
    for (targets.items) |t| {
        if (closure.contains(t.target.label)) continue;
        try target_rows.append(a, .{ .entry = t.entry, .configured = t.target.configured });
    }

    // The targets of the closure the new graph holds are configured again, each package that holds one evaluated.
    var wanted: std.StringHashMapUnmanaged(void) = .empty;
    var holding: std.StringHashMapUnmanaged(void) = .empty;
    for (plan.nodes) |n| {
        if (!closure.contains(n.target.label)) continue;
        try wanted.put(a, n.target.label, {});
        try holding.put(a, packageOf(n.target.label), {});
    }
    var packages: std.ArrayList(labels.CellPath) = .empty;
    for (plan.packages) |cp| {
        if (holding.contains(try cp.text(a))) try packages.append(a, cp);
    }
    const fresh = try configured.made(a, o.gpa, produce.repositoryOf(o), packages.items, c, .{ .targets = &wanted, .kept = &kept }, why);
    try node_rows.appendSlice(a, fresh.nodes);
    try target_rows.appendSlice(a, fresh.targets);
    return try prune(a, .{ .targets = target_rows.items, .nodes = node_rows.items });
}

/// The rows of `m` that a target row reaches: each target row, and each node row that a target row's node, or a node row so reached, names
/// as a dependency; sorted by key.
fn prune(a: Allocator, m: configured.Made) Allocator.Error![]const table.Entry {
    var index: std.StringHashMapUnmanaged(usize) = .empty;
    for (m.nodes, 0..) |n, i| try index.put(a, n.configured, i);
    const live = try a.alloc(bool, m.nodes.len);
    @memset(live, false);
    // Each node row is followed once: the room is reserved.
    var work: std.ArrayList(usize) = .empty;
    try work.ensureTotalCapacity(a, m.nodes.len);
    for (m.targets) |t| reach(&index, live, &work, t.configured);
    while (work.pop()) |i| {
        for (m.nodes[i].deps) |d| reach(&index, live, &work, d);
    }
    var reached: std.ArrayList(configured.Row) = .empty;
    for (m.nodes, live) |n, l| {
        if (l) try reached.append(a, n);
    }
    return configured.entries(a, .{ .targets = m.targets, .nodes = reached.items });
}

/// Marks the node row of the configured label `text` reached, and to be followed, when there is one and it was not reached before.
fn reach(index: *const std.StringHashMapUnmanaged(usize), live: []bool, work: *std.ArrayList(usize), text: []const u8) void {
    const i = index.get(text) orelse return;
    if (live[i]) return;
    live[i] = true;
    work.appendAssumeCapacity(i);
}

/// Records that `from` depends on `dep`.
fn depend(a: Allocator, dependents: *std.StringHashMapUnmanaged(std.ArrayList([]const u8)), dep: []const u8, from: []const u8) Allocator.Error!void {
    const gop = try dependents.getOrPut(a, dep);
    if (!gop.found_existing) gop.value_ptr.* = .empty;
    try gop.value_ptr.append(a, from);
}

/// Adds `label` to `closure`, and to `work` when it was not in it: the room for every label of the closure was reserved.
fn mark(closure: *std.StringHashMapUnmanaged(void), work: *std.ArrayList([]const u8), label: []const u8) void {
    if (closure.getOrPutAssumeCapacity(label).found_existing) return;
    work.appendAssumeCapacity(label);
}

/// Whether a read of `reads` is of a path an edit affects.
fn affected(edits: *const edit.Edits, reads: []const ct.Read) bool {
    for (reads) |r| {
        if (edits.affects(r.path)) return true;
    }
    return false;
}

/// The label of the configured label `text`: what comes before its configuration.
fn unconfigured(text: []const u8) []const u8 {
    var parts = std.mem.splitSequence(u8, text, " (");
    return parts.first();
}

/// `cell//dir` of the label `cell//dir:name`.
fn packageOf(label: []const u8) []const u8 {
    var parts = std.mem.splitBackwardsScalar(u8, label, ':');
    _ = parts.first();
    return parts.rest();
}

/// Whether the node of the target `label` is of a package the base graph does not hold and that is not an external cell's.
fn blind(resolver: *const labels.Resolver, known: *const std.StringHashMapUnmanaged(void), label: []const u8) bool {
    const package = packageOf(label);
    if (known.contains(package)) return false;
    var halves = std.mem.splitSequence(u8, package, "//");
    const cell = halves.first();
    for (resolver.cells) |c| {
        if (c.external and std.mem.eql(u8, c.name, cell)) return false;
    }
    return true;
}
