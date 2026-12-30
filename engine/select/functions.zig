//! The globals a `.bzl` file and a build file see for `select()` (Buck2's `register_select`, in app/buck2_interpreter_for_build/src/
//! interpreter/selector.rs at the commit select.zig names), each taking Buck2's parameters:
//!
//! | global | parameters | gives |
//! |---|---|---|
//! | `select` | `d, /` | a selector of the dict `d`, every key of which is a string |
//! | `select_fail` | `msg, /` | a value that fails the configuration that picks its branch, with `msg` |
//! | `select_incompatible` | `msg, /` | a value that makes the target incompatible with the configuration that picks its branch |
//! | `select_map` | `d, func, /, *, recurse=False` | `d` with `func` applied to each value it can resolve to |
//! | `select_test` | `d, func, /` | whether `func` is true of any value `d` can resolve to |
//!
//! `select_map`: a value that is not a selector is `func(value)`, except a bare `select_fail` or `select_incompatible` value (at the top
//! level or as a `+` operand), which is kept as it is. A sum is the sum of both sides mapped. A `select(d)` is a new selector
//! of `d`'s keys, in their order, each value `func(value)` (with `recurse`, the value mapped by `select_map` itself, so the selects
//! inside it are mapped too); a `select_fail` or a `select_incompatible` value is kept as it is.
//!
//! `select_test`: a value that is not a selector is `func(value)`, except a bare `select_fail` or `select_incompatible` value (at the top
//! level or as a `+` operand), which is not tested (false). A sum is the left side's test, or else the right side's. A `select(d)`
//! is true when `func` is true of one of its values, in the order of `d`, the first true one ending the test; a value that is itself a
//! selector is given to `func` as it is, and a `select_fail` or a `select_incompatible` value is not tested. `func` must give a bool:
//! anything else is refused, `Expected testing function to have a boolean return type`.
//!
//! An argument of the wrong type is refused with starlark-rust's words (``Type of parameter `d` doesn't match, expected
//! `dict[str, typing.Any]`, actual `list (repr: [])` ``); a missing, extra or repeated argument with the evaluator's (starlark_eval's
//! args.zig). A selector nested in itself (a dict that holds a select of itself) is mapped with `recurse = True` only as deep as the
//! evaluator's calls may nest: past it, `Starlark call stack overflow`. Each `select(d)` entered counts as one call; a sum does not, as
//! the sums a value nests are bounded when `+` makes them (value.zig), and `select_map` refuses the same way a sum it would make too
//! deep. `select_test` walks only sums, and passes the values of a `select(d)` to the function without entering them.

const std = @import("std");
const eval = @import("starlark_eval");
const attrs = @import("attrs");
const Value = eval.value.Value;
const Args = eval.value.Args;
const Builtin = eval.value.Builtin;
const Eval = eval.interp.Eval;
const Error = eval.interp.Error;
const value = @import("value.zig");
const Selector = value.Selector;

/// The globals, sorted by name.
pub const globals = [_]Builtin{
    .{ .name = "select", .call = selectFn },
    .{ .name = "select_fail", .call = selectFailFn },
    .{ .name = "select_incompatible", .call = selectIncompatibleFn },
    .{ .name = "select_map", .call = selectMapFn },
    .{ .name = "select_test", .call = selectTestFn },
};

/// The names of the globals, sorted.
pub const names = blk: {
    var ns: [globals.len][]const u8 = undefined;
    for (&ns, &globals) |*n, *g| n.* = g.name;
    break :blk ns;
};

fn selectFn(ev: *Eval, _: ?Value, args: Args) Error!Value {
    var out: [1]?Value = undefined;
    try eval.args.bind(ev, "select", args, &.{.{ .name = "d", .required = true, .positional_only = true }}, &out);
    const d = out[0].?;
    if (d != .dict) return paramType(ev, "d", "dict[str, typing.Any]", d);
    for (d.dict.map.keys()) |k| if (k.value != .string) return paramType(ev, "d", "dict[str, typing.Any]", d);
    return Selector.new(ev, .{ .primary = d.dict });
}

fn selectFailFn(ev: *Eval, _: ?Value, args: Args) Error!Value {
    return messageFn(ev, "select_fail", &value.fail_kind, args);
}

fn selectIncompatibleFn(ev: *Eval, _: ?Value, args: Args) Error!Value {
    return messageFn(ev, "select_incompatible", &value.incompatible_kind, args);
}

