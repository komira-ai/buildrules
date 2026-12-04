//! The traversals of `deps`, `rdeps`, `allpaths` and `somepath`, in Buck2's orders (app/buck2_query/src/query/traversal.rs,
//! graph/graph.rs, graph/async_bfs.rs and environment.rs at the commit query.zig names). Every traversal marks the targets it has met,
//! so a cycle ends it.
//!
//! - Unbounded: a depth-first walk from the roots that lists a target after its children (post-order). The walk keeps a stack: the
//!   roots go on in order and the last comes off first; a target taken off for the first time goes back as "list me", then its children
//!   in order, so the last child is walked first.
//! - Bounded: a breadth-first walk that lists each target when it is reached, at most `depth` edges from a root (0: the roots).
//! - `rdeps(universe, from, depth)`: the targets of the closure of `universe` numbered in depth-first pre-order (first child first);
//!   each target's parents in that numbering; from the members of `from` in the closure, the walk above over parents (bounded: over the
//!   targets at most `depth` edges up).
//! - `somepath(from, to)`: a root in `to`, alone; else a breadth-first walk from the roots, which stops at the first child in `to`
//!   and answers the path from its root down to it; no path, no targets.
//!
//! The children of a target are its `deps`, or what the expression of the traversal (its last argument) answers for it. Each target
//! is read from the graph when the walk reaches it, and keeps the target it was first met from. A failure, of reading a target or of
//! the expression, names each target above it from its parent up to a root, as Buck2 does: `Error traversing children of <label>`;
//! for `somepath`, whose walk Buck2 writes apart, a target that cannot be read is named itself too, each as `traversing <label>`.

const std = @import("std");
const graph = @import("graph.zig");
const syntax = @import("syntax.zig");
const eval = @import("eval.zig");
const Allocator = std.mem.Allocator;
const Node = graph.Node;
const Label = @import("labels").Label;
const Error = graph.Error;
const Evaluator = eval.Evaluator;
const TargetSet = eval.TargetSet;

/// What a traversal follows: each target's `deps`, or the answer of `filter` for it.
pub const Edges = struct {
    e: *Evaluator,
    filter: ?*const syntax.Expr,

    /// The labels of the children of `n`. An error of the expression gains `Error traversing children of `<n>``.
    pub fn children(self: Edges, n: *const Node) Error![]const Label {
        const e = self.e;
        const filter = self.filter orelse return n.deps;
        const saved = e.filter_node;
        e.filter_node = n;
        defer e.filter_node = saved;
        const v = e.eval(filter) catch |err| return e.prepend(err, try traversing(e.a, n));
        const set = e.toTargets(filter, v, "target_set") catch |err| return e.prepend(err, try traversing(e.a, n));
        const out = try e.a.alloc(Label, set.nodes().len);
        for (set.nodes(), out) |c, *o| o.* = c.label;
        return out;
    }
};

fn traversing(a: Allocator, n: *const Node) Allocator.Error![]const u8 {
    return std.mem.concat(a, u8, &.{ "Error traversing children of `", try n.label.text(a), "`" });
}

const above_children = "Error traversing children of ";

const Step = struct { node: u32, post: bool };

/// The post-order walk of the file comment over targets numbered from 0, from `roots`, along `walk.next`, skipping a target
/// `walk.allowed` refuses. Answers the targets' numbers.
fn postorder(a: Allocator, roots: []const u32, walk: Walk) Error![]const u32 {
    var seen: std.AutoHashMapUnmanaged(u32, void) = .empty;
    var out: std.ArrayList(u32) = .empty;
    var stack: std.ArrayList(Step) = .empty;
    for (roots) |r| try stack.append(a, .{ .node = r, .post = false });
    while (stack.pop()) |s| {
        if (s.post) {
            try out.append(a, s.node);
            continue;
        }
        if ((try seen.getOrPut(a, s.node)).found_existing) continue;
        try stack.append(a, .{ .node = s.node, .post = true });
        for (try walk.next(s.node)) |c| {
            if (!seen.contains(c) and walk.allowed(c)) try stack.append(a, .{ .node = c, .post = false });
        }
    }
    return out.items;
}

