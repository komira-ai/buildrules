//! The providers of configuration and `DefaultInfo`, as globals of every file (Buck2's builtin providers of
//! app/buck2_configuration_providers/src and app/buck2_build_api/src/interpreter/rule_defs at the commit config.zig names), and
//! `CommandExecutorConfig`; and what a host gives a package evaluation for them and for `select()` (`natives`).
//!
//! | global | parameters (named only) |
//! |---|---|
//! | `ConstraintSettingInfo` | `label`, `default=None` |
//! | `ConstraintValueInfo` | `setting`, `label` |
//! | `ConfigurationInfo` | `constraints`, `values`, `root_values={}` |
//! | `PlatformInfo` | `label`, `configuration` |
//! | `TransitionInfo` | `impl`, `attrs=None` |
//! | `ExecutionPlatformInfo` | `label`, `configuration`, `executor_config` |
//! | `ExecutionPlatformRegistrationInfo` | `platforms`, `fallback=None`, `exec_marker_constraint=None` |
//! | `DefaultInfo` | `default_output`, `default_outputs`, `other_outputs`, `sub_targets`, each optional |
//! | `CommandExecutorConfig` | `local_enabled`, `remote_enabled`, and any other named argument, kept as given |
//!
//! and `cmd_args`, which only a rule's implementation calls: the resolver finds the name, and a call is refused, as the engine runs no
//! analysis.
//!
//! A provider is a value of type `Provider` whose `repr` is its name; `attrs.dep(providers = [ConfigurationInfo])` names it
//! (`provider`). Calling one binds its parameters as Buck2 does (a missing, extra or repeated one refused with the evaluator's words;
//! `CommandExecutorConfig` keeps an extra named argument as a field instead, see `command_executor_config`) and
//! gives a struct of its fields, each argument as it was given and, for one not given, `None` (Buck2's other defaults are not kept)
//! or, for `root_values`, an empty dict: the engine runs no rule's implementation yet, so nothing reads them, and the fields are not
//! checked for their types. A configuration target's providers are computed by the engine itself
//! (rules.zig), as Buck2's prelude computes them. A host that runs rules' implementations gives engine/analysis's providers in their
//! place, `TransitionInfo` among them, with Buck2's checks; this one is what a file naming it loads with in a host that runs none.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const eval = @import("starlark_eval");
const attrs = @import("attrs");
const select = @import("select");
const rule = @import("rule");
const modifier = @import("modifier.zig");
const Value = eval.value.Value;
const Args = eval.value.Args;
const Eval = eval.interp.Eval;
const Error = eval.interp.Error;
const Param = eval.args.Param;

/// A provider, or `CommandExecutorConfig`: its name and its parameters, each with its default when it has one.
pub const Provider = struct {
    name: []const u8,
    params: []const Field,
    /// A named argument that is none of `params` is kept as a field, as given, rather than refused (`CommandExecutorConfig`).
    others: bool = false,

    pub const Field = struct {
        name: []const u8,
        /// The value when the call does not give it; null: the call must (unless `empty_dict`).
        default: ?Value = null,
        /// The value when the call does not give it is a new empty dict (Buck2's `ConfigurationInfo.root_values`).
        empty_dict: bool = false,
    };

    pub fn toValue(p: *const Provider) Value {
        return .{ .host = .{ .kind = &kind, .ptr = p } };
    }

    /// The provider `v` is, or null.
    pub fn fromValue(v: Value) ?*const Provider {
        if (v != .host or v.host.kind != &kind) return null;
        return @ptrCast(@alignCast(v.host.ptr));
    }
};

const none: ?Value = .none;

