//! The builtin providers of configuration (Buck2's app/buck2_configuration_providers/src, at the commit analysis.zig names), as a
//! rule's implementation makes them, and `CommandExecutorConfig`. Every parameter is named only.
//!
//! | provider | parameters (default) | fields, in order |
//! |---|---|---|
//! | `ConstraintSettingInfo` | `label: TargetLabel`, `default: None \| ProvidersLabel = None` | the same |
//! | `ConstraintValueInfo` | `setting: ConstraintSettingInfo`, `label: ProvidersLabel \| TargetLabel` | the same, `label` a `ProvidersLabel` |
//! | `ConfigurationInfo` | `constraints: dict[TargetLabel, ConstraintValueInfo]`, `values: dict[str, str]`, `root_values: dict[str, str] = {}` | the same, `constraints` a copy |
//! | `PlatformInfo` | `label: str`, `configuration: ConfigurationInfo` | the same |
//! | `ExecutionPlatformInfo` | `label: TargetLabel`, `configuration: ConfigurationInfo`, `executor_config: CommandExecutorConfig` | the same |
//! | `ExecutionPlatformRegistrationInfo` | `platforms: list[ExecutionPlatformInfo]`, `fallback: None \| str \| ExecutionPlatformInfo = None`, `exec_marker_constraint: None \| str = None` | the same |
//! | `DepOnlyIncompatibleRollout` | `target_patterns: list[str]`, `exclusions: list[str]` | the same |
//! | `DepOnlyIncompatibleInfo` | `custom_soft_errors: dict[str, DepOnlyIncompatibleRollout]` | the same, a copy |
//!
//! The checks, in Buck2's words, when the provider is made:
//!
//! | provider | case | message |
//! |---|---|---|
//! | `ConfigurationInfo` | a key of `constraints` not the setting of its value | ``key `root//:os` in constraints dict does not match constraint value `ConstraintValueInfo(...)` `` |
//! | `ConfigurationInfo` | a key of `values` or `root_values` with no `.` | ``Could not find section separator (`.`) in pair `k` `` |
//! | `ConfigurationInfo` | ... with a space in its section or key | ``Contains whitespace in key-value pair `a .b` `` |
//! | `ConfigurationInfo` | ... with an empty section or key | ``Expected key-value in format of `section.key=value` but only got `.b` `` |
//! | `ConfigurationInfo` | a key in both | ``key `a.b` appears in both `values` and `root_values`; a buckconfig may only be checked in one cell`` |
//! | `ExecutionPlatformInfo` | a configuration with values | ``` `ConfigurationInfo` cannot have buckconfigs or root buckconfigs when it is used to create a platform``` |
//! | `ExecutionPlatformRegistrationInfo` | a fallback word but `"error"` and `"use_unspecified"` | ``expected an ExecutionPlatformInfo or one of the strings "error" or "use_unspecified", got `"x"` (type `string`)`` |
//! | `DepOnlyIncompatibleInfo` | a key not in lower snake case | ``Invalid category, must be lower_snake_case, got `A` `` |
//!
//! `ConfigurationInfo` has the methods `get(setting)` (the value of the setting, or its default as a `ConstraintValueInfo`, or None),
//! `insert(value)` (sets it; gives what `get` gave before), `pop(setting)` (removes it; gives what `get` gave before) and `copy()` (a
//! new one with copies of the three dicts). A frozen one refuses `insert` and `pop` as a frozen dict does.
//!
//! The platform and the `refs` a transition's `impl` is given hold engine/config's `TargetLabel`s and its instances of
//! `ConstraintSettingInfo`, `ConstraintValueInfo` and `ConfigurationInfo` (engine/config's transition.zig), whose type names these
//! parameters admit: each is read where this module's is, so an `impl` may make a `ConfigurationInfo` of them, as the prelude's
//! Android transitions do.
//!
//! `CommandExecutorConfig(local_enabled, remote_enabled, ...)` binds as engine/config's does and gives a value of type
//! `CommandExecutorConfig` whose fields are its attributes, written `CommandExecutorConfig(local_enabled=True, ...)`: Buck2 writes it
//! by Rust's `Debug`, which the engine does not copy.

