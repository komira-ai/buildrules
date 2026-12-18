//! `dynamic_actions(impl, attrs)` and what it makes (Buck2's app/buck2_dynamic_actions/src/dynamic_actions_globals.rs,
//! dynamic_actions_callable.rs and dynamic_actions.rs, at the commit engine/analysis/analysis.zig names).
//!
//! `dynamic_actions(impl = f, attrs = {"name": dynattrs.<type>(), ...})` makes a `DynamicActionCallable`. It takes a name when it is first
//! assigned to a global, and is called once its module is frozen: `c(name = value, ...)`, every attribute by name, each coerced to its
//! type (attrs.zig), gives a `DynamicAction`, which `ctx.actions.dynamic_output_new` registers (registry.zig). When the step runs, `f`
//! is called with `actions` (the step's `ctx.actions`) and each attribute by name, and returns a list of providers.
//!
//! `impl` must be a function made by `def` or `lambda`: the engine keeps a step as its function's module and name (registry.zig). The
//! refusals, in Buck2's words where Buck2 has them:
//!
//! | case | message |
//! |---|---|
//! | `impl` not made by `def` or `lambda` | ``dynamic_actions: `impl` must be a function made by `def` or `lambda`, got <repr>`` |
//! | an attribute named `actions` | ``Cannot define `actions` attribute`` |
//! | `impl` cannot be called with `actions` and each attribute by name, and nothing else | ``` `impl` function must be callable with given params``` |
//! | a call before the module is frozen | ``DynamicActionCallable can be called only if frozen`` |
//! | a call of one never assigned to a global | ``DynamicActionCallable must be exported (assigned to global variable)`` |
//! | an argument its type refuses | ``Error coercing attribute `<name>` `` then, under `Caused by:`, the refusal |
//! | a `DynamicAction` registered twice | ``dynamic_action data can be used only in one `dynamic_output_new` call`` |
//!
//! Written as Buck2 writes them: `DynamicActionCallable[<name>]` (`(unbound)` before it has one) until it is frozen, then
//! `DynamicActionsCallable[<name>]`; a `DynamicAction` as `DynamicActions<...>`.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const eval = @import("starlark_eval");
const attrs = @import("attrs.zig");
const Value = eval.value.Value;
const Args = eval.value.Args;
const Eval = eval.interp.Eval;
const Error = eval.interp.Error;
const Function = eval.value.Function;

/// A `DynamicActionCallable`.
pub const Callable = struct {
    impl: *Function,
    /// The attributes, in the order `attrs` gave them, and their types.
    names: []const []const u8,
    types: []const *const attrs.AttrType,
    /// The global it was first assigned to.
    name: ?[]const u8 = null,
    frozen: bool = false,

    pub fn toValue(c: *const Callable) Value {
        return .{ .host = .{ .kind = &callable_kind, .ptr = c } };
    }
};

pub const callable_kind: eval.value.HostKind = .{
    .name = "DynamicActionCallable",
    .repr = writeCallable,
    .call = call,
    .export_as = exportAs,
    .freeze = freeze,
};

fn callableOf(ptr: *const anyopaque) *Callable {
    return @ptrCast(@alignCast(@constCast(ptr)));
}

fn writeCallable(ptr: *const anyopaque, w: *Writer, _: usize) Writer.Error!void {
    const c = callableOf(ptr);
    if (c.frozen) return w.print("DynamicActionsCallable[{s}]", .{c.name orelse "(unbound)"});
    return w.print("DynamicActionCallable[{s}]", .{c.name orelse "(unbound)"});
}

fn exportAs(ptr: *const anyopaque, name: []const u8) void {
    const c = callableOf(ptr);
    if (c.name == null and !c.frozen) c.name = name;
}

fn freeze(ptr: *const anyopaque) void {
    const c = callableOf(ptr);
    if (c.frozen) return;
    c.frozen = true;
    eval.value.freeze(.{ .function = c.impl });
}

/// `c(name = value, ...)`: every attribute by name, each coerced to its type.
fn call(ev: *Eval, ptr: *const anyopaque, args: Args) Error!Value {
    const c = callableOf(ptr);
    if (!c.frozen) return ev.fail("DynamicActionCallable can be called only if frozen", &.{});
    const name = c.name orelse return ev.fail("DynamicActionCallable must be exported (assigned to global variable)", &.{});
    const params = try ev.arena.alloc(eval.args.Param, c.names.len);
    for (c.names, params) |n, *p| p.* = .{ .name = n, .required = true, .named_only = true };
    const given = try ev.arena.alloc(?Value, c.names.len);
    try eval.args.bind(ev, name, args, params, given);
    const values = try ev.arena.alloc(attrs.AttrValue, c.names.len);
    for (c.names, c.types, given, values) |n, t, g, *v| {
        v.* = attrs.coerce(ev, t, g.?) catch |e| {
            if (e != error.Starlark) return e;
            return ev.fail("Error coercing attribute `{}`\n\nCaused by:\n    {}", &.{ .{ .s = n }, .{ .s = ev.failure.message } });
        };
    }
    const d = try ev.arena.create(Actions);
    d.* = .{ .callable = c, .values = values };
    return d.toValue();
}

