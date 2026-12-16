//! A transitive set's projections and traversals as values, as Buck2 has them (transitive_set/transitive_set_args_projection.rs,
//! transitive_set_json_projection.rs and traversal.rs at the commit tset.zig names).
//!
//! `s.project_as_args("p", ordering = ...)` is a `TransitiveSetArgsProjection`: a command-line argument (engine/analysis's
//! cmd_args.zig, `Projection`) standing for the projected value `p` of each node below `s` that has a value, in the ordering's order,
//! each node once: a command renders each of those values (a list's elements one by one) and reads what they read.
//! `s.project_as_json("p", ...)` is a `TransitiveSetJsonProjection`, which `json.encode` (and `write_json`) writes as the list of those
//! values. Both are written `TransitiveSetProjection(p, TransitiveSet=FooSet(...))`, and have the attributes `projection_name`,
//! `transitive_set` and `traverse()`.
//!
//! `s.traverse(ordering = ...)` is a `TransitiveSetIterator` over the values of the nodes below `s`, written `Traversal(FooSet(...))`;
//! a projection's `traverse()` is a `TransitiveSetArgsProjectionIterator` over its projected values, written
//! `Traversal(FooSet(...)["<index of the projection>"])`, as Buck2 writes both. A `for` loop, a comprehension, `list()` and every
//! builtin that takes an iterable go over one; a set never changes, so its values are read when the iterator is made.

const std = @import("std");
const Writer = std.Io.Writer;
const eval = @import("starlark_eval");
const analysis = @import("analysis");
const order = @import("order.zig");
const set_ = @import("set.zig");
const Set = set_.Set;
const Value = eval.value.Value;
const Args = eval.value.Args;
const Eval = eval.interp.Eval;
const Error = eval.interp.Error;

/// A projection: the set, the index of the projection in its definition, and the ordering. The value points at `p`, what a command
/// line reads (engine/analysis's `Projection`).
pub const Projected = struct {
    p: analysis.cmd_args.Projection,
    set: *const Set,
    index: usize,
    ordering: order.Ordering,
    kind: *const eval.value.HostKind,

    fn ofPtr(ptr: *const anyopaque) *const Projected {
        const p: *const analysis.cmd_args.Projection = @ptrCast(@alignCast(ptr));
        return @fieldParentPtr("p", p);
    }

    /// The projection `v` is, of either kind, or null.
    pub fn fromValue(v: Value) ?*const Projected {
        if (v != .host or (v.host.kind != &args_kind and v.host.kind != &json_kind)) return null;
        return ofPtr(v.host.ptr);
    }

    /// The projected value of each node below the set that has a value, in the projection's order.
    pub fn values(x: *const Projected, ev: *Eval) Error![]const Value {
        return x.set.projected(ev, x.index, x.ordering);
    }
};

pub const args_kind: eval.value.HostKind = .{ .name = "TransitiveSetArgsProjection", .repr = write, .freeze = freeze, .attr = attr, .attr_names = attrNames };
pub const json_kind: eval.value.HostKind = .{ .name = "TransitiveSetJsonProjection", .repr = write, .freeze = freeze, .attr = attr, .attr_names = attrNames, .json = json };

/// Freezing a projection freezes its set.
fn freeze(ptr: *const anyopaque) void {
    eval.value.freeze(Projected.ofPtr(ptr).set.toValue());
}

/// The projection `index` of `s` in the order `o`, of the kind of that projection.
pub fn make(ev: *Eval, s: *const Set, index: usize, o: order.Ordering) Error!Value {
    const x = try ev.arena.create(Projected);
    const k = switch (s.definition.projections[index].kind) {
        .args => &args_kind,
        .json => &json_kind,
    };
    x.* = .{ .p = .{ .set = s, .index = index, .values = argValues }, .set = s, .index = index, .ordering = o, .kind = k };
    return .{ .host = .{ .kind = k, .ptr = &x.p } };
}

