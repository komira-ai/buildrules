//! The analysis of one configured target: its rule's implementation called with `ctx` (Buck2's AnalysisContext,
//! app/buck2_build_api/src/interpreter/rule_defs/context.rs at the commit analysis.zig names), and the collection of providers it
//! returned (collection.zig), frozen, with its storable flag (storable.zig). Once frozen, the builtin providers it holds, at any depth,
//! are checked again as Buck2 checks them when it freezes them (builtin.zig, `checkFrozen`).
//!
//! `ctx` (`AnalysisContext`, written `<ctx label="cell//pkg:name (cfg)" attrs=... actions=...>`) has:
//!
//! - `ctx.attrs`: a struct of every attribute of the rule, the implicit ones first (Buck2's `node_to_attrs_struct`), each the target's
//!   configured value: None, a bool, an int, a string (an `attrs.enum` value too), a list, a tuple, a dict; a dependency of any kind
//!   (`dep`, `exec_dep`, `toolchain_dep`) a `Dependency` holding the providers `DepProviders` gives for its configured label; an
//!   `attrs.label` value a `Label` of the target's configuration; an `attrs.source` file or directory of the package a source
//!   `Artifact` (artifact.zig); an `attrs.source` naming a target the one default output of its `DefaultInfo` (another count is
//!   refused, ``Expected a single artifact from <label>, but it returned <n> artifacts``), and as an element of a list each of its
//!   default outputs (Buck2's `SourceAttrType::resolve_label`); an `attrs.arg` a `ResolvedStringWithMacros`, each of its macros
//!   resolved from the providers of the target it names (macros.zig); an `attrs.query` value a list of `Dependency`, one per target of
//!   the query's result in result order, each with the providers `DepProviders` gives for it, the result `Inputs.queries` gives
//!   (without it the attribute is refused, and so is a result `DepProviders` has no providers for); an `attrs.plugin_dep` value the
//!   `TargetLabel` of its target (Buck2's). A value of a kind the analysis does not resolve yet (a `transition_dep` whose transition a
//!   target gives, which engine/config keeps as it is when no host that analyses gives it that transition) is refused naming the
//!   attribute, the target and the kind.
//! - `ctx.label`: the target's `Label`.
//! - `ctx.actions`: the handle the modules after this one give actions through (`Inputs.actions`); without one, an `AnalysisActions`
//!   whose one attribute is `declare_output` (outputs.zig).
//! - `ctx.plugins`: `AnalysisPlugins`, written `<ctx.plugins>` (Buck2's): for each plugin kind the rule uses (`uses_plugins`), the list
//!   of a `Dependency` for each plugin of that kind engine/config configured for the target (`Node.uses`), its providers read from
//!   `DepProviders`. `ctx.plugins[K]` is that list, refused for a kind the rule does not use (``The rule did not declare that it uses
//!   plugins of kind <name>``); `K in ctx.plugins` whether the rule uses it. A value that is not a plugin kind is refused by both
//!   (``Expected a plugin kind, got a <repr>``), and so is a kind no global names yet (engine/rule's plugins.zig).
//!
//! What the implementation returned is first given to `Inputs.promises` when the caller gives one (engine/anon runs the anon targets the
//! analysis asked for there, and resolves its promises), and the value that gives is read as its providers.
//!
//! The outputs the implementation declares are those of `Inputs.outputs`, or of a registry `run` makes; once the implementation
//! returned, every one of them must be bound (outputs.zig, `Outputs.finish`), and its artifacts are then those of a finished analysis.
//! Then `Inputs.finish`, when the caller gives one, is called in the session (the module of actions records its actions there), and a
//! failure of it fails the analysis.
//!
//! A dependency's configured label is the one engine/config gave its node (a toolchain's has its execution configuration), with the
//! sub-target the attribute named. Its providers are those `DepProviders` gives for the target (its label with no sub-target), or, for
//! a sub-target `[a][b]`, the collection those select (collection.zig, `subTarget`), whose refusal names the missing name. A target
//! `DepProviders` has no providers for is refused with Buck2's words: ``required dependency `root//pkg:dep (cfg)` was not found``.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const eval = @import("starlark_eval");
const attrs = @import("attrs");
const config = @import("config");
const rule = @import("rule");
const labels = @import("labels");
const collection = @import("collection.zig");
const label = @import("label.zig");
const storable = @import("storable.zig");
const artifact = @import("artifact.zig");
const outputs = @import("outputs.zig");
const macros = @import("macros.zig");
const builtin = @import("builtin.zig");
const Value = eval.value.Value;
const Args = eval.value.Args;
const Eval = eval.interp.Eval;
const Error = eval.interp.Error;
const NodeValue = attrs.NodeValue;
const Collection = collection.Collection;