/// Each provider, then `CommandExecutorConfig`; sorted by name.
pub const all = [_]Provider{
    .{ .name = "CommandExecutorConfig", .params = &command_executor_config, .others = true },
    .{ .name = "ConfigurationInfo", .params = &.{ .{ .name = "constraints" }, .{ .name = "values" }, .{ .name = "root_values", .empty_dict = true } } },
    .{ .name = "ConstraintSettingInfo", .params = &.{ .{ .name = "label" }, .{ .name = "default", .default = none } } },
    .{ .name = "ConstraintValueInfo", .params = &.{ .{ .name = "setting" }, .{ .name = "label" } } },
    .{ .name = "DefaultInfo", .params = &.{ .{ .name = "default_output", .default = none }, .{ .name = "default_outputs", .default = none }, .{ .name = "other_outputs", .default = none }, .{ .name = "sub_targets", .default = none } } },
    .{ .name = "ExecutionPlatformInfo", .params = &.{ .{ .name = "label" }, .{ .name = "configuration" }, .{ .name = "executor_config" } } },
    .{ .name = "ExecutionPlatformRegistrationInfo", .params = &.{ .{ .name = "platforms" }, .{ .name = "fallback", .default = none }, .{ .name = "exec_marker_constraint", .default = none } } },
    .{ .name = "PlatformInfo", .params = &.{ .{ .name = "label" }, .{ .name = "configuration" } } },
    .{ .name = "TransitionInfo", .params = &.{ .{ .name = "impl" }, .{ .name = "attrs", .default = none } } },
};

/// `CommandExecutorConfig`'s two required parameters. Buck2's optional parameters are not listed: many are settings of the remote build
/// protocol, whose words engine/ spells nowhere outside its farm directories (//ci:engine_names_check). The call keeps every other named
/// argument as given (`others`); the engine reads none of them.
const command_executor_config = [_]Provider.Field{
    .{ .name = "local_enabled" },
    .{ .name = "remote_enabled" },
};

/// The type of a provider as a value: `type(PlatformInfo)` is `Provider`; it is called as its constructor, and names the type of its
/// instances in an annotation (`platform: PlatformInfo`).
pub const kind: eval.value.HostKind = .{ .name = "Provider", .repr = writeProvider, .call = callProvider, .as_type = providerType };

/// An instance of a provider of `all` but `CommandExecutorConfig` (which gives a struct): a host value whose type is the provider's
/// name (`type(PlatformInfo(...))` is `PlatformInfo`), its fields its attributes, its `repr` Buck2's `PlatformInfo(label="x", ...)`.
pub const Instance = struct {
    provider: *const Provider,
    fields: eval.value.Struct,

    pub fn toValue(i: *const Instance) Value {
        return .{ .host = .{ .kind = &instance_kinds[index(i.provider)], .ptr = i } };
    }

    /// The instance `v` is, of any provider of `all`, or null: another module's instance of a provider of the same name is none.
    pub fn fromValue(v: Value) ?*const Instance {
        if (v != .host) return null;
        for (&instance_kinds) |*k| {
            if (v.host.kind == k) return @ptrCast(@alignCast(v.host.ptr));
        }
        return null;
    }

    /// The fields of `v` when it is an instance of `p`, else null.
    pub fn of(v: Value, p: *const Provider) ?*const eval.value.Struct {
        if (v != .host or v.host.kind != &instance_kinds[index(p)]) return null;
        const i: *const Instance = @ptrCast(@alignCast(v.host.ptr));
        return &i.fields;
    }
};

/// The names of the fields of an instance of `p`, in order.
pub fn fieldNames(p: *const Provider) []const []const u8 {
    return instance_names[index(p)];
}

/// The position of `p` in `all`.
pub fn index(p: *const Provider) usize {
    return (@intFromPtr(p) - @intFromPtr(&all[0])) / @sizeOf(Provider);
}

/// The provider of `all` named `name`.
pub fn named(comptime name: []const u8) *const Provider {
    inline for (&all) |*p| if (comptime std.mem.eql(u8, p.name, name)) return p;
    @compileError("no provider " ++ name);
}

/// The kind of the instances of each provider of `all`, in its order.
const instance_kinds = blk: {
    var ks: [all.len]eval.value.HostKind = undefined;
    for (&ks, all) |*k, p| k.* = .{ .name = p.name, .repr = writeInstance, .attr = instanceAttr, .attr_names = instanceAttrNames, .freeze = freezeInstance };
    break :blk ks;
};

/// The names of the fields of the instances of each provider of `all`, in its order.
const instance_names = blk: {
    var ns: [all.len][]const []const u8 = undefined;
    for (&ns, all) |*n, p| n.* = paramNames(p);
    break :blk ns;
};