/// The targets of a traversal numbered as they are first met, each with the number of the target it was met from (null for a root).
const Numbering = struct {
    a: Allocator,
    index: std.StringHashMapUnmanaged(u32) = .empty,
    nodes: std.ArrayList(*const Node) = .empty,
    from: std.ArrayList(?u32) = .empty,

    fn number(self: *Numbering, n: *const Node, from: ?u32) Allocator.Error!u32 {
        const slot = try self.index.getOrPut(self.a, try n.label.text(self.a));
        if (!slot.found_existing) {
            slot.value_ptr.* = @intCast(self.nodes.items.len);
            try self.nodes.append(self.a, n);
            try self.from.append(self.a, from);
        }
        return slot.value_ptr.*;
    }

    fn has(self: *Numbering, l: Label) Allocator.Error!bool {
        return self.index.contains(try l.text(self.a));
    }

    /// Fails with `err`, which names the target `at` and each target above it as `<prefix><label>`, the root outermost.
    fn above(self: *Numbering, e: *Evaluator, err: Error, at: ?u32, prefix: []const u8) Error {
        var failed = err;
        var i = at;
        while (i) |n| {
            failed = e.prepend(failed, try std.mem.concat(self.a, u8, &.{ prefix, try self.nodes.items[n].label.text(self.a) }));
            i = self.from.items[n];
        }
        return failed;
    }

    fn set(self: *Numbering, order: []const u32) Allocator.Error!TargetSet {
        var out: TargetSet = .{};
        for (order) |i| try out.add(self.a, self.nodes.items[i]);
        return out;
    }
};

/// What a post-order walk follows from a target number: forward, the children `edges` reads (numbering them as it meets them); or
/// backward, the `parents` of a closure, within the targets `within` holds (all when null).
const Walk = struct {
    numbering: *Numbering,
    edges: ?Edges = null,
    parents: []const std.ArrayList(u32) = &.{},
    within: ?[]const bool = null,

    fn next(self: Walk, i: u32) Error![]const u32 {
        const edges = self.edges orelse return self.parents[i].items;
        const t = self.numbering;
        const e = edges.e;
        const children = edges.children(t.nodes.items[i]) catch |err| return t.above(e, err, t.from.items[i], above_children);
        const out = try t.a.alloc(u32, children.len);
        for (children, out) |l, *o| {
            const c = e.node(l) catch |err| return t.above(e, err, i, above_children);
            o.* = try t.number(c, i);
        }
        return out;
    }

    fn allowed(self: Walk, i: u32) bool {
        const w = self.within orelse return true;
        return w[i];
    }
};

/// A target a walk has met and will read: its label, how far it is from a root, and the number of the target it was met from.
const Met = struct { label: Label, depth: u32 = 0, from: ?u32 = null };

/// `deps(roots, depth, filter)`: unbounded when `depth` is null.
pub fn deps(edges: Edges, roots: TargetSet, depth: ?u32) Error!TargetSet {
    const e = edges.e;
    const a = e.a;
    var numbering: Numbering = .{ .a = a };
    const max = depth orelse {
        const starts = try a.alloc(u32, roots.nodes().len);
        for (roots.nodes(), starts) |n, *s| s.* = try numbering.number(n, null);
        const order = try postorder(a, starts, .{ .numbering = &numbering, .edges = edges });
        return numbering.set(order);
    };
    var met: std.StringHashMapUnmanaged(void) = .empty;
    var queue: std.ArrayList(Met) = .empty;
    for (roots.nodes()) |n| {
        try met.put(a, try n.label.text(a), {});
        try queue.append(a, .{ .label = n.label });
    }
    var out: TargetSet = .{};
    var head: usize = 0;
    while (head < queue.items.len) : (head += 1) {
        const m = queue.items[head];
        const n = e.node(m.label) catch |err| return numbering.above(e, err, m.from, above_children);
        const i = try numbering.number(n, m.from);
        try out.add(a, n);
        if (m.depth == max) continue;
        const children = edges.children(n) catch |err| return numbering.above(e, err, m.from, above_children);
        for (children) |l| {
            if ((try met.getOrPut(a, try l.text(a))).found_existing) continue;
            try queue.append(a, .{ .label = l, .depth = m.depth + 1, .from = i });
        }
    }
    return out;
}