/// Where an analysis reads the providers of its dependencies: the job binds it to the store, a test to a table.
pub const DepProviders = struct {
    ctx: *anyopaque,
    /// The collection of the target `l` (with no sub-target, and its execution configuration when it is a toolchain), or null when
    /// there is none.
    get: *const fn (ctx: *anyopaque, l: labels.ConfiguredLabel) Allocator.Error!?*const Collection,
};

/// The interface through which the analysis evaluates the queries of a node (engine/cquery/closure.zig implements it over the
/// configured closure of the node's dependencies), Buck2's `AttrResolutionContext::resolve_query` (app/buck2_analysis/src/attrs/resolve/ctx.rs at
/// the commit analysis.zig names). `resolve` gives the configured label of each target of the result of `query` for `node`, in result
/// order, allocated in `a`, or `error.Refused` with `refusal` set to the message (a function the query does not support, a target the
/// evaluator cannot reach).
pub const Queries = struct {
    ctx: *anyopaque,
    resolve: *const fn (ctx: *anyopaque, a: Allocator, node: *const config.configured.Node, query: *const attrs.node_value.Query, refusal: *[]const u8) error{ OutOfMemory, Refused }![]const labels.ConfiguredLabel,
};

/// What one analysis reads.
pub const Inputs = struct {
    /// The target, configured with its dependencies; its rule's implementation runs in the session that evaluated its package.
    node: *const config.configured.Node,
    deps: DepProviders,
    /// What evaluates the queries of `node` (`attrs.query` values and query macros); null: an analysis that holds one is refused.
    queries: ?Queries = null,
    /// `ctx.actions`; null: an `AnalysisActions` that declares outputs into `outputs`.
    actions: ?Value = null,
    /// The outputs the analysis declares (outputs.zig), which a caller that gives `actions` gives its handle too; null: `run` makes
    /// them for `node`.
    outputs: ?*outputs.Outputs = null,
    /// The kinds of host values that are storable besides those of this module (storable.zig).
    storable_kinds: []const storable.Kind = &.{},
    /// Called in the session once the implementation returned and every output it declared is bound, before the collection is marked
    /// (Buck2's `ActionsRegistry::finalize`): where the module of actions makes its records. A failure fails the analysis.
    finish: ?Finish = null,
    /// Where `run` writes the `ctx` it made, before the implementation runs: the dynamic steps of engine/dynamic give their callback a
    /// `ctx` with its `label`, `attrs` and `plugins` (`makeContext`), as Buck2's `dynamic_output` does.
    context: ?*Context = null,
    /// Called in the session with what the implementation returned, before it is frozen and read as a collection (Buck2's
    /// `run_promises`): engine/anon analyses the anon targets the analysis asked for and resolves its promises there, and gives the value
    /// to read in place of the one returned (a promise's value). A failure fails the analysis.
    promises: ?Promises = null,
};

/// What `Inputs.finish` calls: `call(ctx, ev)`.
pub const Finish = struct {
    ctx: *anyopaque,
    call: *const fn (ctx: *anyopaque, ev: *Eval) Error!void,
};

