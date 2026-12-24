//! A dynamic step run: the second analysis step of a target, inside the same job, once what it reads exists (Buck2's
//! app/buck2_dynamic_actions/src/deferred.rs, `prepare_and_execute_lambda`, at the commit engine/analysis/analysis.zig names).
//!
//! `run(a, p, contents, failure)` runs the step `p` (registry.zig, `Pending`). When a step whose providers it reads has not run, nothing
//! runs, and the outcome is `waiting`, naming that step. Then it asks `contents` for the content of each artifact the step reads, by the
//! input an action would name it by (engine/actions, `registry.inputOf`): the job reads it from its tree and its store, a test from a fake.
//! When one does not exist, nothing runs, and the outcome is `waiting`, naming it.
//!
//! Otherwise the step's analysis runs in the session that registered it: its outputs (engine/analysis/outputs.zig, `initStep`), with each
//! output bound to the step declared again (`redeclare`); its `ctx.actions` (engine/actions) with the methods of this module (a step
//! may register steps: `Done.pending`); and its function, called as its form says (registry.zig, `Form`):
//!
//! - `dynamic_output`: `f(ctx, artifacts, outputs)`, `ctx` with the target's `label`, `attrs` and `plugins` and the step's `actions`;
//!   `artifacts` a dict from each artifact read to its `ArtifactValue`; `outputs` a dict from each output to its artifact in the step.
//!   It must return None (Buck2: ``dynamic_output lambda must return `None`, got: `<repr>` ``); its providers are none.
//! - `dynamic_output_new`: `impl(actions = <the step's ctx.actions>, <attribute> = <value>, ...)`, an output given as the
//!   `OutputArtifact` of its artifact in the step, an artifact as its `ArtifactValue`, a `DynamicValue` as the `ResolvedDynamicValue`
//!   of the providers that step returned. It returns a list of providers, with no `DefaultInfo` required
//!   (engine/analysis/collection.zig, `fromDynamic`).
//!
//! Its `ctx.actions` (and the `actions` of `dynamic_output_new`) carries what a module after this one adds (registry.zig,
//! `Options.step_actions`; engine/anon adds its anon targets): what the function returned is given to that module (`Added.promises`), and
//! what it gives is read in its place, after the check that a `dynamic_output` function returned None.
//!
//! Then every output the step's analysis declared must be bound (`Outputs.finish`), its actions become their records (engine/actions),
//! the steps it registered are checked (registry.zig), and that module finishes (`Added.finish`: engine/anon adds the records of the
//! anon targets the step asked for). The outcome is `done`: the records, the steps it registered, and its
//! providers, which `p.result` keeps for the steps that read them. A failure is the analysis's (`error.AnalysisFailed`, `failure` set),
//! with the message and the rendering engine/analysis gives one (`context.failed`).

const std = @import("std");
const Allocator = std.mem.Allocator;
const eval = @import("starlark_eval");
const analysis = @import("analysis");
const actions = @import("actions");
const attrs = @import("attrs.zig");
const registry = @import("registry.zig");
const values = @import("values.zig");
const Value = eval.value.Value;
const Args = eval.value.Args;
const Eval = eval.interp.Eval;
const Error = eval.interp.Error;
const Artifact = analysis.Artifact;
const Pending = registry.Pending;
const record = actions.record;

/// Where a step reads the content of the artifacts it reads: the job binds it to its tree and its store (engine/job), a test to a table.
pub const Contents = struct {
    ctx: *anyopaque,
    /// The content of the artifact `input` names, made in `a`, or null when it does not exist.
    get: *const fn (ctx: *anyopaque, a: Allocator, input: record.Input) Allocator.Error!?[]const u8,
};

/// What a step that ran gives.
pub const Done = struct {
    /// One record for each action of the step, in the order they were registered.
    records: []const record.Record,
    /// The steps the step registered, each checked, in order.
    pending: []const *Pending,
    /// What the step's function returned.
    providers: *const analysis.Collection,
};

/// What a step waits for.
pub const Waiting = union(enum) {
    /// The artifact, by its input, that does not exist.
    artifact: record.Input,
    /// The step whose providers it reads, which has not run.
    step: *const Pending,
};

pub const Outcome = union(enum) {
    done: Done,
    waiting: Waiting,
};