fn instanceAttrNames(_: *Eval, ptr: *const anyopaque) Error![]const []const u8 {
    const i: *const Instance = @ptrCast(@alignCast(ptr));
    return fieldNames(i.provider);
}

/// The type each provider of `all` names, in its order: its instances.
const instance_types = blk: {
    var ts: [all.len]eval.types.Type = undefined;
    for (&ts, &instance_customs) |*t, *c| t.* = .{ .custom = c };
    break :blk ts;
};

const instance_customs = blk: {
    var cs: [all.len]eval.types.Custom = undefined;
    for (&cs, all, 0..) |*c, p, i| c.* = .{ .name = p.name, .id = i, .matches = isInstance };
    break :blk cs;
};

fn paramNames(comptime p: Provider) []const []const u8 {
    var ns: [p.params.len][]const u8 = undefined;
    for (&ns, p.params) |*n, f| n.* = f.name;
    const out = ns;
    return &out;
}

fn isInstance(id: u64, v: Value) bool {
    return v == .host and v.host.kind == &instance_kinds[@intCast(id)];
}

fn providerType(ptr: *const anyopaque) ?*const eval.types.Type {
    const p: *const Provider = @ptrCast(@alignCast(ptr));
    if (p.others) return null;
    return &instance_types[index(p)];
}

fn writeInstance(ptr: *const anyopaque, w: *Writer, depth: usize) Writer.Error!void {
    const i: *const Instance = @ptrCast(@alignCast(ptr));
    try w.print("{s}(", .{i.provider.name});
    for (i.fields.names, i.fields.values, 0..) |n, v, k| {
        if (k != 0) try w.writeAll(", ");
        try w.print("{s}=", .{n});
        try eval.value.writeRepr(w, v, depth + 1);
    }
    try w.writeByte(')');
}

fn instanceAttr(_: *Eval, ptr: *const anyopaque, name: []const u8) Error!?Value {
    const i: *const Instance = @ptrCast(@alignCast(ptr));
    return i.fields.field(name);
}

fn freezeInstance(ptr: *const anyopaque) void {
    const i: *const Instance = @ptrCast(@alignCast(ptr));
    for (i.fields.values) |v| eval.value.freeze(v);
}

fn writeProvider(ptr: *const anyopaque, w: *Writer, _: usize) Writer.Error!void {
    // `ptr` is a `*const Provider` (`toValue`); read without an alignment check, which no pointer here could fail.
    const p: *align(1) const Provider = @ptrCast(ptr);
    try w.writeAll(p.name);
}

/// The most parameters a provider has.
const max_params = blk: {
    var n: usize = 0;
    for (all) |p| n = @max(n, p.params.len);
    break :blk n;
};

fn callProvider(ev: *Eval, ptr: *const anyopaque, args: Args) Error!Value {
    const p: *const Provider = @ptrCast(@alignCast(ptr));
    var params: [max_params]Param = undefined;
    for (p.params, params[0..p.params.len]) |f, *q| q.* = .{ .name = f.name, .required = f.default == null and !f.empty_dict, .named_only = true };
    // The named arguments the parameters bind, and those a provider keeping `others` keeps as given (the evaluator has refused a name
    // given twice already).
    var bound = args;
    var others: []const eval.value.Named = &.{};
    if (p.others) {
        var kept: usize = 0;
        for (args.named) |n| kept += @intFromBool(!isParam(p, n.name));
        const split = try ev.arena.alloc(eval.value.Named, args.named.len);
        var i: usize = 0;
        var j: usize = args.named.len - kept;
        for (args.named) |n| {
            if (isParam(p, n.name)) {
                split[i] = n;
                i += 1;
            } else {
                split[j] = n;
                j += 1;
            }
        }
        bound.named = split[0 .. args.named.len - kept];
        others = split[args.named.len - kept ..];
    }
    var out: [max_params]?Value = undefined;
    try eval.args.bind(ev, p.name, bound, params[0..p.params.len], out[0..p.params.len]);
    // The instance and the empty dict a field may default to, then its fields: the parameters in their order, then the others as given.
    const Made = struct { i: Instance, dict: eval.value.Dict };
    const m = try ev.arena.create(Made);
    m.dict = .{};
    const names = try ev.arena.alloc([]const u8, p.params.len + others.len);
    const values = try ev.arena.alloc(Value, p.params.len + others.len);
    for (p.params, out[0..p.params.len], names[0..p.params.len], values[0..p.params.len]) |f, given, *n, *v| {
        n.* = f.name;
        v.* = given orelse if (f.empty_dict) .{ .dict = &m.dict } else f.default.?;
    }
    for (others, names[p.params.len..], values[p.params.len..]) |o, *n, *v| {
        n.* = o.name;
        v.* = o.value;
    }
    m.i = .{ .provider = p, .fields = .{ .names = names, .values = values } };
    if (p.others) return .{ .structure = &m.i.fields };
    return m.i.toValue();
}