/// What `Inputs.promises` calls: `call(ctx, ev, returned)`, which gives the value the analysis reads as its providers.
pub const Promises = struct {
    ctx: *anyopaque,
    call: *const fn (ctx: *anyopaque, ev: *Eval, returned: Value) Error!Value,
};

/// Why an analysis failed: the message, and the error as the interpreter renders it (with the file, line and source line when it has
/// a location).
pub const Failure = struct {
    message: []const u8 = "",
    rendered: []const u8 = "",
};

pub const RunError = error{ OutOfMemory, AnalysisFailed };

/// Calls the implementation of `in.node`'s rule with its `ctx` and gives the collection it returned, frozen, or fails, with `failure`
/// set. Every value the analysis makes, the collection too, is allocated from `a`, counted against the budget of the package's session.
pub fn run(a: Allocator, in: Inputs, failure: *Failure) RunError!*const Collection {
    const r = in.node.node.rule;
    const session = r.host.session;
    const outs = in.outputs orelse made: {
        const o = try a.create(outputs.Outputs);
        o.* = try outputs.Outputs.init(a, in.node.label);
        break :made o;
    };
    var job: Job = .{ .in = in, .outputs = outs };
    _ = session.call(@constCast(r.module), a, .{ .host = .{ .kind = &job_kind, .ptr = &job.shown } }, .{ .positional = &.{} }) catch |e| {
        return failed(a, session, e, failure);
    };
    return job.result.?;
}

/// Sets `failure` to the error `e` of a call in `session`, and gives `error.AnalysisFailed` (`error.OutOfMemory` for `e` out of memory):
/// what `run` gives, and a dynamic step of engine/dynamic.
pub fn failed(a: Allocator, session: *eval.module.Session, e: Error, failure: *Failure) RunError {
    if (e == error.OutOfMemory) return error.OutOfMemory;
    var out: Writer.Allocating = .init(a);
    session.render(&out.writer, e) catch return error.OutOfMemory;
    // A failure of the program has its message; the interpreter's limits have only the rendering's line.
    const message = if (e == error.Starlark) session.failure().message else std.mem.trimEnd(u8, out.written(), "\n");
    failure.* = .{ .message = message, .rendered = out.written() };
    return error.AnalysisFailed;
}

/// One analysis, as the host value `run` calls inside the session: what it reads and, once it ran, its collection. The value points at
/// `shown`, its repr (`writeShown`).
const Job = struct {
    shown: Shown = .{ .text = "<analysis>" },
    in: Inputs,
    outputs: *outputs.Outputs,
    result: ?*const Collection = null,
};

const job_kind: eval.value.HostKind = .{ .name = "Analysis", .repr = writeShown, .call = callJob };

/// The text a host value with no other state points at, its repr.
const Shown = struct { text: []const u8 };

/// The repr of a host value that points at a `Shown`: the analysis.
fn writeShown(ptr: *const anyopaque, w: *Writer, _: usize) Writer.Error!void {
    const shown: *const Shown = @ptrCast(@alignCast(ptr));
    return w.writeAll(shown.text);
}

fn callJob(ev: *Eval, ptr: *const anyopaque, _: Args) Error!Value {
    const shown: *Shown = @ptrCast(@alignCast(@constCast(ptr)));
    const job: *Job = @fieldParentPtr("shown", shown);
    const ctx = try context(ev, job.in, job.outputs);
    if (job.in.context) |out| out.* = contextOf(ctx.host.ptr).*;
    const called = try eval.call.callValue(ev, job.in.node.node.rule.impl, .{ .positional = &.{ctx} });
    const returned = if (job.in.promises) |p| try p.call(p.ctx, ev, called) else called;
    eval.value.freeze(returned);
    const c = try collection.fromImpl(ev, returned);
    try builtin.checkFrozen(ev, c.toValue());
    // Buck2 checks the outputs once the providers are a collection (`finalize`, after `ProviderCollection::try_from_value`).
    try job.outputs.finish(ev);
    if (job.in.finish) |f| try f.call(f.ctx, ev);
    storable.mark(c, job.in.storable_kinds);
    job.result = c;
    return .none;
}

