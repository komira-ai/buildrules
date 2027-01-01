//! The configured target graph: a target configured for a configuration with each of its dependencies configured, and its execution
//! platform (Buck2's `compute_configured_target_node` and `resolve_execution_platform`, app/buck2_configured/src/nodes.rs and
//! execution.rs at the commit config.zig names). Where Buck2 has a message, it is the one `buck2 cquery` of the release tools/buck2 pins
//! prints.
//!
//! **A target configured** for `cfg`:
//!
//! 1. its attributes resolved for `cfg` (resolve.zig): a `select_incompatible` taken, or a key of its `target_compatible_with` or
//!    `compatible_with` not satisfied, makes it incompatible, by its own cause (`Reason`);
//! 2. its dependencies read from the resolved values, in the rule's order of attributes: each `attrs.dep`, built for `cfg`; each
//!    `attrs.exec_dep`, built for the configuration of the target's execution platform; each `attrs.toolchain_dep`, the toolchain built
//!    for `cfg` with the target's execution platform; the dependency of each `attrs.configured_dep`, a plain `dep` built for the
//!    configuration of the platform it names (below); the target of each macro of an `attrs.arg` as a dependency of the macro's kind
//!    (`$(location t)` a `dep`, `$(exe t)` an `exec_dep`, `$(location_toolchain t)` a `toolchain_dep`: attrs' macros.zig), its label in
//!    the value then configured; the target an `attrs.source` value names when it is a label (Buck2's `SourceLabel`), a plain `dep`
//!    built for `cfg`, its label in the value then configured; each target literal of an `attrs.query` and of a query macro (attrs'
//!    deps.zig, `query`) a plain `dep` built for `cfg` (Buck2's `QueryAttrBase::configure` configures each with the node's own
//!    configuration, as an `attrs.dep` with no transition), its label in the value then configured. `Node.dep_kinds` keeps the kind each
//!    dependency was first met as. A `toolchain_dep` naming a target whose rule is not a toolchain rule (`is_toolchain_rule = True`) is
//!    refused, ``Target `<label>` was used as a toolchain_dep, but is not a toolchain rule``; an `attrs.dep` or an `attrs.exec_dep` naming
//!    one whose rule is, ``Target `<label>` was used not as a toolchain_dep, but is a toolchain rule``;
//! 3. its plugin lists (plugins.zig): its plugin dependencies, and the plugins each `attrs.dep` that pulls plugins pulls from its
//!    dependency, configured for `cfg` first; and the plugins of each kind its rule uses (`uses_plugins`), each an `exec_dep` (once,
//!    and once with an `exec_dep` an attribute names), as Buck2 makes them;
//! 4. its execution platform (below), when it has an `exec_dep` (a plugin too) or a `toolchain_dep` in the default execution group, or
//!    its rule is a toolchain rule; and the platform of each named execution group its rule declares (below), in the rule's order;
//! 5. each dependency configured: one that is incompatible makes the target incompatible, the dependency's reason its cause;
//! 6. each dependency's `visibility` checked against the target (engine/rule's `visibility.checkEdge`), and before them (right after its
//!    plugin lists) that of each of its own plugin dependencies, of any kind (Buck2's `check_plugin_deps`): a dependency in another
//!    package whose `visibility` does not hold the target is refused with Buck2's text, ``<dep> is not visible to <target> (run `buck2
//!    uquery --output-attribute visibility <dep>` to check the visibility)``;
//! 7. each plugin of a kind its rule uses configured for the configuration of its execution platform, a dependency after the others
//!    (an `exec_dep` in `Node.dep_kinds`) unless it is one already; a plugin pulled from a dependency is not checked for visibility, as
//!    in Buck2.
//!
//! **Transitions** (transition.zig applies one). Each `attrs.transition_dep` whose attribute names a transition object is built for
//! the configuration the transition gives for `cfg` and the attributes it reads; each `attrs.split_transition_dep`, for each
//! configuration its split transition gives, its value a dict of each key to the dependency built for it. A split transition where one
//! that is not split is taken (a rule's `cfg`, an `attrs.transition_dep`) is refused, ``Transition object is declared split, but
//! transition to one is needed in this context``, and the other way round ``Transition object is declared non-split, but split
//! transition is needed in this context``, Buck2's words.
//!
//! **A transition a target defines** (Buck2's `TransitionId::Target`) is the `TransitionInfo` the target's analysis gives (of its
//! sub-target, when the label names one): the transition of an `attrs.transition_dep` whose `cfg` is that target's label, or of one
//! that names none whose value is the pair `(dep, <label>)`; and a rule's incoming transition when the rule has
//! `supports_incoming_transition = True` and the target's `incoming_transition` names one. engine/config runs no analysis: the host
//! that does gives it (`Targets.transition_targets`, `TransitionTargets`), from the target configured for `<unbound>` (Buck2 analyses a
//! transition target in no configuration), once per graph for each label. The transition takes no `refs` and is not split
//! (transition.zig applies it as any other). A target whose analysis gives no `TransitionInfo` is refused, ``Expected `<label>` to be
//! a transition target, but it had no `TransitionInfo` provider.``, Buck2's words; one incompatible with `<unbound>` is refused with its
//! reason. With no host that analyses (`transition_targets` null: a job's graph, whose dependencies' providers come from the store, and
//! the queries), a `transition_dep` keeps its value, which an analysis refuses by name, and a target whose `incoming_transition` names
//! one is refused, ``The transition `<label>` is the `TransitionInfo` of that target's analysis, which this command does not run``.
//!
//! **Configured dependencies.** The dependency of an `attrs.configured_dep` value `(dep, platform)` is built for the configuration of
//! the platform it names, read as a platform of `--target-platforms` is (platform.zig's `configurationOf`: a target that gives no
//! `PlatformInfo` is refused, ``Expected `<platform>` to be a `platform()` target, but it had no `PlatformInfo` provider.``), not for
//! `cfg` and with no transition; the value becomes an `attrs.dep` value of that configured label, as in Buck2, so the analysis reads it
//! as a `Dependency`. The dependency is checked as an `attrs.dep` is (a toolchain rule is refused, its `visibility` is checked).
//!
//! A rule's incoming transition (`rule(cfg = ...)`, Buck2's `compute_configured_forward_target_node`): the target's attributes are
//! resolved for `cfg`, and the transition applied to `cfg` with them. When it gives `cfg` again the target is configured as any other.
//! Otherwise each attribute the transition reads must resolve in the new configuration as it did, else
//! ``Target <label> configuration transitioned`` with the old and new configurations and both values, Buck2's words; and the target in
//! `cfg` is a forward node: its values those of the target configured for the new configuration, its one dependency that target
//! (`Node.forward`). A target incompatible in either configuration is incompatible, with the reason of the one it was found in. A
//! forward node has the plugin lists of that target and uses no plugin kind, as in Buck2.
//!
//! The configured values hold each dependency as its configured label, `cell//pkg:name (cfg)` (with its sub-target, if it names one), as
//! `buck2 cquery -a` prints a dependency; a toolchain's is printed without its execution configuration.
//!
//! **The execution platform** of a target is that of its default execution group. Each execution group of the target, the default one
//! and each named one its rule declares (engine/analysis/docs/execution-groups.md), has its own: the first of RULES.toml's
//! `execution_platforms` (platform.zig, in its order) for which each of these holds for the group, checked in this order:
//!
//! - each of the group's constraints (groups.zig: the target's `exec_compatible_with`, and the rule's `attrs.exec_compatible_with` of the
//!   group) matches the platform's configuration (as a select key matches one), else ``exec_compatible_with requires `<key>` but it was
//!   not satisfied``, the first key that does not;
//! - each toolchain dependency of the group, configured for `cfg`: each key of its own `exec_compatible_with` matches the platform (the
//!   same words), and, built with this platform, it is compatible (else its reason); a toolchain's own `toolchain_dep` takes the platform
//!   it is given, its keys not checked against it;
//! - each `exec_dep` of the group, configured for the platform's configuration, is compatible (else its reason).
//!
//! A dependency is in the group its attribute names (groups.zig), and is configured with that group's platform. A group's platform is
//! chosen from its own constraints and dependencies alone: a named group takes no account of the default group's platform, nor of
//! another group's, as in Buck2.
//!
//! The first platform that holds is taken, and no later platform is tried: a later platform's toolchains and `exec_dep`s are never
//! configured (Buck2's test_toolchain_overconfiguration: a toolchain configured for every platform, or for the target's own
//! configuration, can reach the target again and report a cycle that is not there). A platform listed twice (RULES.toml names one target
//! by two names) is tried twice, and gives the same answer each time. A toolchain asked for as a `toolchain_dep` takes the execution
//! platform of the target that asks: its configured label is `cell//pkg:name (cfg) (exec cfg)`, and that is its key.
//!
//! When no platform holds, a group with an `exec_dep` or a `toolchain_dep` refuses the target, each platform named with why it was
//! skipped:
//!
//!     No compatible execution platform for `<configured label>`[ in execution group `<group>`]:
//!       Skipped <platform's target>
//!         <reason, each further line indented as much>
//!
//! (Buck2 says the first line, `buck2 audit execution-platform-resolution` the others; with no execution platform in RULES.toml the
//! first line ends `: RULES.toml lists no execution_platforms`; a named group is named.) A default group with neither needs no platform
//! and is not refused (Buck2 leaves it on `<unspecified_exec>`); a toolchain asked for alone, with neither, is `cell//pkg:name (cfg)
//! (<unspecified_exec>)`. A named group with neither has none (`Node.groups`; `buck2 cquery` prints `<NONE>`).
//!
//! **Incompatibility**, Buck2's `IncompatiblePlatformReason` (`Reason.text`):
//!
//! - a key not satisfied: `<label>`, then a line ``    is incompatible with <cfg> (<key> unsatisfied), check the target's compatibility
//!   attributes``;
//! - a `select_incompatible(msg)` taken: `<label>`, then a line `    is incompatible: select resolved to select_incompatible(): <msg>`;
//! - a dependency incompatible: `<configured label>`, then a line `    -> ` followed by the dependency's reason, each further line of it
//!   indented four more.
//!
//! **What a command asked for** (`Targets.requested`): a target incompatible by its own cause is left out (null), unless the command
//! named it and is one that builds it (`Asked.named`, Buck2's `build`): then it is refused with its reason. A target incompatible because
//! of a dependency is refused however it was asked for: ``<configured label> does not pass compatibility check (will be error in future)
//! because its transitive dep <reason>``, the reason of the dependency whose cause is its own (Buck2 makes this soft error an error).
//! `buck2 cquery` leaves out a target it was given by name as it leaves out one of a pattern: cquery.zig asks for both as `pattern`.
//!
//! **A cycle**: a target that reaches itself is refused, ``Configured target cycle detected (`->` means "depends on"):``, then a line
//! `  <key> ->` for each target from the one met again, then `  <key>` of the one met again; a key is a configured label.