pub const RunError = analysis.context.RunError;

/// Runs the step `p` (see the file comment). Every value it makes is allocated from `a`, counted against the budget of its session.
/// A step runs once: `p` is a step that has not run (`p.result` null; a step that waited has not run), and the caller runs steps in the
/// order of their numbers, so that the steps they register are numbered alike in every build (registry.zig).
pub fn run(a: Allocator, p: *Pending, contents: Contents, failure: *analysis.Failure) RunError!Outcome {
    std.debug.assert(p.result == null);
    for (p.waits) |w| if (w.result == null) return .{ .waiting = .{ .step = w } };
    const read = try a.alloc(Read, p.inputs.len);
    for (p.inputs, read) |x, *r| {
        const in = try actions.registry.inputOf(a, x);
        const content = try contents.get(contents.ctx, a, in) orelse return .{ .waiting = .{ .artifact = in } };
        r.* = .{ .artifact = x, .path = try pathOf(a, in), .content = content };
    }
    var job: Job = .{ .pending = p, .read = read };
    const session = p.session;
    _ = session.call(p.function.module, a, .{ .host = .{ .kind = &job_kind, .ptr = &job } }, .{ .positional = &.{} }) catch |e| {
        return analysis.context.failed(a, session, e, failure);
    };
    return .{ .done = job.done.? };
}

/// The path of `in` as an `ArtifactValue`'s refusals name it: below the project's root, `cell//path` for a source.
fn pathOf(a: Allocator, in: record.Input) Allocator.Error![]const u8 {
    return switch (in.base) {
        .source => |s| std.mem.concat(a, u8, &.{ s.cell, "//", s.path }),
        .output => |o| o.path,
        .dynamic => |o| o.path,
    };
}

/// An artifact the step reads, and its content.
const Read = struct {
    artifact: *const Artifact,
    path: []const u8,
    content: []const u8,
};

/// One step run, as the host value `run` calls inside the session.
const Job = struct {
    pending: *Pending,
    read: []const Read,
    done: ?Done = null,
};

/// The kind of the value a step's run calls its function through: a host value, so that the session calls it as it calls any value.
/// Nothing in Starlark reaches it; it is written `<dynamic step>`.
pub const job_kind: eval.value.HostKind = .{ .name = "DynamicStep", .repr = writeJob, .call = callJob };

fn writeJob(_: *const anyopaque, w: *std.Io.Writer, _: usize) std.Io.Writer.Error!void {
    return w.writeAll("<dynamic step>");
}

