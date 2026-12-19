//! What the query language reads: a graph of target nodes behind `GraphView`, and the `Failure` a query fails with (re-exported from
//! query_syntax).
//!
//! A `Node` holds what Buck2's `TargetNode` gives its query (app/buck2_node/src/query/unconfigured.rs at the commit query.zig names): the
//! label, the rule type, the build file, the dependencies by kind, the tests, the input files and the attributes. An attribute's value is
//! a `Value`, the shapes of Buck2's `CoercedAttr` that the query matches, prints and serializes, each as Buck2 does.
//!
//! A node is named by its `Id`: its label alone in a graph of targets (uquery), its label with its configuration, and the execution
//! configuration of a toolchain, in a configured graph (cquery, `ConfiguredTargetNode` of app/buck2_node/src/nodes/configured.rs at commit 5b3b13d3eacefe325bf971369197e33c5f4b3968). The
//! dependency lists of a node, the sets of a query and the lines of its output all read `Id`s, and print an `Id`'s `text`. A configured
//! node also holds what Buck2's configured special attributes read: its execution platform, its plugins and its execution groups.
//!
//! `GraphView` is the interface the evaluator reads a graph through: `node`, `deps`, `rdeps`, `owner` and `byPattern`. memory.zig is an
//! implementation over nodes held in memory; stored_graph.zig is another, which reads the same five answers from the build graph tables of
//! an object store.

const std = @import("std");
const labels = @import("labels");
const failure_mod = @import("query_syntax").failure;
const Allocator = std.mem.Allocator;
const Label = labels.Label;
const CellPath = labels.CellPath;

/// The identity of a node: its target, and for a configured node its configuration and, for a toolchain dependency, the execution
/// configuration. `cfg` null names a node of an unconfigured graph, whose text is the label's.
pub const Id = struct {
    label: Label,
    cfg: ?labels.Configuration = null,
    exec: ?labels.Configuration = null,

    /// `cell//pkg:name` when `cfg` is null, else `cell//pkg:name (cfg)` and, with `exec`, `cell//pkg:name (cfg) (exec)`, Buck2's
    /// display of the configured target label (`labels.ConfiguredLabel`).
    pub fn text(self: Id, a: Allocator) Allocator.Error![]const u8 {
        const cfg = self.cfg orelse return self.label.text(a);
        return (labels.ConfiguredLabel{ .label = self.label, .cfg = cfg, .exec = self.exec }).text(a);
    }

    pub fn eql(self: Id, other: Id) bool {
        return self.label.eql(other.label) and configEql(self.cfg, other.cfg) and configEql(self.exec, other.exec);
    }
};

fn configEql(x: ?labels.Configuration, y: ?labels.Configuration) bool {
    const l = x orelse return y == null;
    const r = y orelse return false;
    if (!std.mem.eql(u8, l.name, r.name)) return false;
    const lh = l.hash orelse return r.hash == null;
    const rh = r.hash orelse return false;
    return std.mem.eql(u8, lh, rh);
}

/// One key and value of a dict.
pub const Entry = struct { key: Value, value: Value };

/// One condition of a select (the label of a config setting) and its value.
pub const Condition = struct { key: []const u8, value: Value };

/// A `select()`: its conditions in order, then its `DEFAULT` when it has one.
pub const Select = struct {
    entries: []const Condition,
    default: ?*const Value = null,
};

/// The value of an attribute, in the shapes of Buck2's `CoercedAttr` (coerced_attr.rs). Each shape matches a filter, prints and
/// serializes as the `CoercedAttr` it stands for: `string` as `String` and `EnumVariant`; `text` as every value Buck2 prints as a quoted
/// string whatever the printing options (`Dep`, `Label`, `SourceLabel`, `ConfigurationDep`, `PluginDep`, `SplitTransitionDep`, `Arg`,
/// `Query`, `SourceFile`); the others as their namesakes.
pub const Value = union(enum) {
    none,
    bool: bool,
    int: i64,
    /// A string literal: printed quoted, or bare where Buck2 leaves quotes out (the attributes of a dot node).
    string: []const u8,
    /// A label, a source path, a command argument or a query: always printed quoted; the text a filter matches.
    text: []const u8,
    list: []const Value,
    tuple: []const Value,
    dict: []const Entry,
    select: Select,
    /// Values joined by `+`.
    concat: []const Value,
    select_fail: []const u8,
    select_incompatible: []const u8,
};

/// An attribute of a target: its name and its value (the default when the build file did not set it).
pub const Attr = struct {
    name: []const u8,
    value: Value,
};

/// The plugins of one kind a configured node holds (`buck.plugins`): their targets, unconfigured as Buck2 prints them.
pub const PluginList = struct { kind: []const u8, targets: []const Label };

/// The execution platform of one named execution group of a configured node (`buck.exec_group_platforms`); null for none, which
/// Buck2 prints `<NONE>`.
pub const GroupPlatform = struct { group: []const u8, platform: ?[]const u8 = null };

