//! The builtin providers of a build (Buck2's app/buck2_build_api/src/interpreter/rule_defs/provider/builtin, at the commit analysis.zig
//! names), and `ValidationSpec` (rule_defs/validation_spec.rs). `CL` is a command-line argument, `CLV` one or a list (typing.zig).
//!
//! | provider | parameters (`*`: named only after it; default) | fields, in order |
//! |---|---|---|
//! | `DefaultInfo` | `default_output: Artifact \| None = None`, `default_outputs: None \| list[Artifact] = None`, `other_outputs: list[CL] = []`, `sub_targets: dict[str, typing.Any] = {}` | `sub_targets`, `default_outputs`, `other_outputs` |
//! | `RunInfo` | `args: CLV = []` | `args`, a `cmd_args` |
//! | `TemplatePlaceholderInfo` | `unkeyed_variables: dict[str, CL] = {}`, `keyed_variables: dict[str, CL \| dict[str, CL]] = {}` | the same |
//! | `LocalResourceInfo` | `*, setup: CLV`, `resource_env_vars: dict[str, str]`, `setup_timeout_seconds: None \| float \| int = None` | the same, `setup` a `cmd_args` |
//! | `WorkerInfo` | `exe = []`, `env: None \| dict[str, CL] = None`, `*, concurrency: None \| int = None`, `streaming: None \| bool = None`, `supports_bazel_remote_persistent_worker_protocol: bool = False` | the same, `exe` a `cmd_args` |
//! | `WorkerRunInfo` | `*, worker: None \| WorkerInfo = None`, `remote_worker: None \| WorkerInfo = None`, `exe = []` | the same, `exe` a `cmd_args` |
//! | `ValidationInfo` | `*, validations: list[ValidationSpec]` | the same |
//! | `InstallInfo` | `installer: Label`, `files: dict[str, Artifact]` | the same |
//!
//! `DefaultInfo`'s outputs are `default_outputs`, or the one `default_output`, never both (``Cannot specify both `default_output` and
//! `default_outputs`.``); each value of `sub_targets` is a list of providers, made a collection (collection.zig, `fromSubTarget`). A
//! `cmd_args` field is a new one holding the argument (cmd_args.zig, `make`): `RunInfo(args = cmd_args("a"))` holds
//! `cmd_args(cmd_args("a"))`, as in Buck2.
//!
//! The checks, in Buck2's words, when the provider is made and again once frozen (`WorkerInfo`'s only once frozen):
//!
//! | provider | case | message |
//! |---|---|---|
//! | `DefaultInfo` | a sub-target changed to no name or no collection | ``` `DefaultInfo.sub_targets` maps `1` to `[]`: a sub-target is a name and the providers made from a list``` (the engine's words: Buck2 has no such check) |
//! | `LocalResourceInfo` | no environment variable | ``Value for `resource_env_vars` field is an empty dictionary: `{}` `` |
//! | `LocalResourceInfo` | an empty command | ``Value for `setup` field is an empty command line: `cmd_args()` `` |
//! | `WorkerInfo` | a negative concurrency | ``Integer value is too big to fit in usize: -1`` |
//! | `WorkerInfo` | an empty command | ``Value for `exe` field is an empty command line: `cmd_args()` `` |
//! | `ValidationInfo` | two specs of one name | ``Multiple specs with same name `a` which is not allowed.`` |
//! | `ValidationInfo` | no spec | ``` `ValidationInfo` should contain at least one validation.``` |
//!
//! `ValidationSpec(*, name: str, validation_result: Artifact, optional: bool = False)` is a value of type `ValidationSpec`, written
//! `ValidationSpec(name="a", validation_result=<artifact>)`, with the attributes `name`, `validation_result` and `optional`; an empty
//! name is refused (``Name of validation spec should not be empty``). Not checked yet, as the engine has no bound or source artifact:
//! that the result is a bound artifact made by an action, and that an artifact of `InstallInfo.files` has no associated artifacts.

