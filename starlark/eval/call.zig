//! Calls: the arguments of a call expression evaluated and spread, and bound to the parameters of a function.
//!
//! The arguments are evaluated in the order they are written; the grammar puts `*args` after the positional and named arguments, and
//! `**kwargs` last (validate.zig). Binding follows Python's rules for the parameter kinds `def` has: positional-only (before `/`),
//! ordinary, `*args`, keyword-only (after `*` or `*args`) and `**kwargs`. The errors are starlark-go's texts (function.star checks
//! them): `function f missing 1 argument (mm)`, `function f got multiple values for parameter "mm"`, `function f got an unexpected keyword
//! argument "z"`, `function f accepts at most 2 positional arguments (3 given)`. A builtin or a bound method given a name by the `**`
//! argument that a named argument already gave fails `<name>: duplicate keyword arg: "<arg>"` (starlark-go's `dict.star`).

const std = @import("std");
const Allocator = std.mem.Allocator;
const syntax = @import("starlark_syntax");
const ast = syntax.ast;
const value = @import("value.zig");
const Value = value.Value;
const interp = @import("interp.zig");
const types = @import("types.zig");
const ops = @import("ops.zig");
const Eval = interp.Eval;
const Error = interp.Error;

/// The code of a `def` or `lambda` at `at` with the parameters `params`.
pub fn code(ev: *Eval, at: usize, name: []const u8, params: []const ast.Parameter, body: interp.Body) Error!*const interp.Code {
    var named: std.ArrayList(ast.Parameter.Named) = .empty;
    var positional_only: usize = 0;
    var positional: ?usize = null;
    var args: ?usize = null;
    var kwargs: ?usize = null;
    for (params) |p| switch (p.node) {
        .slash => positional_only = named.items.len,
        .no_args => positional = named.items.len,
        .normal => |n| try named.append(ev.arena, n),
        .args => |n| {
            positional = named.items.len;
            args = named.items.len;
            try named.append(ev.arena, n);
        },
        .kwargs => |n| {
            kwargs = named.items.len;
            try named.append(ev.arena, n);
        },
    };
    const c = try ev.arena.create(interp.Code);
    c.* = .{
        .name = name,
        .body = body,
        .scope = ev.module.resolution.scopes.get(at).?,
        .positional_only = positional_only,
        .positional = positional orelse named.items.len - @intFromBool(kwargs != null),
        .args = args,
        .kwargs = kwargs,
        .named = named.items,
    };
    return c;
}

/// Evaluates the call `c` at `span`: its callee, then its arguments, then the call.
pub fn callExpr(ev: *Eval, c: ast.Expr.Call, span: ast.Span) Error!Value {
    const callee = try ev.eval(c.callee);
    var positional: std.ArrayList(Value) = .empty;
    defer positional.deinit(ev.gpa);
    var named: std.ArrayList(value.Named) = .empty;
    defer named.deinit(ev.gpa);
    for (c.args) |a| switch (a.node) {
        .positional => |x| try positional.append(ev.gpa, try ev.eval(x)),
        .named => |n| try named.append(ev.gpa, .{ .name = n.name.text, .value = try ev.eval(n.value) }),
        .args, .kwargs => {},
    };
    const explicit = named.items.len;
    for (c.args) |a| switch (a.node) {
        .args => |x| {
            const xs = try ops.items(ev, try ev.eval(x), "argument after *");
            try positional.appendSlice(ev.gpa, xs);
        },
        .kwargs => |x| {
            const d = try ev.eval(x);
            if (d != .dict) return ev.fail("argument after ** must be a dict, not {}", &.{.{ .t = d }});
            for (d.dict.map.keys(), d.dict.map.values()) |k, v| {
                if (k.value != .string) return ev.fail("keywords must be strings, not {}", &.{.{ .t = k.value }});
                if (builtinName(callee)) |name| {
                    for (named.items[0..explicit]) |n| {
                        if (!std.mem.eql(u8, n.name, k.value.string)) continue;
                        return ev.fail("{}: duplicate keyword arg: {}", &.{ .{ .s = name }, .{ .v = k.value } });
                    }
                }
                try named.append(ev.gpa, .{ .name = k.value.string, .value = v });
            }
        },
        .positional, .named => {},
    };
    ev.call_span = span;
    ev.next_site = span;
    return callValue(ev, callee, .{ .positional = positional.items, .named = named.items });
}

/// The name of a builtin or of a bound method; null for any other callee.
fn builtinName(callee: Value) ?[]const u8 {
    return switch (callee) {
        .builtin => |b| b.name,
        .bound => |b| b.method.name,
        else => null,
    };
}

