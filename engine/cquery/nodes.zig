//! A configured target as the node a query reads (`query.Node`, Buck2's `ConfiguredTargetNode` as its query sees it, app/buck2_node/src/
//! query/configured.rs at the commit engine/query/query.zig names).
//!
//! - The identity is the configured label (`idOf`): the target, its configuration and, for a toolchain, its execution configuration.
//! - The rule type is the rule's file and name as `buck.type` prints it (`cell//path.bzl:name`, `@<cell of the target>` after the file when
//!   the cells differ); a forward node's is `forward`, which `kind(forward, ...)` finds.
//! - The dependencies are in Buck2's order: those met as `dep`s in the order first met, then the toolchain dependencies, then the exec
//!   dependencies. `target_deps`, `toolchain_deps` and `configuration_deps` are the dependencies that are not exec dependencies whose
//!   rule is a normal, a toolchain or a configuration rule (`rule_kind()`), `exec_deps` the exec dependencies.
//! - The attributes are the configured values, in the rule's order, each as `query.Value` reads it: a select is already resolved, a
//!   dependency, a label and a plugin dependency are their configured label's text, a source file `cell//package/path`, an `attrs.arg`
//!   and an `attrs.query` their text. A forward node has the attribute `actual` alone, the configured label of the target it stands for.
//! - The tests are the targets of the `tests` attribute, in the node's own configuration; the inputs the source files of its attributes
//!   (a directory's files each), those of a `$(source ...)` macro too.
//! - The execution platform is that of its default execution group; a node whose rule declares named execution groups has the
//!   platform of each (`buck.exec_group_platforms`, `<NONE>` for a group with none: engine/config's `Node.groups`).

const std = @import("std");
const labels = @import("labels");
const attrs = @import("attrs");
const config = @import("config");
const query = @import("query");
const tree = @import("tree");
const configured = config.configured;
const graph = query.graph;
const Allocator = std.mem.Allocator;
const Id = graph.Id;
const NodeValue = attrs.NodeValue;

/// The identity of `c`.
pub fn idOf(c: *const configured.Node) Id {
    return .{ .label = c.label.label, .cfg = c.label.cfg, .exec = c.label.exec };
}

/// The node of `c`, allocated from `a`.
pub fn convert(a: Allocator, c: *const configured.Node) Allocator.Error!graph.Node {
    const deps = try depLists(a, c);
    var tests: std.ArrayList(Id) = .empty;
    for (c.node.rule.spec, c.values) |e, v| {
        if (std.mem.eql(u8, e.name, "tests")) try testsOf(a, &tests, v, c.label.cfg);
    }
    var inputs: std.ArrayList(labels.CellPath) = .empty;
    for (c.values) |v| try inputsOf(a, &inputs, v);
    return .{
        .label = c.label.label,
        .cfg = c.label.cfg,
        .exec = c.label.exec,
        .rule_type = try ruleType(a, c),
        .buildfile = @tagName(c.node.rule.host.rules.build_file_name),
        .deps = deps.all,
        .target_deps = deps.target,
        .exec_deps = deps.exec,
        .toolchain_deps = deps.toolchain,
        .configuration_deps = deps.configuration,
        .tests = tests.items,
        .inputs = inputs.items,
        .execution_platform = if (c.execution) |e| try e.target.text(a) else null,
        .exec_group_platforms = try groupPlatforms(a, c),
        .attrs = try attributes(a, c),
    };
}

/// `buck.exec_group_platforms`: the platform of each named execution group of `c`, in its rule's order; null when it has none.
fn groupPlatforms(a: Allocator, c: *const configured.Node) Allocator.Error!?[]const graph.GroupPlatform {
    if (c.groups.len == 0) return null;
    const out = try a.alloc(graph.GroupPlatform, c.groups.len);
    for (c.groups, out) |g, *o| o.* = .{ .group = g.id.name, .platform = if (g.execution) |e| try e.target.text(a) else null };
    return out;
}

fn ruleType(a: Allocator, c: *const configured.Node) Allocator.Error![]const u8 {
    if (c.forward != null) return "forward";
    const r = c.node.rule;
    if (std.mem.eql(u8, r.cell(), c.label.label.cell)) return std.mem.concat(a, u8, &.{ r.path, ":", r.name.? });
    return std.mem.concat(a, u8, &.{ r.path, "@", c.label.label.cell, ":", r.name.? });
}

const Lists = struct {
    all: []const Id,
    target: []const Id,
    exec: []const Id,
    toolchain: []const Id,
    configuration: []const Id,
};

/// The dependencies of `c` in Buck2's order and by kind (the file comment).
fn depLists(a: Allocator, c: *const configured.Node) Allocator.Error!Lists {
    var all: std.ArrayList(Id) = .empty;
    var target: std.ArrayList(Id) = .empty;
    var exec: std.ArrayList(Id) = .empty;
    var toolchain: std.ArrayList(Id) = .empty;
    var configuration: std.ArrayList(Id) = .empty;
    for ([_]attrs.types.DepKind{ .dep, .toolchain_dep, .exec_dep }) |kind| {
        for (c.deps, c.dep_kinds) |d, k| {
            if (k != kind) continue;
            const id = idOf(d);
            try all.append(a, id);
            if (kind == .exec_dep) {
                try exec.append(a, id);
                continue;
            }
            switch (d.node.rule.kind) {
                .normal => try target.append(a, id),
                .toolchain => try toolchain.append(a, id),
                .configuration => try configuration.append(a, id),
            }
        }
    }
    return .{ .all = all.items, .target = target.items, .exec = exec.items, .toolchain = toolchain.items, .configuration = configuration.items };
}

