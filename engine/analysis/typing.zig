//! The types the builtin providers and `cmd_args` give their parameters, each written as Buck2 writes it in a type error (Buck2's
//! `starlark_type_repr` of each parameter, at the commit analysis.zig names), and the test of a value against it; and the names of
//! Buck2's types (`AnalysisContext`, `Artifact`, `Provider`, ...) as globals a type annotation writes (`globals`).
//!
//! A value of a type the engine's modules define (an artifact, a label, a provider instance, `cmd_args`) is known by the name `type()`
//! gives it, as Buck2 knows it by its type: an artifact is a host value of type `Artifact`, whichever module made it. The names a
//! command-line argument may have (`arg`) are Buck2's: a string, or a value of one of `arg_names`.
//!
//! A union is written in Buck2's order: starlark-rust sorts its members, a type of a value by the raw name of the type (`NoneType`
//! among the capitals, `string` among the lower-case names), then `list`, `tuple` and `dict`, then a provider instance (a custom type),
//! last. So `RunInfo` ends every union of command-line arguments.

const std = @import("std");
const eval = @import("starlark_eval");
const Value = eval.value.Value;
const Type = eval.types.Type;

/// The types of the host values a command-line argument may be, besides a string (Buck2's `command_line_arg_like_impl!`
/// registrations): an artifact, an output artifact, a label, a target label, a cell path, a cell root, the project root, a string with
/// macros, a tagged command line, a transitive set's arguments projection, the arguments of `write_json`, `cmd_args` and `RunInfo`.
pub const arg_names = [_][]const u8{
    "Artifact",
    "CellPath",
    "CellRoot",
    "Label",
    "OutputArtifact",
    "ProjectRoot",
    "ResolvedStringWithMacros",
    "RunInfo",
    "TaggedCommandLine",
    "TargetLabel",
    "TransitiveSetArgsProjection",
    "WriteJsonCliArgs",
    "cmd_args",
};

/// Whether `v` is a host value of the type `name`.
pub fn isHost(v: Value, name: []const u8) bool {
    return v == .host and std.mem.eql(u8, v.host.kind.name, name);
}

/// Whether `v` can be a command-line argument: a string, or a value of a type of `arg_names`.
pub fn isArg(v: Value) bool {
    if (v == .string) return true;
    for (arg_names) |n| {
        if (isHost(v, n)) return true;
    }
    return false;
}

/// The text of a command-line argument's type.
pub const arg_text = "Artifact | CellPath | CellRoot | Label | OutputArtifact | ProjectRoot | ResolvedStringWithMacros | TaggedCommandLine | TargetLabel | TransitiveSetArgsProjection | WriteJsonCliArgs | cmd_args | str | RunInfo";

/// The text of what a `cmd_args` is made from: a command-line argument, or a list (of such, at any depth).
pub const arg_or_list_text = "Artifact | CellPath | CellRoot | Label | OutputArtifact | ProjectRoot | ResolvedStringWithMacros | TaggedCommandLine | TargetLabel | TransitiveSetArgsProjection | WriteJsonCliArgs | cmd_args | str | list | RunInfo";

/// The text of what `ctx.actions.write_json` writes (Buck2's `JsonUnpack`): None, a string, an int, a bool, a list, a tuple, a dict, a
/// struct, a record, an enum value, a transitive set's JSON projection, a label, a cell path, an artifact, an output artifact, a
/// command-line argument, a provider instance, a tagged value, and BXL's two `select` values.
pub const json_text = "Artifact | CellPath | CellRoot | Label | None | OutputArtifact | ProjectRoot | ResolvedStringWithMacros | TaggedCommandLine | TaggedValue | TargetLabel | TransitiveSetArgsProjection | TransitiveSetJsonProjection | WriteJsonCliArgs | bool | bxl.SelectConcat | bxl.SelectDict | cmd_args | enum | int | record | str | list | tuple | dict | struct(..) | Provider | RunInfo";

/// The custom types, by their index: what `Custom.id` holds, so that one test (`matches`) serves them all.
const Tag = enum(u64) {
    artifact,
    label,
    target_label,
    providers_label,
    cmd_args,
    executor_config,
    exec_group,
    worker_info,
    validation_spec,
    required_local_resource,
    constraint_setting,
    constraint_value,
    configuration,
    execution_platform,
    rollout,
    arg,
    arg_or_list,
    template_value,
    relative_origin,
    relative_to,
    replace_regex,
    json,
    output,
    transition_impl,
};

