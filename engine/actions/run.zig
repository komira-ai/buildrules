//! `ctx.actions.run` (Buck2's app/buck2_action_impl/src/context/run.rs, at the commit analysis.zig names): every argument Buck2's
//! `run` takes, checked as Buck2 checks it and kept in the action's record (record.zig, `Run`). docs/run-arguments.md says what each
//! argument does here: run by the job, a job attribute, a rule of the cache, recorded only, or accepted only (only its empty value).
//!
//! `run(arguments, /, *, category, identifier = None, env = ..., local_only = False, prefer_local = False, prefer_remote = False,
//! low_pass_filter = True, always_print_stderr = False, weight = ..., weight_percentage = ..., dep_files = ..., dep_file_fingerprints =
//! [], metadata_env_var = ..., metadata_path = ..., incremental_metadata_ignore_tags = [], no_outputs_cleanup = False,
//! incremental_remote_outputs = False, allow_cache_upload = None, allow_dep_file_cache_upload = False, allow_offline_output_cache =
//! False, force_full_hybrid_if_capable = False, exe = ..., unique_input_inodes = False, error_handler = None,
//! remote_execution_dependencies = [], re_gang_workers = [], remote_execution_dynamic_image = None, timeout_seconds = None,
//! meta_internal_extra_params = None, outputs_for_error_handler = [], expect_eligible_for_dedupe = None, exec_group = None)` registers
//! one action and gives None. `...`: no default, and None is not a value of it (Buck2's `Option`): the argument is given or not.
//!
//! The command is `exe`'s arguments (a `RunInfo`'s `args`, a `WorkerRunInfo`'s `exe`), then `arguments` (a list is copied into a
//! `cmd_args` there and then; a `cmd_args` is kept, so what is added to it later is in the command, as in Buck2). What it reads and
//! writes is what the command, `exe` and the values of `env` hold (analysis/cmd_args.zig, `walk`): every artifact read, hidden ones
//! too, each an input of the record; every output artifact, each an output the action binds. The command and its environment are
//! rendered once the analysis is done (analysis/render.zig), when the record's inputs are collected again from them: an argument added
//! after the call is both in the command and an input. An output artifact added after the call is refused then (``ctx.actions.run:
//! the output `<path>` was added to the command of the action `<category>` after the action was registered``): the outputs an action
//! binds are fixed when it is registered.
//!
//! **Calls.** A missing argument and an unknown one are refused in Buck2's (starlark-rust's) words and order: ``Missing
//! positional-only parameter `arguments` for call to `run` ``, ``Missing named-only parameter `category` for call to `run` ``,
//! ``Found <n> extra positional argument(s) for call to run``, ``Found `<name>` `<name>` extra named parameter(s) for call to run``.
//! Then each argument's type, in the order of the parameters (``Type of parameter `env` doesn't match, expected `dict[str, ...]`,
//! actual `...` ``); an int that must fit 32 bits and does not (``Integer value is too big to fit in u32: <n>``).
//!
//! **Checks**, in Buck2's order, its words:
//!
//! | case | message |
//! |---|---|
//! | `incremental_remote_outputs` without `no_outputs_cleanup` | ``Action is marked with `incremental_remote_outputs` but not `no_outputs_cleanup`, which is not allowed.`` |
//! | more than one of `local_only`, `prefer_local`, `prefer_remote` | ``cannot have `local_only = True` and `prefer_local = True` at the same time``, and the other three pairings |
//! | an input not bound yet, an output artifact as an input | analysis/artifact.zig's (`input`) |
//! | an output of another analysis | analysis/artifact.zig's, when `as_output()` is called on it |
//! | `weight = 0` | ``` `weight` must be a positive integer, got `0` ``` |
//! | `weight_percentage` past 100 | ``Invalid `weight_percentage`\n\nCaused by:\n    WeightPercentage value cannot exceed 100: <n>``, past 255 the conversion to a byte under it |
//! | `weight` and `weight_percentage` | ``` `weight` and `weight_percentage` cannot both be passed ``` |
//! | `metadata_env_var` without `metadata_path`, or the reverse | ``missing `metadata_path` parameter which is required when `metadata_env_var` parameter is present`` and its reverse |
//! | a `metadata_path` that is not a forward relative path | analysis/out_path.zig's |
//! | no output | ``expected at least one output artifact, did not get any`` |
//! | an output for the error handler that is not an output of the action | ``` `<repr>` was marked to be materialized on failure but is not declared as an output of the action.``` |
//! | a category that is not snake case | ``Invalid category `<category>`. Must be a snake_cased identifier ...`` |
//! | `timeout_seconds = 0` | ``` `timeout_seconds` must be a positive integer, got `0` ``` |
//! | `incremental_remote_outputs` and an output whose path is made from its content | ``Action is marked with `incremental_remote_outputs` but output `(<owner>)/<path>` is content-based, which is not allowed.`` |
//! | `expect_eligible_for_dedupe = True` and an output whose path is not made from its content | ``Action is marked with `expect_eligible_for_dedupe` but output `(<owner>)/<path>` is not content-based`` |
//! | an error handler the job cannot find by its module and name (not a function its module holds at its top level under its name) | ``ctx.actions.run: `error_handler` must be a function defined with `def` at the top level of a module: the job finds it by its module and name; got `<repr>` `` (the engine's: Buck2 takes any callable) |
//! | two actions that produce one output | registry.zig's |
//!
//! `dep_files` (a dict of a key to an `ArtifactTag`, analysis/tag.zig) names the run's dep files: for each key, the one output its tag
//! tags (`tag_artifacts`), which the tool writes, and the inputs it tags, which that file may leave out of the action's key
//! (docs/dep-files.md, dep_file.zig). Checked after the walk, before `metadata_path`, in Buck2's order and words:
//!
//! | case | message |
//! |---|---|
//! | a tag that tags no output, or more than one | ``` `dep_files` value with key `<key>` has an invalid count of associated outputs. Expected 1, got <n>.``` |
//! | one tag under two keys | ``` `dep_files` with keys `<first>` and `<second>` are using the same tag``` |
//! | an input met with the tags of two dep files at once | ``Dep-files input `<repr>` is tagged with multiple tags relevant for dep-files: `<key>` and `<key>` `` |
//!
//! A non-empty `incremental_metadata_ignore_tags` is refused, the engine's: ``ctx.actions.run: `incremental_metadata_ignore_tags` is
//! not supported by the engine yet`` (the engine has no incremental metadata to leave a tag out of).
//!
//! `dep_file_fingerprints`, whose values (`DepFileFingerprint`) the engine cannot make yet, is checked by its type, which lets only its
//! empty value through; Buck2's checks of what those values hold are not made. `exec_group` (`ExecGroup`) is the execution group the
//! run runs in, the default one for None (registry.zig, `execGroup`): the default group of a rule that does not declare it is refused
//! once the run's own checks pass, and a named group as registry.zig refuses it. Neither are Buck2's checks of
//! the shapes of `remote_execution_dependencies`, `re_gang_workers`, `remote_execution_dynamic_image` and
//! `meta_internal_extra_params`, which only Buck2's remote executor reads: each is recorded as given. Of
//! `expect_eligible_for_dedupe`, the check of the outputs is made; that of the inputs (whose paths name a configuration) is not.
//!
//! **Category and identifier**: as given; two actions of one analysis under one name are refused once it is done (record.zig, `Names`).

