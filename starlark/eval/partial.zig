//! `partial(func, *args, **kwargs)`, as starlark-rust has it (stdlib/partial.rs at the commit starlark/conformance/data/PINS.tsv pins):
//! a function that calls `func` with the arguments it was made with before those of its own call: its positional arguments first, then
//! the call's; its named arguments first, then the call's. A call that names an argument the partial already has fails
//! ``partial() got multiple values for argument `x` ``. Its type is "function"; it is written `partial(f, *[1,"a"], **{k:2})`.

const std = @import("std");
const value = @import("value.zig");
const Value = value.Value;
const Args = value.Args;
const call_mod = @import("call.zig");
const interp = @import("interp.zig");
const Eval = interp.Eval;
const Error = interp.Error;

/// `partial(func, /, *args, **kwargs)`: the arguments are kept as they are; `func` is called only when the partial is.
pub fn partialFn(ev: *Eval, _: ?Value, args: Args) Error!Value {
    if (args.positional.len == 0) return ev.fail("partial: missing argument for func", &.{});
    const p = try ev.arena.create(value.Partial);
    p.* = .{
        .func = args.positional[0],
        .positional = try ev.arena.dupe(Value, args.positional[1..]),
        .named = try ev.arena.dupe(value.Named, args.named),
    };
    return .{ .partial = p };
}

/// A call of `p` with `args`.
pub fn call(ev: *Eval, p: *const value.Partial, args: Args) Error!Value {
    for (args.named) |n| {
        for (p.named) |m| {
            if (std.mem.eql(u8, n.name, m.name)) return ev.fail("partial() got multiple values for argument `{}`", &.{.{ .s = n.name }});
        }
    }
    const positional = try std.mem.concat(ev.arena, Value, &.{ p.positional, args.positional });
    const named = try std.mem.concat(ev.arena, value.Named, &.{ p.named, args.named });
    return call_mod.callValue(ev, p.func, .{ .positional = positional, .named = named });
}