/// The targets `v`, the value of a `tests` attribute, names, each in the configuration `cfg`.
fn testsOf(a: Allocator, out: *std.ArrayList(Id), v: NodeValue, cfg: labels.Configuration) Allocator.Error!void {
    switch (v) {
        .label => |l| try out.append(a, bare(l.label, cfg)),
        .list => |xs| for (xs) |x| try testsOf(a, out, x, cfg),
        else => {},
    }
}

fn bare(l: labels.Label, cfg: labels.Configuration) Id {
    return .{ .label = .{ .cell = l.cell, .package = l.package, .name = l.name }, .cfg = cfg };
}

/// Adds the source files `v` names to `out`.
fn inputsOf(a: Allocator, out: *std.ArrayList(labels.CellPath), v: NodeValue) Allocator.Error!void {
    switch (v) {
        .source_file => |s| try sourceFile(a, out, s),
        .arg => |x| for (x.parts) |p| switch (p) {
            .literal => {},
            .macro => |m| if (m.what == .source) try sourceFile(a, out, m.what.source),
        },
        .list, .tuple, .concat => |xs| for (xs) |x| try inputsOf(a, out, x),
        .dict => |es| for (es) |e| {
            try inputsOf(a, out, e.key);
            try inputsOf(a, out, e.value);
        },
        .one_of => |o| try inputsOf(a, out, o.value.*),
        else => {},
    }
}

fn sourceFile(a: Allocator, out: *std.ArrayList(labels.CellPath), s: *const attrs.node_value.SourceFile) Allocator.Error!void {
    for (s.files orelse &.{s.path}) |f| try out.append(a, .{ .cell = s.package.cell, .path = try tree.join(a, s.package.path, f) });
}


fn attributes(a: Allocator, c: *const configured.Node) Allocator.Error![]const graph.Attr {
    // A forward node has the attribute `actual` alone, the configured label of the target it stands for (`attrs`, `get` and `attr_matches`
    // of app/buck2_node/src/nodes/configured.rs at the commit engine/query/query.zig names): the attributes of the target are its own.
    if (c.forward) |actual| {
        const out = try a.alloc(graph.Attr, 1);
        out[0] = .{ .name = "actual", .value = .{ .text = try actual.label.text(a) } };
        return out;
    }
    const out = try a.alloc(graph.Attr, c.values.len);
    for (c.node.rule.spec, c.values, out) |e, v, *o| o.* = .{ .name = e.name, .value = try value(a, v) };
    return out;
}

/// `v` as the value a query reads (the file comment).
pub fn value(a: Allocator, v: NodeValue) Allocator.Error!graph.Value {
    switch (v) {
        .none => return .none,
        .bool => |b| return .{ .bool = b },
        .int => |i| return .{ .int = i },
        .string, .enum_variant => |s| return .{ .string = s },
        .list => |xs| return .{ .list = try values(a, xs) },
        .tuple => |xs| return .{ .tuple = try values(a, xs) },
        .concat => |xs| return .{ .concat = try values(a, xs) },
        .dict => |es| {
            const out = try a.alloc(graph.Entry, es.len);
            for (es, out) |e, *o| o.* = .{ .key = try value(a, e.key), .value = try value(a, e.value) };
            return .{ .dict = out };
        },
        .one_of => |o| return value(a, o.value.*),
        .select => |s| {
            const entries = try a.alloc(graph.Condition, s.branches.len);
            for (s.branches, entries) |b, *o| o.* = .{ .key = b.condition, .value = try value(a, b.value) };
            var default: ?*const graph.Value = null;
            if (s.default) |d| {
                const held = try a.create(graph.Value);
                held.* = try value(a, d.*);
                default = held;
            }
            return .{ .select = .{ .entries = entries, .default = default } };
        },
        .select_fail => |m| return .{ .select_fail = m },
        .select_incompatible => |m| return .{ .select_incompatible = m },
        .dep => |d| return .{ .text = d.target.text },
        .transition_dep => |d| return .{ .text = d.target.text },
        // Unconfigured (a uquery's node), the pair of its target and its platform; configured, it is a `dep` (engine/config).
        .configured_dep => |d| {
            const pair = try a.alloc(graph.Value, 2);
            pair[0] = .{ .text = d.target.text };
            pair[1] = .{ .text = d.platform.text };
            return .{ .tuple = pair };
        },
        .label, .source_label, .plugin_dep => |l| return .{ .text = l.text },
        // As Buck2 displays a source, its package then its path: `root//pkg/a.c`, and `root///a.c` in the root package.
        .source_file => |s| return .{ .text = try std.fmt.allocPrint(a, "{s}//{s}/{s}", .{ s.package.cell, s.package.path, s.path }) },
        .arg => |x| return .{ .text = x.text },
        .query => |q| return .{ .text = q.text },
    }
}

fn values(a: Allocator, xs: []const NodeValue) Allocator.Error![]const graph.Value {
    const out = try a.alloc(graph.Value, xs.len);
    for (xs, out) |x, *o| o.* = try value(a, x);
    return out;
}