const std = @import("std");
const Writer = std.Io.Writer;
const eval = @import("starlark_eval");
const builtin = @import("builtin.zig");
const typing = @import("typing.zig");
const cmd_args = @import("cmd_args.zig");
const collection = @import("collection.zig");
const provider = @import("provider.zig");
const Value = eval.value.Value;
const Args = eval.value.Args;
const Eval = eval.interp.Eval;
const Error = eval.interp.Error;
const Spec = builtin.Spec;
const t = typing;

pub const providers = [_]*const Spec{ &default_info, &run_info, &template_placeholder_info, &local_resource_info, &worker_info, &worker_run_info, &validation_info, &install_info };

// ---------------------------------------------------------------------------------------------------------------------------------
// DefaultInfo.

pub const default_info: Spec = .{
    .name = "DefaultInfo",
    .params = &.{
        .{ .name = "default_output", .ty = &t.orNone(&t.artifact), .style = .either },
        .{ .name = "default_outputs", .ty = &t.noneOr(&t.listOf(&t.artifact)), .style = .either },
        .{ .name = "other_outputs", .ty = &t.listOf(&t.arg), .default = .empty_list, .style = .either },
        .{ .name = "sub_targets", .ty = &t.dictOf(&t.str, &t.any), .default = .empty_dict, .style = .either },
    },
    .fields = &.{ "sub_targets", "default_outputs", "other_outputs" },
    .make = makeDefaultInfo,
    .check = checkDefaultInfo,
};

fn makeDefaultInfo(ev: *Eval, args: []const Value) Error![]const Value {
    const output, const outputs, const others, const subs = args[0..4].*;
    if (output != .none and outputs != .none) return ev.fail("Cannot specify both `default_output` and `default_outputs`.", &.{});
    const outs: Value = if (outputs != .none) outputs else blk: {
        const l = try eval.ops.newList(ev, 1);
        if (output != .none) l.items.appendAssumeCapacity(output);
        break :blk .{ .list = l };
    };
    const made = try eval.ops.newDict(ev);
    for (subs.dict.map.keys(), subs.dict.map.values()) |k, v| {
        const c = try collection.fromSubTarget(ev, v, try emptyDefaultInfo(ev));
        try made.put(ev, k.value, c.toValue());
    }
    return ev.arena.dupe(Value, &.{ .{ .dict = made }, outs, others });
}

/// Each entry of `sub_targets` a name and a collection: what the call made, and what a sub-target is read as once frozen (an
/// implementation may change the dict before it returns).
fn checkDefaultInfo(ev: *Eval, fields: []const Value) Error!void {
    const d = fields[0].dict;
    for (d.map.keys(), d.map.values()) |k, v| {
        if (k.value != .string or collection.Collection.fromValue(v) == null) {
            return ev.fail("`DefaultInfo.sub_targets` maps `{}` to `{}`: a sub-target is a name and the providers made from a list", &.{ .{ .v = k.value }, .{ .v = v } });
        }
    }
}

/// `DefaultInfo()`, made in the evaluation's arena.
pub fn emptyDefaultInfo(ev: *Eval) Error!*provider.Instance {
    const fields = try ev.arena.dupe(Value, &.{ .{ .dict = try eval.ops.newDict(ev) }, .{ .list = try eval.ops.newList(ev, 0) }, .{ .list = try eval.ops.newList(ev, 0) } });
    return provider.Instance.fromValue(try builtin.instance(ev, builtin.named("DefaultInfo"), fields)).?;
}

// ---------------------------------------------------------------------------------------------------------------------------------
// RunInfo and TemplatePlaceholderInfo.

pub const run_info: Spec = .{
    .name = "RunInfo",
    .params = &.{.{ .name = "args", .ty = &t.arg_or_list, .default = .empty_list, .style = .either }},
    .fields = &.{"args"},
    .make = makeRunInfo,
};

fn makeRunInfo(ev: *Eval, args: []const Value) Error![]const Value {
    return ev.arena.dupe(Value, &.{(try cmd_args.make(ev, args[0])).toValue()});
}

pub const template_placeholder_info: Spec = .{
    .name = "TemplatePlaceholderInfo",
    .params = &.{
        .{ .name = "unkeyed_variables", .ty = &t.dict_str_arg, .default = .empty_dict, .style = .either },
        .{ .name = "keyed_variables", .ty = &t.dictOf(&t.str, &t.template_value), .default = .empty_dict, .style = .either },
    },
    .fields = &.{ "unkeyed_variables", "keyed_variables" },
};

