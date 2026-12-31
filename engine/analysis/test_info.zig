//! `ExternalRunnerTestInfo`, what a test rule gives the test runner (Buck2's provider/builtin/external_runner_test_info.rs, at the
//! commit analysis.zig names), and `RequiredTestLocalResource` (rule_defs/required_test_local_resource.rs).
//!
//! `ExternalRunnerTestInfo` takes only named arguments, each `None` when not given but `type`:
//!
//! | parameter | type | field |
//! |---|---|---|
//! | `type` | `str` (any: the rules of this repository use `"custom"`) | `test_type` |
//! | `command` | `None \| list[CL] \| tuple[CL, ...]` | `command` |
//! | `env` | `None \| dict[str, CL]` | `env` |
//! | `labels`, `contacts` | `None \| list[str] \| tuple[str, ...]` | the same |
//! | `use_project_relative_paths`, `run_from_project_root` | `None \| bool` | the same |
//! | `default_executor` | `CommandExecutorConfig \| None` | the same |
//! | `exec_group` | `ExecGroup \| None` | the same |
//! | `executor_overrides` | `None \| dict[str, CommandExecutorConfig]` | the same |
//! | `local_resources` | `None \| dict[str, Label \| None]` | the same |
//! | `required_local_resources` | `None \| list[RequiredTestLocalResource] \| tuple[RequiredTestLocalResource, ...]` | the same |
//! | `worker` | `None \| WorkerInfo` | the same |
//! | `supports_test_execution_caching` | `None \| bool` | the same, last |
//!
//! (`CL` a command-line argument: typing.zig.) Each field holds the value given. A resource `required_local_resources` names must be
//! a key of `local_resources` (its value may be None), else ``` `required_local_resources` contains `a` which is not present in
//! `local_resources` ```: when the provider is made and again once frozen. `exec_group` holds the group given (None, `DefaultExecGroup` or a
//! named group, a value of type `ExecGroup`), and `default_executor` is never made from a group's platform: it is the value given.
//!
//! `RequiredTestLocalResource(name, *, listing = True, execution = True)` is a value of type `RequiredTestLocalResource`, written
//! `RequiredTestLocalResource(name: a, listing: false, execution: true)` (Buck2's `Display`, the name unquoted), with the attributes
//! `name`, `listing` and `execution`; one of neither stage is refused (``` `RequiredTestLocalResource` should not be disabled for both
//! listing and execution stages ```).

const std = @import("std");
const Writer = std.Io.Writer;
const eval = @import("starlark_eval");
const builtin = @import("builtin.zig");
const typing = @import("typing.zig");
const Value = eval.value.Value;
const Args = eval.value.Args;
const Eval = eval.interp.Eval;
const Error = eval.interp.Error;
const Spec = builtin.Spec;
const t = typing;

pub const providers = [_]*const Spec{&external_runner_test_info};

const bool_or_none = t.noneOr(&t.bool);
const strings = t.noneOrListOrTuple(&t.str);

pub const external_runner_test_info: Spec = .{
    .name = "ExternalRunnerTestInfo",
    .params = &.{
        .{ .name = "type", .ty = &t.str, .default = .required },
        .{ .name = "command", .ty = &t.noneOrListOrTuple(&t.arg) },
        .{ .name = "env", .ty = &t.noneOr(&t.dict_str_arg) },
        .{ .name = "labels", .ty = &strings },
        .{ .name = "contacts", .ty = &strings },
        .{ .name = "use_project_relative_paths", .ty = &bool_or_none },
        .{ .name = "run_from_project_root", .ty = &bool_or_none },
        .{ .name = "default_executor", .ty = &t.orNone(&t.executor_config) },
        .{ .name = "exec_group", .ty = &t.orNone(&t.exec_group) },
        .{ .name = "executor_overrides", .ty = &t.noneOr(&t.dictOf(&t.str, &t.executor_config)) },
        .{ .name = "local_resources", .ty = &t.noneOr(&t.dictOf(&t.str, &t.orNone(&t.label))) },
        .{ .name = "required_local_resources", .ty = &t.noneOrListOrTuple(&t.required_local_resource) },
        .{ .name = "worker", .ty = &t.noneOr(&t.worker_info) },
        .{ .name = "supports_test_execution_caching", .ty = &bool_or_none },
    },
    .fields = &.{
        "test_type",              "command",               "env",                        "labels",
        "contacts",               "use_project_relative_paths", "run_from_project_root", "default_executor",
        "exec_group",             "executor_overrides",    "local_resources",            "required_local_resources",
        "worker",                 "supports_test_execution_caching",
    },
    .check = checkResources,
};

