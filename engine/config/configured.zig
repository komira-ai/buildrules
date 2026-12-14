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
//!    for `cfg` with the target's execution platform. A `toolchain_dep` naming a target whose rule is not a toolchain rule
//!    (`is_toolchain_rule = True`) is refused, ``Target `<label>` was used as a toolchain_dep, but is not a toolchain rule``; an
//!    `attrs.dep` or an `attrs.exec_dep` naming one whose rule is, ``Target `<label>` was used not as a toolchain_dep, but is a toolchain
//!    rule``;
//! 3. its execution platform (below), when it has an `exec_dep` or a `toolchain_dep`, or its rule is a toolchain rule;
//! 4. each dependency configured: one that is incompatible makes the target incompatible, the dependency's reason its cause.
//!
//! The configured values hold each dependency as its configured label, `cell//pkg:name (cfg)` (with its sub-target, if it names one), as
//! `buck2 cquery -a` prints a dependency; a toolchain's is printed without its execution configuration.
//!
//! **The execution platform** of a target is the first of RULES.toml's `execution_platforms` (platform.zig, in its order) for which each
//! of these holds, checked in this order:
//!
//! - each key of the target's `exec_compatible_with` matches the platform's configuration (as a select key matches one), else
//!   ``exec_compatible_with requires `<key>` but it was not satisfied``, the first key that does not;
//! - each toolchain dependency, configured for `cfg`: each key of its own `exec_compatible_with` matches the platform (the same words),
//!   and, built with this platform, it is compatible (else its reason); a toolchain's own `toolchain_dep` takes the platform it is
//!   given, its keys not checked against it;
//! - each `exec_dep`, configured for the platform's configuration, is compatible (else its reason).
//!
//! The first platform that holds is taken, and no later platform is tried: a later platform's toolchains and `exec_dep`s are never
//! configured (Buck2's test_toolchain_overconfiguration: a toolchain configured for every platform, or for the target's own
//! configuration, can reach the target again and report a cycle that is not there). A platform listed twice (RULES.toml names one target
//! by two names) is tried twice, and gives the same answer each time. A toolchain asked for as a `toolchain_dep` takes the execution
//! platform of the target that asks: its configured label is `cell//pkg:name (cfg) (exec cfg)`, and that is its key.
//!
//! When no platform holds, a target with an `exec_dep` or a `toolchain_dep` is refused, each platform named with why it was skipped:
//!
//!     No compatible execution platform for `<configured label>`:
//!       Skipped <platform's target>
//!         <reason, each further line indented as much>
//!
//! (Buck2 says the first line, `buck2 audit execution-platform-resolution` the others; with no execution platform in RULES.toml the
//! first line ends `: RULES.toml lists no execution_platforms`.) A target with neither needs no platform and is not refused (Buck2
//! leaves it on `<unspecified_exec>`); a toolchain asked for alone, with neither, is `cell//pkg:name (cfg) (<unspecified_exec>)`.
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
const Graph = graph.Graph;
const Error = graph.Error;
const NodeValue = attrs.NodeValue;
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