const std = @import("std");
const Allocator = std.mem.Allocator;
const eval = @import("starlark_eval");
const analysis = @import("analysis");
const registry = @import("registry.zig");
const record = @import("record.zig");
const json = @import("json.zig");
const Value = eval.value.Value;
const Args = eval.value.Args;
const Eval = eval.interp.Eval;
const Error = eval.interp.Error;
const Type = eval.types.Type;
const Artifact = analysis.Artifact;
const OutputArtifact = analysis.OutputArtifact;
const typing = analysis.typing;
const cmd_args = analysis.cmd_args;
const checkParam = analysis.builtin.checkParam;
const Tag = analysis.tag.Tag;

/// The parameters of `run`, in Buck2's order.
pub const P = enum {
    arguments,
    category,
    identifier,
    env,
    local_only,
    prefer_local,
    prefer_remote,
    low_pass_filter,
    always_print_stderr,
    weight,
    weight_percentage,
    dep_files,
    dep_file_fingerprints,
    metadata_env_var,
    metadata_path,
    incremental_metadata_ignore_tags,
    no_outputs_cleanup,
    incremental_remote_outputs,
    allow_cache_upload,
    allow_dep_file_cache_upload,
    allow_offline_output_cache,
    force_full_hybrid_if_capable,
    exe,
    unique_input_inodes,
    error_handler,
    remote_execution_dependencies,
    re_gang_workers,
    remote_execution_dynamic_image,
    timeout_seconds,
    meta_internal_extra_params,
    outputs_for_error_handler,
    expect_eligible_for_dedupe,
    exec_group,
};

