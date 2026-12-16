//! `transitive_set()`, the definition of a kind of transitive set, as Buck2 has it (app/buck2_build_api/src/interpreter/rule_defs/
//! transitive_set/transitive_set_definition.rs at the commit tset.zig names).
//!
//! `transitive_set(args_projections = {...}, json_projections = {...}, reductions = {...})`, each parameter named and optional, each a
//! dict of names to functions: a projection takes a node's value (`def project(value)`), a reduction the reduced values of the node's
//! children and its value (`def reduce(children, value)`). The projections of both kinds share one list, the arguments projections
//! first, in the order given; a json projection named as an arguments one takes its place. A definition is named by the first global
//! it is assigned to (`FooSet = transitive_set()`), and its identity is that name and the file of the `transitive_set()` call: two
//! definitions of one name and file are one, equal and one key of a dict. Named, it is a type annotation (`def f(s: FooSet)`) that a
//! set of it matches. It is written as its name (`FooSet`), or `unnamed transitive set`; its type is `TransitiveSetDefinition`; its one
//! attribute is `type`, its name (`TransitiveSetDefinition` while it has none).
//!
//! The refusals, in Buck2's words where Buck2 has them:
//!
//! | case | message |
//! |---|---|
//! | a call outside a `.bzl` file | ``` `transitive_set()` can only be used in `bzl` files ``` |
//! | a parameter that is not a dict of names to functions | ``Type of parameter `args_projections` doesn't match, expected `None \| dict[str, typing.Callable[[typing.Any], typing.Any]]`, actual `int (repr: 1)` `` (reductions: `typing.Callable[[list[typing.Any], typing.Any], typing.Any]`) |
//! | a function that one value (two for a reduction) cannot be passed to by position | ``Invalid `args_projections` entry `foo` `` then, under `Caused by:`, ``Callable of type `function` does not match the expected signature `typing.Callable[[typing.Any], typing.Any]` `` |

const std = @import("std");
const Writer = std.Io.Writer;
const eval = @import("starlark_eval");
const rule = @import("rule");
const Value = eval.value.Value;
const Args = eval.value.Args;
const Eval = eval.interp.Eval;
const Error = eval.interp.Error;

/// What a projection makes of a node's value: arguments of a command line, or a value `write_json` writes.
pub const Kind = enum {
    args,
    json,

    /// Buck2's short name of the kind, in its refusals.
    pub fn text(k: Kind) []const u8 {
        return @tagName(k);
    }

    /// The method that projects as this kind.
    pub fn method(k: Kind) []const u8 {
        return switch (k) {
            .args => "project_as_args",
            .json => "project_as_json",
        };
    }
};

pub const Projection = struct { name: []const u8, kind: Kind, func: Value };
pub const Reduction = struct { name: []const u8, func: Value };

/// A definition: its name once a global names it, the file of its call, its projections and its reductions.
pub const Definition = struct {
    name: ?[]const u8 = null,
    /// `cell//path` of the `.bzl` file that called `transitive_set()`.
    file: []const u8,
    projections: []const Projection,
    reductions: []const Reduction,
    frozen: bool = false,
    /// Its address, the key of a definition no global has named yet (`key`).
    addr: usize = 0,
    /// Its identity as a type once named (a hash of its name and file), and the type it names.
    custom: eval.types.Custom = undefined,
    ty: eval.types.Type = undefined,

    pub fn toValue(d: *const Definition) Value {
        return .{ .host = .{ .kind = &kind, .ptr = d } };
    }

    /// The definition `v` is, or null.
    pub fn fromValue(v: Value) ?*const Definition {
        if (v != .host or v.host.kind != &kind) return null;
        return @ptrCast(@alignCast(v.host.ptr));
    }

    /// Whether `e` is this definition: the same one, or one of the same name and file.
    pub fn same(d: *const Definition, e: *const Definition) bool {
        if (d == e) return true;
        const x = d.name orelse return false;
        const y = e.name orelse return false;
        return std.mem.eql(u8, x, y) and std.mem.eql(u8, d.file, e.file);
    }

    /// Buck2's debug text of a definition, in its refusals: `TransitiveSetDefinition(FooSet declared in root//pkg/defs.bzl)`.
    pub fn debug(d: *const Definition, w: *Writer) Writer.Error!void {
        try w.print("TransitiveSetDefinition({s} declared in {s})", .{ d.name.?, d.file });
    }

    /// The index of the projection `name`, or null.
    pub fn projection(d: *const Definition, name: []const u8) ?usize {
        for (d.projections, 0..) |p, i| {
            if (std.mem.eql(u8, p.name, name)) return i;
        }
        return null;
    }
};

pub const kind: eval.value.HostKind = .{
    .name = "TransitiveSetDefinition",
    .repr = write,
    .freeze = freeze,
    .export_as = exportAs,
    .attr = attr,
    .attr_names = attrNames,
    .equals = equals,
    .key = key,
    .as_type = asType,
};

fn of(ptr: *const anyopaque) *Definition {
    return @ptrCast(@alignCast(@constCast(ptr)));
}

fn write(ptr: *const anyopaque, w: *Writer, _: usize) Writer.Error!void {
    return w.writeAll(of(ptr).name orelse "unnamed transitive set");
}

fn freeze(ptr: *const anyopaque) void {
    const d = of(ptr);
    if (d.frozen) return;
    d.frozen = true;
    for (d.projections) |p| eval.value.freeze(p.func);
    for (d.reductions) |r| eval.value.freeze(r.func);
}

