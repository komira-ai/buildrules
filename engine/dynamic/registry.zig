//! `ctx.actions.dynamic_output` and `ctx.actions.dynamic_output_new` (Buck2's app/buck2_action_impl/src/context/dynamic_output.rs, at
//! the commit engine/analysis/analysis.zig names), and the dynamic steps one analysis registers through them: its `pending` records.
//!
//! A caller gives an analysis's `ctx.actions` (engine/actions, `Actions`) these two methods by making a `Registry` over it (`make`),
//! and gives the analysis the registry's hook (`finishHook`, as `Inputs.finish`) and its `context` (as `Inputs.context`).
//!
//! **`dynamic_output(*, dynamic, inputs = None, outputs, f)`.** `dynamic`: the artifacts whose content the step reads, each a source or a
//! bound output (list or tuple). `inputs` is taken and not read, as Buck2 does. `outputs`: the `OutputArtifact`s of the outputs the
//! step binds, each once; none is refused, ``Output list may not be empty``. `f`: the function the step calls with `ctx` (the target's
//! `label`, `attrs` and `plugins`, and the step's `actions`), a dict from each artifact of `dynamic` to its `ArtifactValue`, and a dict
//! from each output to the artifact the step's actions bind (`outputs[out].as_output()`); it must return None. Gives None.
//!
//! **`dynamic_output_new(dynamic_actions)`.** Registers the `DynamicAction` a `DynamicActionCallable` gave (callable.zig): the step
//! reads the content of each `dynattrs.artifact_value()` artifact and the providers of each `dynattrs.dynamic_value()` step, and binds
//! each `dynattrs.output()` output. Gives the step's `DynamicValue` (values.zig).
//!
//! **Registration** binds each output to the step at once (engine/analysis/artifact.zig, `bindDynamic`), so the analysis that registers
//! it is done with every output it declared bound, and an output bound twice is refused there. Steps are numbered from 0 for each
//! target, in the order they are registered, a step registered by a step after every step registered before it: a step registered by
//! the target's analysis, and one a step registers (a nested step), are numbered alike. A nested step's number so depends on the order
//! the steps run: the caller runs them in the order of their numbers (step.zig), which makes it one number for one build.
//!
//! **What the step binds.** The step's analysis declares again each output bound to it (engine/analysis/outputs.zig, `redeclare`), and
//! its actions bind those: an output the step's callback did not declare and the step was not given is an output of an analysis that is
//! done, which an action of the step cannot bind (engine/analysis/artifact.zig, `outputCheck`). Every output given must be bound by the
//! step's end.
//!
//! **The record of a step** (`Pending`): the artifacts it reads and the steps whose providers it reads (what it waits for), the outputs
//! it binds (placeholders, until its actions bind them), and its function: the file that defines it, its name, and what it captures:
//! the variables of the functions around it that it reads and the defaults of its parameters (capture.zig); for `dynamic_output_new`,
//! also the attribute values. Each value of those must be one a store can keep (engine/analysis/storable.zig, with the kinds of
//! `Options.storable_kinds` and a `DynamicValue`). Once the analysis is done (`finishHook`, after the hook of engine/actions), each
//! record is checked in turn and its values frozen; the first that holds another value fails the analysis, naming it:
//!
//! | what | message |
//! |---|---|
//! | a variable | ``<method>: the function `<name>` of `<file>` captures `<variable>`, a value of type `<type>`, which a store cannot keep`` |
//! | a default | ``<method>: the function `<name>` of `<file>` has a default for `<parameter>`, a value of type `<type>`, which a store cannot keep`` |
//! | an attribute | ``dynamic_output_new: the attribute `<attribute>` of `<callable>` holds a value of type `<type>`, which a store cannot keep`` |
//!
//! **A step's `ctx.actions`** is engine/actions's, with these two methods, and with what a module after this one adds to it
//! (`Options.step_actions`; engine/anon adds its anon targets): step.zig.
//!
//! `f` must be a function made by `def` or `lambda`: ``dynamic_output: `f` must be a function made by `def` or `lambda`, got <repr>``.
//! A parameter of another type is refused as Buck2's signature refuses it: ``<method>: for parameter <name>: got <type>, want <type>``.

const std = @import("std");
const Allocator = std.mem.Allocator;
const eval = @import("starlark_eval");
const analysis = @import("analysis");
const actions = @import("actions");
const attrs = @import("attrs.zig");
const callable = @import("callable.zig");
const capture = @import("capture.zig");
const values = @import("values.zig");
const Value = eval.value.Value;
const Args = eval.value.Args;
const Eval = eval.interp.Eval;
const Error = eval.interp.Error;
const Artifact = analysis.Artifact;
const Function = eval.value.Function;

