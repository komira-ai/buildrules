//! `ctx.actions.anon_target`, `anon_targets`, `assert_short_path` and `assert_has_content_based_path` (Buck2's app/buck2_anon_target/
//! src/starlark_defs.rs and anon_promises.rs, at the commit engine/analysis/analysis.zig names), and the promises of one analysis.
//!
//! A caller gives an analysis these methods by making a `Registry` over its `ctx.actions` (`make`; `value` is the `ctx.actions` the
//! analysis gets, which has each attribute of the one it was made over too), and gives the analysis the registry's hooks: `promisesHook`
//! as `Inputs.promises`, and `finishHook` as `Inputs.finish`.
//!
//! **`anon_target(rule, attrs, *, exec_group = None)`.** `rule` a rule (`rule()` or `anon_rule()`), `attrs` a dict of strings, read as
//! attr.zig says; `exec_group` is None or `DefaultExecGroup`, the group of every anon target here: a named group is refused (``ctx.actions.
//! anon_target: named execution groups are not supported by the engine yet``), and so is a `rule` that declares one (Buck2's ``Rule `<name>`
//! declares execution groups, which anon targets do not have. ...``). Gives an `AnonTarget`: `.promise`, a promise of the
//! anon target's providers; `.artifact(name)`, a promise artifact of the mapping `name` of an `anon_rule` (``artifact with name `<name>`
//! was not found``); `.artifacts()`, a dict of each mapping's. Written `<anon target declared at <where>>`.
//!
//! **`anon_targets(rules, *, exec_group = None)`.** `rules` a list or tuple of `(rule, attrs)` pairs. Gives an `AnonTargets`:
//! `.anon_targets`, the list of their `AnonTarget`s, and `.promise`, a promise of the list of their providers. Written `<anon targets
//! declared at <where>>`.
//!
//! **`assert_short_path(artifact, short_path)`** and **`assert_has_content_based_path(artifact)`** take a promise artifact (an artifact
//! that is not one: ``Only promise artifacts are accepted here, got `<repr>` ``; a value that is no artifact is refused as the
//! parameter `artifact`), record that the analysis asserts the short path, or a content-based path, of the
//! artifact it promises (a later assertion of a short path replacing an earlier one), and give the promise artifact with it asserted.
//!
//! **In a dynamic step** of engine/dynamic (`stepActions`): the step's `ctx.actions` has these methods too, over the job's cache, and
//! the step's promises run once its function returned, as an analysis's do.
//!
//! **Running the promises** (`run`, Buck2's `run_promises`): once the implementation returned, each anon target asked for is analysed
//! (cache.zig) and its promise resolved with its providers, in the order they were asked for; a function a promise's `map` calls may ask
//! for more, analysed in turn. Then the artifact of each mapping of each anon target asked for is checked against what the analysis
//! asserted of it (engine/analysis's artifact.zig, `check`). The value the analysis reads as its providers is what the implementation
//! returned, seen through each resolved promise.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const eval = @import("starlark_eval");
const labels = @import("labels");
const analysis = @import("analysis");
const attrs_mod = @import("attrs");
const actions = @import("actions");
const rule_mod = @import("rule");
const attr = @import("attr.zig");
const cache_mod = @import("cache.zig");
const promise = @import("promise.zig");
const Value = eval.value.Value;
const Args = eval.value.Args;
const Eval = eval.interp.Eval;
const Error = eval.interp.Error;
const Artifact = analysis.Artifact;
const Cache = cache_mod.Cache;
const Entry = cache_mod.Entry;
const Fulfilled = analysis.artifact.Promise;
const dynamic = @import("dynamic");