// ---------------------------------------------------------------------------------------------------------------------------------
// ctx.

/// `ctx`: the target's label, attributes, actions and plugins.
pub const Context = struct {
    label: Value,
    attrs: Value,
    actions: Value,
    plugins: Value,
};

/// The `ctx` value of `c`, made in `a`.
pub fn makeContext(a: Allocator, c: Context) Allocator.Error!Value {
    const x = try a.create(Context);
    x.* = c;
    return .{ .host = .{ .kind = &context_kind, .ptr = x } };
}

const context_kind: eval.value.HostKind = .{ .name = "AnalysisContext", .repr = writeContext, .attr = contextAttr, .attr_names = contextAttrNames };

fn contextOf(ptr: *const anyopaque) *const Context {
    return @ptrCast(@alignCast(ptr));
}

/// `<ctx label="root//pkg:t (cfg)" attrs=... actions=...>`, as Buck2 writes it.
fn writeContext(ptr: *const anyopaque, w: *Writer, _: usize) Writer.Error!void {
    return w.print("<ctx label=\"{s}\" attrs=... actions=...>", .{label.Label.fromValue(contextOf(ptr).label).?.text});
}

fn contextAttr(_: *Eval, ptr: *const anyopaque, name: []const u8) Error!?Value {
    const c = contextOf(ptr);
    if (std.mem.eql(u8, name, "attrs")) return c.attrs;
    if (std.mem.eql(u8, name, "label")) return c.label;
    if (std.mem.eql(u8, name, "actions")) return c.actions;
    if (std.mem.eql(u8, name, "plugins")) return c.plugins;
    return null;
}

fn contextAttrNames(_: *Eval, _: *const anyopaque) Error![]const []const u8 {
    return &.{ "actions", "attrs", "label", "plugins" };
}

/// `ctx.plugins`: for each kind the rule uses, the list of its plugins' dependencies.
pub const Plugins = struct {
    kinds: []const Used = &.{},

    pub const Used = struct { kind: attrs.types.PluginKind, deps: Value };

    /// The list of `kind`, or null when the rule does not use it.
    fn get(p: *const Plugins, kind: attrs.types.PluginKind) ?Value {
        for (p.kinds) |u| if (u.kind.eql(kind)) return u.deps;
        return null;
    }
};

const plugins_kind: eval.value.HostKind = .{ .name = "AnalysisPlugins", .repr = writePlugins, .index = pluginsIndex, .contains = pluginsContains, .freeze = freezePlugins };
const no_plugins: Plugins = .{};

/// `ctx.plugins` with no plugin kind: an anon target's (engine/anon), as Buck2 gives one none.
pub const plugins: Value = .{ .host = .{ .kind = &plugins_kind, .ptr = &no_plugins } };

fn pluginsOf(ptr: *const anyopaque) *const Plugins {
    return @ptrCast(@alignCast(ptr));
}

fn writePlugins(_: *const anyopaque, w: *Writer, _: usize) Writer.Error!void {
    return w.writeAll("<ctx.plugins>");
}

fn freezePlugins(ptr: *const anyopaque) void {
    for (pluginsOf(ptr).kinds) |u| eval.value.freeze(u.deps);
}

/// The plugin kind `v` is, refused when it is not one (Buck2's `plugin_kind_from_value`).
fn pluginKind(ev: *Eval, v: Value) Error!attrs.types.PluginKind {
    return try rule.plugins.kindOf(ev, v) orelse ev.fail("Expected a plugin kind, got a {}", &.{.{ .v = v }});
}

fn pluginsIndex(ev: *Eval, ptr: *const anyopaque, index: Value) Error!Value {
    const kind = try pluginKind(ev, index);
    return pluginsOf(ptr).get(kind) orelse ev.fail("The rule did not declare that it uses plugins of kind {}", &.{.{ .s = kind.name }});
}

