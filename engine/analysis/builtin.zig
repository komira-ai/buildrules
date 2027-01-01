//! The builtin providers of Buck2 (app/buck2_build_api's `#[internal_provider]`s and the configuration providers, at the commit
//! analysis.zig names), each with Buck2's parameters, field names, types and defaults: what a call of one takes and the instance it
//! makes. The providers are in build_info.zig (`DefaultInfo`, `RunInfo`, ...), test_info.zig (`ExternalRunnerTestInfo`),
//! config_info.zig (`ConfigurationInfo`, ...) and transition_info.zig (`TransitionInfo`); this file is what they share, and the table of
//! them all (`all`).
//!
//! A builtin provider is a provider type (provider.zig) with a `Spec`. A call binds its arguments to the spec's parameters (each
//! positional or named, named only, or positional only, as Buck2 declares it), checks each argument given against the parameter's type
//! (``Type of parameter `a` doesn't match, expected `int`, actual `string (repr: "x")` ``, typing.zig writes the types), gives each
//! parameter not given its default, and makes the instance's fields from them (`Spec.make`; the fields are the parameters, one for one,
//! when it is null), checked (`Spec.check`). An instance is written `RunInfo(args=cmd_args())`, its fields in Buck2's order, and its
//! type is the provider's name (`type(RunInfo())` is `RunInfo`); the provider is written as its name and its type is Buck2's callable
//! type (`run_info_callable`).
//!
//! Some providers check their fields again once the analysis froze them (Buck2's freeze validators: a dict a provider holds may change
//! after the call): `checkFrozen`, over every provider instance the analysis returned, at any depth.

const std = @import("std");
const Allocator = std.mem.Allocator;
const eval = @import("starlark_eval");
const rule = @import("rule");
const provider = @import("provider.zig");
const collection = @import("collection.zig");
const typing = @import("typing.zig");
const build_info = @import("build_info.zig");
const test_info = @import("test_info.zig");
const config_info = @import("config_info.zig");
const transition_info = @import("transition_info.zig");
const Value = eval.value.Value;
const Args = eval.value.Args;
const Eval = eval.interp.Eval;
const Error = eval.interp.Error;
const Type = eval.types.Type;
const Instance = provider.Instance;

/// The value a parameter takes when a call does not give it.
pub const Default = enum {
    /// No default: the call must give it.
    required,
    /// None.
    none,
    /// False.
    false,
    /// A new empty list.
    empty_list,
    /// A new empty dict.
    empty_dict,
};

/// A parameter of a builtin provider: its name, its type, its default, and how a call may give it.
pub const Param = struct {
    name: []const u8,
    ty: *const Type,
    default: Default = .none,
    style: enum { either, named, positional } = .named,
};

/// A builtin provider: its name, parameters and fields, and how its fields are made and checked.
pub const Spec = struct {
    name: []const u8,
    params: []const Param,
    /// The fields of an instance, in Buck2's order: its attributes, and the order it is written in.
    fields: []const []const u8,
    /// The fields made from the arguments (`args`, one for each parameter, in their order, a default in place of each one not given);
    /// null: the fields are the arguments.
    make: ?*const fn (ev: *Eval, args: []const Value) Error![]const Value = null,
    /// Checks the fields once made, and again once frozen (Buck2's validator); null: none.
    check: ?*const fn (ev: *Eval, fields: []const Value) Error!void = null,
    /// Checks the fields once frozen only (`WorkerInfo`); null: none.
    frozen: ?*const fn (ev: *Eval, fields: []const Value) Error!void = null,
    /// The attributes an instance has besides its fields (`ConfigurationInfo`'s methods), and their names; null: none.
    attr: ?*const fn (ev: *Eval, i: *const Instance, name: []const u8) Error!?Value = null,
    attr_names: []const []const u8 = &.{},
};

/// The provider type of `s`, a constant: its kinds are made at compile time, `type(P)` Buck2's callable type (`run_info_callable`) and
/// `type(P())` the name.
pub fn of(comptime s: *const Spec) provider.Provider {
    const fields = comptime blk: {
        var out: [s.fields.len]provider.Field = undefined;
        for (s.fields, &out) |n, *f| f.* = .{ .name = n, .ty = &eval.types.any, .default = null };
        const final = out;
        break :blk &final;
    };
    return .{ .name = s.name, .file = "", .fields = fields, .ty = provider.builtinType(s.name), .builtin = .{
        .spec = s,
        .callable = provider.callableKind(callableName(s.name)),
        .instance = provider.instanceKind(s.name),
    } };
}

/// `RunInfo` -> `run_info_callable` (Buck2's `<Name>Callable` in snake case).
fn callableName(comptime name: []const u8) []const u8 {
    comptime {
        var out: []const u8 = "";
        for (name, 0..) |c, i| {
            if (std.ascii.isUpper(c)) {
                if (i != 0) out = out ++ "_";
                out = out ++ .{std.ascii.toLower(c)};
            } else out = out ++ .{c};
        }
        return out ++ "_callable";
    }
}