/// What the steps of an analysis need besides its actions' options.
pub const Options = struct {
    /// The kinds of host values that a store keeps besides those of engine/analysis and a `DynamicValue` (storable.zig of
    /// engine/analysis): the kinds a caller gives the analysis as `Inputs.storable_kinds`.
    storable_kinds: []const analysis.storable.Kind = &.{},
    /// What a module after this one adds to the `ctx.actions` of each step (engine/anon: its anon targets), null for nothing
    /// (step.zig). A step a step registers is given it too.
    step_actions: ?StepActions = null,
};

/// The methods a module after this one adds to the `ctx.actions` of a step: `make(ctx, ev, x, then)` gives them for the step whose
/// actions are `x` and whose analysis, once done, calls `then` (step.zig).
pub const StepActions = struct {
    ctx: *anyopaque,
    make: *const fn (ctx: *anyopaque, ev: *Eval, x: *actions.Actions, then: analysis.Finish) Error!Added,
};

/// What `StepActions.make` gives one step.
pub const Added = struct {
    /// The step's `ctx.actions`: `x.value()` with the module's methods.
    actions: Value,
    /// Called with what the step's function returned; gives what the step reads in its place.
    promises: analysis.context.Promises,
    /// Called once every output of the step is bound, in place of `then`, which it calls.
    finish: analysis.Finish,
};

/// The dynamic steps of one analysis: the target's, or a step's.
pub const Registry = struct {
    actions: *actions.Actions,
    options: Options,
    /// The analysis's `ctx` (`Inputs.context` of engine/analysis): its `label`, `attrs` and `plugins` are those of each step it
    /// registers with `dynamic_output`.
    context: analysis.context.Context = undefined,
    /// The number the next step of the target takes, shared by the target's registry and its steps'.
    next: *u32,
    registered: std.ArrayList(*Pending) = .empty,
    /// Every step registered, in order, each checked: set once the analysis is done (`finishHook`).
    pending: []const *Pending = &.{},

    /// The registry of the analysis whose `ctx.actions` is `x`, made in `a`: `x` gains `dynamic_output` and `dynamic_output_new`.
    pub fn make(a: Allocator, x: *actions.Actions, options: Options) Allocator.Error!*Registry {
        const next = try a.create(u32);
        next.* = 0;
        return makeShared(a, x, options, next);
    }

    /// The registry of a step's analysis, whose `ctx.actions` is `x`, numbering its steps after `next` (step.zig).
    pub fn makeShared(a: Allocator, x: *actions.Actions, options: Options, next: *u32) Allocator.Error!*Registry {
        const r = try a.create(Registry);
        r.* = .{ .actions = x, .options = options, .next = next };
        x.extension = .{ .ctx = r, .methods = &methods };
        return r;
    }

    /// What the analysis calls once it is done (`Inputs.finish`): the hook of `actions`, then the check of each step.
    pub fn finishHook(r: *Registry) analysis.Finish {
        return .{ .ctx = r, .call = finish };
    }

    fn of(this: ?Value) *Registry {
        return @ptrCast(@alignCast(actions.registry.self(this).extension.?.ctx));
    }
};

/// A dynamic step: what it reads and binds, and what it calls (see the file comment).
pub const Pending = struct {
    /// Its number among the steps of its target.
    index: u32,
    /// The analysis that registered it: the target's, or a step's (`Owner.dynamic`).
    owner: *const analysis.artifact.Owner,
    /// The artifacts whose content it reads, each once, in order.
    inputs: []const *const Artifact,
    /// The steps whose providers it reads, each once, in order.
    waits: []const *Pending,
    /// The outputs it binds, each once, in order: outputs of the analysis that registered it.
    outputs: []const *const Artifact,
    /// The function it calls.
    function: *Function,
    /// What `function` captures; set once the analysis that registered it is done.
    captures: []const capture.Capture = &.{},
    form: Form,
    /// Where it runs: the registry that registered it, whose session it runs in.
    registry: *const Registry,
    session: *eval.module.Session,
    /// The providers its callback returned, once it ran (step.zig).
    result: ?*const analysis.Collection = null,

    /// The file that defines its function (`cell//path`).
    pub fn module(p: *const Pending) []const u8 {
        return p.function.module.path;
    }

    /// Its function's name.
    pub fn name(p: *const Pending) []const u8 {
        return p.function.name;
    }
};

/// How a step calls its function.
pub const Form = union(enum) {
    /// `dynamic_output`: with `ctx`, the artifact values and the outputs.
    output,
    /// `dynamic_output_new`: with `actions` and each attribute by name.
    actions: struct { callable: *const callable.Callable, values: []const attrs.AttrValue },
};

