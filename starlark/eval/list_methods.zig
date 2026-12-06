//! The methods of lists (`[].append(x)`), as starlark-rust's `values/types/list/value.rs` has them (the commit
//! starlark/conformance/data/PINS.tsv pins).

const std = @import("std");
const syntax = @import("starlark_syntax");
const value = @import("value.zig");
const Value = value.Value;
const Args = value.Args;
const interp = @import("interp.zig");
const ops = @import("ops.zig");
const args_ = @import("args.zig");
const methods = @import("methods.zig");
const Eval = interp.Eval;
const Error = interp.Error;
const Method = methods.Method;
const method = methods.method;

/// The methods, sorted by name.
pub const table = [_]Method{
    method("append", listAppend),
    method("clear", listClear),
    method("extend", listExtend),
};

/// `list.append(x)`.
fn listAppend(ev: *Eval, self: ?Value, args: Args) Error!Value {
    try args.count(ev, "append", 1, 1);
    const l = self.?.list;
    try l.checkMutable(ev, "append to");
    try l.items.append(ev.arena, args.positional[0]);
    return .none;
}

/// `list.clear()`.
fn listClear(ev: *Eval, self: ?Value, args: Args) Error!Value {
    try args.count(ev, "clear", 0, 0);
    const l = self.?.list;
    try l.checkMutable(ev, "clear");
    l.items.clearRetainingCapacity();
    return .none;
}

/// `list.extend(iterable)`.
fn listExtend(ev: *Eval, self: ?Value, args: Args) Error!Value {
    try args.count(ev, "extend", 1, 1);
    const l = self.?.list;
    try l.checkMutable(ev, "extend");
    const xs = try ops.items(ev, args.positional[0], "extend");
    try l.items.appendSlice(ev.arena, xs);
    return .none;
}