const count = @typeInfo(P).@"enum".fields.len;

/// The parameters as the binder takes them: `arguments` by position, every other by name.
pub const params = blk: {
    var out: [count]eval.args.Param = undefined;
    for (&out, 0..) |*p, i| p.* = .{
        .name = @tagName(@as(P, @enumFromInt(i))),
        .required = i <= @intFromEnum(P.category),
        .positional_only = i == @intFromEnum(P.arguments),
        .named_only = i != @intFromEnum(P.arguments),
    };
    break :blk out;
};

// The types Buck2 gives the parameters, written as it writes them.

/// A host value of a type the engine's modules may not make: its name is its test.
fn host(comptime name: []const u8) Type {
    return .{ .custom = &.{ .name = name, .id = 0, .matches = struct {
        fn f(_: u64, v: Value) bool {
            return typing.isHost(v, name);
        }
    }.f } };
}

fn listOrTuple(comptime t: *const Type) Type {
    return .{ .@"union" = &.{ &typing.listOf(t), &typing.tupleOf(t) } };
}

const artifact_tag = host("ArtifactTag");
const types = blk: {
    var out: [count]*const Type = undefined;
    for (&out, 0..) |*t, i| t.* = switch (@as(P, @enumFromInt(i))) {
        .arguments => &typing.arg_or_list,
        .category, .metadata_env_var, .metadata_path => &typing.str,
        .identifier => &typing.noneOr(&typing.str),
        .env => &typing.dict_str_arg,
        .weight, .weight_percentage => &typing.int,
        .dep_files => &typing.dictOf(&typing.str, &artifact_tag),
        .dep_file_fingerprints => &listOrTuple(&host("DepFileFingerprint")),
        .incremental_metadata_ignore_tags => &listOrTuple(&artifact_tag),
        .allow_cache_upload, .expect_eligible_for_dedupe => &typing.noneOr(&typing.bool),
        .exe => &.{ .@"union" = &.{ &host("RunInfo"), &host("WorkerRunInfo") } },
        .error_handler => &typing.noneOr(&eval.types.callable),
        .remote_execution_dependencies, .re_gang_workers => &typing.listOf(&typing.dict_str_str),
        .remote_execution_dynamic_image, .meta_internal_extra_params => &typing.noneOr(&eval.types.dict),
        .timeout_seconds => &typing.noneOr(&typing.int),
        .outputs_for_error_handler => &listOrTuple(&host("OutputArtifact")),
        .exec_group => &typing.orNone(&typing.exec_group),
        else => &typing.bool,
    };
    break :blk out;
};

/// A `run` as it was registered: what its record is made from once the analysis is done (`payload`).
pub const Pending = struct {
    /// The arguments of `exe` (a `cmd_args`), when it was given.
    exe: ?Value,
    /// A `cmd_args`.
    arguments: Value,
    env: []const analysis.render.EnvArg,
    /// Every field but the command, the environment and the dep files.
    fields: record.Run,
    /// `dep_files`, in the dict's order.
    dep_files: []const DepFile = &.{},
};

/// A dep file as `run` was given it: its key and its tag.
pub const DepFile = struct { key: []const u8, tag: *const Tag };