const methods = [_]eval.value.Builtin{
    .{ .name = "dynamic_output", .call = dynamicOutput },
    .{ .name = "dynamic_output_new", .call = dynamicOutputNew },
};

/// The items of `v` when it is a list or a tuple, each of the kind `is` accepts, or the refusal of `v` as the parameter `param`.
fn listOf(ev: *Eval, param: []const u8, v: Value, comptime is: fn (Value) bool, want: []const u8) Error![]const Value {
    const items: []const Value = switch (v) {
        .list => |l| l.items.items,
        .tuple => |t| t,
        else => return eval.args.wrongType(ev, "dynamic_output", param, v, want),
    };
    for (items) |x| if (!is(x)) return eval.args.wrongType(ev, "dynamic_output", param, v, want);
    return items;
}

fn isArtifact(v: Value) bool {
    return Artifact.fromValue(v) != null;
}

fn isOutput(v: Value) bool {
    return analysis.OutputArtifact.fromValue(v) != null;
}

const artifacts_type = "list[Artifact] | tuple[Artifact, ...]";

fn dynamicOutput(ev: *Eval, this: ?Value, args: Args) Error!Value {
    const r = Registry.of(this);
    const params = [_]eval.args.Param{
        .{ .name = "dynamic", .required = true, .named_only = true },
        .{ .name = "inputs", .named_only = true },
        .{ .name = "outputs", .required = true, .named_only = true },
        .{ .name = "f", .required = true, .named_only = true },
    };
    var given: [params.len]?Value = undefined;
    try eval.args.bind(ev, "dynamic_output", args, &params, &given);
    const dynamic = try listOf(ev, "dynamic", given[0].?, isArtifact, artifacts_type);
    if (given[1]) |v| if (v != .none) {
        _ = try listOf(ev, "inputs", v, isArtifact, "None | " ++ artifacts_type);
    };
    const outs = try listOf(ev, "outputs", given[2].?, isOutput, "list[OutputArtifact] | tuple[OutputArtifact, ...]");
    const f = try callable.function(ev, "dynamic_output", "f", given[3].?);
    if (outs.len == 0) return ev.fail("Output list may not be empty", &.{});
    var inputs: Set = .{};
    for (dynamic) |x| try inputs.add(ev.arena, (try analysis.artifact.input(ev, x)).?);
    var outputs: Set = .{};
    for (outs) |o| {
        const x = analysis.OutputArtifact.fromValue(o).?.artifact;
        try attrs.wholeOutput(ev, x);
        try outputs.add(ev.arena, x);
    }
    _ = try register(ev, r, outputs.items.items, .{ .inputs = inputs.items.items, .function = f, .form = .output });
    return .none;
}

fn dynamicOutputNew(ev: *Eval, this: ?Value, args: Args) Error!Value {
    const r = Registry.of(this);
    var given: [1]?Value = undefined;
    try eval.args.bind(ev, "dynamic_output_new", args, &.{.{ .name = "dynamic_actions", .required = true, .positional_only = true }}, &given);
    const d = callable.Actions.fromValue(given[0].?) orelse return eval.args.wrongType(ev, "dynamic_output_new", "dynamic_actions", given[0].?, "DynamicAction");
    if (d.taken) return ev.fail("dynamic_action data can be used only in one `dynamic_output_new` call", &.{});
    d.taken = true;
    var found: Found = .{};
    try attrs.walk(d.values, Found.Ctx{ .found = &found, .a = ev.arena }, Found.add);
    const p = try register(ev, r, found.outputs.items.items, .{
        .inputs = found.inputs.items.items,
        .waits = found.waits.items,
        .function = d.callable.impl,
        .form = .{ .actions = .{ .callable = d.callable, .values = d.values } },
    });
    const v = try ev.arena.create(values.DynamicValue);
    v.* = .{ .pending = p };
    return v.toValue();
}

/// What a step is registered with besides its outputs.
const Registration = struct {
    inputs: []const *const Artifact,
    waits: []const *Pending = &.{},
    function: *Function,
    form: Form,
};

/// Registers the step that binds `outputs`: numbers it, and binds each output to it.
fn register(ev: *Eval, r: *Registry, outputs: []const *const Artifact, g: Registration) Error!*Pending {
    const index = r.next.*;
    for (outputs) |o| _ = try analysis.artifact.bindDynamic(ev, o, index);
    const p = try ev.arena.create(Pending);
    p.* = .{
        .index = index,
        .owner = &r.actions.outputs.owner,
        .inputs = g.inputs,
        .waits = g.waits,
        .outputs = outputs,
        .function = g.function,
        .form = g.form,
        .registry = r,
        .session = ev.session,
    };
    try r.registered.append(ev.arena, p);
    r.next.* = index + 1;
    return p;
}