/// Whether `name` is one of the parameters of `p`.
fn isParam(p: *const Provider, name: []const u8) bool {
    for (p.params) |f| {
        if (std.mem.eql(u8, f.name, name)) return true;
    }
    return false;
}

/// The provider `v` is (the id `attrs.dep(providers = [...])` keeps), or null: a provider of this file, not `CommandExecutorConfig`.
pub fn provider(v: Value) ?attrs.types.ProviderId {
    const p = Provider.fromValue(v) orelse return null;
    if (p == &all[0]) return null;
    return .{ .name = p.name };
}

/// What a host gives a package evaluation (engine/rule's `Natives`): the globals of engine/select and the providers above, sorted by name;
/// the providers; and engine/select's coercion of a `select()`. Made in `a`.
pub fn natives(a: Allocator) Allocator.Error!rule.package.Natives {
    const sel = try select.predeclared(a);
    var globals: std.ArrayList(eval.value.Named) = try .initCapacity(a, sel.names.len + all.len + 1 + modifier.globals.len);
    for (sel.names, sel.values) |n, v| globals.appendAssumeCapacity(.{ .name = n, .value = v });
    for (&all) |*p| globals.appendAssumeCapacity(.{ .name = p.name, .value = p.toValue() });
    globals.appendAssumeCapacity(.{ .name = "cmd_args", .value = .{ .builtin = &cmd_args } });
    globals.appendSliceAssumeCapacity(&modifier.globals);
    std.mem.sort(eval.value.Named, globals.items, {}, byName);
    return .{ .globals = globals.items, .provider = provider, .selector = &select.selector, .platform = platformSample };
}

/// A `PlatformInfo` with no constraint: what `transition()` tries the annotations of an `impl` on (engine/rule's transition.zig).
fn platformSample(ev: *Eval) Error!Value {
    var dicts: [3]Value = undefined;
    for (&dicts) |*d| {
        const made = try ev.arena.create(eval.value.Dict);
        made.* = .{};
        d.* = .{ .dict = made };
    }
    const configuration = try ev.arena.create(Instance);
    configuration.* = .{ .provider = named("ConfigurationInfo"), .fields = .{ .names = fieldNames(named("ConfigurationInfo")), .values = try ev.arena.dupe(Value, &dicts) } };
    const platform = try ev.arena.create(Instance);
    const fields = [_]Value{ .{ .string = "<sample>" }, configuration.toValue() };
    platform.* = .{ .provider = named("PlatformInfo"), .fields = .{ .names = fieldNames(named("PlatformInfo")), .values = try ev.arena.dupe(Value, &fields) } };
    return platform.toValue();
}

/// Buck2's `cmd_args`, a global of every file that only an analysis calls (a rule's implementation): a name the resolver finds, which
/// refuses to be called, as the engine runs no analysis.
const cmd_args: eval.value.Builtin = .{ .name = "cmd_args", .call = callCmdArgs };

fn callCmdArgs(ev: *Eval, _: ?Value, _: Args) Error!Value {
    return ev.fail("`cmd_args()` is called by a rule's analysis, which the engine does not run", &.{});
}

fn byName(_: void, x: eval.value.Named, y: eval.value.Named) bool {
    return std.mem.lessThan(u8, x.name, y.name);
}

comptime {
    for (all[0 .. all.len - 1], all[1..]) |x, y| std.debug.assert(std.mem.lessThan(u8, x.name, y.name));
}