/// The arguments of one call, by parameter, and the ints Buck2 takes as a `u32` (`weight`, `weight_percentage`, `timeout_seconds`).
const Given = struct {
    v: [count]?Value,
    n: [count]?u32 = @splat(null),

    fn get(g: Given, p: P) ?Value {
        return g.v[@intFromEnum(p)];
    }

    fn flag(g: Given, p: P) bool {
        return registry.flag(g.get(p));
    }
};

/// `ctx.actions.run` (see the file comment).
pub fn run(ev: *Eval, this: ?Value, args: Args) Error!Value {
    const x = registry.self(this);
    var g: Given = .{ .v = undefined };
    try bind(ev, args, &g.v);
    // Each in turn, as starlark-rust unpacks them: its type, then an int as a `u32`.
    for (g.v, types, params, &g.n) |v, t, p, *n| if (v) |given| {
        try checkParam(ev, p.name, t, given);
        // Only `weight`, `weight_percentage` and `timeout_seconds` take an int.
        if (given == .int) n.* = try toU32(ev, given);
    };
    const group = try registry.execGroup(ev, "run", g.get(.exec_group));
    if (g.flag(.incremental_remote_outputs) and !g.flag(.no_outputs_cleanup)) {
        return ev.fail("Action is marked with `incremental_remote_outputs` but not `no_outputs_cleanup`, which is not allowed.", &.{});
    }
    var fields: record.Run = .{
        .arguments = &.{},
        .executor = try executor(ev, g.flag(.local_only), g.flag(.prefer_local), g.flag(.prefer_remote)),
        .low_pass_filter = if (g.get(.low_pass_filter)) |v| v.bool else true,
        .always_print_stderr = g.flag(.always_print_stderr),
        .no_outputs_cleanup = g.flag(.no_outputs_cleanup),
        .incremental_remote_outputs = g.flag(.incremental_remote_outputs),
        .allow_cache_upload = registry.optBool(g.get(.allow_cache_upload)),
        .allow_dep_file_cache_upload = g.flag(.allow_dep_file_cache_upload),
        .allow_offline_output_cache = g.flag(.allow_offline_output_cache),
        .force_full_hybrid_if_capable = g.flag(.force_full_hybrid_if_capable),
        .unique_input_inodes = g.flag(.unique_input_inodes),
        .expect_eligible_for_dedupe = registry.optBool(g.get(.expect_eligible_for_dedupe)),
    };

    if (g.get(.incremental_metadata_ignore_tags)) |v| if ((if (v == .list) v.list.items.items.len else v.tuple.len) != 0) {
        return ev.fail("ctx.actions.run: `incremental_metadata_ignore_tags` is not supported by the engine yet", &.{});
    };
    // What the command, `exe` and `env` read and write, in Buck2's order: the arguments, `exe`, then (after the weight) `env`; each
    // input met with the tags of two dep files noted.
    var met: cmd_args.Collected = .{};
    if (g.get(.dep_files)) |d| {
        const watch = try ev.arena.alloc(*const Tag, d.dict.map.count());
        for (d.dict.map.values(), watch) |v, *w| w.* = Tag.fromValue(v).?;
        met.watch = watch;
    }
    const arguments = (try cmd_args.make(ev, g.get(.arguments).?)).toValue();
    try cmd_args.walk(ev, arguments, &met);
    const exe: ?Value = if (g.get(.exe)) |v| exeArgs(v) else null;
    if (exe) |v| try cmd_args.walk(ev, v, &met);
    fields.weight = try weight(ev, g.n[@intFromEnum(P.weight)], g.n[@intFromEnum(P.weight_percentage)]);
    var env: []analysis.render.EnvArg = &.{};
    if (g.get(.env)) |d| {
        env = try ev.arena.alloc(analysis.render.EnvArg, d.dict.map.count());
        for (d.dict.map.keys(), d.dict.map.values(), env) |k, v, *e| {
            e.* = .{ .name = k.value.string, .value = v };
            try cmd_args.walk(ev, v, &met);
        }
    }

    const dep_files: []const DepFile = if (g.get(.dep_files)) |d| try depFiles(ev, d, &met) else &.{};
    fields.metadata = try metadata(ev, g.get(.metadata_env_var), g.get(.metadata_path));
    if (met.outputs.items.len == 0) return ev.fail("expected at least one output artifact, did not get any", &.{});
    // Each declared output once, in the order first met: a projection of an output and the output itself (or two projections) are one
    // output of the action (Buck2 keeps the outputs of a run as a set of the bound artifacts); `slot` gives, for each artifact met, its
    // index among `produced`.
    var produced_list: std.ArrayList(registry.Produced) = .empty;
    const slot = try ev.arena.alloc(u32, met.outputs.items.len);
    for (met.outputs.items, slot) |o, *s| {
        const declared = o.artifact.output().?;
        s.* = for (produced_list.items, 0..) |p, i| {
            if (p.artifact.output().? == declared) break @as(u32, @intCast(i));
        } else blk: {
            try produced_list.append(ev.arena, .{ .artifact = o.artifact, .type = registry.typeOf(declared) });
            break :blk @as(u32, @intCast(produced_list.items.len - 1));
        };
    }
    const produced = produced_list.items;
    if (g.get(.outputs_for_error_handler)) |v| fields.outputs_for_error_handler = try forErrorHandler(ev, v, met.outputs.items, slot);
    const category = g.get(.category).?.string;
    try checkCategory(ev, category);
    if (g.get(.remote_execution_dependencies)) |v| fields.remote_execution_dependencies = try maps(ev, v);
    if (g.get(.re_gang_workers)) |v| fields.re_gang_workers = try maps(ev, v);
    fields.remote_execution_dynamic_image = try jsonOf(ev, x, g.get(.remote_execution_dynamic_image));
    if (g.n[@intFromEnum(P.timeout_seconds)]) |n| {
        if (n == 0) return ev.fail("`timeout_seconds` must be a positive integer, got `0`", &.{});
        fields.timeout_seconds = n;
    }
    fields.meta_internal_extra_params = try jsonOf(ev, x, g.get(.meta_internal_extra_params));
    for (produced) |p| {
        const o = p.artifact.output().?;
        if (fields.incremental_remote_outputs and o.content_based) {
            return ev.fail("Action is marked with `incremental_remote_outputs` but output `({})/{}` is content-based, which is not allowed.", &.{ .{ .s = o.owner.text }, .{ .s = o.path } });
        }
        if (fields.expect_eligible_for_dedupe == true and !o.content_based) {
            return ev.fail("Action is marked with `expect_eligible_for_dedupe` but output `({})/{}` is not content-based", &.{ .{ .s = o.owner.text }, .{ .s = o.path } });
        }
    }
    if (g.get(.error_handler)) |v| if (v != .none) {
        fields.error_handler = try handler(ev, v);
    };

    const pending = try ev.arena.create(Pending);
    pending.* = .{ .exe = exe, .arguments = arguments, .env = env, .fields = fields, .dep_files = dep_files };
    const identifier: ?[]const u8 = if (g.get(.identifier)) |v| switch (v) {
        .string => |s| s,
        else => null,
    } else null;
    try registry.defaultDeclared(ev, x, group);
    try registry.register(ev, x, .{ .category = category, .identifier = identifier, .outputs = produced, .work = .{ .run = pending }, .group = group });
    return .none;
}