/// A call of the builtin provider `p`: the instance it makes, or Buck2's refusal.
pub fn call(ev: *Eval, p: *const provider.Provider, args: Args) Error!Value {
    const s = p.builtin.?.spec;
    const params = try ev.arena.alloc(eval.args.Param, s.params.len);
    for (s.params, params) |q, *b| b.* = .{
        .name = q.name,
        .required = q.default == .required,
        .named_only = q.style == .named,
        .positional_only = q.style == .positional,
    };
    const given = try ev.arena.alloc(?Value, s.params.len);
    try eval.args.bind(ev, s.name, args, params, given);
    const values = try ev.arena.alloc(Value, s.params.len);
    for (s.params, given, values) |q, g, *v| {
        if (g) |x| {
            try checkParam(ev, q.name, q.ty, x);
            v.* = x;
        } else v.* = try default(ev, q.default);
    }
    const fields = if (s.make) |m| try m(ev, values) else values;
    if (s.check) |c| try c(ev, fields);
    return instance(ev, p, fields);
}

/// An instance of `p` holding `fields`, made in the evaluation's arena.
pub fn instance(ev: *Eval, p: *const provider.Provider, fields: []const Value) Error!Value {
    const i = try ev.arena.create(Instance);
    i.* = .{ .provider = p, .values = fields };
    return i.toValue();
}

/// The refusal of `v`, given for the parameter `name`, unless it is of the type `ty`.
pub fn checkParam(ev: *Eval, name: []const u8, ty: *const Type, v: Value) Error!void {
    if (ty.matches(v)) return;
    return rule.spec.paramType(ev, name, try typing.text(ev.arena, ty), v);
}

fn default(ev: *Eval, d: Default) Error!Value {
    return switch (d) {
        .required, .none => .none,
        .false => .{ .bool = false },
        .empty_list => .{ .list = try eval.ops.newList(ev, 0) },
        .empty_dict => .{ .dict = try eval.ops.newDict(ev) },
    };
}

/// Buck2's error for a value that is no `ty` where it is unpacked (not a parameter): ``Expected `<ty>`, but got `<type> (repr: ...)` ``.
pub fn expected(ev: *Eval, ty: []const u8, v: Value) Error {
    return ev.fail("Expected `{}`, but got `{}`", &.{ .{ .s = ty }, .{ .s = try @import("attrs").coerce.typeError(ev, ev.arena, v) } });
}

// ---------------------------------------------------------------------------------------------------------------------------------
// Checks once frozen.

/// Runs the checks a builtin provider makes once frozen over every instance `v` holds, at any depth (a value nested past
/// `max_nesting`, as a list that holds itself, is not visited further): what Buck2's freeze validators refuse.
pub fn checkFrozen(ev: *Eval, v: Value) Error!void {
    return frozenAt(ev, v, 0);
}

fn frozenAt(ev: *Eval, v: Value, depth: usize) Error!void {
    if (depth == eval.value.max_nesting) return;
    const inner: []const Value = switch (v) {
        .tuple => |t| t,
        .list => |l| l.items.items,
        .dict => |d| d.map.values(),
        .structure => |s| s.values,
        .host => blk: {
            if (collection.Collection.fromValue(v)) |c| {
                for (c.providers) |i| try frozenAt(ev, i.toValue(), depth + 1);
                return;
            }
            const i = Instance.fromValue(v) orelse return;
            if (i.provider.builtin) |b| {
                if (b.spec.check) |c| try c(ev, i.values);
                if (b.spec.frozen) |c| try c(ev, i.values);
            }
            break :blk i.values;
        },
        else => return,
    };
    for (inner) |x| try frozenAt(ev, x, depth + 1);
}

// ---------------------------------------------------------------------------------------------------------------------------------
// The table.

/// Every builtin provider, sorted by name.
pub const all = blk: {
    const groups = build_info.providers ++ test_info.providers ++ config_info.providers ++ transition_info.providers;
    var out: [groups.len]provider.Provider = undefined;
    @setEvalBranchQuota(100_000);
    for (groups, &out) |s, *p| p.* = of(s);
    // `builtinType` tells the builtins apart by the hash of the name: no two may share one.
    for (out, 0..) |x, i| for (out[0..i]) |y| if (x.ty.custom.id == y.ty.custom.id) @compileError("two builtin providers' names hash alike: " ++ x.name.? ++ ", " ++ y.name.?);
    std.mem.sortUnstable(provider.Provider, &out, {}, byName);
    const final = out;
    break :blk final;
};

fn byName(_: void, x: provider.Provider, y: provider.Provider) bool {
    return std.mem.lessThan(u8, x.name.?, y.name.?);
}

/// The builtin provider named `name`.
pub fn named(comptime name: []const u8) *const provider.Provider {
    inline for (&all) |*p| {
        if (comptime std.mem.eql(u8, p.name.?, name)) return p;
    }
    @compileError("no builtin provider " ++ name);
}

/// The globals besides the providers that a rule's implementation calls: `cmd_args`, `ValidationSpec`, `RequiredTestLocalResource`
/// and `CommandExecutorConfig`.
pub const functions = [_]eval.value.Named{
    .{ .name = "CommandExecutorConfig", .value = .{ .builtin = &config_info.command_executor_config } },
    .{ .name = "RequiredTestLocalResource", .value = .{ .builtin = &test_info.required_local_resource } },
    .{ .name = "ValidationSpec", .value = .{ .builtin = &build_info.validation_spec } },
    .{ .name = "cmd_args", .value = .{ .builtin = &@import("cmd_args.zig").constructor } },
};