/// The type of a value of the type named `name`, tagged `tag`.
fn named(comptime tag: Tag, comptime name: []const u8) Type {
    return .{ .custom = &.{ .name = name, .id = @intFromEnum(tag), .matches = matches } };
}

fn matches(id: u64, v: Value) bool {
    const tag: Tag = @enumFromInt(id);
    return switch (tag) {
        .arg => isArg(v),
        .arg_or_list => v == .list or isArg(v),
        // A command-line argument, or a dict of such by name.
        .template_value => isArg(v) or (v == .dict and dict_str_arg.matches(v)),
        .relative_origin => isOrigin(v),
        .json => isJson(v),
        .output => v == .string or isHost(v, "Artifact") or isHost(v, "OutputArtifact"),
        // Any callable: whether its signature is one is checked where it is given (transition_info.zig).
        .transition_impl => eval.types.callable.matches(v),
        // An origin, or an origin and the number of directories above it.
        .relative_to => isOrigin(v) or (v == .tuple and v.tuple.len == 2 and isOrigin(v.tuple[0]) and v.tuple[1] == .int),
        // A pattern and its replacement, or a list of such.
        .replace_regex => isReplacement(v) or (v == .list and for (v.list.items.items) |x| {
            if (!isReplacement(x)) break false;
        } else true),
        else => isHost(v, names[@intFromEnum(tag)]),
    };
}

/// The type name each tag of a single type tests for.
const names = blk: {
    var out: [@typeInfo(Tag).@"enum".fields.len][]const u8 = undefined;
    for (&out) |*n| n.* = "";
    out[@intFromEnum(Tag.artifact)] = "Artifact";
    out[@intFromEnum(Tag.label)] = "Label";
    out[@intFromEnum(Tag.target_label)] = "TargetLabel";
    out[@intFromEnum(Tag.providers_label)] = "ProvidersLabel";
    out[@intFromEnum(Tag.cmd_args)] = "cmd_args";
    out[@intFromEnum(Tag.executor_config)] = "CommandExecutorConfig";
    out[@intFromEnum(Tag.exec_group)] = "ExecGroup";
    out[@intFromEnum(Tag.worker_info)] = "WorkerInfo";
    out[@intFromEnum(Tag.validation_spec)] = "ValidationSpec";
    out[@intFromEnum(Tag.required_local_resource)] = "RequiredTestLocalResource";
    out[@intFromEnum(Tag.constraint_setting)] = "ConstraintSettingInfo";
    out[@intFromEnum(Tag.constraint_value)] = "ConstraintValueInfo";
    out[@intFromEnum(Tag.configuration)] = "ConfigurationInfo";
    out[@intFromEnum(Tag.execution_platform)] = "ExecutionPlatformInfo";
    out[@intFromEnum(Tag.rollout)] = "DepOnlyIncompatibleRollout";
    break :blk out;
};

/// Whether `v` is where a `cmd_args` may be made relative to: an artifact, an output artifact, a cell root or the project root.
fn isOrigin(v: Value) bool {
    return isHost(v, "Artifact") or isHost(v, "OutputArtifact") or isHost(v, "CellRoot") or isHost(v, "ProjectRoot");
}

/// Whether `v` is a pattern (a string or a regular expression) and its replacement (a string).
fn isReplacement(v: Value) bool {
    return v == .tuple and v.tuple.len == 2 and (v.tuple[0] == .string or isHost(v.tuple[0], "BuckRegex")) and v.tuple[1] == .string;
}

// The types.

