//! What `starlark run` predeclares beyond the universe, as starlark-rust's test harness (starlark/src/assert/assert.rs) and starlark-go's
//! predeclare them for the conformance scripts (starlark/conformance/README.md, "The interpreter contract"):
//!
//! - for every file `run` evaluates: `fibonacci`, the list upstream's `test_functions` defines (control.star iterates it);
//! - for `asserts.star` only: `catch(f)` (calls `f()`; the message of the error it failed with, or None), `matches(pattern, s)` (whether
//!   the pattern matches somewhere in `s`, in the subset of Go's regular expressions the conformance runner matches, regex.zig) and
//!   `_freeze(x)` (freezes `x`).

const std = @import("std");
const eval = @import("starlark_eval");
const regex = @import("conformance_regex");
const Value = eval.value.Value;
const Args = eval.value.Args;
const Eval = eval.interp.Eval;
const Error = eval.interp.Error;
const Predeclared = eval.resolve.Predeclared;

const fibonacci_items = [_]Value{
    Value.of(0), Value.of(1), Value.of(1),  Value.of(2),  Value.of(3),  Value.of(5),
    Value.of(8), Value.of(13), Value.of(21), Value.of(34), Value.of(55), Value.of(89),
};

/// The predeclared names of every file `run` evaluates: the universe and `fibonacci`. `fibonacci` is a new frozen list each time.
pub fn forFiles(arena: std.mem.Allocator) std.mem.Allocator.Error!Predeclared {
    const l = try arena.create(eval.value.List);
    l.* = .{ .frozen = true };
    try l.items.appendSlice(arena, &fibonacci_items);
    const extra: Predeclared = .{ .names = &.{"fibonacci"}, .values = try arena.dupe(Value, &.{.{ .list = l }}) };
    return eval.builtins.merge(arena, eval.builtins.universe, extra);
}

const b_catch: eval.value.Builtin = .{ .name = "catch", .call = catchFn };
const b_freeze: eval.value.Builtin = .{ .name = "freeze", .call = freezeFn };
const b_matches: eval.value.Builtin = .{ .name = "matches", .call = matchesFn };

/// The predeclared names of `asserts.star`: the universe and `catch`, `matches` and `_freeze`.
pub fn forAsserts(arena: std.mem.Allocator) std.mem.Allocator.Error!Predeclared {
    const extra: Predeclared = .{
        .names = &.{ "_freeze", "catch", "matches" },
        .values = &.{ .{ .builtin = &b_freeze }, .{ .builtin = &b_catch }, .{ .builtin = &b_matches } },
    };
    return eval.builtins.merge(arena, eval.builtins.universe, extra);
}

fn catchFn(ev: *Eval, _: ?Value, args: Args) Error!Value {
    try args.count(ev, "catch", 1, 1);
    _ = eval.call.callValue(ev, args.positional[0], .{ .positional = &.{} }) catch |e| {
        if (e != error.Starlark) return e;
        return .{ .string = ev.failure.message };
    };
    return .none;
}

fn freezeFn(ev: *Eval, _: ?Value, args: Args) Error!Value {
    try args.count(ev, "freeze", 1, 1);
    eval.value.freeze(args.positional[0]);
    return .none;
}

fn matchesFn(ev: *Eval, _: ?Value, args: Args) Error!Value {
    try args.count(ev, "matches", 2, 2);
    const pattern = args.positional[0];
    const s = args.positional[1];
    if (pattern != .string or s != .string) return ev.fail("matches: got {} and {}, want two strings", &.{ .{ .t = pattern }, .{ .t = s } });
    var bad: usize = 0;
    const p = regex.compile(ev.arena, pattern.string, &bad) catch |e| return switch (e) {
        error.OutOfMemory => ev.oom(),
        error.Unsupported => ev.fail("matches: the pattern {} is outside the subset the conformance runner matches (at offset {})", &.{ .{ .v = pattern }, .{ .u = bad } }),
    };
    return .{ .bool = p.matchesSomeLine(s.string) };
}
