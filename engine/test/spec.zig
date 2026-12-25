//! A test target's `ExternalRunnerTestInfo` (engine/analysis's test_info.zig) read into what the runner runs (`read`): its command and
//! environment rendered as a `run` action's are (engine/analysis's render.zig), into the record of an action of category `test` with no
//! output, whose inputs are the artifacts the command line and the environment name; its timeout; and its labels (`labelsOf`), which the
//! selection reads (selection.zig).
//!
//! The fields it reads, and what it refuses (docs/test-runner.md, "What the runner reads of a test"):
//!
//! | field | read |
//! |---|---|
//! | `test_type` | `custom` runs the command; any other type is refused, naming it, until a rule needs it |
//! | `command` | the arguments, rendered; None, or a command line of no argument, is refused |
//! | `env` | each value rendered as one argument, sorted by name |
//! | `labels` | the test's labels; a label `timeout=<seconds>` (1 to 2^32-1, decimal) is its timeout, given once at most |
//! | `local_resources` | a resource whose value is a label is one the runner would have to set up: refused, naming it |
//! | `run_from_project_root`, `use_project_relative_paths` | the command runs from the project's root with paths relative to it: `False` is refused |
//!
//! The other fields (`contacts`, the executors, `worker`, `required_local_resources`, which names only keys of `local_resources`,
//! `supports_test_execution_caching`) change nothing the runner does.
//!
//! The command is rendered in an evaluation of its own (`evaluator`): a session with one empty module, whose arena holds what rendering
//! makes. The providers' values are frozen and only read.

const std = @import("std");
const Allocator = std.mem.Allocator;
const eval = @import("starlark_eval");
const Dialect = @import("starlark_syntax").dialect.Dialect;
const labels = @import("labels");
const analysis = @import("analysis");
const actions = @import("actions");
const record = actions.record;
const Value = eval.value.Value;
const Eval = eval.interp.Eval;

/// The category of a test's action, as its events name it.
pub const category = "test";

/// The provider a test target gives.
pub const provider_name = "ExternalRunnerTestInfo";

/// The one test type the runner runs.
pub const custom = "custom";

/// What a test runs.
pub const Spec = struct {
    /// A `run` of category `test`, its identifier the test's label: the rendered command and environment, the inputs they name, and no
    /// output.
    record: record.Record,
    /// The timeout of its label `timeout=<seconds>`, else the one the runner was given.
    timeout_seconds: ?u32,
};

/// Why a test cannot run: the message names the test.
pub const Refusal = struct { message: []const u8 = "" };

/// The `ExternalRunnerTestInfo` of `c`, or null when it gives none.
pub fn testInfo(c: *const analysis.Collection) ?*const analysis.Instance {
    for (c.providers) |i| if (i.isBuiltin(provider_name)) return i;
    return null;
}

/// The labels of `info`: its field `labels`, a list or a tuple of strings, or None (no label).
pub fn labelsOf(a: Allocator, info: *const analysis.Instance) Allocator.Error![]const []const u8 {
    const items = sequence(info.get("labels").?);
    const out = try a.alloc([]const u8, items.len);
    for (items, out) |v, *o| o.* = v.string;
    return out;
}

/// The items of a value the provider holds as `None | list | tuple`: none for None.
fn sequence(v: Value) []const Value {
    return switch (v) {
        .list => |l| l.items.items,
        .tuple => |x| x,
        else => &.{},
    };
}

/// A fresh evaluation to render commands in (the file comment), made in `a`.
pub fn evaluator(a: Allocator) eval.interp.Error!*Eval {
    const s = try a.create(eval.module.Session);
    const kind: eval.loader.Kind = .{ .dialect = Dialect.bzl, .predeclared = .{ .names = &.{}, .values = &.{} } };
    s.init(a, .{ .kinds = eval.loader.Kinds.all(kind) });
    return s.host(try s.run(.{ .path = "test runner", .text = "" }));
}

/// Where the artifacts and cells of a test's command are, below the project's root, for the cells `r` knows.
pub fn resolverOf(r: *const labels.Resolver) analysis.Resolver {
    return .{ .ctx = @constCast(r), .artifact = artifactPath, .cell = cellPath };
}

/// A source below its cell's directory, an output at its path below the project's root.
fn artifactPath(ctx: *anyopaque, a: Allocator, x: *const analysis.Artifact) Allocator.Error![]const u8 {
    return switch (try analysis.artifact.location(a, x)) {
        .source => |s| analysis.out_path.join(a, cellPath(ctx, s.cell), s.path),
        .output => |p| p,
    };
}

/// The directory of the cell `cell` below the project's root. The analysis names only cells RULES.toml declares.
fn cellPath(ctx: *anyopaque, cell: []const u8) []const u8 {
    const r: *const labels.Resolver = @ptrCast(@alignCast(ctx));
    for (r.cells) |c| if (std.mem.eql(u8, c.name, cell)) return c.path;
    return cell;
}