pub const any: Type = .any;
pub const none: Type = .none;
pub const @"bool": Type = .bool;
pub const int: Type = .int;
pub const float: Type = .float;
pub const str: Type = .str;
pub const artifact = named(.artifact, "Artifact");
pub const label = named(.label, "Label");
pub const target_label = named(.target_label, "TargetLabel");
pub const providers_label = named(.providers_label, "ProvidersLabel");
pub const cmd_args = named(.cmd_args, "cmd_args");
pub const executor_config = named(.executor_config, "CommandExecutorConfig");
pub const exec_group = named(.exec_group, "ExecGroup");
pub const worker_info = named(.worker_info, "WorkerInfo");
pub const validation_spec = named(.validation_spec, "ValidationSpec");
pub const required_local_resource = named(.required_local_resource, "RequiredTestLocalResource");
pub const constraint_setting = named(.constraint_setting, "ConstraintSettingInfo");
pub const constraint_value = named(.constraint_value, "ConstraintValueInfo");
pub const configuration = named(.configuration, "ConfigurationInfo");
pub const execution_platform = named(.execution_platform, "ExecutionPlatformInfo");
pub const rollout = named(.rollout, "DepOnlyIncompatibleRollout");
/// A command-line argument.
pub const arg = named(.arg, arg_text);
/// What a `cmd_args` is made from (Buck2's `StarlarkCommandLineValueUnpack`).
pub const arg_or_list = named(.arg_or_list, arg_or_list_text);
/// A value of `TemplatePlaceholderInfo.keyed_variables`: a command-line argument, or a dict of such by name.
pub const template_value = named(.template_value, "Artifact | CellPath | CellRoot | Label | OutputArtifact | ProjectRoot | ResolvedStringWithMacros | TaggedCommandLine | TargetLabel | TransitiveSetArgsProjection | WriteJsonCliArgs | cmd_args | str | dict[str, " ++ arg_text ++ "] | RunInfo");
/// What `cmd_args(...).relative_to(...)` takes.
pub const relative_origin = named(.relative_origin, "Artifact | CellRoot | OutputArtifact | ProjectRoot");
/// What `cmd_args(relative_to = ...)` takes: an origin, or an origin and a number of parents.
pub const relative_to = named(.relative_to, "Artifact | CellRoot | OutputArtifact | ProjectRoot | (Artifact | CellRoot | OutputArtifact | ProjectRoot, int)");

/// What `cmd_args(replace_regex = ...)` takes.
pub const replace_regex = named(.replace_regex, "list[(BuckRegex | str, str)] | (BuckRegex | str, str)");

/// What `ctx.actions.write_json` takes (`json_text`), its elements aside.
pub const json = named(.json, json_text);

/// The output of an action (Buck2's `OutputArtifactArg`): a name to declare, or a declared output.
pub const output = named(.output, "Artifact | OutputArtifact | str");
/// The `impl` of a `TransitionInfo`: a function that takes `platform`, and `attrs` if given, by name and returns a `PlatformInfo`
/// (Buck2's `StarlarkCallable<TransitionImplParams, PlatformInfo>`, written as starlark-rust writes it).
pub const transition_impl = named(.transition_impl, "typing.Callable[\"*, platform: PlatformInfo, attrs: struct(..) = ...\", PlatformInfo]");

/// Whether `ctx.actions.write_json` writes `v`, its elements aside: None, a bool, an int, a string, a list, a tuple, a dict, a struct,
/// a record, an enum value, a command-line argument (a label, a cell path, an artifact, an output artifact, a `cmd_args`, ...), a
/// transitive set's json projection, or a provider instance.
pub fn isJson(v: Value) bool {
    return switch (v) {
        .none, .bool, .int, .string, .list, .tuple, .dict, .record, .enum_value => true,
        .structure => |s| s.kind == .structure,
        .host => isArg(v) or isHost(v, "TaggedValue") or isHost(v, "TransitiveSetJsonProjection") or @import("provider.zig").Instance.fromValue(v) != null,
        else => false,
    };
}