fn pluginsContains(ev: *Eval, ptr: *const anyopaque, v: Value) Error!bool {
    return pluginsOf(ptr).get(try pluginKind(ev, v)) != null;
}

/// The `ctx.plugins` of `in.node`: for each kind its rule uses, a `Dependency` of each of its plugins.
fn pluginsValue(ev: *Eval, in: Inputs) Error!Value {
    const uses = in.node.uses;
    if (uses.len == 0) return plugins;
    const kinds = try ev.arena.alloc(Plugins.Used, uses.len);
    for (uses, kinds) |u, *k| {
        const l = try eval.ops.newList(ev, u.deps.len);
        for (u.deps) |d| {
            const c = try in.deps.get(in.deps.ctx, d.label) orelse return missing(ev, d.label);
            l.items.appendAssumeCapacity(try collection.dependency(ev.arena, d.label, c));
        }
        k.* = .{ .kind = u.kind, .deps = .{ .list = l } };
    }
    const p = try ev.arena.create(Plugins);
    p.* = .{ .kinds = kinds };
    return .{ .host = .{ .kind = &plugins_kind, .ptr = p } };
}

/// The `ctx` of the analysis of `in.node`, which declares its outputs into `outs`.
fn context(ev: *Eval, in: Inputs, outs: *outputs.Outputs) Error!Value {
    const n = in.node;
    const spec = n.node.rule.spec;
    const names = try ev.arena.alloc([]const u8, spec.len);
    const values = try ev.arena.alloc(Value, spec.len);
    for (spec, n.values, names, values) |e, v, *name, *value| {
        name.* = e.name;
        value.* = try resolve(ev, in, e.name, argCompatible(e.attr.ty), v);
    }
    const s = try ev.arena.create(eval.value.Struct);
    s.* = .{ .names = names, .values = values };
    const c = try ev.arena.create(Context);
    c.* = .{
        .label = try label.make(ev.arena, .providers, n.label),
        .attrs = .{ .structure = s },
        .actions = in.actions orelse try outputs.handle(ev.arena, outs),
        .plugins = try pluginsValue(ev, in),
    };
    return .{ .host = .{ .kind = &context_kind, .ptr = c } };
}

/// Whether the type `ty` is, or holds, an `attrs.arg(anon_target_compatible = True)`. Buck2 keeps the flag of the `arg` type each value
/// was coerced by; a type that holds two `arg` types differing in it is not one a rule declares, and here they share the flag of any.
fn argCompatible(ty: *const attrs.types.AttrType) bool {
    return switch (ty.*) {
        .arg => |x| x.anon_target_compatible,
        .list, .option => |inner| argCompatible(inner),
        // A dict's keys never hold an arg value: a resolved one is not hashable.
        .dict => |d| argCompatible(d.value),
        .tuple, .one_of => |xs| for (xs) |x| {
            if (argCompatible(x)) break true;
        } else false,
        else => false,
    };
}