const std = @import("std");
const Allocator = std.mem.Allocator;
const labels = @import("labels");
const attrs = @import("attrs");
const rule = @import("rule");
const data = @import("data.zig");
const rules = @import("rules.zig");
const graph = @import("graph.zig");
const platform = @import("platform.zig");
const resolve = @import("resolve.zig");
const transition = @import("transition.zig");
const modifier = @import("modifier.zig");
const plugins = @import("plugins.zig");
const groups = @import("groups.zig");
const Graph = graph.Graph;
const Error = graph.Error;
const NodeValue = attrs.NodeValue;
const AttrType = attrs.types.AttrType;
const Dep = attrs.node_value.Dep;

/// Why a configured target is incompatible with its configuration (the file comment says how it is printed).
pub const Reason = struct {
    /// The target, with the configuration it was configured for and is incompatible with (an execution platform's for an `exec_dep`),
    /// never with a toolchain's execution configuration.
    target: labels.ConfiguredLabel,
    cause: Cause,

    pub const Cause = union(enum) {
        /// A key of `target_compatible_with` or `compatible_with` that the configuration does not satisfy.
        unsatisfied: labels.Label,
        /// The message of the `select_incompatible` taken.
        select: []const u8,
        /// A dependency that is incompatible.
        dependency: *const Reason,
    };

    /// The reason at the end of the chain of dependencies: the one whose cause is its own.
    pub fn root(r: *const Reason) *const Reason {
        var x = r;
        while (x.cause == .dependency) x = x.cause.dependency;
        return x;
    }

    /// Buck2's display of the reason (the file comment).
    pub fn text(r: *const Reason, a: Allocator) Allocator.Error![]const u8 {
        return switch (r.cause) {
            .unsatisfied => |k| std.mem.concat(a, u8, &.{ try r.target.label.text(a), "\n    is incompatible with ", try r.target.cfg.text(a), " (", try k.text(a), " unsatisfied), check the target's compatibility attributes" }),
            .select => |m| std.mem.concat(a, u8, &.{ try r.target.label.text(a), "\n    is incompatible: select resolved to select_incompatible(): ", m }),
            .dependency => |d| std.mem.concat(a, u8, &.{ try r.target.text(a), "\n    -> ", try indent(a, try d.text(a), "    ") }),
        };
    }
};