/// The anon targets and promise artifacts one analysis asked for.
pub const Registry = struct {
    cache: *Cache,
    /// The `ctx.actions` it adds its methods to.
    inner: Value,
    /// The execution configuration of the analysis.
    exec: labels.Configuration,
    /// How many anon targets of the cache were analysed when it was made: those after are the ones its analysis asked for.
    start: usize,
    /// The promises to resolve, each with the anon target it waits for.
    pending: std.ArrayList(Pending) = .empty,
    /// The promise of each mapping of each anon target asked for, in order.
    promised: std.ArrayList(*Fulfilled) = .empty,
    /// The short paths asserted, the last of each promise first found.
    shorts: std.ArrayList(Short) = .empty,
    /// The promises a content-based path was asserted of.
    content_based: std.ArrayList(*const Fulfilled) = .empty,

    /// A registry over `inner`, the `ctx.actions` of an analysis whose execution configuration is `exec`, its anon targets in `cache`.
    pub fn make(a: Allocator, cache: *Cache, inner: Value, exec: labels.Configuration) Allocator.Error!*Registry {
        const r = try a.create(Registry);
        r.* = .{ .cache = cache, .inner = inner, .exec = exec, .start = cache.analysed.items.len };
        return r;
    }

    /// The `ctx.actions` the analysis gets: `inner`, with this module's methods.
    pub fn value(r: *Registry) Value {
        return .{ .host = .{ .kind = &actions_kind, .ptr = r } };
    }

    /// What the analysis calls once its implementation returned (`Inputs.promises`): `run`.
    pub fn promisesHook(r: *Registry) analysis.context.Promises {
        return .{ .ctx = r, .call = runHook };
    }

    /// What the analysis calls once it is done (`Inputs.finish`): `then` (the hook of its actions `x`, or one that calls it); then the
    /// records of each anon target analysed in the job since the registry was made are added to `x`'s, after its own, in the order their
    /// analyses ended: an anon target the job analysed before, for its target or an earlier step, is not added again. Made in `a`.
    pub fn finishHook(r: *Registry, a: Allocator, then: analysis.Finish, x: *actions.Actions) Allocator.Error!analysis.Finish {
        const f = try a.create(Finish);
        f.* = .{ .registry = r, .then = then, .actions = x };
        return .{ .ctx = f, .call = finish };
    }

    /// Runs the promises of the analysis (the file comment), and gives what it reads as its providers.
    pub fn run(r: *Registry, ev: *Eval, returned: Value) Error!Value {
        while (r.pending.items.len != 0) {
            const batch = r.pending.items;
            r.pending = .empty;
            for (batch) |p| try r.cache.analyse(ev, p.entry);
            for (batch) |p| try p.promise.resolve(ev, p.entry.collection.?.toValue());
        }
        for (r.promised.items) |p| try analysis.artifact.check(ev, p, r.shortOf(p), r.contentBased(p), true);
        return promise.seen(returned);
    }

    fn shortOf(r: *const Registry, p: *const Fulfilled) ?[]const u8 {
        var i = r.shorts.items.len;
        while (i > 0) {
            i -= 1;
            if (r.shorts.items[i].promise == p) return r.shorts.items[i].path;
        }
        return null;
    }

    fn contentBased(r: *const Registry, p: *const Fulfilled) bool {
        for (r.content_based.items) |q| if (q == p) return true;
        return false;
    }
};

/// The state of `Registry.finishHook`.
const Finish = struct {
    registry: *Registry,
    then: analysis.Finish,
    actions: *actions.Actions,
};

fn finish(ctx: *anyopaque, ev: *Eval) Error!void {
    const f: *Finish = @ptrCast(@alignCast(ctx));
    try f.then.call(f.then.ctx, ev);
    var all: std.ArrayList(actions.Record) = .empty;
    try all.appendSlice(ev.arena, f.actions.records);
    for (f.registry.cache.analysed.items[f.registry.start..]) |e| try all.appendSlice(ev.arena, e.actions.?.records);
    f.actions.records = all.items;
}

fn runHook(ctx: *anyopaque, ev: *Eval, returned: Value) Error!Value {
    const r: *Registry = @ptrCast(@alignCast(ctx));
    return r.run(ev, returned);
}