/// Calls `callee` with `args`. `args` is only read during the call: a builtin that keeps an argument list copies it.
pub fn callValue(ev: *Eval, callee: Value, args: value.Args) Error!Value {
    const site = ev.next_site;
    ev.next_site = null;
    try ev.step();
    if (ev.depth == ev.limits.max_depth) return ev.fail("Starlark call stack overflow", &.{});
    ev.depth += 1;
    defer ev.depth -= 1;
    const frame: interp.Call = .{ .callee = callee, .site = ev.module, .span = site, .parent = ev.calls };
    ev.calls = &frame;
    defer ev.calls = frame.parent;
    return switch (callee) {
        .function => |f| callFunction(ev, f, args),
        .builtin => |b| b.call(ev, null, args),
        .bound => |b| b.method.call(ev, b.receiver, args),
        .record_type => |t| @import("record.zig").call(ev, t, args),
        .enum_type => |t| @import("enums.zig").call(ev, t, args),
        .partial => |p| @import("partial.zig").call(ev, p, args),
        .host => |h| if (h.kind.call) |c| c(ev, h.ptr, args) else ev.fail("invalid call of non-function ({})", &.{.{ .t = callee }}),
        else => ev.fail("invalid call of non-function ({})", &.{.{ .t = callee }}),
    };
}

fn callFunction(ev: *Eval, f: *value.Function, args: value.Args) Error!Value {
    const c = f.code;
    const n = c.scope.slots;
    // A frame no nested function reads is given back when the call returns; one that is read lives as long as the values do.
    const persistent = c.scope.captured;
    // A persistent frame is made before the slots: after the `defer` the only exits are the call's own (bind's error, the return).
    var local: interp.Frame = undefined;
    const frame = if (persistent) try ev.arena.create(interp.Frame) else &local;
    const slots = try (if (persistent) ev.arena else ev.gpa).alloc(?Value, n);
    defer if (!persistent) ev.gpa.free(slots);
    @memset(slots, null);
    frame.* = .{ .slots = slots, .parent = f.env, .persistent = persistent };
    try bind(ev, f, args, slots);
    return ev.runFunction(f, frame);
}

/// Binds `args` to the parameters of `f`, in `slots` (its first slots are its named parameters, in order).
fn bind(ev: *Eval, f: *value.Function, args: value.Args, slots: []?Value) Error!void {
    const c = f.code;
    const kwargs = if (c.kwargs != null) try ops.newDict(ev) else null;
    // The positional arguments fill the positional parameters; the rest go to `*args`.
    const fill = @min(args.positional.len, c.positional);
    for (args.positional[0..fill], 0..) |v, i| slots[i] = v;
    if (c.args) |a| {
        slots[a] = .{ .tuple = try ev.arena.dupe(Value, args.positional[fill..]) };
    } else if (args.positional.len > fill) {
        return ev.fail("function {} accepts at most {} positional arguments ({} given)", &.{ .{ .s = c.name }, .{ .u = c.positional }, .{ .u = args.positional.len } });
    }
    for (args.named) |a| {
        const i = for (c.named, 0..) |p, i| {
            if (i >= c.positional_only and i != c.args and i != c.kwargs and std.mem.eql(u8, p.name.text, a.name)) break i;
        } else null;
        if (i) |k| {
            if (slots[k] != null) return multiple(ev, c, a.name);
            slots[k] = a.value;
            continue;
        }
        const d = kwargs orelse return ev.fail("function {} got an unexpected keyword argument \"{}\"", &.{ .{ .s = c.name }, .{ .s = a.name } });
        const key = Value{ .string = a.name };
        if (d.map.contains(try value.keyOf(ev, key))) return multiple(ev, c, a.name);
        try d.put(ev, key, a.value);
    }
    if (kwargs) |d| slots[c.kwargs.?] = .{ .dict = d };
    // The parameters still unset take their defaults; those without one are missing.
    var missing: std.ArrayList(u8) = .empty;
    var count: usize = 0;
    for (c.named, f.defaults, 0..) |p, d, i| {
        if (slots[i] != null) continue;
        if (d) |v| {
            slots[i] = v;
            continue;
        }
        if (count != 0) try missing.appendSlice(ev.arena, ", ");
        try missing.appendSlice(ev.arena, p.name.text);
        count += 1;
    }
    if (count != 0) return ev.fail("function {} missing {} argument{} ({})", &.{ .{ .s = c.name }, .{ .u = count }, .{ .s = if (count == 1) "" else "s" }, .{ .s = missing.items } });
    // The type of `*args` is each extra positional argument's, the type of `**kwargs` each extra named argument's.
    for (c.named, f.param_types, 0..) |p, t, i| if (t) |ty| {
        const v = slots[i].?;
        const each: []const Value = if (i == c.args) v.tuple else if (i == c.kwargs) v.dict.map.values() else &.{v};
        for (each) |x| try types.check(ev, ty, x, p.name.text);
    };
}

fn multiple(ev: *Eval, c: *const interp.Code, name: []const u8) Error {
    return ev.fail("function {} got multiple values for parameter \"{}\"", &.{ .{ .s = c.name }, .{ .s = name } });
}