/// `s` with `by` after each of its newlines.
fn indent(a: Allocator, s: []const u8, by: []const u8) Allocator.Error![]const u8 {
    return std.mem.replaceOwned(u8, a, s, "\n", try std.mem.concat(a, u8, &.{ "\n", by }));
}

/// A target configured, with its dependencies.
pub const Node = struct {
    /// Its configured label; a toolchain's has its execution configuration.
    label: labels.ConfiguredLabel,
    node: *const rule.Node,
    /// The value of each attribute of its rule, in the rule's order, each dependency holding its configured label as its text.
    values: []const NodeValue,
    /// Its execution platform; null when it needs none and none holds.
    execution: ?*const platform.Execution,
    /// Each dependency configured, once each, in the order first met.
    deps: []const *const Node,
    /// The kind each of `deps` was first met as, beside it: `attrs.dep`, a transition dependency, a target literal of a query and a
    /// macro of an `attrs.arg` of that kind are `dep`; a forward node's one dependency is a `dep`. Empty only with no `deps`.
    dep_kinds: []const attrs.types.DepKind = &.{},
    /// A forward node (Buck2's): the target its rule's incoming transition moved to another configuration, which this node stands
    /// for in its own (its `values` are that target's, and it depends on it alone).
    forward: ?*const Node = null,
    /// Its plugin lists (plugins.zig), the kinds sorted; a forward node's are those of the target it stands for.
    plugins: []const plugins.List = &.{},
    /// For each kind its rule uses (`uses_plugins`), in the rule's order: the plugins of that kind, each configured as an `exec_dep`
    /// (and in `deps`), in the order of the kind's list. None for a forward node.
    uses: []const Used = &.{},
    /// Each named execution group of its rule, in the rule's order, with its execution platform (groups.zig). None for a forward node.
    groups: []const groups.Group = &.{},

    pub const Used = struct {
        kind: attrs.types.PluginKind,
        deps: []const *const Node,
    };

    /// The configured value of the attribute `name`, or null when the rule has none.
    pub fn get(n: *const Node, name: []const u8) ?NodeValue {
        return n.values[n.node.rule.index(name) orelse return null];
    }
};

/// A target configured, or why it is incompatible.
pub const Outcome = union(enum) {
    node: *const Node,
    incompatible: *const Reason,
};

/// How a command asked for a target (the file comment says what each does with an incompatible target).
pub const Asked = enum { named, pattern };

/// What gives the transition a target defines (the file comment): the host that analyses. `get` gives the transition the
/// `TransitionInfo` of `node` gives, `node` the target configured for `<unbound>`, the providers of its sub-target `sub` read (none:
/// the target's own); null when they hold none. A refusal says why in the graph's message.
pub const TransitionTargets = struct {
    ctx: *anyopaque,
    get: *const fn (ctx: *anyopaque, node: *const Node, sub: []const []const u8) Error!?*const attrs.transition.Transition,
};