/// The value the attribute `name` of `in.node` holding `v` has in `ctx.attrs`; `compatible` whether its type has an
/// `attrs.arg(anon_target_compatible = True)` (`argCompatible`), which an `arg` value it holds keeps.
fn resolve(ev: *Eval, in: Inputs, name: []const u8, compatible: bool, v: NodeValue) Error!Value {
    switch (v) {
        .none => return .none,
        .bool => |b| return .{ .bool = b },
        .int => |i| return Value.of(i),
        .string, .enum_variant => |s| return .{ .string = s },
        .list => |xs| {
            // A source naming a target gives each of its default outputs (Buck2's `ConfiguredAttr::resolve`), any other value one.
            const l = try eval.ops.newList(ev, xs.len);
            for (xs) |x| switch (unwrapped(x)) {
                .source_label => |t| try l.items.appendSlice(ev.arena, try sourceOutputs(ev, in, t.*)),
                else => try l.items.append(ev.arena, try resolve(ev, in, name, compatible, x)),
            };
            return .{ .list = l };
        },
        .tuple => |xs| {
            const out = try ev.arena.alloc(Value, xs.len);
            for (xs, out) |x, *o| o.* = try resolve(ev, in, name, compatible, x);
            return .{ .tuple = out };
        },
        .dict => |es| {
            const d = try eval.ops.newDict(ev);
            for (es) |e| try d.put(ev, try resolve(ev, in, name, compatible, e.key), try resolve(ev, in, name, compatible, e.value));
            return .{ .dict = d };
        },
        .one_of => |o| return resolve(ev, in, name, compatible, o.value.*),
        .dep => |d| return dependency(ev, in, d),
        .label => |l| return label.make(ev.arena, .providers, .{ .label = l.label, .cfg = in.node.label.cfg }),
        .plugin_dep => |l| return label.make(ev.arena, .target, .{ .label = l.label, .cfg = in.node.label.cfg }),
        .source_file => |s| return artifact.source(ev.arena, s.*),
        .source_label => |t| {
            const outs = try sourceOutputs(ev, in, t.*);
            if (outs.len != 1) return ev.fail("Expected a single artifact from {}, but it returned {} artifacts", &.{ .{ .s = t.text }, .{ .u = outs.len } });
            return outs[0];
        },
        .arg => |x| return macros.resolve(ev, x, .{ .ctx = &in, .get = macroTarget, .all = allDeps, .query = macroQuery, .anon_target_compatible = compatible }),
        .query => |q| return queryAttr(ev, in, name, q),
        else => return ev.fail("attribute `{}` of `{}` holds a value of kind `{}`, which the analysis does not resolve yet", &.{ .{ .s = name }, .{ .s = try in.node.label.text(ev.arena) }, .{ .s = @tagName(v) } }),
    }
}

/// `v` without the `one_of` around it, at any depth.
fn unwrapped(v: NodeValue) NodeValue {
    return switch (v) {
        .one_of => |o| unwrapped(o.value.*),
        else => v,
    };
}

/// The default outputs of the target the source `target` of `in.node` names (Buck2's `SourceAttrType::resolve_label`): those of the
/// `DefaultInfo` of its providers, or of its sub-target's, read as a dependency is (`found`).
fn sourceOutputs(ev: *Eval, in: Inputs, target: attrs.node_value.LabelValue) Error![]const Value {
    const c = (try found(ev, in, target, .dep)).collection;
    return c.get(builtin.named("DefaultInfo")).?.get("default_outputs").?.list.items.items;
}

/// An `attrs.query` value (Buck2's `ConfiguredQueryAttrExt::resolve`): a list of `Dependency`, one per target of the result in result order,
/// each the providers of the target's default sub-target.
fn queryAttr(ev: *Eval, in: Inputs, name: []const u8, q: *const attrs.node_value.Query) Error!Value {
    const results = try evaluate(ev, in, name, q);
    const l = try eval.ops.newList(ev, results.len);
    for (results) |r| l.items.appendAssumeCapacity(try collection.dependency(ev.arena, r.label, r.collection));
    return .{ .list = l };
}

