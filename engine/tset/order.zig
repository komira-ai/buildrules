//! The orders a transitive set is traversed in, as Buck2 has them (transitive_set/traversal.rs and transitive_set_iterator.rs at the
//! commit tset.zig names). Every order visits each node of the graph below a set once: a node two parents share (a diamond) is one
//! node, and a node is one when it is one `ctx.actions.tset` call's set, whatever its value (set.zig).
//!
//! | order | what |
//! |---|---|
//! | `preorder` (the default) | a node before its children; the children of a node are taken first to last, but a node another node met before it already queued is not queued again, so it comes where it was first queued |
//! | `postorder` | the children of a node, first to last, before it |
//! | `topological` | a node after every node it is below: as `preorder`, but a node shared by several parents comes where its last parent puts it |
//! | `bfs` | a node, then its children first to last, then their children |
//! | `dfs` | as `preorder`, but always the first child's graph before the second child |

const std = @import("std");
const eval = @import("starlark_eval");
const Set = @import("set.zig").Set;
const Allocator = std.mem.Allocator;
const Eval = eval.interp.Eval;
const Error = eval.interp.Error;

pub const Ordering = enum {
    preorder,
    postorder,
    topological,
    bfs,
    dfs,

    /// The ordering `text` names, or Buck2's refusal.
    pub fn parse(ev: *Eval, text: []const u8) Error!Ordering {
        return std.meta.stringToEnum(Ordering, text) orelse
            ev.fail("Expected ordering to be one of `preorder`, `postorder`, `topological`, `bfs`, or `dfs`,  but got `{}`", &.{.{ .s = text }});
    }
};

const Seen = std.AutoHashMapUnmanaged(*const Set, void);

/// The nodes of the graph below `root` (`root` first or last as the order puts it), each once, in the order `o`.
pub fn nodes(a: Allocator, root: *const Set, o: Ordering) Allocator.Error![]const *const Set {
    var out: std.ArrayList(*const Set) = .empty;
    switch (o) {
        .preorder => try preorder(a, root, &out),
        .postorder => try postorder(a, root, &out),
        .topological => try topological(a, root, &out),
        .bfs => try bfs(a, root, &out),
        .dfs => try dfs(a, root, &out),
    }
    return out.items;
}

/// A stack; each node popped is next, its children pushed last to first unless queued before.
fn preorder(a: Allocator, root: *const Set, out: *std.ArrayList(*const Set)) Allocator.Error!void {
    var seen: Seen = .empty;
    var stack: std.ArrayList(*const Set) = .empty;
    try stack.append(a, root);
    while (stack.pop()) |next| {
        try out.append(a, next);
        var i = next.children.len;
        while (i > 0) {
            i -= 1;
            const c = next.children[i];
            if ((try seen.getOrPut(a, c)).found_existing) continue;
            try stack.append(a, c);
        }
    }
}

/// A node popped once its children were is next; a child popped that was seen before is skipped.
fn postorder(a: Allocator, root: *const Set, out: *std.ArrayList(*const Set)) Allocator.Error!void {
    const Mark = struct { set: *const Set, ready: bool };
    var seen: Seen = .empty;
    var stack: std.ArrayList(Mark) = .empty;
    try stack.append(a, .{ .set = root, .ready = true });
    try pushPending(a, &stack, root);
    while (stack.pop()) |m| {
        if (m.ready) {
            try out.append(a, m.set);
            continue;
        }
        if ((try seen.getOrPut(a, m.set)).found_existing) continue;
        // In the place `m` was popped from.
        stack.appendAssumeCapacity(.{ .set = m.set, .ready = true });
        try pushPending(a, &stack, m.set);
    }
}

fn pushPending(a: Allocator, stack: anytype, s: *const Set) Allocator.Error!void {
    var i = s.children.len;
    while (i > 0) {
        i -= 1;
        try stack.append(a, .{ .set = s.children[i], .ready = false });
    }
}

/// How many edges lead to each node below `root` is counted first; a node is pushed when the last of them is met.
fn topological(a: Allocator, root: *const Set, out: *std.ArrayList(*const Set)) Allocator.Error!void {
    var counts: std.AutoHashMapUnmanaged(*const Set, u32) = .empty;
    var stack: std.ArrayList(*const Set) = .empty;
    try stack.append(a, root);
    while (stack.pop()) |next| {
        for (next.children) |c| {
            const e = try counts.getOrPut(a, c);
            if (e.found_existing) {
                e.value_ptr.* += 1;
                continue;
            }
            e.value_ptr.* = 1;
            try stack.append(a, c);
        }
    }
    var ready: std.ArrayList(*const Set) = .empty;
    try ready.append(a, root);
    while (ready.pop()) |next| {
        try out.append(a, next);
        var i = next.children.len;
        while (i > 0) {
            i -= 1;
            const count = counts.getPtr(next.children[i]).?;
            if (count.* == 1) try ready.append(a, next.children[i]);
            count.* -= 1;
        }
    }
}

/// A queue; each node taken is next, its children queued first to last unless queued before.
fn bfs(a: Allocator, root: *const Set, out: *std.ArrayList(*const Set)) Allocator.Error!void {
    var seen: Seen = .empty;
    try out.append(a, root);
    var next: usize = 0;
    while (next < out.items.len) : (next += 1) {
        for (out.items[next].children) |c| {
            if ((try seen.getOrPut(a, c)).found_existing) continue;
            try out.append(a, c);
        }
    }
}

/// A stack of nodes and whether each was a child; a child is next when it was not seen, and its unseen children are pushed last to
/// first.
fn dfs(a: Allocator, root: *const Set, out: *std.ArrayList(*const Set)) Allocator.Error!void {
    const Entry = struct { set: *const Set, child: bool };
    var seen: Seen = .empty;
    var stack: std.ArrayList(Entry) = .empty;
    try stack.append(a, .{ .set = root, .child = false });
    while (stack.pop()) |e| {
        if (e.child and (try seen.getOrPut(a, e.set)).found_existing) continue;
        var i = e.set.children.len;
        while (i > 0) {
            i -= 1;
            const c = e.set.children[i];
            if (!seen.contains(c)) try stack.append(a, .{ .set = c, .child = true });
        }
        try out.append(a, e.set);
    }
}