/// A `DynamicAction`: a callable and the values of its attributes, which one `dynamic_output_new` registers.
pub const Actions = struct {
    callable: *const Callable,
    values: []const attrs.AttrValue,
    /// Registered by a `dynamic_output_new`.
    taken: bool = false,

    pub fn toValue(d: *const Actions) Value {
        return .{ .host = .{ .kind = &actions_kind, .ptr = d } };
    }

    /// The dynamic action `v` is, or null.
    pub fn fromValue(v: Value) ?*Actions {
        if (v != .host or v.host.kind != &actions_kind) return null;
        return @ptrCast(@alignCast(@constCast(v.host.ptr)));
    }
};

pub const actions_kind: eval.value.HostKind = .{ .name = "DynamicAction", .repr = writeActions };

fn writeActions(_: *const anyopaque, w: *Writer, _: usize) Writer.Error!void {
    return w.writeAll("DynamicActions<...>");
}

// ---------------------------------------------------------------------------------------------------------------------------------
// dynamic_actions.

pub const b_dynamic_actions: eval.value.Builtin = .{ .name = "dynamic_actions", .call = dynamicActions };

/// The function `f` is, made by `def` or `lambda`, or the refusal of another value as the parameter `param` of `func`.
pub fn function(ev: *Eval, func: []const u8, param: []const u8, f: Value) Error!*Function {
    if (f != .function) return ev.fail("{}: `{}` must be a function made by `def` or `lambda`, got {}", &.{ .{ .s = func }, .{ .s = param }, .{ .v = f } });
    return f.function;
}

fn dynamicActions(ev: *Eval, _: ?Value, args: Args) Error!Value {
    const params = [_]eval.args.Param{
        .{ .name = "impl", .required = true, .named_only = true },
        .{ .name = "attrs", .required = true, .named_only = true },
    };
    var given: [params.len]?Value = undefined;
    try eval.args.bind(ev, "dynamic_actions", args, &params, &given);
    const want = "dict[str, DynamicAttrType]";
    const d = given[1].?;
    if (d != .dict) return eval.args.wrongType(ev, "dynamic_actions", "attrs", d, want);
    const map = d.dict.map;
    const names = try ev.arena.alloc([]const u8, map.count());
    const types = try ev.arena.alloc(*const attrs.AttrType, map.count());
    for (map.keys(), map.values(), names, types) |k, v, *n, *t| {
        if (k.value != .string) return eval.args.wrongType(ev, "dynamic_actions", "attrs", d, want);
        n.* = k.value.string;
        t.* = attrs.AttrType.fromValue(v) orelse return eval.args.wrongType(ev, "dynamic_actions", "attrs", d, want);
    }
    for (names) |n| if (std.mem.eql(u8, n, "actions")) return ev.fail("Cannot define `actions` attribute", &.{});
    const impl = try function(ev, "dynamic_actions", "impl", given[0].?);
    if (!callableWith(impl, names)) return ev.fail("`impl` function must be callable with given params", &.{});
    const c = try ev.arena.create(Callable);
    c.* = .{ .impl = impl, .names = names, .types = types };
    return c.toValue();
}

/// Whether `f` can be called with `actions` and each of `names` by name, and nothing else: each names a parameter other
/// than `*args` and `**kwargs`, or `**kwargs` takes it; and each parameter without a default is one of them. A `.bzl` file has no
/// positional-only parameter: its dialect refuses `/` (starlark_syntax, `Dialect.bzl`).
fn callableWith(f: *const Function, names: []const []const u8) bool {
    const c = f.code;
    for ([_][]const []const u8{ &.{"actions"}, names }) |list| for (list) |n| {
        const k = for (c.named, 0..) |p, k| {
            if (std.mem.eql(u8, p.name.text, n)) break k;
        } else {
            if (c.kwargs == null) return false;
            continue;
        };
        if (k == c.args or k == c.kwargs) return false;
    };
    for (c.named, f.defaults, 0..) |p, d, k| {
        if (d != null or k == c.args or k == c.kwargs) continue;
        if (std.mem.eql(u8, p.name.text, "actions")) continue;
        for (names) |n| {
            if (std.mem.eql(u8, n, p.name.text)) break;
        } else return false;
    }
    return true;
}