/// The targets of one graph configured so far, each once per key.
pub const Targets = struct {
    g: *Graph,
    /// What gives the transitions targets define; null: nothing here analyses (the file comment).
    transition_targets: ?TransitionTargets = null,
    /// The transition each target defines, by the text of its label, once it gave one.
    defined: std.StringHashMapUnmanaged(*const attrs.transition.Transition) = .empty,
    done: std.StringHashMapUnmanaged(Outcome) = .empty,
    /// The keys of the targets being configured, outermost first: one met again is a cycle.
    stack: std.ArrayList([]const u8) = .empty,
    /// RULES.toml's execution platforms, once read.
    platforms: ?[]const platform.Execution = null,

    pub fn init(g: *Graph) Targets {
        return .{ .g = g };
    }

    /// The target `n` configured for `cfg` (which the graph's arena, or longer, holds), as a command asked for it (`asked`): its node,
    /// or null when it is left out.
    pub fn requested(ts: *Targets, n: *const rule.Node, cfg: *const data.Configuration, asked: Asked) Error!?*const Node {
        const r = switch (try ts.configure(n.label, cfg, null)) {
            .node => |x| return x,
            .incompatible => |x| x,
        };
        const a = ts.g.a;
        if (r.cause == .dependency) {
            return ts.g.refuse("{s} does not pass compatibility check (will be error in future) because its transitive dep {s}", &.{ try r.target.text(a), try r.root().text(a) });
        }
        if (asked == .named) return ts.g.refuse("{s}", &.{try r.text(a)});
        return null;
    }

    /// The target `l` (its sub-target not read) configured for `cfg`; a toolchain with the execution platform `exec` of the target that
    /// asks for it, or null when it is asked for alone.
    fn configure(ts: *Targets, l: labels.Label, cfg: *const data.Configuration, exec: ?*const platform.Execution) Error!Outcome {
        const a = ts.g.a;
        const bare: labels.Label = .{ .cell = l.cell, .package = l.package, .name = l.name };
        const key = try (labels.ConfiguredLabel{ .label = bare, .cfg = cfg.name(), .exec = if (exec) |e| e.configuration.name() else null }).text(a);
        if (ts.done.get(key)) |o| return o;
        for (ts.stack.items, 0..) |k, i| {
            if (std.mem.eql(u8, k, key)) return ts.cycle(i);
        }
        try ts.stack.append(a, key);
        defer _ = ts.stack.pop();
        // Each caller has read the node already (`requested` was given it, `Found.collect` and `rewrite` read each dependency's):
        // its package is held and has the target.
        const n = ts.g.node(bare) catch unreachable;
        const tr = n.rule.cfg orelse try ts.incomingDefined(n);
        const o = if (tr) |x| try ts.incoming(n, x, cfg) else try ts.compute(n, cfg, exec);
        try ts.done.put(a, key, o);
        return o;
    }

    /// The incoming transition of `n` that a target defines: the one its `incoming_transition` names when its rule has
    /// `supports_incoming_transition = True`; null for none.
    fn incomingDefined(ts: *Targets, n: *const rule.Node) Error!?*const attrs.transition.Transition {
        if (!n.rule.supports_incoming_transition) return null;
        const l = switch (n.get(rule.spec.incoming_transition.name).?) {
            .label => |x| x.label,
            else => return null,
        };
        if (ts.transition_targets == null) return ts.g.refuse("The transition `{s}` is the `TransitionInfo` of that target's analysis, which this command does not run", &.{try l.text(ts.g.a)});
        return try ts.definedBy(l);
    }

    /// The transition the target `l` defines (the file comment), once per graph for each label; `transition_targets` is set.
    fn definedBy(ts: *Targets, l: labels.Label) Error!*const attrs.transition.Transition {
        const g = ts.g;
        const a = g.a;
        const key = try l.text(a);
        if (ts.defined.get(key)) |tr| return tr;
        const source = ts.transition_targets.?;
        _ = try g.node(.{ .cell = l.cell, .package = l.package, .name = l.name });
        const node = switch (try ts.configure(l, &unbound, null)) {
            .node => |x| x,
            .incompatible => |r| return g.refuse("{s}", &.{try r.text(a)}),
        };
        const tr = (try source.get(source.ctx, node, l.sub)) orelse
            return g.refuse("Expected `{s}` to be a transition target, but it had no `TransitionInfo` provider.", &.{key});
        try ts.defined.put(a, key, tr);
        return tr;
    }

    fn cycle(ts: *Targets, from: usize) Error {
        var out: std.Io.Writer.Allocating = .init(ts.g.a);
        const w = &out.writer;
        w.writeAll("Configured target cycle detected (`->` means \"depends on\"):") catch return error.OutOfMemory;
        for (ts.stack.items[from..]) |k| w.print("\n  {s} ->", .{k}) catch return error.OutOfMemory;
        w.print("\n  {s}", .{ts.stack.items[from]}) catch return error.OutOfMemory;
        return ts.g.refuse("{s}", &.{out.written()});
    }

    /// The target `n`, whose rule's incoming transition is `tr`, configured for `cfg` (the file comment): the transition applied to
    /// `cfg`, its attributes resolved for `cfg`; the target itself when it gives `cfg` again, else a forward node to the target in the
    /// configuration it gives, whose attributes the transition reads must resolve as they did.
    fn incoming(ts: *Targets, n: *const rule.Node, tr: *const attrs.transition.Transition, cfg: *const data.Configuration) Error!Outcome {
        const g = ts.g;
        const a = g.a;
        const own = data.configured(n.label, cfg);
        const before = switch (try resolve.configure(g, n, cfg)) {
            .configured => |x| x,
            .incompatible => return ts.compute(n, cfg, null),
        };
        const read = try valuesFor(a, before, tr);
        const to = try one(g, try transition.apply(g, tr, cfg, read));
        if (to.eql(cfg.*)) return ts.compute(n, cfg, null);
        // The attributes the transition read must resolve in the new configuration as they did (an incompatible target has none).
        const after: ?resolve.Configured = switch (try resolve.configure(g, n, to)) {
            .configured => |x| x,
            .incompatible => null,
        };
        if (after) |x| for (tr.attrs orelse &.{}, read) |name, old| {
            const new = x.get(name);
            if (old == null or new == null or old.?.eql(new.?)) continue;
            return g.refuse("Target {s} configuration transitioned\nold: {s}\nnew: {s}\nbut attribute: {s}\nresolved with old configuration to: {s}\nresolved with new configuration to: {s}", &.{
                n.text, try cfg.text(a), try to.text(a), name, try display(a, old.?), try display(a, new.?),
            });
        };
        const actual = switch (try ts.configure(n.label, to, null)) {
            .node => |x| x,
            .incompatible => |r| return .{ .incompatible = r },
        };
        const deps = try a.alloc(*const Node, 1);
        deps[0] = actual;
        const kinds = try a.alloc(attrs.types.DepKind, 1);
        kinds[0] = .dep;
        const node = try a.create(Node);
        node.* = .{ .label = own, .node = n, .values = actual.values, .execution = null, .deps = deps, .dep_kinds = kinds, .forward = actual, .plugins = actual.plugins };
        return .{ .node = node };
    }

    fn compute(ts: *Targets, n: *const rule.Node, cfg: *const data.Configuration, exec: ?*const platform.Execution) Error!Outcome {
        const g = ts.g;
        const a = g.a;
        const own = data.configured(n.label, cfg);
        const c = switch (try resolve.configure(g, n, cfg)) {
            .configured => |x| x,
            .incompatible => |why| return incompatible(a, own, switch (why) {
                .select => |m| .{ .select = m },
                .unsatisfied => |k| .{ .unsatisfied = k },
            }),
        };
        // The exec deps and toolchain deps of each group: 0 the default group, then each named group (groups.zig).
        const found = try a.alloc(Found, n.rule.exec_groups.len + 1);
        for (found) |*f| f.* = .{};
        for (n.rule.spec, c.values) |e, v| try collect(g, found, n.rule, e.attr.ty, v);
        const lists = switch (try ts.pluginLists(n, &c, cfg)) {
            .lists => |x| x,
            .incompatible => |r| return incompatible(a, own, .{ .dependency = r }),
        };
        // Each plugin dependency of the target itself, of any kind, is visible to it (Buck2's `check_plugin_deps`); a pulled one need not be.
        for (lists) |l| for (l.entries) |e| if (e.how == .direct) try checkVisible(g, n, e.node);
        // The plugins of each kind the rule uses are `exec_dep`s: each once, an `exec_dep` an attribute names already one.
        for (n.rule.uses_plugins) |k| for (plugins.of(lists, k)) |e| {
            for (found[0].exec_deps.items) |x| {
                if (x.target.eql(e.target)) break;
            } else try found[0].exec_deps.append(a, .{ .target = e.target, .node = e.node });
        };
        // The default group's platform, then each named group's, each chosen by its own constraints and dependencies alone.
        const toolchain = n.rule.kind == .toolchain;
        const execs = try a.alloc(?*const platform.Execution, found.len);
        for (found, execs, 0..) |*f, *x, i| {
            const needs = f.needs();
            const name = if (i == 0) null else n.rule.exec_groups[i - 1].name;
            x.* = if (i == 0 and exec != null) exec else if (i != 0 or needs or toolchain) try ts.execution(c, cfg, try groups.constraints(a, c, i), f, needs, name) else null;
        }
        const chosen = execs[0];
        var deps: Deps = .{};
        const values = try a.alloc(NodeValue, c.values.len);
        for (n.rule.spec, c.values, values) |e, v, *o| switch (try ts.rewrite(v, e.attr.ty, &c, cfg, execs, &deps)) {
            .value => |x| o.* = x,
            .incompatible => |r| return incompatible(a, own, .{ .dependency = r }),
        };
        for (deps.nodes.items) |d| try checkVisible(g, n, d.node);
        // The plugins of each kind the rule uses, each an `exec_dep` after the dependencies, once; not checked for visibility here, as
        // Buck2 adds them with `CheckVisibility::No` (a direct plugin dependency was checked above).
        const uses = try a.alloc(Node.Used, n.rule.uses_plugins.len);
        for (n.rule.uses_plugins, uses) |k, *u| {
            const entries = plugins.of(lists, k);
            const nodes = try a.alloc(*const Node, entries.len);
            for (entries, nodes) |e, *o| switch (try ts.configure(e.target, try modifier.execDepConfiguration(g, e.target, &chosen.?.configuration), null)) {
                .node => |x| {
                    o.* = x;
                    try deps.add(a, x, .exec_dep);
                },
                // When this target's platform was chosen here, each of these was configured for it (`skip`) and none is incompatible.
                // A toolchain is given its platform by the target that names it, so one of them may be: its reason is the target's.
                .incompatible => |r| return incompatible(a, own, .{ .dependency = r }),
            };
            u.* = .{ .kind = k, .deps = nodes };
        }
        const node = try a.create(Node);
        const named = try a.alloc(groups.Group, n.rule.exec_groups.len);
        for (n.rule.exec_groups, execs[1..], named) |id, x, *o| o.* = .{ .id = id, .execution = x };
        node.* = .{ .label = own, .node = n, .values = values, .execution = chosen, .deps = deps.nodes.items, .dep_kinds = deps.kinds.items, .plugins = lists, .uses = uses, .groups = named };
        if (toolchain) node.label.exec = if (chosen) |e| e.configuration.name() else data.Configuration.name(&unspecified_exec);
        return .{ .node = node };
    }

    const Lists = union(enum) {
        lists: []const plugins.List,
        incompatible: *const Reason,
    };

    /// The plugin lists of the target `n`, resolved for `cfg` as `c` (plugins.zig): each dependency that pulls plugins configured for
    /// `cfg` first, or the reason it is incompatible.
    fn pluginLists(ts: *Targets, n: *const rule.Node, c: *const resolve.Configured, cfg: *const data.Configuration) Error!Lists {
        const g = ts.g;
        var gathered: plugins.Gathered = .{};
        for (n.rule.spec, c.values) |e, v| try gathered.walk(g, e.attr.ty, v);
        for (gathered.pulling.items) |p| switch (try ts.configure(p.target, cfg, null)) {
            .node => |d| try gathered.pull(g.a, p, d.plugins),
            .incompatible => |r| return .{ .incompatible = r },
        };
        return .{ .lists = try gathered.finish(g.a) };
    }

    /// The execution platform of a group of the target `c` configured for `cfg` (the file comment), whose constraints are `keys` and
    /// dependencies `found`: the first that holds; when none does, refused if the group `needs` one (the message names a named group,
    /// `group`), else null.
    fn execution(ts: *Targets, c: resolve.Configured, cfg: *const data.Configuration, keys: []const labels.Label, found: *const Found, needs: bool, group: ?[]const u8) Error!?*const platform.Execution {
        const a = ts.g.a;
        const all = ts.platforms orelse try platform.executionPlatforms(ts.g);
        ts.platforms = all;
        var out: std.Io.Writer.Allocating = .init(a);
        const w = &out.writer;
        for (all) |*p| {
            const why = (try ts.skip(cfg, keys, found, p)) orelse return p;
            w.print("\n  Skipped {s}\n    {s}", .{ try p.target.text(a), try indent(a, why, "    ") }) catch return error.OutOfMemory;
        }
        if (!needs) return null;
        const target = try c.label.text(a);
        const in = if (group) |name| try std.mem.concat(a, u8, &.{ " in execution group `", name, "`" }) else "";
        if (all.len == 0) return ts.g.refuse("No compatible execution platform for `{s}`{s}: RULES.toml lists no execution_platforms", &.{ target, in });
        return ts.g.refuse("No compatible execution platform for `{s}`{s}:{s}", &.{ target, in, out.written() });
    }

    /// Why the platform `p` cannot run a group, whose constraints are `keys` and dependencies `found`, of a target configured for `cfg`,
    /// or null when it can.
    fn skip(ts: *Targets, cfg: *const data.Configuration, keys: []const labels.Label, found: *const Found, p: *const platform.Execution) Error!?[]const u8 {
        const g = ts.g;
        const a = g.a;
        if (try unmatched(g, keys, p)) |k| return try requires(a, k);
        for (found.toolchain_deps.items) |d| {
            // A toolchain incompatible with `cfg` has no `exec_compatible_with` to read: its configuring below gives its reason.
            switch (try resolve.configure(g, d.node, cfg)) {
                .configured => |t| if (try unmatched(g, try keysOf(a, t.get("exec_compatible_with").?), p)) |k| return try requires(a, k),
                .incompatible => {},
            }
            switch (try ts.configure(d.target, cfg, p)) {
                .node => {},
                .incompatible => |r| return try r.text(a),
            }
        }
        for (found.exec_deps.items) |d| switch (try ts.configure(d.target, try modifier.execDepConfiguration(g, d.target, &p.configuration), null)) {
            .node => {},
            .incompatible => |r| return try r.text(a),
        };
        return null;
    }

    /// The value `d` of an `attrs.transition_dep` or an `attrs.split_transition_dep` of the target `owner`, configured for `cfg`: the
    /// dependency configured for the configuration its transition gives (each, split: a dict of each key to its dependency), each added
    /// to `deps` once. Its transition is the object the attribute names, else the one the target its `cfg` or its value names defines
    /// (the file comment); with no host that analyses, `d` as it is.
    fn transitioned(ts: *Targets, d: *const attrs.node_value.TransitionDep, owner: *const resolve.Configured, cfg: *const data.Configuration, deps: *Deps) Error!Rewritten {
        const g = ts.g;
        const a = g.a;
        const tr = d.object orelse blk: {
            // A value of an attribute that names no transition is a pair, whose second label names one.
            const l = d.cfg orelse d.transition.?.label;
            if (ts.transition_targets == null) return .{ .value = .{ .transition_dep = d } };
            break :blk try ts.definedBy(l);
        };
        const applied = try transition.apply(g, tr, cfg, try valuesFor(a, owner.*, tr));
        if (!d.split) {
            const to = try one(g, applied);
            return switch (try ts.depIn(d.target, d.providers, to, deps)) {
                .value => |x| .{ .value = x },
                .incompatible => |r| .{ .incompatible = r },
            };
        }
        const all = switch (applied) {
            .split => |x| x,
            .one => return g.refuse("{s}", &.{single_where_split}),
        };
        const out = try a.alloc(attrs.node_value.Entry, all.len);
        for (all, out) |s, *o| switch (try ts.depIn(d.target, d.providers, s.cfg, deps)) {
            .value => |x| o.* = .{ .key = .{ .string = s.key }, .value = x },
            .incompatible => |r| return .{ .incompatible = r },
        };
        return .{ .value = .{ .dict = out } };
    }

    /// The dependency `target` configured for `to`, as a value of the kind `dep` holding its configured label and requiring
    /// `providers`, added to `deps` once.
    fn depIn(ts: *Targets, target: attrs.node_value.LabelValue, providers: []const attrs.types.ProviderId, to: *const data.Configuration, deps: *Deps) Error!Rewritten {
        const a = ts.g.a;
        _ = try ts.g.node(target.label);
        const node = switch (try ts.configure(target.label, to, null)) {
            .node => |x| x,
            .incompatible => |r| return .{ .incompatible = r },
        };
        try deps.add(a, node, .dep);
        const held = try a.create(Dep);
        held.* = .{ .target = .{ .label = target.label, .text = try (labels.ConfiguredLabel{ .label = target.label, .cfg = node.label.cfg }).text(a) }, .kind = .dep, .providers = providers };
        return .{ .value = .{ .dep = held } };
    }

    /// The value `d` of an `attrs.configured_dep`: its dependency configured for the configuration of the platform it names, and no
    /// other (Buck2's `platform_cfg`), as a value of the kind `dep` holding its configured label, added to `deps` once; or the reason
    /// it is incompatible.
    fn configuredDep(ts: *Targets, d: *const attrs.node_value.ConfiguredDep, deps: *Deps) Error!Rewritten {
        const to = try ts.g.a.create(data.Configuration);
        to.* = try platform.configurationOf(ts.g, d.platform.label);
        return ts.depIn(d.target, d.providers, to, deps);
    }

    /// The dependency `l` of the kind `kind` configured (the file comment says for which configuration), added to `deps` once: its label
    /// holding its configured text; or the reason it is incompatible. An exec_dep or a toolchain_dep makes the target need an execution
    /// platform: `compute` found one for its group (`exec`) or refused.
    fn dependency(ts: *Targets, l: labels.Label, kind: attrs.types.DepKind, cfg: *const data.Configuration, exec: ?*const platform.Execution, deps: *Deps) Error!Configured {
        const a = ts.g.a;
        const o = switch (kind) {
            .dep => try ts.configure(l, cfg, null),
            .exec_dep => try ts.configure(l, try modifier.execDepConfiguration(ts.g, l, &exec.?.configuration), null),
            .toolchain_dep => try ts.configure(l, cfg, exec.?),
        };
        const node = switch (o) {
            .node => |x| x,
            .incompatible => |r| return .{ .incompatible = r },
        };
        try deps.add(a, node, kind);
        return .{ .label = .{ .label = l, .text = try (labels.ConfiguredLabel{ .label = l, .cfg = node.label.cfg }).text(a) } };
    }

    const Configured = union(enum) {
        label: attrs.node_value.LabelValue,
        incompatible: *const Reason,
    };

    /// The target literals `ls` of a query, each configured as an `attrs.dep` is (for `cfg`, with no transition) and holding its
    /// configured label, each added to `deps` once; or the reason of the first that is incompatible.
    fn queryLiterals(ts: *Targets, ls: []const attrs.node_value.QueryLiteral, cfg: *const data.Configuration, deps: *Deps) Error!QueryLiterals {
        const out = try ts.g.a.dupe(attrs.node_value.QueryLiteral, ls);
        for (out) |*l| switch (try ts.dependency(l.target.label, .dep, cfg, null, deps)) {
            .label => |held| l.target = held,
            .incompatible => |r| return .{ .incompatible = r },
        };
        return .{ .literals = out };
    }

    const QueryLiterals = union(enum) {
        literals: []const attrs.node_value.QueryLiteral,
        incompatible: *const Reason,
    };

    /// `v`, a value of the type `ty`, with each dependency in it configured (the file comment says for which configuration: an exec dep
    /// or a toolchain dep with the platform of its group, `execs`, groups.zig) and holding its configured label, or the reason of the
    /// first dependency that is incompatible. Each dependency configured is added to `deps`, once.
    fn rewrite(ts: *Targets, v: NodeValue, ty: *const AttrType, owner: *const resolve.Configured, cfg: *const data.Configuration, execs: []const ?*const platform.Execution, deps: *Deps) Error!Rewritten {
        const a = ts.g.a;
        const exec = execs[groups.index(owner.node.rule, groups.of(ty))];
        switch (v) {
            .transition_dep => |d| return ts.transitioned(d, owner, cfg, deps),
            .configured_dep => |d| return ts.configuredDep(d, deps),
            .dep => |d| {
                const target = switch (try ts.dependency(d.target.label, d.kind, cfg, exec, deps)) {
                    .label => |l| l,
                    .incompatible => |r| return .{ .incompatible = r },
                };
                const held = try a.create(Dep);
                held.* = .{ .target = target, .kind = d.kind, .providers = d.providers };
                return .{ .value = .{ .dep = held } };
            },
            .source_label => |l| {
                const held = try a.create(attrs.node_value.LabelValue);
                held.* = switch (try ts.dependency(l.label, .dep, cfg, null, deps)) {
                    .label => |x| x,
                    .incompatible => |r| return .{ .incompatible = r },
                };
                return .{ .value = .{ .source_label = held } };
            },
            .query => |q| {
                const literals = switch (try ts.queryLiterals(q.literals, cfg, deps)) {
                    .literals => |ls| ls,
                    .incompatible => |r| return .{ .incompatible = r },
                };
                const held = try a.create(attrs.node_value.Query);
                held.* = .{ .text = q.text, .literals = literals };
                return .{ .value = .{ .query = held } };
            },
            .arg => |x| {
                // Each macro that names a target names it configured, as a dependency of the macro's kind, and each target literal of a
                // query macro is a `dep` (attrs' macros.zig).
                const parts = try a.dupe(attrs.macros.Part, x.parts);
                for (parts) |*p| switch (p.*) {
                    .literal => {},
                    .macro => |*m| if (m.what == .query) {
                        switch (try ts.queryLiterals(m.what.query.literals, cfg, deps)) {
                            .literals => |ls| m.what.query.literals = ls,
                            .incompatible => |r| return .{ .incompatible = r },
                        }
                    } else if (m.what.dependency()) |d| switch (try ts.dependency(d.target.label, d.kind, cfg, exec, deps)) {
                        .label => |l| m.what = m.what.withTarget(l),
                        .incompatible => |r| return .{ .incompatible = r },
                    },
                };
                return .{ .value = .{ .arg = try attrs.macros.Arg.make(a, parts) } };
            },
            .list, .tuple => |xs| {
                const out = try a.alloc(NodeValue, xs.len);
                for (xs, out, 0..) |x, *o, i| switch (try ts.rewrite(x, if (v == .list) groups.item(ty) else groups.element(ty, i), owner, cfg, execs, deps)) {
                    .value => |y| o.* = y,
                    .incompatible => |r| return .{ .incompatible = r },
                };
                return .{ .value = if (v == .list) .{ .list = out } else .{ .tuple = out } };
            },
            .dict => |es| {
                const out = try a.alloc(attrs.node_value.Entry, es.len);
                for (es, out) |e, *o| {
                    const k = switch (try ts.rewrite(e.key, groups.entry(ty, false), owner, cfg, execs, deps)) {
                        .value => |y| y,
                        .incompatible => |r| return .{ .incompatible = r },
                    };
                    switch (try ts.rewrite(e.value, groups.entry(ty, true), owner, cfg, execs, deps)) {
                        .value => |y| o.* = .{ .key = k, .value = y },
                        .incompatible => |r| return .{ .incompatible = r },
                    }
                }
                return .{ .value = .{ .dict = out } };
            },
            .one_of => |x| {
                const inner = switch (try ts.rewrite(x.value.*, groups.choice(ty, x.index), owner, cfg, execs, deps)) {
                    .value => |y| y,
                    .incompatible => |r| return .{ .incompatible = r },
                };
                const held = try a.create(NodeValue);
                held.* = inner;
                return .{ .value = .{ .one_of = .{ .value = held, .index = x.index } } };
            },
            else => return .{ .value = v },
        }
    }
};

