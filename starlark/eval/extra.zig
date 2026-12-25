//! The library extensions of starlark-rust that Buck2 turns on (app/buck2_interpreter_for_build/src/interpreter/globals.rs,
//! `starlark_library_extensions_for_buck2`) and the universe did not have: `filter` and `map` (starlark-rust's stdlib/extra.rs) and
//! `namespace` (values/types/namespace/globals.rs).
//!
//! - `filter(func, seq, /)`: the items of `seq` for which `func(item)` is true, as a list; `filter(None, seq)` the items that are not
//!   `None`.
//! - `map(func, seq, /)`: `func(item)` for each item of `seq`, as a list.
//! - `namespace(**kwargs)`: a namespace of the named arguments (a struct whose type is `namespace`); a positional argument is refused.

const std = @import("std");
const value = @import("value.zig");
const Value = value.Value;
const Builtin = value.Builtin;
const Args = value.Args;
const args_mod = @import("args.zig");
const call = @import("call.zig");
const interp = @import("interp.zig");
const ops = @import("ops.zig");
const types = @import("types.zig");
const Eval = interp.Eval;
const Error = interp.Error;

pub const b_filter: Builtin = .{ .name = "filter", .call = filterFn };
pub const b_map: Builtin = .{ .name = "map", .call = mapFn };
pub const b_namespace: Builtin = .{ .name = "namespace", .call = namespaceFn };

const pos = [_]args_mod.Param{
    .{ .name = "func", .required = true, .positional_only = true },
    .{ .name = "seq", .required = true, .positional_only = true },
};

fn filterFn(ev: *Eval, _: ?Value, args: Args) Error!Value {
    var out: [2]?Value = undefined;
    try args_mod.bind(ev, "filter", args, &pos, &out);
    const func = out[0].?;
    if (func != .none and !types.callable.matches(func)) return args_mod.wrongType(ev, "filter", "func", func, "None | typing.Callable");
    const l = try ops.newList(ev, 0);
    for (try ops.items(ev, out[1].?, "filter")) |x| {
        const keep = if (func == .none) x != .none else (try call1(ev, func, x)).truth();
        if (keep) try l.items.append(ev.arena, x);
    }
    return .{ .list = l };
}

fn mapFn(ev: *Eval, _: ?Value, args: Args) Error!Value {
    var out: [2]?Value = undefined;
    try args_mod.bind(ev, "map", args, &pos, &out);
    const func = out[0].?;
    if (!types.callable.matches(func)) return args_mod.wrongType(ev, "map", "func", func, "typing.Callable");
    const xs = try ops.items(ev, out[1].?, "map");
    const l = try ops.newList(ev, xs.len);
    for (xs) |x| l.items.appendAssumeCapacity(try call1(ev, func, x));
    return .{ .list = l };
}

fn namespaceFn(ev: *Eval, _: ?Value, args: Args) Error!Value {
    if (args.positional.len != 0) return ev.fail("Wrong number of positional arguments, expected 0, got {}", &.{.{ .u = args.positional.len }});
    const names = try ev.arena.alloc([]const u8, args.named.len);
    const values = try ev.arena.alloc(Value, args.named.len);
    for (args.named, names, values) |n, *name, *v| {
        name.* = n.name;
        v.* = n.value;
    }
    const s = try ev.arena.create(value.Struct);
    s.* = .{ .names = names, .values = values, .kind = .namespace };
    return .{ .structure = s };
}

fn call1(ev: *Eval, f: Value, x: Value) Error!Value {
    const xs = [1]Value{x};
    return call.callValue(ev, f, .{ .positional = &xs });
}