fn argValues(p: *const analysis.cmd_args.Projection, ev: *Eval) Error![]const Value {
    const x: *const Projected = @fieldParentPtr("p", p);
    return x.values(ev);
}

/// Whether a store can keep the projection `v`: whether it can keep its set (set.zig, `storable_kinds`).
pub fn storable(v: Value) bool {
    return Projected.fromValue(v).?.set.storable;
}

/// `TransitiveSetProjection(<name>, TransitiveSet=<set>)`.
fn write(ptr: *const anyopaque, w: *Writer, depth: usize) Writer.Error!void {
    const x = Projected.ofPtr(ptr);
    try w.print("TransitiveSetProjection({s}, TransitiveSet=", .{x.set.definition.projections[x.index].name});
    try set_.write(x.set, w, depth + 1);
    try w.writeAll(")");
}

const b_traverse: eval.value.Builtin = .{ .name = "traverse", .call = traverse };

fn attr(ev: *Eval, ptr: *const anyopaque, name: []const u8) Error!?Value {
    const x = Projected.ofPtr(ptr);
    if (std.mem.eql(u8, name, "projection_name")) return .{ .string = x.set.definition.projections[x.index].name };
    if (std.mem.eql(u8, name, "transitive_set")) return x.set.toValue();
    if (std.mem.eql(u8, name, "traverse")) return try analysis.collection.bound(ev, .{ .host = .{ .kind = x.kind, .ptr = ptr } }, &b_traverse);
    return null;
}

fn attrNames(_: *Eval, _: *const anyopaque) Error![]const []const u8 {
    return &.{ "projection_name", "transitive_set", "traverse" };
}

fn traverse(ev: *Eval, self: ?Value, args: Args) Error!Value {
    try args.count(ev, "traverse", 0, 0);
    const x = Projected.ofPtr(self.?.host.ptr);
    return iterator(ev, x.set, x.index, x.ordering);
}

/// What `json.encode` writes for a json projection: the list of its projected values.
fn json(ev: *Eval, ptr: *const anyopaque) Error!Value {
    const xs = try Projected.ofPtr(ptr).values(ev);
    const l = try eval.ops.newList(ev, xs.len);
    l.items.appendSliceAssumeCapacity(xs);
    return .{ .list = l };
}

// ---------------------------------------------------------------------------------------------------------------------------------
// Traversals.

/// A traversal: the set, the projection (null: the values themselves), and the values it gives, read when it was made.
const Traversal = struct {
    set: *const Set,
    index: ?usize,
    items: []const Value,
};

const values_kind: eval.value.HostKind = .{ .name = "TransitiveSetIterator", .repr = writeTraversal, .items = items };
const projected_kind: eval.value.HostKind = .{ .name = "TransitiveSetArgsProjectionIterator", .repr = writeTraversal, .items = items };

/// The traversal of `s` in the order `o`: of its values, or of its projected values `index`.
pub fn iterator(ev: *Eval, s: *const Set, index: ?usize, o: order.Ordering) Error!Value {
    const t = try ev.arena.create(Traversal);
    t.* = .{ .set = s, .index = index, .items = if (index) |i| try s.projected(ev, i, o) else try s.values(ev, o) };
    return .{ .host = .{ .kind = if (index == null) &values_kind else &projected_kind, .ptr = t } };
}

fn traversalOf(ptr: *const anyopaque) *const Traversal {
    return @ptrCast(@alignCast(ptr));
}

fn items(ptr: *const anyopaque) []const Value {
    return traversalOf(ptr).items;
}

/// `Traversal(<set>)`, or `Traversal(<set>["<index>"])` for a projection's.
fn writeTraversal(ptr: *const anyopaque, w: *Writer, depth: usize) Writer.Error!void {
    const t = traversalOf(ptr);
    try w.writeAll("Traversal(");
    try set_.write(t.set, w, depth + 1);
    if (t.index) |i| try w.print("[\"{d}\"]", .{i});
    try w.writeAll(")");
}