/// The result of the query `q` of `in.node` with the providers of each target: from `in.queries`, whose refusal fails the analysis with
/// its message. `name` is the attribute holding the query (null for a macro, which the failure then does not name).
fn evaluate(ev: *Eval, in: Inputs, name: ?[]const u8, q: *const attrs.node_value.Query) Error![]const macros.QueryResult {
    const target = try in.node.label.text(ev.arena);
    const qs = in.queries orelse {
        if (name) |n| return ev.fail("attribute `{}` of `{}` holds a query, and the analysis is given no way to evaluate queries", &.{ .{ .s = n }, .{ .s = target } });
        return ev.fail("the query of `{}` is not evaluated: the analysis is given no way to evaluate queries", &.{.{ .s = target }});
    };
    var refusal: []const u8 = "";
    const ls = qs.resolve(qs.ctx, ev.arena, in.node, q, &refusal) catch |e| switch (e) {
        error.OutOfMemory => return ev.oom(),
        error.Refused => return ev.fail("{}", &.{.{ .s = refusal }}),
    };
    const out = try ev.arena.alloc(macros.QueryResult, ls.len);
    for (ls, out) |l, *o| {
        const c = try in.deps.get(in.deps.ctx, l) orelse return ev.fail("the query `{}` of `{}` gives `{}`, whose providers the analysis is not given", &.{ .{ .s = q.text }, .{ .s = target }, .{ .s = try l.text(ev.arena) } });
        o.* = .{ .label = l, .collection = c };
    }
    return out;
}

/// The result of a query macro of the target (macros.zig, `Deps.query`).
fn macroQuery(ctx: *const anyopaque, ev: *Eval, q: *const attrs.node_value.Query) Error![]const macros.QueryResult {
    const in: *const Inputs = @ptrCast(@alignCast(ctx));
    return evaluate(ev, in.*, null, q);
}

/// The `Dependency` of the dependency `d` of `in.node` (`found`).
fn dependency(ev: *Eval, in: Inputs, d: *const attrs.node_value.Dep) Error!Value {
    const f = try found(ev, in, d.target, d.kind);
    return collection.dependency(ev.arena, f.label, f.collection);
}

const Found = struct { label: labels.ConfiguredLabel, collection: *const Collection };

/// The dependency `target` (configured: its text is its configured label's) of the kind `kind` of `in.node`: its configured label is
/// that of the dependency engine/config configured for it (the node of `in.node.deps` whose label, with the target's sub-target, has its
/// text), its providers what `in.deps` gives for its target, or the collection its sub-target selects in those.
fn found(ev: *Eval, in: Inputs, target: attrs.node_value.LabelValue, kind: attrs.types.DepKind) Error!Found {
    var bare = target.label;
    bare.sub = &.{};
    for (in.node.deps) |x| {
        if (!x.label.label.eql(bare) or (x.label.exec != null) != (kind == .toolchain_dep)) continue;
        const l: labels.ConfiguredLabel = .{ .label = target.label, .cfg = x.label.cfg, .exec = x.label.exec };
        const text = try (labels.ConfiguredLabel{ .label = target.label, .cfg = x.label.cfg }).text(ev.arena);
        if (!std.mem.eql(u8, text, target.text)) continue;
        const c = try in.deps.get(in.deps.ctx, x.label) orelse return missing(ev, x.label);
        return .{ .label = l, .collection = try collection.subTarget(ev, c, target.label.sub, text) };
    }
    return ev.fail("required dependency `{}` was not found", &.{.{ .s = target.text }});
}

fn missing(ev: *Eval, l: labels.ConfiguredLabel) Error {
    return ev.fail("required dependency `{}` was not found", &.{.{ .s = try l.text(ev.arena) }});
}

/// The providers of the target a macro names (macros.zig, `Deps.get`).
fn macroTarget(ctx: *const anyopaque, ev: *Eval, t: attrs.macros.Target) Error!*const Collection {
    const in: *const Inputs = @ptrCast(@alignCast(ctx));
    return (try found(ev, in.*, t.target, t.kind)).collection;
}

/// The providers of each dependency of the target, in the order of its dependencies (macros.zig, `Deps.all`).
fn allDeps(ctx: *const anyopaque, ev: *Eval) Error![]const *const Collection {
    const in: *const Inputs = @ptrCast(@alignCast(ctx));
    const out = try ev.arena.alloc(*const Collection, in.node.deps.len);
    for (in.node.deps, out) |x, *o| o.* = try in.deps.get(in.deps.ctx, x.label) orelse return missing(ev, x.label);
    return out;
}