// ---------------------------------------------------------------------------------------------------------------------------------
// LocalResourceInfo, WorkerInfo and WorkerRunInfo.

pub const local_resource_info: Spec = .{
    .name = "LocalResourceInfo",
    .params = &.{
        .{ .name = "setup", .ty = &t.arg_or_list, .default = .required },
        .{ .name = "resource_env_vars", .ty = &t.dict_str_str, .default = .required },
        .{ .name = "setup_timeout_seconds", .ty = &.{ .@"union" = &.{ &t.none, &t.float, &t.int } } },
    },
    .fields = &.{ "setup", "resource_env_vars", "setup_timeout_seconds" },
    .make = makeLocalResourceInfo,
    .check = checkLocalResourceInfo,
};

fn makeLocalResourceInfo(ev: *Eval, args: []const Value) Error![]const Value {
    return ev.arena.dupe(Value, &.{ (try cmd_args.make(ev, args[0])).toValue(), args[1], args[2] });
}

fn checkLocalResourceInfo(ev: *Eval, fields: []const Value) Error!void {
    if (fields[1].dict.map.count() == 0) return ev.fail("Value for `resource_env_vars` field is an empty dictionary: `{}`", &.{.{ .v = fields[1] }});
    try nonEmpty(ev, "setup", fields[0]);
}

/// The refusal of the field `name` holding `c`, a `cmd_args` with no argument.
fn nonEmpty(ev: *Eval, name: []const u8, c: Value) Error!void {
    if (cmd_args.CmdArgs.fromValue(c).?.items.items.len != 0) return;
    return ev.fail("Value for `{}` field is an empty command line: `{}`", &.{ .{ .s = name }, .{ .v = c } });
}

pub const worker_info: Spec = .{
    .name = "WorkerInfo",
    .params = &.{
        .{ .name = "exe", .ty = &t.any, .default = .empty_list, .style = .either },
        .{ .name = "env", .ty = &t.noneOr(&t.dict_str_arg), .style = .either },
        .{ .name = "concurrency", .ty = &t.noneOr(&t.int) },
        .{ .name = "streaming", .ty = &t.noneOr(&t.bool) },
        .{ .name = "supports_bazel_remote_persistent_worker_protocol", .ty = &t.bool, .default = .false },
    },
    .fields = &.{ "exe", "env", "concurrency", "streaming", "supports_bazel_remote_persistent_worker_protocol" },
    .make = makeExeFirst,
    .frozen = checkWorkerInfo,
};

/// The arguments, the first made a `cmd_args`.
fn makeExeFirst(ev: *Eval, args: []const Value) Error![]const Value {
    const out = try ev.arena.dupe(Value, args);
    out[0] = (try cmd_args.make(ev, args[0])).toValue();
    return out;
}

fn checkWorkerInfo(ev: *Eval, fields: []const Value) Error!void {
    if (fields[2] == .int) {
        const n = eval.int.toI64(fields[2].int) orelse -1;
        if (n < 0) return ev.fail("Integer value is too big to fit in usize: {}", &.{.{ .v = fields[2] }});
    }
    try nonEmpty(ev, "exe", fields[0]);
}

pub const worker_run_info: Spec = .{
    .name = "WorkerRunInfo",
    .params = &.{
        .{ .name = "worker", .ty = &t.noneOr(&t.worker_info) },
        .{ .name = "remote_worker", .ty = &t.noneOr(&t.worker_info) },
        .{ .name = "exe", .ty = &t.any, .default = .empty_list },
    },
    .fields = &.{ "worker", "remote_worker", "exe" },
    .make = makeExeLast,
};

fn makeExeLast(ev: *Eval, args: []const Value) Error![]const Value {
    return ev.arena.dupe(Value, &.{ args[0], args[1], (try cmd_args.make(ev, args[2])).toValue() });
}

// ---------------------------------------------------------------------------------------------------------------------------------
// ValidationInfo, ValidationSpec and InstallInfo.