/// `rdeps(universe, from, depth, filter)`: unbounded when `depth` is null. Without a filter, the parents come from the view's
/// `rdeps`; with one, from the children the filter answers.
pub fn rdeps(edges: Edges, universe: TargetSet, from: TargetSet, depth: ?u32) Error!TargetSet {
    const e = edges.e;
    const a = e.a;
    var numbering: Numbering = .{ .a = a };
    // The closure of the universe, numbered in pre-order, first child first.
    var stack: std.ArrayList(Met) = .empty;
    for (universe.nodes()) |n| try stack.append(a, .{ .label = n.label });
    std.mem.reverse(Met, stack.items);
    var forward: std.ArrayList([]const Label) = .empty;
    while (stack.pop()) |m| {
        if (try numbering.has(m.label)) continue;
        const n = e.node(m.label) catch |err| return numbering.above(e, err, m.from, above_children);
        const i = try numbering.number(n, m.from);
        const children = edges.children(n) catch |err| return numbering.above(e, err, m.from, above_children);
        try forward.append(a, children);
        const top = stack.items.len;
        for (children) |l| {
            if (!try numbering.has(l)) try stack.append(a, .{ .label = l, .from = i });
        }
        std.mem.reverse(Met, stack.items[top..]);
    }
    const count = numbering.nodes.items.len;
    const parents = try a.alloc(std.ArrayList(u32), count);
    for (parents) |*p| p.* = .empty;
    if (edges.filter == null) {
        for (numbering.nodes.items, 0..) |n, i| {
            const up = e.view.rdeps(a, n.label, e.failure) catch |err| return e.viewFailed(err);
            for (up) |l| {
                // The view names each parent once.
                const p = numbering.index.get(try l.text(a)) orelse continue;
                try parents[i].append(a, p);
            }
            std.mem.sort(u32, parents[i].items, {}, std.sort.asc(u32));
        }
    } else {
        // A filter answers a set, so each child once; every child was numbered in the walk above.
        for (forward.items, 0..) |children, i| {
            for (children) |child| try parents[numbering.index.get(try child.text(a)).?].append(a, @intCast(i));
        }
    }
    var roots: std.ArrayList(u32) = .empty;
    for (from.nodes()) |n| {
        if (numbering.index.get(try n.label.text(a))) |i| try roots.append(a, i);
    }
    var within: ?[]bool = null;
    if (depth) |max| {
        const w = try a.alloc(bool, count);
        @memset(w, false);
        var level: std.ArrayList(u32) = .empty;
        for (roots.items) |r| {
            w[r] = true;
            try level.append(a, r);
        }
        var d: u32 = 0;
        while (d < max and level.items.len > 0) : (d += 1) {
            var up: std.ArrayList(u32) = .empty;
            for (level.items) |i| {
                for (parents[i].items) |p| {
                    if (w[p]) continue;
                    w[p] = true;
                    try up.append(a, p);
                }
            }
            level = up;
        }
        within = w;
    }
    const order = try postorder(a, roots.items, .{ .numbering = &numbering, .parents = parents, .within = within });
    return numbering.set(order);
}

/// `somepath(from, to, filter)`.
pub fn somepath(edges: Edges, from: TargetSet, to: TargetSet) Error!TargetSet {
    const e = edges.e;
    const a = e.a;
    var out: TargetSet = .{};
    for (from.nodes()) |n| {
        if (to.map.contains(try n.label.text(a))) {
            try out.add(a, n);
            return out;
        }
    }
    var numbering: Numbering = .{ .a = a };
    var met: std.StringHashMapUnmanaged(void) = .empty;
    var queue: std.ArrayList(Met) = .empty;
    for (from.nodes()) |n| {
        try met.put(a, try n.label.text(a), {});
        try queue.append(a, .{ .label = n.label });
    }
    var head: usize = 0;
    while (head < queue.items.len) : (head += 1) {
        const m = queue.items[head];
        const n = e.node(m.label) catch |err| {
            const failed = e.prepend(err, try std.mem.concat(a, u8, &.{ "traversing ", try m.label.text(a) }));
            return numbering.above(e, failed, m.from, "traversing ");
        };
        const i = try numbering.number(n, m.from);
        // An error of the expression gains no targets above it here.
        for (try edges.children(n)) |l| {
            const text = try l.text(a);
            if ((try met.getOrPut(a, text)).found_existing) continue;
            if (to.map.get(text)) |found| {
                var path: std.ArrayList(*const Node) = .empty;
                var at: ?u32 = i;
                while (at) |q| {
                    try path.append(a, numbering.nodes.items[q]);
                    at = numbering.from.items[q];
                }
                std.mem.reverse(*const Node, path.items);
                for (path.items) |x| try out.add(a, x);
                try out.add(a, found);
                return out;
            }
            try queue.append(a, .{ .label = l, .from = i });
        }
    }
    return out;
}