/// The configuration a transition target is analysed in (Buck2's `get_configuration_analysis_result`).
const unbound: data.Configuration = .{ .builtin = .unbound };

/// Buck2's refusals of a split transition where one that is not split is needed, and the other way round (`TransitionAppliedError`).
const split_where_single = "Transition object is declared split, but transition to one is needed in this context";
const single_where_split = "Transition object is declared non-split, but split transition is needed in this context";

/// The configuration a transition that is not split gave; a split one is refused (`split_where_single`).
fn one(g: *Graph, applied: transition.Applied) Error!*const data.Configuration {
    return switch (applied) {
        .one => |x| x,
        .split => g.refuse("{s}", &.{split_where_single}),
    };
}

/// The value of each attribute `tr` reads of the resolved target `c` (null for one its rule does not have), in `tr`'s order.
fn valuesFor(a: Allocator, c: resolve.Configured, tr: *const attrs.transition.Transition) Allocator.Error![]const ?NodeValue {
    const names = tr.attrs orelse &.{};
    const out = try a.alloc(?NodeValue, names.len);
    for (names, out) |name, *o| o.* = c.get(name);
    return out;
}

/// Buck2's display of a value.
fn display(a: Allocator, v: NodeValue) Allocator.Error![]const u8 {
    var out: std.Io.Writer.Allocating = .init(a);
    v.writeDisplay(&out.writer) catch return error.OutOfMemory;
    return out.written();
}