/// The first global a definition is assigned to names it (Buck2: the first export wins).
fn exportAs(ptr: *const anyopaque, name: []const u8) void {
    const d = of(ptr);
    if (d.name != null) return;
    d.name = name;
    var h = std.hash.Wyhash.init(0);
    h.update(d.file);
    h.update(&.{0});
    h.update(name);
    d.custom = .{ .name = name, .id = h.final(), .matches = isSetOf };
    d.ty = .{ .custom = &d.custom };
}

/// Whether `v` is a transitive set of the definition whose identity is `id` (set.zig answers for a set).
fn isSetOf(id: u64, v: Value) bool {
    const s = @import("set.zig").Set.fromValue(v) orelse return false;
    return s.definition.custom.id == id;
}

fn attr(_: *Eval, ptr: *const anyopaque, name: []const u8) Error!?Value {
    if (!std.mem.eql(u8, name, "type")) return null;
    return .{ .string = of(ptr).name orelse "TransitiveSetDefinition" };
}

fn attrNames(_: *Eval, _: *const anyopaque) Error![]const []const u8 {
    return &.{"type"};
}

fn equals(_: *Eval, ptr: *const anyopaque, other: Value) Error!bool {
    const e = Definition.fromValue(other) orelse return false;
    return of(ptr).same(e);
}

/// Named, its identity (a hash of its name and file): two definitions of one name and file are equal (`equals`), so they have one key.
/// Unnamed, its address: it is equal only to itself.
fn key(ptr: *const anyopaque) []const u8 {
    const d = of(ptr);
    return if (d.name == null) std.mem.asBytes(&d.addr) else std.mem.asBytes(&d.custom.id);
}

fn asType(ptr: *const anyopaque) ?*const eval.types.Type {
    const d = of(ptr);
    if (d.name == null) return null;
    return &d.ty;
}

// ---------------------------------------------------------------------------------------------------------------------------------
// transitive_set().

pub const builtin: eval.value.Builtin = .{ .name = "transitive_set", .call = call };

const projection_type = "None | dict[str, typing.Callable[[typing.Any], typing.Any]]";
const reduction_type = "None | dict[str, typing.Callable[[list[typing.Any], typing.Any], typing.Any]]";

fn call(ev: *Eval, _: ?Value, args: Args) Error!Value {
    var out: [3]?Value = undefined;
    try eval.args.bind(ev, "transitive_set", args, &.{
        .{ .name = "args_projections", .named_only = true },
        .{ .name = "json_projections", .named_only = true },
        .{ .name = "reductions", .named_only = true },
    }, &out);
    const params = [3][]const u8{ "args_projections", "json_projections", "reductions" };
    const types = [3][]const u8{ projection_type, projection_type, reduction_type };
    for (&out, params, types) |*o, p, t| {
        const v = o.* orelse continue;
        if (!isFunctions(v)) return rule.spec.paramType(ev, p, t, v);
        // None is no entries, as an absent parameter.
        if (v == .none) o.* = null;
    }
    if (!std.mem.endsWith(u8, ev.module.at.path, ".bzl")) return ev.fail("`transitive_set()` can only be used in `bzl` files", &.{});
    var projections: std.ArrayList(Projection) = .empty;
    for ([2]Kind{ .args, .json }, out[0..2], params[0..2]) |k, given, param| {
        const d = (given orelse continue).dict;
        for (d.map.keys(), d.map.values()) |name, f| {
            try checkSignature(ev, param, name.value.string, f, 1);
            const p: Projection = .{ .name = name.value.string, .kind = k, .func = f };
            for (projections.items) |*x| {
                if (std.mem.eql(u8, x.name, p.name)) {
                    x.* = p;
                    break;
                }
            } else try projections.append(ev.arena, p);
        }
    }
    var reductions: std.ArrayList(Reduction) = .empty;
    if (out[2]) |given| {
        for (given.dict.map.keys(), given.dict.map.values()) |name, f| {
            try checkSignature(ev, "reductions", name.value.string, f, 2);
            try reductions.append(ev.arena, .{ .name = name.value.string, .func = f });
        }
    }
    const d = try ev.arena.create(Definition);
    d.* = .{ .file = try std.fmt.allocPrint(ev.arena, "{f}", .{ev.module.at}), .projections = projections.items, .reductions = reductions.items, .addr = @intFromPtr(d) };
    return d.toValue();
}

/// Whether `v` is None or a dict of strings to callables.
fn isFunctions(v: Value) bool {
    if (v == .none) return true;
    if (v != .dict) return false;
    for (v.dict.map.keys(), v.dict.map.values()) |k, f| {
        if (k.value != .string or !eval.types.callable.matches(f)) return false;
    }
    return true;
}

/// Refuses the entry `name` of `param` when `f` cannot be called with `n` values by position (a `def` or a `lambda` whose parameters
/// do not take them; any other callable may be).
fn checkSignature(ev: *Eval, param: []const u8, name: []const u8, f: Value, n: usize) Error!void {
    if (f != .function or accepts(f.function, n)) return;
    const expected = if (n == 1) "typing.Callable[[typing.Any], typing.Any]" else "typing.Callable[[list[typing.Any], typing.Any], typing.Any]";
    return ev.fail("Invalid `{}` entry `{}`\n\nCaused by:\n    Callable of type `function` does not match the expected signature `{}`", &.{ .{ .s = param }, .{ .s = name }, .{ .s = expected } });
}

/// Whether `f` can be called with `n` values by position and nothing else: it has room for them, and every parameter without a
/// default is one of them.
fn accepts(f: *const eval.value.Function, n: usize) bool {
    const c = f.code;
    if (n > c.positional and c.args == null) return false;
    for (c.named, f.defaults, 0..) |_, d, i| {
        if (i == c.args or i == c.kwargs or d != null) continue;
        if (i >= n or i >= c.positional) return false;
    }
    return true;
}