/// A target node, Buck2's `TargetNode` as its query sees it, or for a configured graph Buck2's `ConfiguredTargetNode`.
pub const Node = struct {
    /// The target; its `sub` is empty.
    label: Label,
    /// The configuration of a configured node, null for an unconfigured one.
    cfg: ?labels.Configuration = null,
    /// The execution configuration of a configured toolchain node, null otherwise.
    exec: ?labels.Configuration = null,
    /// The rule's name, `buck.type`.
    rule_type: []const u8,
    /// The name of the package's build file (`BUCK`); the file is the package's directory and this name.
    buildfile: []const u8,
    /// Every dependency the query follows, Buck2's `TargetNode::deps`: the target dependencies, then the transition, execution, toolchain
    /// and plugin dependencies. `buck.deps`.
    deps: []const Id = &.{},
    /// The dependencies `target_deps()` follows: the target dependencies alone.
    target_deps: []const Id = &.{},
    /// The dependencies `exec_deps()` follows.
    exec_deps: []const Id = &.{},
    /// The dependencies `toolchain_deps()` follows.
    toolchain_deps: []const Id = &.{},
    /// Whether `target_deps`, `exec_deps` and `toolchain_deps` are known: false for a graph whose producer does not tell the kinds of
    /// dependencies apart (Buck2's uquery output names `buck.deps` alone), where `target_deps()`, `exec_deps()` and `toolchain_deps()` are
    /// refused by name rather than answered empty.
    dep_kinds: bool = true,
    /// The conditions of its selects and its platform, `buck.configuration_deps`, which `configuration_deps()` follows.
    configuration_deps: []const Id = &.{},
    /// The targets its `tests` attribute names, which `testsof` answers.
    tests: []const Id = &.{},
    /// The files its attributes name as sources, which `inputs` answers and `owner` looks up.
    inputs: []const CellPath = &.{},
    /// `buck.oncall`: the oncall of its package, or null.
    oncall: ?[]const u8 = null,
    /// `buck.tree_modifiers`: the modifiers of its package, or null.
    tree_modifiers: ?Value = null,
    /// `buck.execution_platform` of a configured node: the id of its execution platform; null when it has none (`<NONE>`).
    execution_platform: ?[]const u8 = null,
    /// `buck.plugins` of a configured node: its plugins by kind.
    plugins: []const PluginList = &.{},
    /// `buck.exec_group_platforms` of a configured node: the platform of each execution group, null for a node with no groups.
    exec_group_platforms: ?[]const GroupPlatform = null,
    /// Every attribute of its rule, the defaults included, in the rule's order (`AttrInspectOptions::All`).
    attrs: []const Attr = &.{},

    /// The identity of this node.
    pub fn id(self: *const Node) Id {
        return .{ .label = self.label, .cfg = self.cfg, .exec = self.exec };
    }

    /// The attribute named `name`, or null.
    pub fn attr(self: *const Node, name: []const u8) ?Value {
        for (self.attrs) |a| {
            if (std.mem.eql(u8, a.name, name)) return a.value;
        }
        return null;
    }
};

/// The special attributes Buck2 gives every target (app/buck2_node/src/nodes.rs), in the order Buck2 lists them.
pub const special_attrs = [_][]const u8{ "buck.type", "buck.configuration_deps", "buck.deps", "buck.package", "buck.oncall", "buck.tree_modifiers" };

/// The special attributes of a configured node, in the order of `ConfiguredTargetNodeRef::special_attrs` (app/buck2_node/src/nodes/
/// configured.rs): `buck.exec_group_platforms` follows them for a node that has execution groups.
pub const configured_special_attrs = [_][]const u8{
    "buck.type",
    "buck.deps",
    "buck.package",
    "buck.oncall",
    "buck.target_configuration",
    "buck.execution_platform",
    "buck.plugins",
};

const exec_group_attr = "buck.exec_group_platforms";
const configured_special_attrs_with_groups = configured_special_attrs ++ [_][]const u8{exec_group_attr};

/// The names of the special attributes of `node`, in the order they are listed.
pub fn specialNames(node: *const Node) []const []const u8 {
    if (node.cfg == null) return &special_attrs;
    return if (node.exec_group_platforms == null) &configured_special_attrs else &configured_special_attrs_with_groups;
}

/// The value of the special attribute `name` of `node`, as `special_attr_or_none` gives it; null when `name` is not one of `node`'s
/// (`specialNames`). Allocated from `a`, which an arena is meant to be.
pub fn specialAttr(a: Allocator, node: *const Node, name: []const u8) Allocator.Error!?Value {
    if (std.mem.eql(u8, name, "buck.type")) return .{ .string = node.rule_type };
    if (std.mem.eql(u8, name, "buck.deps")) return try idList(a, node.deps);
    if (std.mem.eql(u8, name, "buck.package"))
        return .{ .string = try std.mem.concat(a, u8, &.{ node.label.cell, "//", node.label.package, ":", node.buildfile }) };
    if (std.mem.eql(u8, name, "buck.oncall")) return if (node.oncall) |o| .{ .string = o } else .none;
    if (node.cfg) |cfg| return configuredAttr(a, node, cfg, name);
    if (std.mem.eql(u8, name, "buck.configuration_deps")) return try idList(a, node.configuration_deps);
    if (std.mem.eql(u8, name, "buck.tree_modifiers")) return node.tree_modifiers orelse .none;
    return null;
}