/// What engine/dynamic gives each step of an analysis whose anon targets are in `cache` and whose execution configuration is `exec`
/// (its `Options.step_actions`), made in `a`: the step's `ctx.actions` has this module's methods, the anon targets it asks for are
/// analysed once its function returned, in `cache` (one analysis for each key in the job, whether the target or a step asked first),
/// and their records follow the step's own. Their outputs are theirs, below their own directories; the step's actions bind only what the
/// step's do without them (engine/dynamic's step.zig). This goes beyond Buck2 (docs/design/cargo-units.md, section 3.6).
pub fn stepActions(a: Allocator, cache: *Cache, exec: labels.Configuration) Allocator.Error!dynamic.StepActions {
    const s = try a.create(ForSteps);
    s.* = .{ .cache = cache, .exec = exec };
    return .{ .ctx = s, .make = forStep };
}

const ForSteps = struct { cache: *Cache, exec: labels.Configuration };

fn forStep(ctx: *anyopaque, ev: *Eval, x: *actions.Actions, then: analysis.Finish) Error!dynamic.Added {
    const s: *ForSteps = @ptrCast(@alignCast(ctx));
    const r = try Registry.make(ev.arena, s.cache, x.value(), s.exec);
    return .{ .actions = r.value(), .promises = r.promisesHook(), .finish = try r.finishHook(ev.arena, then, x) };
}

/// A promise of the providers of one anon target.
const Pending = struct {
    promise: *promise.Promise,
    entry: *Entry,
};

const Short = struct { promise: *const Fulfilled, path: []const u8 };

// ---------------------------------------------------------------------------------------------------------------------------------
// ctx.actions.

const actions_kind: eval.value.HostKind = .{ .name = "AnalysisActions", .repr = writeActions, .attr = actionsAttr, .attr_names = actionsAttrNames };

fn registryOf(ptr: *const anyopaque) *Registry {
    return @ptrCast(@alignCast(@constCast(ptr)));
}

fn writeActions(ptr: *const anyopaque, w: *Writer, depth: usize) Writer.Error!void {
    return eval.value.writeRepr(w, registryOf(ptr).inner, depth);
}

/// The methods, sorted by name.
const methods = [_]eval.value.Builtin{
    .{ .name = "anon_target", .call = anonTarget },
    .{ .name = "anon_targets", .call = anonTargets },
    .{ .name = "assert_has_content_based_path", .call = assertContentBased },
    .{ .name = "assert_short_path", .call = assertShortPath },
};

fn actionsAttr(ev: *Eval, ptr: *const anyopaque, name: []const u8) Error!?Value {
    for (&methods) |*m| if (std.mem.eql(u8, m.name, name)) return try analysis.collection.bound(ev, .{ .host = .{ .kind = &actions_kind, .ptr = ptr } }, m);
    return eval.ops.attr(ev, registryOf(ptr).inner, name);
}

fn actionsAttrNames(ev: *Eval, ptr: *const anyopaque) Error![]const []const u8 {
    const names = try eval.ops.attrNames(ev, registryOf(ptr).inner);
    const out = try ev.arena.alloc([]const u8, names.len + methods.len);
    @memcpy(out[0..names.len], names);
    for (&methods, out[names.len..]) |m, *o| o.* = m.name;
    std.mem.sort([]const u8, out, {}, struct {
        fn less(_: void, x: []const u8, y: []const u8) bool {
            return std.mem.lessThan(u8, x, y);
        }
    }.less);
    return out;
}

const rule_type = "Rule";
const attrs_type = "dict[str, typing.Any]";

/// The rule `v` is, or the refusal of `whole` (the parameter `param` of `func`, which holds `v`).
fn ruleOf(ev: *Eval, func: []const u8, param: []const u8, v: Value, whole: Value, want: []const u8) Error!*const rule_mod.spec.Rule {
    if (v != .host or v.host.kind != &rule_mod.spec.kind) return eval.args.wrongType(ev, func, param, whole, want);
    return @ptrCast(@alignCast(v.host.ptr));
}