/// The names Buck2 gives its types as globals, which a `.bzl` file writes in a type annotation (`def _impl(ctx: AnalysisContext) ->
/// list[Provider]:`): each is the type of the host values whose kind has that name, but `Provider`, the type of every provider instance,
/// a builtin's or one of `provider()`. Sorted. engine/anon gives `AnonTarget` and `AnonTargets` itself. A type whose values no module
/// makes yet (`ActionErrorCtx` and `ActionSubError`, the arguments of an action's error handler) names them all the same, so that an
/// annotation naming it loads; no value matches it. `ConfiguredProvidersLabel` is Buck2's other name of the type `Label`
/// (app/buck2_interpreter/src/types/configured_providers_label.rs, `register_providers_label`): it matches a `Label` and is written
/// `Label` (`typeName`).
pub const type_names = [_][]const u8{
    "ActionErrorCtx",
    "ActionSubError",
    "AnalysisActions",
    "AnalysisContext",
    "Artifact",
    "ArtifactTag",
    "ArtifactValue",
    "Attr",
    "CellPath",
    "CellRoot",
    "ConfiguredProvidersLabel",
    "ConfiguredTargetLabel",
    "Dependency",
    "DigestConfig",
    "DynamicValue",
    "ExecGroup",
    "Label",
    "OutputArtifact",
    "ProjectRoot",
    "Promise",
    "Provider",
    "ProviderCollection",
    "ProvidersLabel",
    "ResolvedDynamicValue",
    "ResolvedStringWithMacros",
    "Select",
    "TaggedCommandLine",
    "TaggedValue",
    "TargetLabel",
    "WriteJsonCliArgs",
};

/// `type_names` as globals: each a builtin whose `as_type` is its type. Called, each is refused, as Buck2 refuses calling a type.
pub const globals = blk: {
    var out: [type_names.len]eval.value.Named = undefined;
    for (&out, &type_builtins) |*n, *b| n.* = .{ .name = b.name, .value = .{ .builtin = b } };
    break :blk out;
};

const type_builtins = blk: {
    var out: [type_names.len]eval.value.Builtin = undefined;
    for (&out, type_names, &type_values) |*b, n, *ty| b.* = .{ .name = n, .call = callType, .as_type = ty };
    break :blk out;
};

const type_values = blk: {
    var out: [type_names.len]Type = undefined;
    for (&out, type_names, 0..) |*ty, n, i| ty.* = .{ .custom = &.{ .name = typeName(n), .id = i, .matches = isNamed } };
    break :blk out;
};

/// The name of the type the global `global` of `type_names` is, and of the host values it matches: `global`, but `Label` for
/// `ConfiguredProvidersLabel`.
fn typeName(global: []const u8) []const u8 {
    return if (std.mem.eql(u8, global, "ConfiguredProvidersLabel")) "Label" else global;
}

fn isNamed(id: u64, v: Value) bool {
    const n = type_names[id];
    if (std.mem.eql(u8, n, "Provider")) return @import("provider.zig").Instance.fromValue(v) != null;
    return isHost(v, typeName(n));
}

fn callType(ev: *eval.interp.Eval, _: ?Value, _: eval.value.Args) eval.interp.Error!Value {
    return ev.fail("Operation `call` not supported on type `type`", &.{});
}

pub fn listOf(comptime t: *const Type) Type {
    return .{ .list = t };
}

pub fn dictOf(comptime k: *const Type, comptime v: *const Type) Type {
    return .{ .dict = .{ k, v } };
}

pub fn tupleOf(comptime t: *const Type) Type {
    return .{ .tuple_variadic = t };
}

/// `a | b`, in the order given (which must be Buck2's).
pub fn either(comptime a: *const Type, comptime b: *const Type) Type {
    return .{ .@"union" = &.{ a, b } };
}

/// `None | t` (or `t | None` for a `t` whose name sorts before `NoneType`: `noneAfter`).
pub fn noneOr(comptime t: *const Type) Type {
    return either(&none, t);
}

/// `t | None`: for a type whose name sorts before `NoneType` (`Artifact`, `CommandExecutorConfig`, `ExecGroup`, `Label`).
pub fn orNone(comptime t: *const Type) Type {
    return either(t, &none);
}

/// `None | list[t] | tuple[t, ...]`.
pub fn noneOrListOrTuple(comptime t: *const Type) Type {
    return .{ .@"union" = &.{ &none, &listOf(t), &tupleOf(t) } };
}

pub const dict_str_arg = dictOf(&str, &arg);
pub const dict_str_str = dictOf(&str, &str);

/// The text of `t`, as an error writes it, made in `a`.
pub fn text(a: std.mem.Allocator, t: *const Type) std.mem.Allocator.Error![]const u8 {
    var out: std.Io.Writer.Allocating = .init(a);
    t.format(&out.writer) catch return error.OutOfMemory;
    return out.written();
}