/// The targets of one graph configured so far, each once per key.
pub const Targets = struct {
    g: *Graph,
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
        // Each caller has read the node already (`requested` was given it, `Found.collect` read each dependency's): its package is
        // held and has the target.
        const n = ts.g.node(bare) catch unreachable;
        const o = try ts.compute(n, cfg, exec);
        try ts.done.put(a, key, o);
        return o;
    }

    fn cycle(ts: *Targets, from: usize) Error {
        var out: std.Io.Writer.Allocating = .init(ts.g.a);
        const w = &out.writer;
        w.writeAll("Configured target cycle detected (`->` means \"depends on\"):") catch return error.OutOfMemory;
        for (ts.stack.items[from..]) |k| w.print("\n  {s} ->", .{k}) catch return error.OutOfMemory;
        w.print("\n  {s}", .{ts.stack.items[from]}) catch return error.OutOfMemory;
        return ts.g.refuse("{s}", &.{out.written()});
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
        var found: Found = .{};
        for (c.values) |v| try found.collect(g, v);
        const toolchain = n.rule.kind == .toolchain;
        const needs = found.exec_deps.items.len + found.toolchain_deps.items.len != 0;
        const chosen = exec orelse if (needs or toolchain) try ts.execution(c, cfg, &found, needs) else null;
        var deps: std.ArrayList(*const Node) = .empty;
        const values = try a.alloc(NodeValue, c.values.len);
        for (c.values, values) |v, *o| switch (try ts.rewrite(v, cfg, chosen, &deps)) {
            .value => |x| o.* = x,
            .incompatible => |r| return incompatible(a, own, .{ .dependency = r }),
        };
        const node = try a.create(Node);
        node.* = .{ .label = own, .node = n, .values = values, .execution = chosen, .deps = deps.items };
        if (toolchain) node.label.exec = if (chosen) |e| e.configuration.name() else data.Configuration.name(&unspecified_exec);
        return .{ .node = node };
    }

    /// The execution platform of the target `c` configured for `cfg` (the file comment): the first that holds; when none does, refused
    /// if the target `needs` one, else null.
    fn execution(ts: *Targets, c: resolve.Configured, cfg: *const data.Configuration, found: *const Found, needs: bool) Error!?*const platform.Execution {
        const a = ts.g.a;
        const all = ts.platforms orelse try platform.executionPlatforms(ts.g);
        ts.platforms = all;
        var out: std.Io.Writer.Allocating = .init(a);
        const w = &out.writer;
        for (all) |*p| {
            const why = (try ts.skip(c, cfg, found, p)) orelse return p;
            w.print("\n  Skipped {s}\n    {s}", .{ try p.target.text(a), try indent(a, why, "    ") }) catch return error.OutOfMemory;
        }
        if (!needs) return null;
        const target = try c.label.text(a);
        if (all.len == 0) return ts.g.refuse("No compatible execution platform for `{s}`: RULES.toml lists no execution_platforms", &.{target});
        return ts.g.refuse("No compatible execution platform for `{s}`:{s}", &.{ target, out.written() });
    }

    /// Why the platform `p` cannot run the target `c` configured for `cfg`, or null when it can.
    fn skip(ts: *Targets, c: resolve.Configured, cfg: *const data.Configuration, found: *const Found, p: *const platform.Execution) Error!?[]const u8 {
        const g = ts.g;
        const a = g.a;
        if (try unmatched(g, c.get("exec_compatible_with").?, p)) |k| return try requires(a, k);
        for (found.toolchain_deps.items) |d| {
            // A toolchain incompatible with `cfg` has no `exec_compatible_with` to read: its configuring below gives its reason.
            switch (try resolve.configure(g, d.node, cfg)) {
                .configured => |t| if (try unmatched(g, t.get("exec_compatible_with").?, p)) |k| return try requires(a, k),
                .incompatible => {},
            }
            switch (try ts.configure(d.dep.target.label, cfg, p)) {
                .node => {},
                .incompatible => |r| return try r.text(a),
            }
        }
        for (found.exec_deps.items) |d| switch (try ts.configure(d.dep.target.label, &p.configuration, null)) {
            .node => {},
            .incompatible => |r| return try r.text(a),
        };
        return null;
    }

    /// `v` with each dependency in it configured (the file comment says for which configuration) and holding its configured label, or
    /// the reason of the first dependency that is incompatible. Each dependency configured is added to `deps`, once.
    fn rewrite(ts: *Targets, v: NodeValue, cfg: *const data.Configuration, exec: ?*const platform.Execution, deps: *std.ArrayList(*const Node)) Error!Rewritten {
        const a = ts.g.a;
        switch (v) {
            .dep => |d| {
                // An exec_dep or a toolchain_dep makes the target need an execution platform: `compute` found one or refused.
                const o = switch (d.kind) {
                    .dep => try ts.configure(d.target.label, cfg, null),
                    .exec_dep => try ts.configure(d.target.label, &exec.?.configuration, null),
                    .toolchain_dep => try ts.configure(d.target.label, cfg, exec.?),
                };
                const node = switch (o) {
                    .node => |x| x,
                    .incompatible => |r| return .{ .incompatible = r },
                };
                for (deps.items) |x| {
                    if (x == node) break;
                } else try deps.append(a, node);
                const held = try a.create(Dep);
                held.* = .{ .target = .{ .label = d.target.label, .text = try (labels.ConfiguredLabel{ .label = d.target.label, .cfg = node.label.cfg }).text(a) }, .kind = d.kind, .providers = d.providers };
                return .{ .value = .{ .dep = held } };
            },
            .list, .tuple => |xs| {
                const out = try a.alloc(NodeValue, xs.len);
                for (xs, out) |x, *o| switch (try ts.rewrite(x, cfg, exec, deps)) {
                    .value => |y| o.* = y,
                    .incompatible => |r| return .{ .incompatible = r },
                };
                return .{ .value = if (v == .list) .{ .list = out } else .{ .tuple = out } };
            },
            .dict => |es| {
                const out = try a.alloc(attrs.node_value.Entry, es.len);
                for (es, out) |e, *o| {
                    const k = switch (try ts.rewrite(e.key, cfg, exec, deps)) {
                        .value => |y| y,
                        .incompatible => |r| return .{ .incompatible = r },
                    };
                    switch (try ts.rewrite(e.value, cfg, exec, deps)) {
                        .value => |y| o.* = .{ .key = k, .value = y },
                        .incompatible => |r| return .{ .incompatible = r },
                    }
                }
                return .{ .value = .{ .dict = out } };
            },
            .one_of => |x| {
                const inner = switch (try ts.rewrite(x.value.*, cfg, exec, deps)) {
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

const Rewritten = union(enum) {
    value: NodeValue,
    incompatible: *const Reason,
};

/// Buck2's `<unspecified_exec>`: the execution configuration of a toolchain that has no execution platform.
const unspecified_exec: data.Configuration = .{ .builtin = .unspecified_exec };

fn incompatible(a: Allocator, target: labels.ConfiguredLabel, cause: Reason.Cause) Allocator.Error!Outcome {
    const r = try a.create(Reason);
    r.* = .{ .target = target, .cause = cause };
    return .{ .incompatible = r };
}

/// The first key of `keys` (an `exec_compatible_with` value: a list of labels) that the configuration of `p` does not match, or null.
fn unmatched(g: *Graph, keys: NodeValue, p: *const platform.Execution) Error!?labels.Label {
    for (keys.list) |k| {
        if (!try resolve.matches(g, &p.configuration, try rules.keyOf(g, k.label.label))) return k.label.label;
    }
    return null;
}

fn requires(a: Allocator, key: labels.Label) Allocator.Error![]const u8 {
    return std.mem.concat(a, u8, &.{ "exec_compatible_with requires `", try key.text(a), "` but it was not satisfied" });
}

/// The `exec_dep`s and `toolchain_dep`s of a target's resolved values, each with its target's node.
const Found = struct {
    exec_deps: std.ArrayList(Item) = .empty,
    toolchain_deps: std.ArrayList(Item) = .empty,

    const Item = struct { dep: *const Dep, node: *const rule.Node };

    /// Adds each `exec_dep` and `toolchain_dep` of `v`; refuses a dependency whose kind does not fit its target's rule (the file
    /// comment).
    fn collect(f: *Found, g: *Graph, v: NodeValue) Error!void {
        switch (v) {
            .dep => |d| {
                const n = try g.node(d.target.label);
                const text = n.text;
                const is_toolchain = n.rule.kind == .toolchain;
                switch (d.kind) {
                    .dep => if (is_toolchain) return notToolchainDep(g, text),
                    .exec_dep => {
                        if (is_toolchain) return notToolchainDep(g, text);
                        try f.exec_deps.append(g.a, .{ .dep = d, .node = n });
                    },
                    .toolchain_dep => {
                        if (!is_toolchain) return g.refuse("Target `{s}` was used as a toolchain_dep, but is not a toolchain rule", &.{text});
                        try f.toolchain_deps.append(g.a, .{ .dep = d, .node = n });
                    },
                }
            },
            .list, .tuple => |xs| for (xs) |x| try f.collect(g, x),
            .dict => |es| for (es) |e| {
                try f.collect(g, e.key);
                try f.collect(g, e.value);
            },
            .one_of => |x| try f.collect(g, x.value.*),
            else => {},
        }
    }
};

fn notToolchainDep(g: *Graph, text: []const u8) Error {
    return g.refuse("Target `{s}` was used not as a toolchain_dep, but is a toolchain rule", &.{text});
}