/// The dict of attributes `v` is, or the refusal of `whole` (the parameter `param` of `func`, which holds `v`).
fn attrsOf(ev: *Eval, func: []const u8, param: []const u8, v: Value, whole: Value, want: []const u8) Error!*eval.value.Dict {
    if (v != .dict) return eval.args.wrongType(ev, func, param, whole, want);
    for (v.dict.map.keys()) |k| if (k.value != .string) return eval.args.wrongType(ev, func, param, whole, want);
    return v.dict;
}

/// Accepts an `exec_group` of None or `DefaultExecGroup` (the group of every anon target here) and refuses any other: a group no global
/// names yet as not assigned (engine/attrs's `exec_group.ref`), a value that is not a group as a parameter of another type, a named group
/// by the engine.
fn noExecGroup(ev: *Eval, func: []const u8, v: ?Value) Error!void {
    const g = v orelse return;
    if (g == .none) return;
    const group = (try attrs_mod.exec_group.ref(ev, g)) orelse return eval.args.wrongType(ev, func, "exec_group", g, "None");
    if (group == .named) return ev.fail("ctx.actions.{}: named execution groups are not supported by the engine yet", &.{.{ .s = func }});
}

/// Asks for the anon target of `rule` with `attrs`: its entry in the cache, its promise pending, its mappings' promises recorded.
fn ask(ev: *Eval, r: *Registry, rule: *const rule_mod.spec.Rule, attrs: *eval.value.Dict) Error!*Entry {
    if (rule.exec_groups.len != 0) {
        return ev.fail("Rule `{}` declares execution groups, which anon targets do not have. Use a rule without execution groups, and pass `exec_group` to `anon_target()` to run it on the platform of one of the caller's groups", &.{.{ .s = rule.name orelse "" }});
    }
    const e = try r.cache.entry(ev, rule, try attr.coerceAll(ev, rule, attrs), r.exec);
    for (e.promises) |p| try r.promised.append(ev.arena, p);
    return e;
}

fn anonTarget(ev: *Eval, this: ?Value, args: Args) Error!Value {
    const r = registryOf(this.?.host.ptr);
    const params = [_]eval.args.Param{
        .{ .name = "rule", .required = true },
        .{ .name = "attrs", .required = true },
        .{ .name = "exec_group", .named_only = true },
    };
    var given: [params.len]?Value = undefined;
    try eval.args.bind(ev, "anon_target", args, &params, &given);
    const rule = try ruleOf(ev, "anon_target", "rule", given[0].?, given[0].?, rule_type);
    const attrs = try attrsOf(ev, "anon_target", "attrs", given[1].?, given[1].?, attrs_type);
    try noExecGroup(ev, "anon_target", given[2]);
    const e = try ask(ev, r, rule, attrs);
    const p = try promise.make(ev.arena);
    try r.pending.append(ev.arena, .{ .promise = p, .entry = e });
    return (try target(ev, p, e, try analysis.out_path.callSite(ev))).toValue();
}

fn anonTargets(ev: *Eval, this: ?Value, args: Args) Error!Value {
    const r = registryOf(this.?.host.ptr);
    const params = [_]eval.args.Param{
        .{ .name = "rules", .required = true },
        .{ .name = "exec_group", .named_only = true },
    };
    var given: [params.len]?Value = undefined;
    try eval.args.bind(ev, "anon_targets", args, &params, &given);
    const want = "list[(Rule, dict[str, typing.Any])] | tuple[(Rule, dict[str, typing.Any]), ...]";
    const v = given[0].?;
    const pairs: []const Value = switch (v) {
        .list => |l| l.items.items,
        .tuple => |t| t,
        else => return eval.args.wrongType(ev, "anon_targets", "rules", v, want),
    };
    for (pairs) |x| {
        if (x != .tuple or x.tuple.len != 2) return eval.args.wrongType(ev, "anon_targets", "rules", v, want);
        // A pair whose rule or dict is refused names the whole parameter, as a pair of the wrong length does.
        _ = try ruleOf(ev, "anon_targets", "rules", x.tuple[0], v, want);
        _ = try attrsOf(ev, "anon_targets", "rules", x.tuple[1], v, want);
    }
    try noExecGroup(ev, "anon_targets", given[1]);
    const at = try analysis.out_path.callSite(ev);
    const promises = try ev.arena.alloc(*promise.Promise, pairs.len);
    const targets = try eval.ops.newList(ev, pairs.len);
    for (pairs, promises) |x, *p| {
        // Each pair was checked above.
        const e = try ask(ev, r, @ptrCast(@alignCast(x.tuple[0].host.ptr)), x.tuple[1].dict);
        p.* = try promise.make(ev.arena);
        try r.pending.append(ev.arena, .{ .promise = p.*, .entry = e });
        targets.items.appendAssumeCapacity((try target(ev, p.*, e, at)).toValue());
    }
    const t = try ev.arena.create(AnonTargets);
    t.* = .{ .promise = try promise.join(ev, promises), .targets = targets, .declared_at = at };
    return .{ .host = .{ .kind = &targets_kind, .ptr = t } };
}