/// The dependencies of a target being configured, each once, with the kind it was first met as.
const Deps = struct {
    nodes: std.ArrayList(*const Node) = .empty,
    kinds: std.ArrayList(attrs.types.DepKind) = .empty,

    fn add(d: *Deps, a: Allocator, node: *const Node, kind: attrs.types.DepKind) Allocator.Error!void {
        for (d.nodes.items) |x| if (x == node) return;
        try d.nodes.append(a, node);
        try d.kinds.append(a, kind);
    }
};

const Rewritten = union(enum) {
    value: NodeValue,
    incompatible: *const Reason,
};

/// Buck2's `<unspecified_exec>`: the execution configuration of a toolchain that has no execution platform.
const unspecified_exec: data.Configuration = .{ .builtin = .unspecified_exec };

/// Refuses the edge from the target of `from` to the target of `to` with Buck2's text unless `to`'s `visibility` holds `from`.
fn checkVisible(g: *Graph, from: *const rule.Node, to: *const rule.Node) Error!void {
    var refusal: rule.visibility.Refusal = .{};
    rule.visibility.checkEdge(g.a, from, to, &refusal) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.NotVisible => return g.refuse("{s}", &.{refusal.message}),
    };
}

fn incompatible(a: Allocator, target: labels.ConfiguredLabel, cause: Reason.Cause) Allocator.Error!Outcome {
    const r = try a.create(Reason);
    r.* = .{ .target = target, .cause = cause };
    return .{ .incompatible = r };
}