fn callJob(ev: *Eval, ptr: *const anyopaque, _: Args) Error!Value {
    const job: *Job = @ptrCast(@alignCast(@constCast(ptr)));
    const p = job.pending;
    const a = ev.arena;
    const parent = p.registry;
    const outs = try a.create(analysis.Outputs);
    outs.* = try analysis.Outputs.initStep(a, p.owner.label, p.index);
    const bound = try a.alloc(*const Artifact, p.outputs.len);
    for (p.outputs, bound) |o, *b| b.* = Artifact.fromValue(try outs.redeclare(ev, o.output().?)).?;
    const x = try actions.Actions.make(a, outs, parent.actions.options);
    const r = try registry.Registry.makeShared(a, x, parent.options, parent.next);
    // What a module after this one adds (registry.zig, `Options.step_actions`), or the step's own actions.
    const added: registry.Added = if (parent.options.step_actions) |s| try s.make(s.ctx, ev, x, r.finishHook()) else .{
        .actions = x.value(),
        .promises = .{ .ctx = r, .call = asReturned },
        .finish = r.finishHook(),
    };
    const outer = parent.context;
    const step: Step = .{ .ev = ev, .job = job, .bound = bound };
    var providers: *const analysis.Collection = undefined;
    switch (p.form) {
        .output => {
            r.context = .{ .label = outer.label, .attrs = outer.attrs, .actions = added.actions, .plugins = outer.plugins };
            const artifacts = try eval.ops.newDict(ev);
            for (job.read) |read| try artifacts.put(ev, read.artifact.toValue(), try step.artifactValue(read));
            const outputs = try eval.ops.newDict(ev);
            for (p.outputs, bound) |o, b| try outputs.put(ev, o.toValue(), b.toValue());
            const ctx = try analysis.context.makeContext(a, r.context);
            const returned = try eval.call.callValue(ev, .{ .function = p.function }, .{ .positional = &.{ ctx, .{ .dict = artifacts }, .{ .dict = outputs } } });
            if (returned != .none) return ev.fail("dynamic_output lambda must return `None`, got: `{}`", &.{.{ .v = returned }});
            _ = try added.promises.call(added.promises.ctx, ev, returned);
            const c = try a.create(analysis.Collection);
            c.* = .{ .providers = &.{} };
            providers = c;
        },
        .actions => |f| {
            // A step `dynamic_output_new` registered has no `ctx` of its own: a `dynamic_output` it registers is given no `attrs`.
            r.context = .{ .label = outer.label, .attrs = .none, .actions = added.actions, .plugins = outer.plugins };
            const named = try a.alloc(eval.value.Named, f.values.len + 1);
            named[0] = .{ .name = "actions", .value = added.actions };
            for (f.callable.names, f.values, named[1..]) |n, v, *o| o.* = .{ .name = n, .value = try step.resolve(v) };
            const called = try eval.call.callValue(ev, .{ .function = p.function }, .{ .positional = &.{}, .named = named });
            const returned = try added.promises.call(added.promises.ctx, ev, called);
            eval.value.freeze(returned);
            providers = try analysis.collection.fromDynamic(ev, returned);
        },
    }
    try outs.finish(ev);
    try added.finish.call(added.finish.ctx, ev);
    const c = @constCast(providers);
    analysis.storable.mark(c, try registry.storableKinds(a, parent.options));
    p.result = providers;
    job.done = .{ .records = x.records, .pending = r.pending, .providers = providers };
    return .none;
}

/// The value a step with nothing added reads as what its function returned: that.
fn asReturned(_: *anyopaque, _: *Eval, returned: Value) Error!Value {
    return returned;
}

/// What a step's function is given of its pending record.
const Step = struct {
    ev: *Eval,
    job: *const Job,
    /// The artifact the step's actions bind for each output of the record, in its order.
    bound: []const *const Artifact,

    fn artifactValue(s: Step, read: Read) Error!Value {
        const v = try s.ev.arena.create(values.ArtifactValue);
        v.* = .{ .artifact = read.artifact, .path = read.path, .content = read.content };
        return v.toValue();
    }

    /// The value the attribute value `v` is given as (Buck2's `new_attr_value`).
    fn resolve(s: Step, v: attrs.AttrValue) Error!Value {
        const ev = s.ev;
        switch (v) {
            .output => |o| {
                const i = indexOf(s.job.pending.outputs, o);
                return (try analysis.artifact.outputArtifact(ev.arena, s.bound[i])).toValue();
            },
            .artifact_value => |x| {
                // Each artifact a value names is one the step read (registry.zig, `Found`).
                var i: usize = 0;
                while (!std.mem.eql(u8, s.job.read[i].artifact.key, x.key)) i += 1;
                return s.artifactValue(s.job.read[i]);
            },
            .dynamic_value => |p| {
                const r = try ev.arena.create(values.Resolved);
                r.* = .{ .providers = p.result.? };
                return r.toValue();
            },
            .value => |x| return x,
            .list => |xs| {
                const l = try eval.ops.newList(ev, xs.len);
                for (xs) |x| l.items.appendAssumeCapacity(try s.resolve(x));
                return .{ .list = l };
            },
            .tuple => |xs| {
                const out = try ev.arena.alloc(Value, xs.len);
                for (xs, out) |x, *o| o.* = try s.resolve(x);
                return .{ .tuple = out };
            },
            .dict => |es| {
                const d = try eval.ops.newDict(ev);
                for (es) |e| try d.put(ev, e.key, try s.resolve(e.value));
                return .{ .dict = d };
            },
            .option => |o| return if (o) |x| s.resolve(x.*) else .none,
        }
    }
};

/// The index in `outputs` of the output `o`, which is one of them (by its identity).
fn indexOf(outputs: []const *const Artifact, o: *const Artifact) usize {
    var i: usize = 0;
    while (!std.mem.eql(u8, outputs[i].key, o.key)) i += 1;
    return i;
}