/// The promise artifact `v` is, or the refusal of `v` (Buck2's `promise_artifact`) as the parameter `artifact` of `func`.
fn promisedOf(ev: *Eval, func: []const u8, v: Value) Error!*const analysis.artifact.Promised {
    const x = Artifact.fromValue(v) orelse return eval.args.wrongType(ev, func, "artifact", v, "Artifact");
    if (x.base != .promise) return ev.fail("Only promise artifacts are accepted here, got `{}`", &.{.{ .v = v }});
    return x.base.promise;
}

fn assertShortPath(ev: *Eval, this: ?Value, args: Args) Error!Value {
    const r = registryOf(this.?.host.ptr);
    const params = [_]eval.args.Param{
        .{ .name = "artifact", .required = true },
        .{ .name = "short_path", .required = true },
    };
    var given: [params.len]?Value = undefined;
    try eval.args.bind(ev, "assert_short_path", args, &params, &given);
    const p = try promisedOf(ev, "assert_short_path", given[0].?);
    const s = given[1].?;
    if (s != .string) return eval.args.wrongType(ev, "assert_short_path", "short_path", s, "str");
    try analysis.out_path.check(ev, s.string);
    try r.shorts.append(ev.arena, .{ .promise = p.promise, .path = s.string });
    var y = p.*;
    y.short_path = s.string;
    return analysis.artifact.promiseValue(ev.arena, y);
}

fn assertContentBased(ev: *Eval, this: ?Value, args: Args) Error!Value {
    const r = registryOf(this.?.host.ptr);
    var given: [1]?Value = undefined;
    try eval.args.bind(ev, "assert_has_content_based_path", args, &.{.{ .name = "artifact", .required = true }}, &given);
    const p = try promisedOf(ev, "assert_has_content_based_path", given[0].?);
    try r.content_based.append(ev.arena, p.promise);
    var y = p.*;
    y.content_based = true;
    return analysis.artifact.promiseValue(ev.arena, y);
}

// ---------------------------------------------------------------------------------------------------------------------------------
// AnonTarget and AnonTargets.

/// What `anon_target` gives (Buck2's `StarlarkAnonTarget`).
pub const AnonTarget = struct {
    promise: *promise.Promise,
    entry: *Entry,
    declared_at: []const u8,

    pub fn toValue(t: *const AnonTarget) Value {
        return .{ .host = .{ .kind = &target_kind, .ptr = t } };
    }

    /// The anon target `v` is, or null.
    pub fn fromValue(v: Value) ?*const AnonTarget {
        if (v != .host or v.host.kind != &target_kind) return null;
        return @ptrCast(@alignCast(v.host.ptr));
    }
};

/// What `anon_targets` gives (Buck2's `StarlarkAnonTargets`).
pub const AnonTargets = struct {
    promise: *promise.Promise,
    targets: *eval.value.List,
    declared_at: []const u8,
};

fn target(ev: *Eval, p: *promise.Promise, e: *Entry, at: []const u8) Error!*const AnonTarget {
    const t = try ev.arena.create(AnonTarget);
    t.* = .{ .promise = p, .entry = e, .declared_at = at };
    return t;
}