/// The dep files of `d` (`dep_files`), checked against what the walk `met` found (see the file comment).
fn depFiles(ev: *Eval, d: Value, met: *const cmd_args.Collected) Error![]const DepFile {
    const out = try ev.arena.alloc(DepFile, d.dict.map.count());
    for (d.dict.map.keys(), d.dict.map.values(), out, 0..) |k, v, *o, i| {
        const t = Tag.fromValue(v).?;
        var n: usize = 0;
        for (met.output_tags.items) |tags| {
            for (tags) |u| if (u.eql(t)) {
                n += 1;
                break;
            };
        }
        if (n != 1) return ev.fail("`dep_files` value with key `{}` has an invalid count of associated outputs. Expected 1, got {}.", &.{ .{ .s = k.value.string }, .{ .u = n } });
        for (out[0..i]) |e| if (e.tag.eql(t)) {
            return ev.fail("`dep_files` with keys `{}` and `{}` are using the same tag", &.{ .{ .s = e.key }, .{ .s = k.value.string } });
        };
        o.* = .{ .key = k.value.string, .tag = t };
    }
    if (met.clash) |c| {
        return ev.fail("Dep-files input `{}` is tagged with multiple tags relevant for dep-files: `{}` and `{}`", &.{ .{ .v = c.artifact.toValue() }, .{ .s = keyOf(out, c.tags[0]) }, .{ .s = keyOf(out, c.tags[1]) } });
    }
    return out;
}