/// The first key of `keys` that the configuration of `p` does not match, or null.
fn unmatched(g: *Graph, keys: []const labels.Label, p: *const platform.Execution) Error!?labels.Label {
    for (keys) |k| {
        if (!try resolve.matches(g, &p.configuration, try rules.keyOf(g, k))) return k;
    }
    return null;
}

/// The keys of an `exec_compatible_with` value (a list of labels).
fn keysOf(a: Allocator, v: NodeValue) Allocator.Error![]const labels.Label {
    const out = try a.alloc(labels.Label, v.list.len);
    for (v.list, out) |k, *o| o.* = k.label.label;
    return out;
}

fn requires(a: Allocator, key: labels.Label) Allocator.Error![]const u8 {
    return std.mem.concat(a, u8, &.{ "exec_compatible_with requires `", try key.text(a), "` but it was not satisfied" });
}

/// The `exec_dep`s and `toolchain_dep`s of one execution group of a target's resolved values, each with its target's node.
const Found = struct {
    exec_deps: std.ArrayList(Item) = .empty,
    toolchain_deps: std.ArrayList(Item) = .empty,

    const Item = struct { target: labels.Label, node: *const rule.Node };

    /// Whether the group has a dependency its execution platform runs.
    fn needs(f: *const Found) bool {
        return f.exec_deps.items.len + f.toolchain_deps.items.len != 0;
    }
};