pub const target_kind: eval.value.HostKind = .{ .name = "AnonTarget", .repr = writeTarget, .attr = targetAttr, .attr_names = targetAttrNames };
pub const targets_kind: eval.value.HostKind = .{ .name = "AnonTargets", .repr = writeTargets, .attr = targetsAttr, .attr_names = targetsAttrNames };

fn targetOf(ptr: *const anyopaque) *const AnonTarget {
    return @ptrCast(@alignCast(ptr));
}

fn targetsOf(ptr: *const anyopaque) *const AnonTargets {
    return @ptrCast(@alignCast(ptr));
}

fn writeTarget(ptr: *const anyopaque, w: *Writer, _: usize) Writer.Error!void {
    return w.print("<anon target declared at {s}>", .{targetOf(ptr).declared_at});
}

fn writeTargets(ptr: *const anyopaque, w: *Writer, _: usize) Writer.Error!void {
    return w.print("<anon targets declared at {s}>", .{targetsOf(ptr).declared_at});
}

const b_artifact: eval.value.Builtin = .{ .name = "artifact", .call = artifactFn };
const b_artifacts: eval.value.Builtin = .{ .name = "artifacts", .call = artifactsFn };

fn targetAttr(ev: *Eval, ptr: *const anyopaque, name: []const u8) Error!?Value {
    const self: Value = .{ .host = .{ .kind = &target_kind, .ptr = ptr } };
    if (std.mem.eql(u8, name, "promise")) return targetOf(ptr).promise.toValue();
    if (std.mem.eql(u8, name, "artifact")) return try analysis.collection.bound(ev, self, &b_artifact);
    if (std.mem.eql(u8, name, "artifacts")) return try analysis.collection.bound(ev, self, &b_artifacts);
    return null;
}

fn targetAttrNames(_: *Eval, _: *const anyopaque) Error![]const []const u8 {
    return &.{ "artifact", "artifacts", "promise" };
}

fn targetsAttr(_: *Eval, ptr: *const anyopaque, name: []const u8) Error!?Value {
    const t = targetsOf(ptr);
    if (std.mem.eql(u8, name, "promise")) return t.promise.toValue();
    if (std.mem.eql(u8, name, "anon_targets")) return .{ .list = t.targets };
    return null;
}

fn targetsAttrNames(_: *Eval, _: *const anyopaque) Error![]const []const u8 {
    return &.{ "anon_targets", "promise" };
}

/// The promise artifact of the mapping number `i` of `t`'s rule, made where the call that asks for it is.
fn promisedArtifact(ev: *Eval, t: *const AnonTarget, i: usize) Error!Value {
    return analysis.artifact.promiseValue(ev.arena, .{ .promise = t.entry.promises[i], .declared_at = try analysis.out_path.callSite(ev) });
}

fn artifactFn(ev: *Eval, self: ?Value, args: Args) Error!Value {
    var given: [1]?Value = undefined;
    try eval.args.bind(ev, "artifact", args, &.{.{ .name = "name", .required = true }}, &given);
    const n = given[0].?;
    if (n != .string) return eval.args.wrongType(ev, "artifact", "name", n, "str");
    const t = targetOf(self.?.host.ptr);
    for (t.entry.rule.mappings orelse &.{}, 0..) |m, i| if (std.mem.eql(u8, m.name, n.string)) return promisedArtifact(ev, t, i);
    return ev.fail("artifact with name `{}` was not found", &.{.{ .s = n.string }});
}

fn artifactsFn(ev: *Eval, self: ?Value, args: Args) Error!Value {
    try args.count(ev, "artifacts", 0, 0);
    const t = targetOf(self.?.host.ptr);
    const d = try eval.ops.newDict(ev);
    for (t.entry.rule.mappings orelse &.{}, 0..) |m, i| try d.put(ev, .{ .string = m.name }, try promisedArtifact(ev, t, i));
    return .{ .dict = d };
}