fn keyOf(dep_files: []const DepFile, t: *const Tag) []const u8 {
    for (dep_files) |d| if (d.tag.eql(t)) return d.key;
    unreachable;
}

/// Binds `args` to the parameters, a missing or unknown argument refused in Buck2's words and order (see the file comment). The
/// evaluator has refused a name given twice before the call.
fn bind(ev: *Eval, args: Args, out: []?Value) Error!void {
    @memset(out, null);
    var extra: std.ArrayList([]const u8) = .empty;
    for (args.named) |n| {
        // `arguments` is taken by position only: by name it is unknown.
        const i = for (params[1..], 1..) |p, k| {
            if (std.mem.eql(u8, p.name, n.name)) break k;
        } else {
            try extra.append(ev.arena, n.name);
            continue;
        };
        out[i] = n.value;
    }
    if (args.positional.len == 0) return ev.fail("Missing positional-only parameter `arguments` for call to `run`", &.{});
    if (out[@intFromEnum(P.category)] == null) return ev.fail("Missing named-only parameter `category` for call to `run`", &.{});
    if (args.positional.len > 1) return ev.fail("Found {} extra positional argument(s) for call to run", &.{.{ .u = args.positional.len - 1 }});
    if (extra.items.len != 0) {
        return ev.fail("Found `{}` extra named parameter(s) for call to run", &.{.{ .s = try std.mem.join(ev.arena, "` `", extra.items) }});
    }
    out[0] = args.positional[0];
}

/// The command-line arguments of `exe`: a `RunInfo`'s `args`, or a `WorkerRunInfo`'s `exe` (Buck2 runs it when the action runs out of
/// a worker; the engine runs no worker).
fn exeArgs(v: Value) Value {
    const fields = analysis.Instance.fromValue(v).?.values;
    return if (typing.isHost(v, "RunInfo")) fields[0] else fields[2];
}

/// Buck2's `new_executor_preference`.
fn executor(ev: *Eval, local_only: bool, prefer_local: bool, prefer_remote: bool) Error!record.Executor {
    if (local_only and prefer_local and prefer_remote) {
        return ev.fail("cannot have `local_only = True`, `prefer_local = True` and `prefer_remote = True` at the same time", &.{});
    }
    if (local_only and prefer_local) return ev.fail("cannot have `local_only = True` and `prefer_local = True` at the same time", &.{});
    if (local_only and prefer_remote) return ev.fail("cannot have `local_only = True` and `prefer_remote = True` at the same time", &.{});
    if (prefer_local and prefer_remote) return ev.fail("cannot have `prefer_local = True` and `prefer_remote = True` at the same time", &.{});
    if (local_only) return .local_only;
    if (prefer_local) return .prefer_local;
    if (prefer_remote) return .prefer_remote;
    return .default;
}

/// `v`, an int, as a `u32`, or Buck2's refusal.
fn toU32(ev: *Eval, v: Value) Error!u32 {
    const n = eval.int.toI64(v.int) orelse -1;
    return std.math.cast(u32, n) orelse ev.fail("Integer value is too big to fit in u32: {}", &.{.{ .v = v }});
}