/// Each resource `required_local_resources` (field 11) names is a key of `local_resources` (field 10).
fn checkResources(ev: *Eval, fields: []const Value) Error!void {
    const required = switch (fields[11]) {
        .list => |l| l.items.items,
        .tuple => |x| x,
        else => return,
    };
    for (required) |r| {
        const name = Resource.of(r).name;
        if (fields[10] == .dict and hasKey(fields[10].dict, name)) continue;
        return ev.fail("`required_local_resources` contains `{}` which is not present in `local_resources`", &.{.{ .s = name }});
    }
}

/// Whether the string `name` is a key of `d`.
fn hasKey(d: *const eval.value.Dict, name: []const u8) bool {
    for (d.map.keys()) |k| {
        if (k.value == .string and std.mem.eql(u8, k.value.string, name)) return true;
    }
    return false;
}

/// What `RequiredTestLocalResource(...)` makes.
pub const Resource = struct {
    name: []const u8,
    listing: bool,
    execution: bool,

    pub fn of(v: Value) *const Resource {
        return @ptrCast(@alignCast(v.host.ptr));
    }
};

pub const resource_kind: eval.value.HostKind = .{
    .name = "RequiredTestLocalResource",
    .repr = writeResource,
    .attr = resourceAttr,
    .attr_names = resourceAttrNames,
};

pub const required_local_resource: eval.value.Builtin = .{ .name = "RequiredTestLocalResource", .call = makeResource, .as_type = &@import("typing.zig").required_local_resource };

fn makeResource(ev: *Eval, _: ?Value, args: Args) Error!Value {
    var out: [3]?Value = undefined;
    try eval.args.bind(ev, "RequiredTestLocalResource", args, &.{
        .{ .name = "name", .required = true, .positional_only = true },
        .{ .name = "listing", .named_only = true },
        .{ .name = "execution", .named_only = true },
    }, &out);
    try builtin.checkParam(ev, "name", &t.str, out[0].?);
    if (out[1]) |v| try builtin.checkParam(ev, "listing", &t.bool, v);
    if (out[2]) |v| try builtin.checkParam(ev, "execution", &t.bool, v);
    const listing = if (out[1]) |v| v.bool else true;
    const execution = if (out[2]) |v| v.bool else true;
    if (!listing and !execution) return ev.fail("`RequiredTestLocalResource` should not be disabled for both listing and execution stages", &.{});
    const r = try ev.arena.create(Resource);
    r.* = .{ .name = out[0].?.string, .listing = listing, .execution = execution };
    return .{ .host = .{ .kind = &resource_kind, .ptr = r } };
}

fn resourceOf(ptr: *const anyopaque) *const Resource {
    return @ptrCast(@alignCast(ptr));
}

fn writeResource(ptr: *const anyopaque, w: *Writer, _: usize) Writer.Error!void {
    const r = resourceOf(ptr);
    try w.print("RequiredTestLocalResource(name: {s}, listing: {}, execution: {})", .{ r.name, r.listing, r.execution });
}

fn resourceAttr(_: *Eval, ptr: *const anyopaque, name: []const u8) Error!?Value {
    const r = resourceOf(ptr);
    if (std.mem.eql(u8, name, "name")) return .{ .string = r.name };
    if (std.mem.eql(u8, name, "listing")) return .{ .bool = r.listing };
    if (std.mem.eql(u8, name, "execution")) return .{ .bool = r.execution };
    return null;
}

fn resourceAttrNames(_: *Eval, _: *const anyopaque) Error![]const []const u8 {
    return &.{ "execution", "listing", "name" };
}
