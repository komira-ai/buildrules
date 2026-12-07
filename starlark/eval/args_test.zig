//! Arguments bound to a builtin's parameters (args.zig): by position, by name, positional-only and named-only, required and optional,
//! and each binding error, through a builtin that gives back what it was bound to.

const std = @import("std");
const kit = @import("testkit.zig");
const eval = kit.eval;
const Value = eval.value.Value;
const Args = eval.value.Args;
const Eval = eval.interp.Eval;
const Error = eval.interp.Error;

/// `probe(p, q=, *, n=)`: `p` positional-only and required, `q` either way, `n` named-only. Gives the tuple of the three, `"-"` for one
/// not given.
fn probe(ev: *Eval, _: ?Value, args: Args) Error!Value {
    var out: [3]?Value = undefined;
    try eval.args.bind(ev, "probe", args, &.{
        .{ .name = "p", .required = true, .positional_only = true },
        .{ .name = "q" },
        .{ .name = "n", .named_only = true },
    }, &out);
    const items = try ev.arena.alloc(Value, 3);
    for (out, items) |o, *i| i.* = o orelse Value{ .string = "-" };
    return .{ .tuple = items };
}

/// `typed(x)`: refuses anything but a string, with `wrongType`.
fn typed(ev: *Eval, _: ?Value, args: Args) Error!Value {
    var out: [1]?Value = undefined;
    try eval.args.bind(ev, "typed", args, &.{.{ .name = "x", .required = true }}, &out);
    if (out[0].? != .string) return eval.args.wrongType(ev, "typed", "x", out[0].?, "string");
    return out[0].?;
}

const b_probe: eval.value.Builtin = .{ .name = "probe", .call = probe };
const b_typed: eval.value.Builtin = .{ .name = "typed", .call = typed };
const extra: eval.resolve.Predeclared = .{ .names = &.{ "probe", "typed" }, .values = &.{ .{ .builtin = &b_probe }, .{ .builtin = &b_typed } } };

test "arguments bind by position and by name, named-only parameters skipped by position" {
    try kit.expectRunsWith(
        \\assert_eq(probe(1), (1, "-", "-"))
        \\assert_eq(probe(1, 2), (1, 2, "-"))
        \\assert_eq(probe(1, q = 2), (1, 2, "-"))
        \\assert_eq(probe(1, n = 3), (1, "-", 3))
        \\assert_eq(probe(1, 2, n = 3), (1, 2, 3))
        \\assert_eq(probe(1, n = 3, q = 2), (1, 2, 3))
        \\assert_eq(typed("s"), "s")
    , .{ .extra = extra });
}

test "each binding error: too many positional, unknown name, a positional-only name, twice, missing, the wrong type" {
    const o: kit.Options = .{ .extra = extra };
    try kit.expectErrorWith("probe(1, 2, 3)", "probe: got 3 arguments, want at most 2", o);
    try kit.expectErrorWith("probe(1, z = 3)", "probe: unexpected keyword argument \"z\"", o);
    try kit.expectErrorWith("probe(p = 1)", "probe: unexpected keyword argument \"p\"", o);
    try kit.expectErrorWith("probe(1, 2, q = 2)", "probe: got multiple values for parameter \"q\"", o);
    try kit.expectErrorWith("probe()", "probe: missing argument for p", o);
    try kit.expectErrorWith("probe(q = 2)", "probe: missing argument for p", o);
    try kit.expectErrorWith("typed(1)", "typed: for parameter x: got int, want string", o);
}