/// Adds each `exec_dep` and `toolchain_dep` of `v`, a value of the type `ty` of an attribute of the rule `r`, to the `found` of its
/// group (groups.zig), the targets of the macros of an `attrs.arg` too (attrs' macros.zig); reads the rule of each target literal of a
/// query, a `dep`; refuses a dependency whose kind does not fit its target's rule (the file comment).
fn collect(g: *Graph, found: []Found, r: *const rule.Rule, ty: *const AttrType, v: NodeValue) Error!void {
    const f = &found[groups.index(r, groups.of(ty))];
    switch (v) {
        .dep => |d| try add(g, f, d.target.label, d.kind),
        .configured_dep => |d| try add(g, f, d.target.label, .dep),
        .query => |q| for (q.literals) |l| try add(g, f, l.target.label, .dep),
        .arg => |x| for (x.parts) |p| switch (p) {
            .literal => {},
            .macro => |m| if (m.what == .query) {
                for (m.what.query.literals) |l| try add(g, f, l.target.label, .dep);
            } else if (m.what.dependency()) |d| try add(g, f, d.target.label, d.kind),
        },
        .list => |xs| for (xs) |x| try collect(g, found, r, groups.item(ty), x),
        .tuple => |xs| for (xs, 0..) |x, i| try collect(g, found, r, groups.element(ty, i), x),
        .dict => |es| for (es) |e| {
            try collect(g, found, r, groups.entry(ty, false), e.key);
            try collect(g, found, r, groups.entry(ty, true), e.value);
        },
        .one_of => |x| try collect(g, found, r, groups.choice(ty, x.index), x.value.*),
        else => {},
    }
}

/// Adds the dependency `l` of the kind `kind` to `f` when it is an `exec_dep` or a `toolchain_dep`, once its target's rule is read and
/// fits.
fn add(g: *Graph, f: *Found, l: labels.Label, kind: attrs.types.DepKind) Error!void {
    const n = try g.node(l);
    const text = n.text;
    const is_toolchain = n.rule.kind == .toolchain;
    switch (kind) {
        .dep => if (is_toolchain) return notToolchainDep(g, text),
        .exec_dep => {
            if (is_toolchain) return notToolchainDep(g, text);
            try f.exec_deps.append(g.a, .{ .target = l, .node = n });
        },
        .toolchain_dep => {
            if (!is_toolchain) return g.refuse("Target `{s}` was used as a toolchain_dep, but is not a toolchain rule", &.{text});
            try f.toolchain_deps.append(g.a, .{ .target = l, .node = n });
        },
    }
}

fn notToolchainDep(g: *Graph, text: []const u8) Error {
    return g.refuse("Target `{s}` was used not as a toolchain_dep, but is a toolchain rule", &.{text});
}
