//! A target node of a package as the node a uquery reads (`query.Node`, Buck2's `TargetNode` as its query sees it, app/buck2_node/src/
//! query/unconfigured.rs and nodes/unconfigured.rs at the commit engine/query/query.zig names). Nothing is configured: a `select()` is
//! kept with every branch.
//!
//! - The rule type is the rule's name (`buck.type`, which `kind()` matches): the global the rule was assigned to.
//! - The dependencies are those `buck.deps` prints (engine/rule's `json.collect`): the `dep`s and source labels, then the transition,
//!   execution, toolchain and plugin dependencies (the target of an `attrs.configured_dep` a `dep`, its platform not one), each in the order first met over every attribute (defaults included) and every branch
//!   of a select. `target_deps` are the `dep`s and transition dependencies, `exec_deps` and `toolchain_deps` their kinds.
//! - The configuration dependencies (`buck.configuration_deps`) are, in the rule's order of attributes, the labels of the configuration
//!   attributes (`default_target_platform`, `target_compatible_with`, `compatible_with`, `exec_compatible_with`, `incoming_transition`)
//!   and the condition of each branch of a select, a select that is a value of a dict too (`lang_compiler_flags` of a `cxx_library`), and
//!   the platform of each `attrs.configured_dep` value of any attribute, each once in the order first met (Buck2's `CoercedDepsCollector`).
//! - The tests are the targets of the `tests` attribute; the inputs the source files `buck.inputs` prints.
//! - The tree modifiers are the package's configuration modifiers (`set_modifiers` of its package files), null when it has none.
//! - The attributes are every attribute of the rule, defaults included, in the rule's order, each as engine/cquery's nodes.zig reads a
//!   value.

const std = @import("std");
const labels = @import("labels");
const attrs = @import("attrs");
const rule = @import("rule");
const query = @import("query");
const nodes = @import("nodes.zig");
const graph = query.graph;
const Allocator = std.mem.Allocator;
const Id = graph.Id;
const NodeValue = attrs.NodeValue;

/// The implicit attributes whose labels are configuration dependencies (engine/rule's spec.zig).
const configuration_attrs = [_][]const u8{ "default_target_platform", "target_compatible_with", "compatible_with", "exec_compatible_with", "incoming_transition" };

/// The node of `n`, a target of `p`, allocated from `a`.
pub fn convert(a: Allocator, p: *const rule.Package, n: *const rule.Node) Allocator.Error!graph.Node {
    const walk = try rule.json.collect(a, n);
    const b = walk.deps;
    var config: Config = .{ .a = a };
    var tests: std.ArrayList(Id) = .empty;
    const out = try a.alloc(graph.Attr, n.rule.spec.len);
    for (n.rule.spec, out, 0..) |e, *o, i| {
        const v = n.value(i);
        o.* = .{ .name = e.name, .value = try nodes.value(a, v) };
        try config.walk(v, isConfigurationAttr(e.name));
        if (std.mem.eql(u8, e.name, "tests")) try testsOf(a, &tests, v);
    }
    return .{
        .label = n.label,
        .rule_type = n.rule.name.?,
        .buildfile = @tagName(n.rule.host.rules.build_file_name),
        .deps = try ids(a, &.{ b[0], b[1], b[2], b[3], b[4] }),
        .target_deps = try ids(a, &.{ b[0], b[1] }),
        .exec_deps = try ids(a, &.{b[2]}),
        .toolchain_deps = try ids(a, &.{b[3]}),
        .configuration_deps = config.out.values(),
        .tests = tests.items,
        .inputs = walk.inputs.items,
        .tree_modifiers = try modifiers(a, p),
        .attrs = out,
    };
}

fn isConfigurationAttr(name: []const u8) bool {
    for (configuration_attrs) |c| {
        if (std.mem.eql(u8, c, name)) return true;
    }
    return false;
}

/// The targets of `buckets`, one after the other, as ids.
fn ids(a: Allocator, buckets: []const std.StringArrayHashMapUnmanaged(labels.Label)) Allocator.Error![]const Id {
    var out: std.ArrayList(Id) = .empty;
    for (buckets) |bucket| {
        for (bucket.values()) |l| try out.append(a, .{ .label = l });
    }
    return out.items;
}

/// The configuration dependencies met so far, by the text of each, in the order first met.
const Config = struct {
    a: Allocator,
    out: std.StringArrayHashMapUnmanaged(Id) = .empty,

    /// Adds the conditions of the selects in `v` and, when `labels_count` (`v` is the value of a configuration attribute), its labels.
    fn walk(c: *Config, v: NodeValue, labels_count: bool) Allocator.Error!void {
        switch (v) {
            .label => |l| if (labels_count) try c.out.put(c.a, l.text, .{ .label = l.label }),
            // The platform of a configured dependency, of any attribute (Buck2's `ConfiguredDepPlatform`).
            .configured_dep => |d| try c.out.put(c.a, d.platform.text, .{ .label = d.platform.label }),
            .list, .tuple, .concat => |xs| for (xs) |x| try c.walk(x, labels_count),
            .one_of => |o| try c.walk(o.value.*, labels_count),
            // The values alone: a key is never a select (a select has no hash, engine/select's `selector_kind`), and no configuration
            // attribute is a dict, so a key adds nothing.
            .dict => |es| for (es) |e| try c.walk(e.value, labels_count),
            .select => |s| {
                for (s.branches) |br| {
                    try c.out.put(c.a, br.condition, .{ .label = canonical(br.condition) });
                    try c.walk(br.value, labels_count);
                }
                if (s.default) |d| try c.walk(d.*, labels_count);
            },
            else => {},
        }
    }
};

/// The label whose canonical text (`cell//package:name`) is `text`. A select's condition is always that text: engine/attrs resolves it
/// where the value is read (node_value.zig's `Select`), so both separators are there.
fn canonical(text: []const u8) labels.Label {
    const slashes = std.mem.indexOf(u8, text, "//").?;
    const colon = std.mem.lastIndexOfScalar(u8, text, ':').?;
    return .{ .cell = text[0..slashes], .package = text[slashes + 2 .. colon], .name = text[colon + 1 ..] };
}

/// The targets `v`, the value of a `tests` attribute, names.
fn testsOf(a: Allocator, out: *std.ArrayList(Id), v: NodeValue) Allocator.Error!void {
    switch (v) {
        .label => |l| try out.append(a, .{ .label = .{ .cell = l.label.cell, .package = l.label.package, .name = l.label.name } }),
        .list => |xs| for (xs) |x| try testsOf(a, out, x),
        else => {},
    }
}

/// The configuration modifiers of `p`'s package files as a query value (null when they set none): a string as itself, a list member by
/// member, any other value as its type's name (Buck2's modifiers are a list of labels' texts).
fn modifiers(a: Allocator, p: *const rule.Package) Allocator.Error!?graph.Value {
    return try modifierValue(a, p.super.get(rule.package_file.modifiers_key) orelse return null);
}

fn modifierValue(a: Allocator, v: anytype) Allocator.Error!graph.Value {
    switch (v) {
        .string => |text| return .{ .string = text },
        .list => |l| {
            const items = l.items.items;
            const out = try a.alloc(graph.Value, items.len);
            for (items, out) |x, *o| o.* = try modifierValue(a, x);
            return .{ .list = out };
        },
        else => return .{ .string = v.typeName() },
    }
}
