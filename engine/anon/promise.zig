//! A promise (Buck2's `StarlarkPromise`, app/buck2_interpreter/src/starlark_promise.rs, at the commit engine/analysis/analysis.zig
//! names): a value that one analysis will have later, which `ctx.actions.anon_target(...).promise` gives
//! for the providers of an anon target (registry.zig). `type(p)` is `Promise`, its `repr` `promise()`. It is never frozen into a value
//! a store keeps: storable.zig of engine/analysis knows no `Promise`.
//!
//! | method | what |
//! |---|---|
//! | `p.map(func)` | a promise of `func(value)`: called at once when `p` is resolved, else when it is |
//! | `p.join(q, ...)` | a promise of the list of the values of `p`, `q`, ...: resolved at once when all are, else when the last of them is |
//!
//! `func` is taken by position only and must be callable (``map: for parameter func: got int, want typing.Callable``); each argument of
//! `join` must be a promise (``join: for parameter args: got int, want Promise``).
//!
//! `resolve` gives a promise its value: then, in the order they were made, each promise made from it by `map` is resolved with what its
//! function returns, and each made by `join` of which it was the last unresolved one with the list of the values. A promise is resolved
//! once: the analysis resolves each anon target's promise, and those made from them, and nothing else does.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const eval = @import("starlark_eval");
const analysis = @import("analysis");
const Value = eval.value.Value;
const Args = eval.value.Args;
const Eval = eval.interp.Eval;
const Error = eval.interp.Error;

pub const Promise = struct {
    /// The value, once resolved.
    value: ?Value = null,
    /// What it was made by: nothing (an anon target's), `map`, or `join`.
    from: From = .none,
    /// The promises made from it by `map` and `join` while it was not resolved, in order.
    downstream: std.ArrayList(*Promise) = .empty,

    pub const From = union(enum) {
        none,
        map: Value,
        /// The promises joined, in order, and how many of them are not resolved yet.
        join: struct { items: []const *Promise, unresolved: usize },
    };

    pub fn toValue(p: *Promise) Value {
        return .{ .host = .{ .kind = &kind, .ptr = p } };
    }

    /// The promise `v` is, or null.
    pub fn fromValue(v: Value) ?*Promise {
        if (v != .host or v.host.kind != &kind) return null;
        return @ptrCast(@alignCast(@constCast(v.host.ptr)));
    }

    /// Resolves `p`, not resolved yet, with `v`, and then the promises made from it (the file comment).
    pub fn resolve(p: *Promise, ev: *Eval, v: Value) Error!void {
        p.value = v;
        const down = p.downstream.items;
        p.downstream = .empty;
        // Only `map` and `join` make a promise downstream of another.
        for (down) |d| {
            if (d.from == .map) {
                try d.resolve(ev, try eval.call.callValue(ev, d.from.map, .{ .positional = &.{v} }));
                continue;
            }
            const j = &d.from.join;
            j.unresolved -= 1;
            if (j.unresolved == 0) try d.resolve(ev, try joined(ev, j.items));
        }
    }
};

/// A new promise, not resolved, made in `a`.
pub fn make(a: Allocator) Allocator.Error!*Promise {
    const p = try a.create(Promise);
    p.* = .{};
    return p;
}

/// `v`, seen through each resolved promise it is (Buck2's `get_recursive`): an unresolved promise, or no promise.
pub fn seen(v: Value) Value {
    var x = v;
    while (Promise.fromValue(x)) |p| x = p.value orelse break;
    return x;
}

/// A promise of the list of the values of `items` (Buck2's `StarlarkPromise::join`).
pub fn join(ev: *Eval, items: []const *Promise) Error!*Promise {
    const p = try make(ev.arena);
    var unresolved: usize = 0;
    for (items) |x| unresolved += @intFromBool(x.value == null);
    if (unresolved == 0) {
        p.value = try joined(ev, items);
        return p;
    }
    p.from = .{ .join = .{ .items = items, .unresolved = unresolved } };
    for (items) |x| if (x.value == null) try x.downstream.append(ev.arena, p);
    return p;
}

/// The list of the values of `items`, each resolved.
fn joined(ev: *Eval, items: []const *Promise) Error!Value {
    const l = try eval.ops.newList(ev, items.len);
    for (items) |x| l.items.appendAssumeCapacity(x.value.?);
    return .{ .list = l };
}

pub const kind: eval.value.HostKind = .{
    .name = "Promise",
    .repr = write,
    .freeze = freeze,
    .attr = attr,
    .attr_names = attrNames,
};

fn of(ptr: *const anyopaque) *Promise {
    return @ptrCast(@alignCast(@constCast(ptr)));
}

fn write(_: *const anyopaque, w: *Writer, _: usize) Writer.Error!void {
    return w.writeAll("promise()");
}

fn freeze(ptr: *const anyopaque) void {
    if (of(ptr).value) |v| eval.value.freeze(v);
}

const b_map: eval.value.Builtin = .{ .name = "map", .call = mapFn };
const b_join: eval.value.Builtin = .{ .name = "join", .call = joinFn };

fn attr(ev: *Eval, ptr: *const anyopaque, name: []const u8) Error!?Value {
    const self = of(ptr).toValue();
    if (std.mem.eql(u8, name, "map")) return try analysis.collection.bound(ev, self, &b_map);
    if (std.mem.eql(u8, name, "join")) return try analysis.collection.bound(ev, self, &b_join);
    return null;
}

fn attrNames(_: *Eval, _: *const anyopaque) Error![]const []const u8 {
    return &.{ "join", "map" };
}

fn mapFn(ev: *Eval, self: ?Value, args: Args) Error!Value {
    var given: [1]?Value = undefined;
    try eval.args.bind(ev, "map", args, &.{.{ .name = "func", .required = true, .positional_only = true }}, &given);
    const f = given[0].?;
    if (!@import("rule").spec.callable(f)) return eval.args.wrongType(ev, "map", "func", f, "typing.Callable");
    const p = Promise.fromValue(self.?).?;
    const q = try make(ev.arena);
    if (p.value) |v| {
        q.value = try eval.call.callValue(ev, f, .{ .positional = &.{v} });
    } else {
        q.from = .{ .map = f };
        try p.downstream.append(ev.arena, q);
    }
    return q.toValue();
}

fn joinFn(ev: *Eval, self: ?Value, args: Args) Error!Value {
    try args.noNamed(ev, "join");
    const items = try ev.arena.alloc(*Promise, args.positional.len + 1);
    items[0] = Promise.fromValue(self.?).?;
    for (args.positional, items[1..]) |v, *o| o.* = Promise.fromValue(v) orelse return eval.args.wrongType(ev, "join", "args", v, "Promise");
    return (try join(ev, items)).toValue();
}