/// The special attributes only a configured node has.
fn configuredAttr(a: Allocator, node: *const Node, cfg: labels.Configuration, name: []const u8) Allocator.Error!?Value {
    if (std.mem.eql(u8, name, "buck.target_configuration")) return .{ .string = try cfg.text(a) };
    if (std.mem.eql(u8, name, "buck.execution_platform")) return .{ .string = node.execution_platform orelse none_platform };
    if (std.mem.eql(u8, name, "buck.plugins")) {
        const kinds = try a.alloc(Entry, node.plugins.len);
        for (node.plugins, kinds) |p, *k| {
            const targets = try a.alloc(Value, p.targets.len);
            for (p.targets, targets) |t, *v| v.* = .{ .text = try t.text(a) };
            k.* = .{ .key = .{ .string = p.kind }, .value = .{ .list = targets } };
        }
        return .{ .dict = kinds };
    }
    if (std.mem.eql(u8, name, exec_group_attr)) {
        const groups = node.exec_group_platforms orelse return null;
        const out = try a.alloc(Entry, groups.len);
        for (groups, out) |g, *o| o.* = .{ .key = .{ .string = g.group }, .value = .{ .string = g.platform orelse none_platform } };
        return .{ .dict = out };
    }
    return null;
}

/// What Buck2 prints for an execution platform a node does not have.
const none_platform = "<NONE>";

/// The ids as `.text` values; a dependency of a configured node prints as a configured providers label, which has no execution
/// configuration.
fn idList(a: Allocator, list: []const Id) Allocator.Error!Value {
    const out = try a.alloc(Value, list.len);
    for (list, out) |d, *v| v.* = .{ .text = try (Id{ .label = d.label, .cfg = d.cfg }).text(a) };
    return .{ .list = out };
}

/// The build file of `node` as a path in its cell: `cell//package/BUCK`.
pub fn buildfilePath(a: Allocator, node: *const Node) Allocator.Error!CellPath {
    const path = if (node.label.package.len == 0) node.buildfile else try std.mem.concat(a, u8, &.{ node.label.package, "/", node.buildfile });
    return .{ .cell = node.label.cell, .path = path };
}

pub const Span = failure_mod.Span;
pub const Class = failure_mod.Class;
pub const Failure = failure_mod.Failure;
pub const Error = failure_mod.Error;
pub const fail = failure_mod.fail;

/// A graph the query language reads. Every answer is allocated from the allocator handed to the call, meant to be an arena freed as a
/// whole, or is held by the implementation for as long as the view lives. A refusal fills the `Failure` (class `graph`, Buck2's message
/// where Buck2 has one) and answers `error.QueryFailed`.
pub const GraphView = struct {
    ptr: *anyopaque,
    vtable: *const VTable,

    pub const VTable = struct {
        node: *const fn (ptr: *anyopaque, a: Allocator, id: Id, failure: *Failure) Error!*const Node,
        deps: *const fn (ptr: *anyopaque, a: Allocator, id: Id, failure: *Failure) Error![]const Id,
        rdeps: *const fn (ptr: *anyopaque, a: Allocator, id: Id, failure: *Failure) Error![]const Id,
        owner: *const fn (ptr: *anyopaque, a: Allocator, path: CellPath, failure: *Failure) Error![]const Id,
        by_pattern: *const fn (ptr: *anyopaque, a: Allocator, pattern: labels.Pattern, failure: *Failure) Error![]const Id,
    };

    /// The node of `id`. An id the graph does not hold is refused with class `missing`.
    pub fn node(self: GraphView, a: Allocator, id: Id, failure: *Failure) Error!*const Node {
        return self.vtable.node(self.ptr, a, id, failure);
    }

    /// The dependencies of `id`, its node's `deps` in their order.
    pub fn deps(self: GraphView, a: Allocator, id: Id, failure: *Failure) Error![]const Id {
        return self.vtable.deps(self.ptr, a, id, failure);
    }

    /// Every node whose `deps` name `id`, each once, in any order.
    pub fn rdeps(self: GraphView, a: Allocator, id: Id, failure: *Failure) Error![]const Id {
        return self.vtable.rdeps(self.ptr, a, id, failure);
    }

    /// The nodes whose inputs hold the file `path`, in Buck2's order (the targets of its enclosing package, in the order the build
    /// file declares them); none when no package encloses the path or no target owns it.
    pub fn owner(self: GraphView, a: Allocator, path: CellPath, failure: *Failure) Error![]const Id {
        return self.vtable.owner(self.ptr, a, path, failure);
    }

    /// The nodes of the targets `pattern` names, in Buck2's order: a target; the targets of a package in the order its build file declares them; the
    /// packages of a recursive pattern sorted by cell and path, each package's targets in that order. A package or target the graph
    /// does not hold is refused with class `missing`.
    pub fn byPattern(self: GraphView, a: Allocator, pattern: labels.Pattern, failure: *Failure) Error![]const Id {
        return self.vtable.by_pattern(self.ptr, a, pattern, failure);
    }
};