const std = @import("std");
const Writer = std.Io.Writer;
const eval = @import("starlark_eval");
const config = @import("config");
const labels = @import("labels");
const builtin = @import("builtin.zig");
const typing = @import("typing.zig");
const label = @import("label.zig");
const provider = @import("provider.zig");
const Value = eval.value.Value;
const Args = eval.value.Args;
const Eval = eval.interp.Eval;
const Error = eval.interp.Error;
const Spec = builtin.Spec;
const Instance = provider.Instance;
const t = typing;

pub const providers = [_]*const Spec{ &constraint_setting_info, &constraint_value_info, &configuration_info, &platform_info, &execution_platform_info, &execution_platform_registration_info, &rollout_info, &dep_only_incompatible_info };

pub const constraint_setting_info: Spec = .{
    .name = "ConstraintSettingInfo",
    .params = &.{
        .{ .name = "label", .ty = &t.target_label, .default = .required },
        .{ .name = "default", .ty = &t.noneOr(&t.providers_label) },
    },
    .fields = &.{ "label", "default" },
};

pub const constraint_value_info: Spec = .{
    .name = "ConstraintValueInfo",
    .params = &.{
        .{ .name = "setting", .ty = &t.constraint_setting, .default = .required },
        .{ .name = "label", .ty = &t.either(&t.providers_label, &t.target_label), .default = .required },
    },
    .fields = &.{ "setting", "label" },
    .make = makeConstraintValue,
};

/// The label made a `ProvidersLabel` (a `TargetLabel` of no sub-target).
fn makeConstraintValue(ev: *Eval, args: []const Value) Error![]const Value {
    // A `TargetLabel` of engine/config's (a transition's `refs` hold them) has no configuration, which the unconfigured form does not show.
    const of: labels.ConfiguredLabel = if (label.Label.fromValue(args[1])) |l| l.of else .{ .label = config.transition.labelOf(args[1]).?.label, .cfg = .{ .name = "" } };
    return ev.arena.dupe(Value, &.{ args[0], try label.make(ev.arena, .unconfigured, of) });
}

// ---------------------------------------------------------------------------------------------------------------------------------
// ConfigurationInfo.

pub const configuration_info: Spec = .{
    .name = "ConfigurationInfo",
    .params = &.{
        .{ .name = "constraints", .ty = &t.dictOf(&t.target_label, &t.constraint_value), .default = .required },
        .{ .name = "values", .ty = &t.dict_str_str, .default = .required },
        .{ .name = "root_values", .ty = &t.dict_str_str, .default = .empty_dict },
    },
    .fields = &.{ "constraints", "values", "root_values" },
    .make = makeConfiguration,
    .attr = configurationAttr,
    .attr_names = &.{ "copy", "get", "insert", "pop" },
};

fn makeConfiguration(ev: *Eval, args: []const Value) Error![]const Value {
    const made = try eval.ops.newDict(ev);
    for (args[0].dict.map.keys(), args[0].dict.map.values()) |k, v| {
        if (!std.mem.eql(u8, labelText(k.value), labelText(settingLabel(v)))) {
            return ev.fail("key `{}` in constraints dict does not match constraint value `{}`", &.{ .{ .v = k.value }, .{ .v = v } });
        }
        try made.put(ev, k.value, v);
    }
    for (args[1].dict.map.keys()) |k| try checkPair(ev, k.value.string);
    for (args[2].dict.map.keys()) |k| {
        try checkPair(ev, k.value.string);
        if (args[1].dict.map.get(k) != null) return ev.fail("key `{}` appears in both `values` and `root_values`; a buckconfig may only be checked in one cell", &.{.{ .s = k.value.string }});
    }
    return ev.arena.dupe(Value, &.{ .{ .dict = made }, args[1], args[2] });
}

/// The text of `v`, a label.
fn labelText(v: Value) []const u8 {
    return labelTextOf(v).?;
}