/// The weight `weight` (`n`) and `weight_percentage` (`p`) give (Buck2's `WeightClass`): one permit when neither is given.
fn weight(ev: *Eval, n: ?u32, p: ?u32) Error!record.Weight {
    if (n != null and p != null) return ev.fail("`weight` and `weight_percentage` cannot both be passed", &.{});
    if (n) |w| {
        if (w == 0) return ev.fail("`weight` must be a positive integer, got `0`", &.{});
        return .{ .permits = w };
    }
    const pct = p orelse return .{ .permits = 1 };
    // `WeightPercentage::try_new`: a byte, then at most 100; each refusal under its context.
    if (pct > 255) {
        return ev.fail("Invalid `weight_percentage`\n\nCaused by:\n    0: WeightPercentage value must convert to u8\n    1: out of range integral type conversion attempted", &.{});
    }
    if (pct > 100) return ev.fail("Invalid `weight_percentage`\n\nCaused by:\n    WeightPercentage value cannot exceed 100: {}", &.{.{ .u = pct }});
    return .{ .percentage = @intCast(pct) };
}

/// `metadata_env_var` and `metadata_path`: both given, or neither.
fn metadata(ev: *Eval, env_var: ?Value, path: ?Value) Error!?record.Metadata {
    const e = env_var orelse {
        if (path != null) return ev.fail("missing `metadata_env_var` parameter which is required when `metadata_path` parameter is present", &.{});
        return null;
    };
    const p = path orelse return ev.fail("missing `metadata_path` parameter which is required when `metadata_env_var` parameter is present", &.{});
    try analysis.out_path.check(ev, p.string);
    return .{ .env_var = e.string, .path = p.string };
}

/// The indexes among the action's outputs of the output artifacts `v` (a list or a tuple of them) names, each once, in the order given: `outputs` are
/// the artifacts met, `slot` the index of each among the action's outputs. One that is not among `outputs` is refused with Buck2's words.
fn forErrorHandler(ev: *Eval, v: Value, outputs: []const *const OutputArtifact, slot: []const u32) Error![]const u32 {
    const items = if (v == .list) v.list.items.items else v.tuple;
    var out: std.ArrayList(u32) = .empty;
    for (items) |item| {
        const o = OutputArtifact.fromValue(item).?;
        const i = for (outputs, slot) |x, k| {
            if (std.mem.eql(u8, x.key, o.key)) break k;
        } else return ev.fail("`{}` was marked to be materialized on failure but is not declared as an output of the action.", &.{.{ .v = item }});
        if (std.mem.indexOfScalar(u32, out.items, @intCast(i)) == null) try out.append(ev.arena, @intCast(i));
    }
    return out.items;
}

/// Buck2's `CategoryRef::new`: `^[a-z][a-z0-9]*(_[a-z][a-z0-9]*)*$`.
fn checkCategory(ev: *Eval, c: []const u8) Error!void {
    // Parts split by `_`, each a lower-case letter then lower-case letters and digits: no part is empty, none begins with a digit.
    var ok = true;
    var parts = std.mem.splitScalar(u8, c, '_');
    while (parts.next()) |part| {
        if (part.len == 0 or !std.ascii.isLower(part[0])) ok = false;
        for (part) |ch| if (!std.ascii.isLower(ch) and !std.ascii.isDigit(ch)) {
            ok = false;
        };
    }
    if (ok) return;
    return ev.fail("Invalid category `{}`. Must be a snake_cased identifier consisting of lowercase alphanumeric characters, e.g. `cxx_compile`. Each section of the snake_cased identifier must begin with a lowercase letter (not a number).", &.{.{ .s = c }});
}

/// The dicts of strings of `v`, a list of them, each in its order.
fn maps(ev: *Eval, v: Value) Error![]const []const record.Pair {
    const out = try ev.arena.alloc([]const record.Pair, v.list.items.items.len);
    for (v.list.items.items, out) |d, *m| {
        const pairs = try ev.arena.alloc(record.Pair, d.dict.map.count());
        for (d.dict.map.keys(), d.dict.map.values(), pairs) |k, x, *p| p.* = .{ .key = k.value.string, .value = x.string };
        m.* = pairs;
    }
    return out;
}

/// A dict argument as compact JSON (json.zig), null for None or not given.
fn jsonOf(ev: *Eval, x: *registry.Actions, v: ?Value) Error!?[]const u8 {
    const d = v orelse return null;
    if (d == .none) return null;
    return try json.write(ev, d, x.options.resolver, .{});
}

