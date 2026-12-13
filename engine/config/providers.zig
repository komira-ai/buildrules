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
//! | `ExecutionPlatformInfo` | `label`, `configuration`, `executor_config` |
//! | `ExecutionPlatformRegistrationInfo` | `platforms`, `fallback=None`, `exec_marker_constraint=None` |
//! | `DefaultInfo` | `default_output`, `default_outputs`, `other_outputs`, `sub_targets`, each optional |
//! | `CommandExecutorConfig` | `local_enabled`, `remote_enabled`, and Buck2's optional parameters |
//!
//! and `cmd_args`, which only a rule's implementation calls: the resolver finds the name, and a call is refused, as the engine runs no
//! analysis.
//!
//! A provider is a value of type `Provider` whose `repr` is its name; `attrs.dep(providers = [ConfigurationInfo])` names it
//! (`provider`). Calling one binds its parameters as Buck2 does (a missing, extra or repeated one refused with the evaluator's words) and
//! gives a struct of its fields, each argument as it was given and, for one not given, `None` (Buck2's other defaults are not kept)
//! or, for `root_values`, an empty dict: the engine runs no rule's implementation yet, so nothing reads them, and the fields are not
//! checked for their types. A configuration target's providers are computed by the engine itself
//! (rules.zig), as Buck2's prelude computes them.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const eval = @import("starlark_eval");
const attrs = @import("attrs");
const select = @import("select");
const rule = @import("rule");
const Value = eval.value.Value;
const Args = eval.value.Args;
const Eval = eval.interp.Eval;
const Error = eval.interp.Error;
const Param = eval.args.Param;

/// A provider, or `CommandExecutorConfig`: its name and its parameters, each with its default when it has one.
pub const Provider = struct {
    name: []const u8,
    params: []const Field,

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
    .{ .name = "CommandExecutorConfig", .params = &command_executor_config },
    .{ .name = "ConfigurationInfo", .params = &.{ .{ .name = "constraints" }, .{ .name = "values" }, .{ .name = "root_values", .empty_dict = true } } },
    .{ .name = "ConstraintSettingInfo", .params = &.{ .{ .name = "label" }, .{ .name = "default", .default = none } } },
    .{ .name = "ConstraintValueInfo", .params = &.{ .{ .name = "setting" }, .{ .name = "label" } } },
    .{ .name = "DefaultInfo", .params = &.{ .{ .name = "default_output", .default = none }, .{ .name = "default_outputs", .default = none }, .{ .name = "other_outputs", .default = none }, .{ .name = "sub_targets", .default = none } } },
    .{ .name = "ExecutionPlatformInfo", .params = &.{ .{ .name = "label" }, .{ .name = "configuration" }, .{ .name = "executor_config" } } },
    .{ .name = "ExecutionPlatformRegistrationInfo", .params = &.{ .{ .name = "platforms" }, .{ .name = "fallback", .default = none }, .{ .name = "exec_marker_constraint", .default = none } } },
    .{ .name = "PlatformInfo", .params = &.{ .{ .name = "label" }, .{ .name = "configuration" } } },
};

/// `CommandExecutorConfig`'s parameters: `local_enabled` and `remote_enabled` required, the others optional.
const command_executor_config = [_]Provider.Field{
    .{ .name = "local_enabled" },
    .{ .name = "remote_enabled" },
    .{ .name = "remote_cache_enabled", .default = none },
    .{ .name = "remote_dep_file_cache_enabled", .default = none },
    .{ .name = "remote_execution_properties", .default = none },
    .{ .name = "remote_execution_action_key", .default = none },
    .{ .name = "remote_execution_max_input_files_mebibytes", .default = none },
    .{ .name = "remote_execution_queue_time_threshold_s", .default = none },
    .{ .name = "remote_execution_use_case", .default = none },
    .{ .name = "use_limited_hybrid", .default = none },
    .{ .name = "allow_limited_hybrid_fallbacks", .default = none },
    .{ .name = "allow_hybrid_fallbacks_on_failure", .default = none },
    .{ .name = "use_windows_path_separators", .default = none },
    .{ .name = "use_persistent_workers", .default = none },
    .{ .name = "use_bazel_protocol_remote_persistent_workers", .default = none },
    .{ .name = "allow_cache_uploads", .default = none },
    .{ .name = "max_cache_upload_mebibytes", .default = none },
    .{ .name = "experimental_low_pass_filter", .default = none },
    .{ .name = "remote_output_paths", .default = none },
    .{ .name = "network_access", .default = none },
    .{ .name = "remote_execution_resource_units", .default = none },
    .{ .name = "remote_execution_dependencies", .default = none },
    .{ .name = "remote_execution_gang_workers", .default = none },
    .{ .name = "remote_execution_dynamic_image", .default = none },
    .{ .name = "meta_internal_extra_params", .default = none },
    .{ .name = "priority", .default = none },
};

/// The type of a provider as a value: `type(PlatformInfo)` is `Provider`; it is called as its constructor.
pub const kind: eval.value.HostKind = .{ .name = "Provider", .repr = writeProvider, .call = callProvider };

fn writeProvider(ptr: *const anyopaque, w: *Writer, _: usize) Writer.Error!void {
    // `ptr` is a `*const Provider` (`toValue`); read without an alignment check, which no pointer here could fail.
    const p: *align(1) const Provider = @ptrCast(ptr);
    try w.writeAll(p.name);
}

/// The most parameters a provider has.
const max_params = command_executor_config.len;

fn callProvider(ev: *Eval, ptr: *const anyopaque, args: Args) Error!Value {
    const p: *const Provider = @ptrCast(@alignCast(ptr));
    var params: [max_params]Param = undefined;
    for (p.params, params[0..p.params.len]) |f, *q| q.* = .{ .name = f.name, .required = f.default == null and !f.empty_dict, .named_only = true };
    var out: [max_params]?Value = undefined;
    try eval.args.bind(ev, p.name, args, params[0..p.params.len], out[0..p.params.len]);
    // The struct, its fields and the empty dict a field may default to, made in one allocation.
    const Made = struct { s: eval.value.Struct, names: [max_params][]const u8, values: [max_params]Value, dict: eval.value.Dict };
    const m = try ev.arena.create(Made);
    m.dict = .{};
    for (p.params, out[0..p.params.len], m.names[0..p.params.len], m.values[0..p.params.len]) |f, given, *n, *v| {
        n.* = f.name;
        v.* = given orelse if (f.empty_dict) .{ .dict = &m.dict } else f.default.?;
    }
    m.s = .{ .names = m.names[0..p.params.len], .values = m.values[0..p.params.len] };
    return .{ .structure = &m.s };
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
    var named: std.ArrayList(eval.value.Named) = try .initCapacity(a, sel.names.len + all.len + 1);
    for (sel.names, sel.values) |n, v| named.appendAssumeCapacity(.{ .name = n, .value = v });
    for (&all) |*p| named.appendAssumeCapacity(.{ .name = p.name, .value = p.toValue() });
    named.appendAssumeCapacity(.{ .name = "cmd_args", .value = .{ .builtin = &cmd_args } });
    std.mem.sort(eval.value.Named, named.items, {}, byName);
    return .{ .globals = named.items, .provider = provider, .selector = &select.selector };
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
    for (all) |p| std.debug.assert(p.params.len <= max_params);
}