/// Artifacts, each once (by their identity, artifact.zig's `key`), in order.
const Set = struct {
    items: std.ArrayList(*const Artifact) = .empty,

    fn add(s: *Set, a: Allocator, x: *const Artifact) Allocator.Error!void {
        for (s.items.items) |y| if (std.mem.eql(u8, y.key, x.key)) return;
        try s.items.append(a, x);
    }
};

/// The outputs, artifacts and steps the values of a `DynamicAction` name, each once (Buck2's `outputs`, `artifact_values` and
/// `dynamic_values`).
const Found = struct {
    outputs: Set = .{},
    inputs: Set = .{},
    waits: std.ArrayList(*Pending) = .empty,

    const Ctx = struct { found: *Found, a: Allocator };

    fn add(c: Ctx, v: attrs.AttrValue) Error!void {
        const f = c.found;
        switch (v) {
            .output => |x| try f.outputs.add(c.a, x),
            .artifact_value => |x| try f.inputs.add(c.a, x),
            .dynamic_value => |p| {
                for (f.waits.items) |w| if (w == p) return;
                try f.waits.append(c.a, p);
            },
            else => {},
        }
    }
};

// ---------------------------------------------------------------------------------------------------------------------------------
// Once the analysis is done.

fn finish(ctx: *anyopaque, ev: *Eval) Error!void {
    const r: *Registry = @ptrCast(@alignCast(ctx));
    const hook = r.actions.finishHook();
    try hook.call(hook.ctx, ev);
    const kinds = try storableKinds(ev.arena, r.options);
    for (r.registered.items) |p| try settle(ev, p, kinds);
    r.pending = r.registered.items;
}

/// The kinds of host values a store keeps besides those of engine/analysis: `options.storable_kinds` and a `DynamicValue`.
pub fn storableKinds(a: Allocator, options: Options) Allocator.Error![]const analysis.storable.Kind {
    const kinds = try a.alloc(analysis.storable.Kind, options.storable_kinds.len + 1);
    @memcpy(kinds[0..options.storable_kinds.len], options.storable_kinds);
    kinds[kinds.len - 1] = .{ .kind = &values.dynamic_value_kind };
    return kinds;
}

/// Checks that what the step `p` keeps is storable (see the file comment), and freezes it.
fn settle(ev: *Eval, p: *Pending, kinds: []const analysis.storable.Kind) Error!void {
    const method = switch (p.form) {
        .output => "dynamic_output",
        .actions => "dynamic_output_new",
    };
    const f = p.function;
    p.captures = try capture.captures(ev.arena, f);
    // Frozen first: a value whose storability is known once frozen (a transitive set the analysis made, engine/tset) is checked so.
    eval.value.freeze(.{ .function = f });
    for (p.captures) |c| {
        if (analysis.storable.storable(c.value, kinds)) continue;
        return ev.fail("{}: the function `{}` of `{}` captures `{}`, a value of type `{}`, which a store cannot keep", &.{ .{ .s = method }, .{ .s = f.name }, .{ .s = p.module() }, .{ .s = c.name }, .{ .t = c.value } });
    }
    for (f.code.named, f.defaults) |n, d| {
        const v = d orelse continue;
        if (analysis.storable.storable(v, kinds)) continue;
        return ev.fail("{}: the function `{}` of `{}` has a default for `{}`, a value of type `{}`, which a store cannot keep", &.{ .{ .s = method }, .{ .s = f.name }, .{ .s = p.module() }, .{ .s = n.name.text }, .{ .t = v } });
    }
    switch (p.form) {
        .output => {},
        .actions => |x| for (x.callable.names, x.values) |n, v| {
            const bad = unstorable(v, kinds) orelse continue;
            return ev.fail("dynamic_output_new: the attribute `{}` of `{}` holds a value of type `{}`, which a store cannot keep", &.{ .{ .s = n }, .{ .v = x.callable.toValue() }, .{ .t = bad } });
        },
    }
}

/// The first value in `v` that is not storable, or null; freezes each value in it.
fn unstorable(v: attrs.AttrValue, kinds: []const analysis.storable.Kind) ?Value {
    switch (v) {
        .output, .artifact_value, .dynamic_value => return null,
        .value => |x| {
            eval.value.freeze(x);
            return if (analysis.storable.storable(x, kinds)) null else x;
        },
        .list, .tuple => |xs| for (xs) |x| if (unstorable(x, kinds)) |bad| return bad,
        .dict => |es| for (es) |e| {
            eval.value.freeze(e.key);
            if (!analysis.storable.storable(e.key, kinds)) return e.key;
            if (unstorable(e.value, kinds)) |bad| return bad;
        },
        .option => |o| if (o) |x| return unstorable(x.*, kinds),
    }
    return null;
}
