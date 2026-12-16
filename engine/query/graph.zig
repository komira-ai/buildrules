//! What the query language reads: a graph of target nodes behind `GraphView`, and the `Failure` a query fails with.
//!
//! A `Node` holds what Buck2's `TargetNode` gives its query (app/buck2_node/src/query/unconfigured.rs at the commit query.zig names): the
//! label, the rule type, the build file, the dependencies by kind, the tests, the input files and the attributes. An attribute's value is
//! a `Value`, the shapes of Buck2's `CoercedAttr` that the query matches, prints and serializes, each as Buck2 does.
//!
//! `GraphView` is the interface the evaluator reads a graph through: `node`, `deps`, `rdeps`, `owner` and `byPattern`. memory.zig is an
//! implementation over nodes held in memory; stored_graph.zig is another, which reads the same five answers from the build graph tables of
//! an object store.

const std = @import("std");
const labels = @import("labels");
const Allocator = std.mem.Allocator;
const Label = labels.Label;
const CellPath = labels.CellPath;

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

/// A target node, Buck2's `TargetNode` as its query sees it.
pub const Node = struct {
    /// The target; its `sub` is empty.
    label: Label,
    /// The rule's name, `buck.type`.
    rule_type: []const u8,
    /// The name of the package's build file (`BUCK`); the file is the package's directory and this name.
    buildfile: []const u8,
    /// Every dependency the query follows, Buck2's `TargetNode::deps`: the target dependencies, then the transition, execution, toolchain
    /// and plugin dependencies. `buck.deps`.
    deps: []const Label = &.{},
    /// The dependencies `target_deps()` follows: the target dependencies alone.
    target_deps: []const Label = &.{},
    /// The dependencies `exec_deps()` follows.
    exec_deps: []const Label = &.{},
    /// The dependencies `toolchain_deps()` follows.
    toolchain_deps: []const Label = &.{},
    /// Whether `target_deps`, `exec_deps` and `toolchain_deps` are known: false for a graph whose producer does not tell the kinds of
    /// dependencies apart (Buck2's uquery output names `buck.deps` alone), where `target_deps()`, `exec_deps()` and `toolchain_deps()` are
    /// refused by name rather than answered empty.
    dep_kinds: bool = true,
    /// The conditions of its selects and its platform, `buck.configuration_deps`, which `configuration_deps()` follows.
    configuration_deps: []const Label = &.{},
    /// The targets its `tests` attribute names, which `testsof` answers.
    tests: []const Label = &.{},
    /// The files its attributes name as sources, which `inputs` answers and `owner` looks up.
    inputs: []const CellPath = &.{},
    /// `buck.oncall`: the oncall of its package, or null.
    oncall: ?[]const u8 = null,
    /// `buck.tree_modifiers`: the modifiers of its package, or null.
    tree_modifiers: ?Value = null,
    /// Every attribute of its rule, the defaults included, in the rule's order (`AttrInspectOptions::All`).
    attrs: []const Attr = &.{},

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

/// The value of the special attribute `name` of `node`, as `special_attr_or_none` gives it; null when `name` is not one. Allocated from
/// `a`, which an arena is meant to be.
pub fn specialAttr(a: Allocator, node: *const Node, name: []const u8) Allocator.Error!?Value {
    if (std.mem.eql(u8, name, "buck.type")) return .{ .string = node.rule_type };
    if (std.mem.eql(u8, name, "buck.configuration_deps")) return try labelList(a, node.configuration_deps);
    if (std.mem.eql(u8, name, "buck.deps")) return try labelList(a, node.deps);
    if (std.mem.eql(u8, name, "buck.package"))
        return .{ .string = try std.mem.concat(a, u8, &.{ node.label.cell, "//", node.label.package, ":", node.buildfile }) };
    if (std.mem.eql(u8, name, "buck.oncall")) return if (node.oncall) |o| .{ .string = o } else .none;
    if (std.mem.eql(u8, name, "buck.tree_modifiers")) return node.tree_modifiers orelse .none;
    return null;
}

fn labelList(a: Allocator, list: []const Label) Allocator.Error!Value {
    const out = try a.alloc(Value, list.len);
    for (list, out) |l, *v| v.* = .{ .text = try l.text(a) };
    return .{ .list = out };
}

/// The build file of `node` as a path in its cell: `cell//package/BUCK`.
pub fn buildfilePath(a: Allocator, node: *const Node) Allocator.Error!CellPath {
    const path = if (node.label.package.len == 0) node.buildfile else try std.mem.concat(a, u8, &.{ node.label.package, "/", node.buildfile });
    return .{ .cell = node.label.cell, .path = path };
}

/// The span of a query a failure points at: byte offsets, `end` excluded.
pub const Span = struct { start: usize, end: usize };

/// What a query failed on. A caller matches on the class, never on the text.
pub const Class = enum {
    /// The query is not of the grammar (syntax.zig).
    syntax,
    /// A function no table names (Buck2's `UnknownFunction`).
    unknown_function,
    /// Too many or too few arguments, or None where an argument does not take it.
    arguments,
    /// A value of another type than the function, the operator or the result takes.
    type,
    /// A package or target the graph does not hold (`targets_in_buildfile` skips a file whose package is missing).
    missing,
    /// A function Buck2 does not implement (`labels`), or one that needs what a `GraphView` does not give (the load graph of
    /// `allbuildfiles` and `rbuildfiles`), or a filter function outside the expression of `deps`, `rdeps`, `allpaths` or `somepath`.
    unsupported,
    /// A target pattern or a file literal that does not parse.
    literal,
    /// A regular expression that does not parse, uses a form engine/regex does not match, or meets text it cannot match the way Rust does.
    regex,
    /// The graph refused: what an implementation of `GraphView` fails on.
    graph,
    /// An attribute value an output format cannot write (a dict with a key that is not a string, in JSON).
    output,
};

/// A failure: its class and Buck2's error chain, the outermost context first and the cause last, each as Buck2 writes it. The chain of
/// a query error ends `<message>:` and the two lines that point at the expression it is about; each expression around it adds an
/// `Error evaluating expression:` with its own two lines.
pub const Failure = struct {
    class: Class = .graph,
    chain: []const []const u8 = &.{},
    /// The span of the expression the cause is about, when it is about one.
    span: ?Span = null,
};

pub const Error = error{ OutOfMemory, QueryFailed };

/// Fills `failure` with `class` and the one message `parts` concatenate, and answers `error.QueryFailed`. The evaluator adds the
/// expressions around it.
pub fn fail(a: Allocator, failure: *Failure, class: Class, parts: []const []const u8) Error {
    const message = std.mem.concat(a, u8, parts) catch return error.OutOfMemory;
    const chain = a.alloc([]const u8, 1) catch return error.OutOfMemory;
    chain[0] = message;
    failure.* = .{ .class = class, .chain = chain };
    return error.QueryFailed;
}

/// A graph the query language reads. Every answer is allocated from the allocator handed to the call, meant to be an arena freed as a
/// whole, or is held by the implementation for as long as the view lives. A refusal fills the `Failure` (class `graph`, Buck2's message
/// where Buck2 has one) and answers `error.QueryFailed`.
pub const GraphView = struct {
    ptr: *anyopaque,
    vtable: *const VTable,

    pub const VTable = struct {
        node: *const fn (ptr: *anyopaque, a: Allocator, label: Label, failure: *Failure) Error!*const Node,
        deps: *const fn (ptr: *anyopaque, a: Allocator, label: Label, failure: *Failure) Error![]const Label,
        rdeps: *const fn (ptr: *anyopaque, a: Allocator, label: Label, failure: *Failure) Error![]const Label,
        owner: *const fn (ptr: *anyopaque, a: Allocator, path: CellPath, failure: *Failure) Error![]const Label,
        by_pattern: *const fn (ptr: *anyopaque, a: Allocator, pattern: labels.Pattern, failure: *Failure) Error![]const Label,
    };

    /// The node of `label`. A label the graph does not hold is refused with class `missing`.
    pub fn node(self: GraphView, a: Allocator, label: Label, failure: *Failure) Error!*const Node {
        return self.vtable.node(self.ptr, a, label, failure);
    }

    /// The dependencies of `label`, its node's `deps` in their order.
    pub fn deps(self: GraphView, a: Allocator, label: Label, failure: *Failure) Error![]const Label {
        return self.vtable.deps(self.ptr, a, label, failure);
    }

    /// Every target whose `deps` name `label`, each once, in any order.
    pub fn rdeps(self: GraphView, a: Allocator, label: Label, failure: *Failure) Error![]const Label {
        return self.vtable.rdeps(self.ptr, a, label, failure);
    }

    /// The targets whose inputs hold the file `path`, in Buck2's order (the targets of its enclosing package, in the order the build
    /// file declares them); none when no package encloses the path or no target owns it.
    pub fn owner(self: GraphView, a: Allocator, path: CellPath, failure: *Failure) Error![]const Label {
        return self.vtable.owner(self.ptr, a, path, failure);
    }

    /// The targets `pattern` names, in Buck2's order: a target; the targets of a package in the order its build file declares them; the
    /// packages of a recursive pattern sorted by cell and path, each package's targets in that order. A package or target the graph
    /// does not hold is refused with class `missing`.
    pub fn byPattern(self: GraphView, a: Allocator, pattern: labels.Pattern, failure: *Failure) Error![]const Label {
        return self.vtable.by_pattern(self.ptr, a, pattern, failure);
    }
};