pub const validation_info: Spec = .{
    .name = "ValidationInfo",
    .params = &.{.{ .name = "validations", .ty = &t.listOf(&t.validation_spec), .default = .required }},
    .fields = &.{"validations"},
    .check = checkValidationInfo,
};

fn checkValidationInfo(ev: *Eval, fields: []const Value) Error!void {
    const specs = fields[0].list.items.items;
    for (specs, 0..) |s, i| {
        const name = ValidationSpec.of(s).name;
        for (specs[0..i]) |earlier| {
            if (std.mem.eql(u8, ValidationSpec.of(earlier).name, name)) return ev.fail("Multiple specs with same name `{}` which is not allowed.", &.{.{ .s = name }});
        }
    }
    if (specs.len == 0) return ev.fail("`ValidationInfo` should contain at least one validation.", &.{});
}

/// What `ValidationSpec(...)` makes: a validation's name, the artifact of its result and whether it is optional.
pub const ValidationSpec = struct {
    name: []const u8,
    result: Value,
    optional: bool,

    pub fn of(v: Value) *const ValidationSpec {
        return @ptrCast(@alignCast(v.host.ptr));
    }
};

pub const validation_spec_kind: eval.value.HostKind = .{
    .name = "ValidationSpec",
    .repr = writeValidationSpec,
    .freeze = freezeValidationSpec,
    .attr = validationSpecAttr,
    .attr_names = validationSpecAttrNames,
};

pub const validation_spec: eval.value.Builtin = .{ .name = "ValidationSpec", .call = makeValidationSpec, .as_type = &@import("typing.zig").validation_spec };

fn makeValidationSpec(ev: *Eval, _: ?Value, args: Args) Error!Value {
    var out: [3]?Value = undefined;
    try eval.args.bind(ev, "ValidationSpec", args, &.{
        .{ .name = "name", .required = true, .named_only = true },
        .{ .name = "validation_result", .required = true, .named_only = true },
        .{ .name = "optional", .named_only = true },
    }, &out);
    try builtin.checkParam(ev, "name", &t.str, out[0].?);
    try builtin.checkParam(ev, "validation_result", &t.artifact, out[1].?);
    if (out[2]) |o| try builtin.checkParam(ev, "optional", &t.bool, o);
    if (out[0].?.string.len == 0) return ev.fail("Name of validation spec should not be empty", &.{});
    const s = try ev.arena.create(ValidationSpec);
    s.* = .{ .name = out[0].?.string, .result = out[1].?, .optional = if (out[2]) |o| o.bool else false };
    return .{ .host = .{ .kind = &validation_spec_kind, .ptr = s } };
}

fn specOf(ptr: *const anyopaque) *const ValidationSpec {
    return @ptrCast(@alignCast(ptr));
}

/// `ValidationSpec(name="a", validation_result=<artifact>)`: `optional` is not written, as in Buck2.
fn writeValidationSpec(ptr: *const anyopaque, w: *Writer, depth: usize) Writer.Error!void {
    const s = specOf(ptr);
    try w.writeAll("ValidationSpec(name=");
    try eval.value.writeQuoted(w, s.name);
    try w.writeAll(", validation_result=");
    try eval.value.writeRepr(w, s.result, depth + 1);
    try w.writeAll(")");
}

fn freezeValidationSpec(ptr: *const anyopaque) void {
    eval.value.freeze(specOf(ptr).result);
}

fn validationSpecAttr(_: *Eval, ptr: *const anyopaque, name: []const u8) Error!?Value {
    const s = specOf(ptr);
    if (std.mem.eql(u8, name, "name")) return .{ .string = s.name };
    if (std.mem.eql(u8, name, "validation_result")) return s.result;
    if (std.mem.eql(u8, name, "optional")) return .{ .bool = s.optional };
    return null;
}

fn validationSpecAttrNames(_: *Eval, _: *const anyopaque) Error![]const []const u8 {
    return &.{ "name", "optional", "validation_result" };
}

pub const install_info: Spec = .{
    .name = "InstallInfo",
    .params = &.{
        .{ .name = "installer", .ty = &t.label, .default = .required, .style = .either },
        .{ .name = "files", .ty = &t.dictOf(&t.str, &t.artifact), .default = .required, .style = .either },
    },
    .fields = &.{ "installer", "files" },
};