/// What the test `label` runs, read from its `info` and rendered in `ev` through `r` (the file comment). `timeout` is the runner's,
/// for a test whose labels name none. Made in `a`; a refusal fills `refusal`.
pub fn read(a: Allocator, ev: *Eval, label: []const u8, info: *const analysis.Instance, r: analysis.Resolver, timeout: ?u32, refusal: *Refusal) (Allocator.Error || error{Refused})!Spec {
    const ty = info.get("test_type").?.string;
    if (!std.mem.eql(u8, ty, custom)) return refuse(refusal, std.fmt.allocPrint(a, "`{s}`: its test type is `{s}`, and the runner runs only tests of type `{s}`", .{ label, ty, custom }));
    for ([_][]const u8{ "run_from_project_root", "use_project_relative_paths" }) |field| {
        const v = info.get(field).?;
        if (v == .bool and !v.bool) return refuse(refusal, std.fmt.allocPrint(a, "`{s}`: `{s} = False`, and the runner runs a test from the project's root with paths relative to it", .{ label, field }));
    }
    const resources = info.get("local_resources").?;
    if (resources == .dict) {
        for (resources.dict.map.keys(), resources.dict.map.values()) |k, v| {
            if (v != .none) return refuse(refusal, std.fmt.allocPrint(a, "`{s}` needs the local resource `{s}`, which the runner does not set up", .{ label, k.value.string }));
        }
    }
    const seconds = try timeoutOf(a, label, try labelsOf(a, info), refusal);
    const command = info.get("command").?;
    if (command == .none) return refuse(refusal, std.fmt.allocPrint(a, "`{s}`: its {s} gives no command", .{ label, provider_name }));
    const env = info.get("env").?;
    const vars: []const analysis.render.EnvArg = if (env == .dict) blk: {
        const out = try a.alloc(analysis.render.EnvArg, env.dict.map.count());
        for (env.dict.map.keys(), env.dict.map.values(), out) |k, v, *o| o.* = .{ .name = k.value.string, .value = v };
        break :blk out;
    } else &.{};
    const rendered = renderCommand(ev, sequence(command), vars, r) catch |e| {
        if (e == error.OutOfMemory) return error.OutOfMemory;
        return refuse(refusal, std.fmt.allocPrint(a, "`{s}`: its command cannot be rendered: {s}", .{ label, ev.failure.message }));
    };
    if (rendered.argv.len == 0) return refuse(refusal, std.fmt.allocPrint(a, "`{s}`: its {s} gives no command", .{ label, provider_name }));
    const pairs = try a.alloc(record.Pair, rendered.env.len);
    for (rendered.env, pairs) |v, *p| p.* = .{ .key = v.name, .value = v.value };
    const inputs = try a.alloc(record.Input, rendered.inputs.len);
    for (rendered.inputs, inputs) |in, *i| i.* = try actions.registry.inputOf(a, in.artifact);
    return .{
        .record = .{
            .category = category,
            .identifier = label,
            .inputs = inputs,
            .outputs = &.{},
            .payload = .{ .run = .{ .arguments = rendered.argv, .env = pairs, .timeout_seconds = seconds orelse timeout } },
        },
        .timeout_seconds = seconds orelse timeout,
    };
}

/// The command line of the arguments `items` (a tuple's too: `cmd_args` takes a list) with the environment `vars`, rendered in `ev`.
fn renderCommand(ev: *Eval, items: []const Value, vars: []const analysis.render.EnvArg, r: analysis.Resolver) eval.interp.Error!analysis.Rendered {
    const line = try eval.ops.newList(ev, items.len);
    line.items.appendSliceAssumeCapacity(items);
    return analysis.render.render(ev, .{ .list = line }, vars, r);
}

/// The prefix of the label that gives a test's timeout.
pub const timeout_label = "timeout=";

/// The timeout `ls` give, or null when no label gives one. A label `timeout=` whose rest is not a decimal number from 1 to 2^32-1, or a
/// second such label, is refused.
fn timeoutOf(a: Allocator, label: []const u8, ls: []const []const u8, refusal: *Refusal) (Allocator.Error || error{Refused})!?u32 {
    var found: ?u32 = null;
    for (ls) |l| {
        if (!std.mem.startsWith(u8, l, timeout_label)) continue;
        if (found != null) return refuse(refusal, std.fmt.allocPrint(a, "`{s}`: two labels give its timeout", .{label}));
        const n = std.fmt.parseInt(u32, l[timeout_label.len..], 10) catch 0;
        // `parseInt` takes a sign and underscores too: the value is decimal digits alone.
        if (n == 0 or std.mem.indexOfNone(u8, l[timeout_label.len..], "0123456789") != null) return refuse(refusal, std.fmt.allocPrint(a, "`{s}`: the label `{s}` is not `timeout=` and a number of seconds from 1 to 4294967295", .{ label, l }));
        found = n;
    }
    return found;
}

/// Refuses with `message`, formatted by the caller: one function for every message, so its allocation failure is one branch.
fn refuse(refusal: *Refusal, message: Allocator.Error![]const u8) (Allocator.Error || error{Refused}) {
    refusal.message = try message;
    return error.Refused;
}