/// The text of `v` if it is a label: one of this module's, or a `TargetLabel` of engine/config's, which the platform and the `refs` a
/// transition's `impl` is given hold; else null.
fn labelTextOf(v: Value) ?[]const u8 {
    if (label.Label.fromValue(v)) |l| return l.text;
    return if (config.transition.labelOf(v)) |l| l.text else null;
}

/// The field `name` of `v`, the `i`th of its provider: an instance of this module's provider, or of engine/config's, which the platform
/// and the `refs` a transition's `impl` is given hold. A parameter's type admits the host values of the provider's name (typing.zig,
/// `isHost`), and an instance of a `provider()` of a file is of the type `Provider`: `v` is one of the two.
fn fieldOf(v: Value, i: usize, name: []const u8) Value {
    if (Instance.fromValue(v)) |x| return x.values[i];
    return config.providers.Instance.fromValue(v).?.fields.field(name).?;
}

/// The label of the setting of `v`, a `ConstraintValueInfo`.
fn settingLabel(v: Value) Value {
    return fieldOf(fieldOf(v, 0, "setting"), 0, "label");
}

/// The refusal of `pair` unless it is `section.key` (Buck2's `parse_config_section_and_key`): split at the first `.`, the section
/// with no leading space, neither part empty nor holding a space.
fn checkPair(ev: *Eval, pair: []const u8) Error!void {
    const dot = std.mem.indexOfScalar(u8, pair, '.') orelse return ev.fail("Could not find section separator (`.`) in pair `{}`", &.{.{ .s = pair }});
    const section = std.mem.trimStart(u8, pair[0..dot], &std.ascii.whitespace);
    const key = pair[dot + 1 ..];
    if (hasSpace(section) or hasSpace(key)) return ev.fail("Contains whitespace in key-value pair `{}`", &.{.{ .s = pair }});
    if (section.len == 0 or key.len == 0) return ev.fail("Expected key-value in format of `section.key=value` but only got `{}`", &.{.{ .s = pair }});
}

fn hasSpace(s: []const u8) bool {
    return std.mem.indexOfAny(u8, s, &std.ascii.whitespace) != null;
}

const b_get: eval.value.Builtin = .{ .name = "get", .call = getMethod };
const b_insert: eval.value.Builtin = .{ .name = "insert", .call = insertMethod };
const b_pop: eval.value.Builtin = .{ .name = "pop", .call = popMethod };
const b_copy: eval.value.Builtin = .{ .name = "copy", .call = copyMethod };

fn configurationAttr(ev: *Eval, i: *const Instance, name: []const u8) Error!?Value {
    inline for (.{ &b_copy, &b_get, &b_insert, &b_pop }) |m| {
        if (std.mem.eql(u8, name, m.name)) return try @import("collection.zig").bound(ev, i.toValue(), m);
    }
    return null;
}

/// The one positional argument of a method of `ConfigurationInfo`, checked against `ty`.
fn oneArg(ev: *Eval, name: []const u8, param: []const u8, ty: *const eval.types.Type, args: Args) Error!Value {
    var out: [1]?Value = undefined;
    try eval.args.bind(ev, name, args, &.{.{ .name = param, .required = true, .positional_only = true }}, &out);
    try builtin.checkParam(ev, param, ty, out[0].?);
    return out[0].?;
}

/// What `get(setting)` gives when `constraints` has no value of `setting`: its default, or None.
fn defaultOf(ev: *Eval, setting: Value) Error!Value {
    const d = fieldOf(setting, 1, "default");
    if (d == .none) return .none;
    return builtin.instance(ev, builtin.named("ConstraintValueInfo"), try ev.arena.dupe(Value, &.{ setting, d }));
}

fn constraintsOf(self: ?Value) *eval.value.Dict {
    return Instance.fromValue(self.?).?.values[0].dict;
}

/// The index in `d` (`ConfigurationInfo.constraints`) of the key that is the label of `setting`, by its text; null when none is (a key
/// that is no label, which an implementation may put in the dict, is none).
fn find(d: *const eval.value.Dict, setting: Value) ?usize {
    const want = labelText(fieldOf(setting, 0, "label"));
    for (d.map.keys(), 0..) |k, i| {
        const text = labelTextOf(k.value) orelse continue;
        if (std.mem.eql(u8, text, want)) return i;
    }
    return null;
}