fn messageFn(ev: *Eval, name: []const u8, kind: *const eval.value.HostKind, args: Args) Error!Value {
    var out: [1]?Value = undefined;
    try eval.args.bind(ev, name, args, &.{.{ .name = "msg", .required = true, .positional_only = true }}, &out);
    const msg = out[0].?;
    if (msg != .string) return paramType(ev, "msg", "str", msg);
    return value.message(ev, kind, msg.string);
}

fn selectMapFn(ev: *Eval, _: ?Value, args: Args) Error!Value {
    var out: [3]?Value = undefined;
    try eval.args.bind(ev, "select_map", args, &.{
        .{ .name = "d", .required = true, .positional_only = true },
        .{ .name = "func", .required = true, .positional_only = true },
        .{ .name = "recurse", .named_only = true },
    }, &out);
    const recurse = if (out[2]) |r| (if (r == .bool) r.bool else return paramType(ev, "recurse", "bool", r)) else false;
    return map(ev, out[0].?, out[1].?, recurse);
}

/// `select_map(v, func, recurse = recurse)` (the file comment says how).
fn map(ev: *Eval, v: Value, func: Value, recurse: bool) Error!Value {
    const s = Selector.fromValue(v) orelse return if (value.isFailOrIncompatible(v)) v else call(ev, func, v);
    switch (s.*) {
        .primary => |d| {
            try enter(ev);
            defer ev.depth -= 1;
            const mapped = try eval.ops.newDict(ev);
            // The callback could reach the dict: it cannot change while it is read (Buck2 holds it borrowed).
            d.iterating += 1;
            defer d.iterating -= 1;
            for (d.map.keys(), d.map.values()) |k, x| {
                const y = if (value.isFailOrIncompatible(x)) x else if (recurse) try map(ev, x, func, true) else try call(ev, func, x);
                try mapped.map.put(ev.arena, k, y);
            }
            return Selector.new(ev, .{ .primary = mapped });
        },
        .sum => |x| return Selector.sumOf(ev, try map(ev, x.left, func, recurse), try map(ev, x.right, func, recurse)),
    }
}

fn selectTestFn(ev: *Eval, _: ?Value, args: Args) Error!Value {
    var out: [2]?Value = undefined;
    try eval.args.bind(ev, "select_test", args, &.{
        .{ .name = "d", .required = true, .positional_only = true },
        .{ .name = "func", .required = true, .positional_only = true },
    }, &out);
    return .{ .bool = try testValue(ev, out[0].?, out[1].?) };
}

/// `select_test(v, func)` (the file comment says how).
fn testValue(ev: *Eval, v: Value, func: Value) Error!bool {
    const s = Selector.fromValue(v) orelse return if (value.isFailOrIncompatible(v)) false else testOne(ev, func, v);
    switch (s.*) {
        .primary => |d| {
            d.iterating += 1;
            defer d.iterating -= 1;
            for (d.map.values()) |x| {
                if (value.isFailOrIncompatible(x)) continue;
                if (try testOne(ev, func, x)) return true;
            }
            return false;
        },
        .sum => |x| return (try testValue(ev, x.left, func)) or (try testValue(ev, x.right, func)),
    }
}

fn testOne(ev: *Eval, func: Value, v: Value) Error!bool {
    const got = try call(ev, func, v);
    if (got != .bool) return ev.fail("Expected testing function to have a boolean return type", &.{});
    return got.bool;
}

fn call(ev: *Eval, func: Value, v: Value) Error!Value {
    return eval.call.callValue(ev, func, .{ .positional = &.{v} });
}

/// One level deeper into the dict of a `select(d)`, as deep as the evaluator's calls may nest (a dict can hold a select of itself); the
/// caller steps back out (`ev.depth -= 1`). A sum is not counted: the sums a value nests are bounded already (`value.max_sum_depth`).
pub fn enter(ev: *Eval) Error!void {
    if (ev.depth == ev.limits.max_depth) return ev.fail("Starlark call stack overflow", &.{});
    ev.depth += 1;
}

/// starlark-rust's refusal of an argument of the wrong type.
fn paramType(ev: *Eval, param: []const u8, want: []const u8, v: Value) Error {
    const actual = try attrs.coerce.typeError(ev, ev.arena, v);
    return ev.fail("Type of parameter `{}` doesn't match, expected `{}`, actual `{}`", &.{ .{ .s = param }, .{ .s = want }, .{ .s = actual } });
}