/// The module and name of the error handler `v`: a function its module holds, at its top level, under the function's own name, the one
/// kind of callable the job can find again by them (a nested `def`, a `lambda`, a builtin or a `partial` is not).
fn handler(ev: *Eval, v: Value) Error!record.Handler {
    if (v == .function) {
        const f = v.function;
        for (f.module.resolution.globals, f.module.slots) |name, slot| {
            if (!std.mem.eql(u8, name, f.name)) continue;
            if (slot) |held| if (held == .function and held.function == f) return .{ .module = f.module.path, .name = f.name };
        }
    }
    return ev.fail("ctx.actions.run: `error_handler` must be a function defined with `def` at the top level of a module: the job finds it by its module and name; got `{}`", &.{.{ .v = v }});
}

// ---------------------------------------------------------------------------------------------------------------------------------
// Once the analysis is done.

/// The record's dep files: for each of `dep_files`, the index among `outputs` of the output its tag tags, and the indexes of the
/// rendered inputs (the record's, in their order) its tag tags.
fn depFilesOf(a: Allocator, dep_files: []const DepFile, rendered: analysis.Rendered, outputs: []const registry.Produced) Allocator.Error![]const record.DepFile {
    const out = try a.alloc(record.DepFile, dep_files.len);
    for (dep_files, out) |d, *o| {
        // `run` checked that the tag tags one output, one of `outputs` (the outputs an action binds are fixed when it is registered).
        const tagged = for (rendered.outputs) |r| {
            if (hasTag(r.tags, d.tag)) break r.artifact.artifact.output().?;
        } else unreachable;
        const output: u32 = for (outputs, 0..) |b, i| {
            if (b.artifact.output().? == tagged) break @intCast(i);
        } else unreachable;
        var ins: std.ArrayList(u32) = .empty;
        for (rendered.inputs, 0..) |in, i| if (hasTag(in.tags, d.tag)) try ins.append(a, @intCast(i));
        o.* = .{ .key = d.key, .output = output, .inputs = ins.items };
    }
    return out;
}

fn hasTag(tags: []const *const Tag, t: *const Tag) bool {
    for (tags) |u| if (u.eql(t)) return true;
    return false;
}

/// What the record of the run `p` reads and does: its command and environment rendered through `r`, the inputs collected from them.
/// An output artifact that is not one of `outputs`, the outputs the run bound, is refused (see the file comment).
pub fn payload(ev: *Eval, p: *const Pending, category: []const u8, outputs: []const registry.Produced, r: analysis.Resolver) Error!struct { inputs: []const record.Input, payload: record.Run } {
    const a = ev.arena;
    const line = try eval.ops.newList(ev, 2);
    if (p.exe) |e| line.items.appendAssumeCapacity(e);
    line.items.appendAssumeCapacity(p.arguments);
    const rendered = try analysis.render.render(ev, .{ .list = line }, p.env, r);
    for (rendered.outputs) |o| {
        for (outputs) |b| {
            if (b.artifact.output().? == o.artifact.artifact.output().?) break;
        } else {
            const out = o.artifact.artifact.output().?;
            return ev.fail("ctx.actions.run: the output `({})/{}` was added to the command of the action `{}` after the action was registered", &.{ .{ .s = out.owner.text }, .{ .s = out.path }, .{ .s = category } });
        }
    }
    var fields = p.fields;
    fields.exe = if (p.exe) |e| try analysis.render.argv(ev, e, r, null) else &.{};
    fields.arguments = rendered.argv[fields.exe.len..];
    const env = try a.alloc(record.Pair, rendered.env.len);
    for (rendered.env, env) |v, *e| e.* = .{ .key = v.name, .value = v.value };
    fields.env = env;
    const inputs = try a.alloc(record.Input, rendered.inputs.len);
    for (rendered.inputs, inputs) |in, *i| i.* = try registry.inputOf(a, in.artifact);
    fields.dep_files = try depFilesOf(a, p.dep_files, rendered, outputs);
    return .{ .inputs = inputs, .payload = fields };
}