fn getMethod(ev: *Eval, self: ?Value, args: Args) Error!Value {
    const setting = try oneArg(ev, "get", "key", &t.constraint_setting, args);
    const d = constraintsOf(self);
    return if (find(d, setting)) |i| d.map.values()[i] else defaultOf(ev, setting);
}

fn insertMethod(ev: *Eval, self: ?Value, args: Args) Error!Value {
    const value = try oneArg(ev, "insert", "value", &t.constraint_value, args);
    const setting = fieldOf(value, 0, "setting");
    const d = constraintsOf(self);
    const before = if (find(d, setting)) |i| d.map.values()[i] else null;
    try d.put(ev, fieldOf(setting, 0, "label"), value);
    return before orelse defaultOf(ev, setting);
}

fn popMethod(ev: *Eval, self: ?Value, args: Args) Error!Value {
    const setting = try oneArg(ev, "pop", "key", &t.constraint_setting, args);
    const d = constraintsOf(self);
    try d.checkMutable(ev, "delete from");
    const i = find(d, setting) orelse return defaultOf(ev, setting);
    const removed = d.map.values()[i];
    d.map.orderedRemoveAt(i);
    return removed;
}

fn copyMethod(ev: *Eval, self: ?Value, args: Args) Error!Value {
    try args.count(ev, "copy", 0, 0);
    const i = Instance.fromValue(self.?).?;
    const fields = try ev.arena.alloc(Value, 3);
    for (i.values, fields) |v, *f| {
        const d = try eval.ops.newDict(ev);
        d.map = try v.dict.map.clone(ev.arena);
        f.* = .{ .dict = d };
    }
    return builtin.instance(ev, i.provider, fields);
}

// ---------------------------------------------------------------------------------------------------------------------------------
// The platforms.

pub const platform_info: Spec = .{
    .name = "PlatformInfo",
    .params = &.{
        .{ .name = "label", .ty = &t.str, .default = .required },
        .{ .name = "configuration", .ty = &t.configuration, .default = .required },
    },
    .fields = &.{ "label", "configuration" },
};

pub const execution_platform_info: Spec = .{
    .name = "ExecutionPlatformInfo",
    .params = &.{
        .{ .name = "label", .ty = &t.target_label, .default = .required },
        .{ .name = "configuration", .ty = &t.configuration, .default = .required },
        .{ .name = "executor_config", .ty = &t.executor_config, .default = .required },
    },
    .fields = &.{ "label", "configuration", "executor_config" },
    .check = checkExecutionPlatform,
};

fn checkExecutionPlatform(ev: *Eval, fields: []const Value) Error!void {
    if (fieldOf(fields[1], 1, "values").dict.map.count() != 0 or fieldOf(fields[1], 2, "root_values").dict.map.count() != 0) {
        return ev.fail("`ConfigurationInfo` cannot have buckconfigs or root buckconfigs when it is used to create a platform", &.{});
    }
}

pub const execution_platform_registration_info: Spec = .{
    .name = "ExecutionPlatformRegistrationInfo",
    .params = &.{
        .{ .name = "platforms", .ty = &t.listOf(&t.execution_platform), .default = .required },
        .{ .name = "fallback", .ty = &.{ .@"union" = &.{ &t.none, &t.str, &t.execution_platform } } },
        .{ .name = "exec_marker_constraint", .ty = &t.noneOr(&t.str) },
    },
    .fields = &.{ "platforms", "fallback", "exec_marker_constraint" },
    .check = checkFallback,
};

fn checkFallback(ev: *Eval, fields: []const Value) Error!void {
    const f = fields[1];
    if (f != .string or std.mem.eql(u8, f.string, "error") or std.mem.eql(u8, f.string, "use_unspecified")) return;
    return ev.fail("expected an ExecutionPlatformInfo or one of the strings \"error\" or \"use_unspecified\", got `{}` (type `string`)", &.{.{ .v = f }});
}

// ---------------------------------------------------------------------------------------------------------------------------------
// DepOnlyIncompatibleInfo.

pub const rollout_info: Spec = .{
    .name = "DepOnlyIncompatibleRollout",
    .params = &.{
        .{ .name = "target_patterns", .ty = &t.listOf(&t.str), .default = .required },
        .{ .name = "exclusions", .ty = &t.listOf(&t.str), .default = .required },
    },
    .fields = &.{ "target_patterns", "exclusions" },
};

pub const dep_only_incompatible_info: Spec = .{
    .name = "DepOnlyIncompatibleInfo",
    .params = &.{.{ .name = "custom_soft_errors", .ty = &t.dictOf(&t.str, &t.rollout), .default = .required }},
    .fields = &.{"custom_soft_errors"},
    .make = makeDepOnly,
};

fn makeDepOnly(ev: *Eval, args: []const Value) Error![]const Value {
    const made = try eval.ops.newDict(ev);
    for (args[0].dict.map.keys(), args[0].dict.map.values()) |k, v| {
        if (!isSnake(k.value.string)) return ev.fail("Invalid category, must be lower_snake_case, got `{}`", &.{.{ .s = k.value.string }});
        try made.put(ev, k.value, v);
    }
    return ev.arena.dupe(Value, &.{.{ .dict = made }});
}

/// Whether `s` is lower snake case (Buck2's `validate_logview_category`): lower-case letters, each `_` after a letter, not last.
fn isSnake(s: []const u8) bool {
    var after_letter = false;
    for (s) |c| {
        if (std.ascii.isLower(c)) {
            after_letter = true;
        } else if (c == '_' and after_letter) {
            after_letter = false;
        } else return false;
    }
    return after_letter;
}

// ---------------------------------------------------------------------------------------------------------------------------------
// CommandExecutorConfig.

/// `CommandExecutorConfig(...)`; as a type (Buck2's `as_type`), the values it makes.
pub const command_executor_config: eval.value.Builtin = .{ .name = "CommandExecutorConfig", .call = makeExecutorConfig, .as_type = &@import("typing.zig").executor_config };

/// engine/config's `CommandExecutorConfig`, whose call binds the arguments.
const config_executor = &config.providers.all[0];

comptime {
    std.debug.assert(std.mem.eql(u8, config_executor.name, "CommandExecutorConfig"));
}

fn makeExecutorConfig(ev: *Eval, _: ?Value, args: Args) Error!Value {
    const s = try config.providers.kind.call.?(ev, config_executor, args);
    return .{ .host = .{ .kind = &executor_kind, .ptr = s.structure } };
}

pub const executor_kind: eval.value.HostKind = .{
    .name = "CommandExecutorConfig",
    .repr = writeExecutor,
    .freeze = freezeExecutor,
    .attr = executorAttr,
    .attr_names = executorAttrNames,
};

fn structOf(ptr: *const anyopaque) *const eval.value.Struct {
    return @ptrCast(@alignCast(ptr));
}

/// `CommandExecutorConfig(local_enabled=True, remote_enabled=False)`.
fn writeExecutor(ptr: *const anyopaque, w: *Writer, depth: usize) Writer.Error!void {
    const s = structOf(ptr);
    try w.writeAll("CommandExecutorConfig(");
    for (s.names, s.values, 0..) |n, v, i| {
        try w.print("{s}{s}=", .{ if (i == 0) "" else ", ", n });
        try eval.value.writeRepr(w, v, depth + 1);
    }
    try w.writeAll(")");
}

fn freezeExecutor(ptr: *const anyopaque) void {
    for (structOf(ptr).values) |v| eval.value.freeze(v);
}

fn executorAttr(_: *Eval, ptr: *const anyopaque, name: []const u8) Error!?Value {
    const s = structOf(ptr);
    for (s.names, s.values) |n, v| {
        if (std.mem.eql(u8, n, name)) return v;
    }
    return null;
}

fn executorAttrNames(_: *Eval, ptr: *const anyopaque) Error![]const []const u8 {
    return structOf(ptr).names;
}
