//! The attribute types of the value kinds and the dependency kinds, and the attribute objects the `attrs.*` constructors make
//! (namespace.zig), as Buck2 has them (`AttrType` and `Attribute` in app/buck2_node/src/attrs, at the commit attrs.zig names).
//!
//! An `Attr` is a value of the interpreter (`toValue`): a host value (starlark_eval's `value.Host`) whose type is `Attr`, equal only to
//! itself and not hashable, as Buck2's `StarlarkAttribute` is. Its `repr` is Buck2's display of the attribute: the constructor and its
//! type arguments, and `default=` with the coerced default's display (node_value.zig) when it has one. Its `doc` is kept and never shown;
//! a type nested in another (`attrs.list(attrs.string(default="a"))`) is shown without its default:
//!
//!     attrs.string(default="x")    attrs.list(attrs.string(), default=["1", "2"])    attrs.enum(["red","green","blue"])
//!     attrs.dict(attrs.string(), attrs.int(), sorted=False)    attrs.tuple(attrs.int(), attrs.bool())    attrs.option(attrs.int())
//!
//! The text of a constructor that has no single name of its own is the text of what it makes: `attrs.regex` is `attrs.string`, `attrs.set`
//! is `attrs.list`, `attrs.named_set` is a `one_of` of a dict and a list, `attrs.versioned` a list of tuples, and `attrs.default_only(x)`
//! is `x` with its default.
//!
//! The types of the dependency kinds show no argument, as Buck2's do: `attrs.dep()` for `attrs.dep`, `attrs.exec_dep` and
//! `attrs.toolchain_dep` alike (the kind is kept in the type and in each value, never shown), `attrs.transition_dep()`,
//! `attrs.split_transition_dep()`, `attrs.configured_dep()`, `attrs.source()`,
//! `attrs.label()`, `attrs.arg()`, `attrs.query()` and `attrs.plugin_dep()`, each with `default=` when there is one.

const std = @import("std");
const Writer = std.Io.Writer;
const eval = @import("starlark_eval");
const labels = @import("labels");
const Value = eval.value.Value;
const node_value = @import("node_value.zig");
const NodeValue = node_value.NodeValue;
const Transition = @import("transition.zig").Transition;

/// A provider, as the host names it: its name and the file that defines it (`cell//path.bzl`), empty for one built into the engine. Two
/// providers are the same provider when both are equal.
pub const ProviderId = struct {
    name: []const u8,
    file: []const u8 = "",

    pub fn eql(a: ProviderId, b: ProviderId) bool {
        return std.mem.eql(u8, a.name, b.name) and std.mem.eql(u8, a.file, b.file);
    }
};

/// A plugin kind, as the host names it: its name and the file that defines it. Two kinds are the same kind when both are equal (Buck2
/// interns the pair).
pub const PluginKind = struct {
    name: []const u8,
    file: []const u8 = "",

    pub fn eql(a: PluginKind, b: PluginKind) bool {
        return std.mem.eql(u8, a.name, b.name) and std.mem.eql(u8, a.file, b.file);
    }
};

/// A named execution group, as the host names it: the global `exec_group()` was assigned to, and the file that made it (`cell`,
/// `path`). Two groups are the same group when all three are equal (Buck2 interns the pair of a name and a file).
pub const ExecGroupId = struct {
    name: []const u8,
    cell: []const u8,
    path: []const u8,

    pub fn eql(a: ExecGroupId, b: ExecGroupId) bool {
        return std.mem.eql(u8, a.name, b.name) and std.mem.eql(u8, a.cell, b.cell) and std.mem.eql(u8, a.path, b.path);
    }
};

/// An execution group a value names: the group every rule has (`DefaultExecGroup`), or a named one.
pub const GroupRef = union(enum) {
    default,
    named: ExecGroupId,

    pub fn eql(a: GroupRef, b: GroupRef) bool {
        return switch (a) {
            .default => b == .default,
            .named => |x| b == .named and x.eql(b.named),
        };
    }

    /// The text of the group in a message: `DefaultExecGroup`, or the name.
    pub fn text(g: GroupRef) []const u8 {
        return switch (g) {
            .default => "DefaultExecGroup",
            .named => |n| n.name,
        };
    }
};

/// How the `attrs.exec_dep`, `attrs.toolchain_dep` and `attrs.arg` within an attribute name their execution group (Buck2's
/// `ToolMarks`), as bits. An attribute's type cannot say them: `exec_group = DefaultExecGroup` makes the type that no `exec_group` makes.
/// A rule that declares named execution groups holds its attributes to them (spec.zig).
pub const Marks = struct {
    /// An `attrs.exec_dep` with no `exec_group`.
    pub const exec_dep: u8 = 1;
    /// An `attrs.toolchain_dep` with no `exec_group`.
    pub const toolchain_dep: u8 = 2;
    /// An `attrs.arg` with no `exec_group`.
    pub const arg: u8 = 4;
    /// An `attrs.arg` with `exec_group = DefaultExecGroup`.
    pub const default_group_arg: u8 = 8;
};

/// Which configuration a dependency is built in: the target's own (`attrs.dep`), the execution platform's (`attrs.exec_dep`), or the
/// toolchain's (`attrs.toolchain_dep`). Buck2's `DepAttrTransition`.
pub const DepKind = enum {
    dep,
    exec_dep,
    toolchain_dep,

    /// The constructor that makes it, which is also the word of a value's canonical text.
    pub fn word(k: DepKind) []const u8 {
        return @tagName(k);
    }
};

pub const AttrType = union(enum) {
    any,
    bool,
    int,
    string,
    list: *const AttrType,
    dict: Dict,
    /// The types of the tuple's elements, in order.
    tuple: []const *const AttrType,
    /// The alternatives, tried in order.
    one_of: []const *const AttrType,
    option: *const AttrType,
    /// The variants, lowercase and distinct, in the order they were given.
    enumeration: []const []const u8,
    /// `attrs.dep`, `attrs.exec_dep` and `attrs.toolchain_dep`: a label; the providers the dependency must give are kept in the type and in each value.
    dep: Dep,
    /// `attrs.transition_dep` and `attrs.split_transition_dep`: a label, built in the configuration (or, split, each configuration) a
    /// transition gives (recorded here; engine/config applies the transition).
    transition_dep: TransitionDep,
    /// `attrs.configured_dep`: a pair of the label of a dependency and the label of the platform it is built for (engine/config reads
    /// the platform and configures the dependency for it); the providers it must give are kept in the type and in each value.
    configured_dep: ConfiguredDep,
    /// `attrs.source`: a file of the package (a directory too when `allow_directory`), or a label of a target that makes one.
    source: Source,
    /// `attrs.label`: a label, which is not a dependency.
    label,
    /// `attrs.arg`: a string read into its literals and `$(...)` macros (macros.zig).
    arg: Arg,
    /// `attrs.query`: a query as written, its target literals read as labels (deps.zig).
    query,
    /// `attrs.plugin_dep`: the label of a target (no sub-target), a plugin of the kind.
    plugin_dep: PluginKind,

    pub const Dict = struct { key: *const AttrType, value: *const AttrType, sorted: bool };

    pub const Dep = struct {
        kind: DepKind,
        /// The providers the dependency must give, in the order they were named.
        providers: []const ProviderId = &.{},
        /// The plugin kinds the dependency's plugins are pulled for (`pulls_plugins`), and pulled and pushed for
        /// (`pulls_and_pushes_plugins`), in the order given; engine/config reads them through `pulls`.
        pulls_plugins: []const PluginKind = &.{},
        pulls_and_pushes_plugins: []const PluginKind = &.{},
        /// `pulls_and_pushes_plugins = plugins.All`: the plugins of every kind pulled and pushed, `pulls_plugins` not read (Buck2's
        /// `PluginKindSet::ALL`).
        pushes_all: bool = false,
        /// The named execution group an `attrs.exec_dep` or `attrs.toolchain_dep` was made with (`exec_group =`); null for none, and for
        /// `DefaultExecGroup`, which is the group every dependency without one is in.
        group: ?ExecGroupId = null,

        /// Whether the dependency's plugins of the kind `want` are pulled: null when they are not, false when they are pulled only, true when they
        /// are pulled and pushed (Buck2's `PluginKindSet::get`; a kind named by both parameters is pushed).
        pub fn pulls(d: Dep, want: PluginKind) ?bool {
            if (d.pushes_all) return true;
            for (d.pulls_and_pushes_plugins) |k| if (k.eql(want)) return true;
            for (d.pulls_plugins) |k| if (k.eql(want)) return false;
            return null;
        }
    };

    pub const TransitionDep = struct {
        providers: []const ProviderId = &.{},
        /// The label of the target whose `TransitionInfo` is the transition, when `cfg` is a string.
        cfg: ?labels.Label = null,
        /// The transition object `cfg` is, when it is one. With neither, each value names its own transition, as `(dep, transition)`.
        transition: ?*const Transition = null,
        /// `attrs.split_transition_dep`: `transition` is a split transition, which gives the dependency in each configuration it returns.
        split: bool = false,

        /// Whether the attribute names its transition (`cfg`), so that a value is the dependency's label alone.
        pub fn named(d: TransitionDep) bool {
            return d.cfg != null or d.transition != null;
        }
    };

    pub const ConfiguredDep = struct {
        /// The providers the dependency must give, in the order they were named.
        providers: []const ProviderId = &.{},
    };

    pub const Source = struct { allow_directory: bool };

    /// `anon_target_compatible`: whether an anon target (engine/anon) may be given a value of it. Not shown in the type's text, as in
    /// Buck2.
    pub const Arg = struct {
        anon_target_compatible: bool = false,
        /// The named execution group the arg's tools are in (`exec_group =`); null for none, and for `DefaultExecGroup`.
        group: ?ExecGroupId = null,
        /// Whether the arg names no execution group (`DefaultExecGroup` is one it names, though `group` is null for it as for none).
        ungrouped: bool = true,
    };

    /// Appends to `out` each named execution group a dependency or an arg within the type is in, in the order the type is read (Buck2's
    /// `for_each_named_execution_group`).
    pub fn namedGroups(t: AttrType, a: std.mem.Allocator, out: *std.ArrayList(ExecGroupId)) std.mem.Allocator.Error!void {
        switch (t) {
            .dep => |d| if (d.group) |g| try out.append(a, g),
            .arg => |x| if (x.group) |g| try out.append(a, g),
            .list, .option => |inner| try inner.namedGroups(a, out),
            .dict => |d| {
                try d.key.namedGroups(a, out);
                try d.value.namedGroups(a, out);
            },
            .tuple, .one_of => |xs| for (xs) |x| try x.namedGroups(a, out),
            else => {},
        }
    }

    /// Whether an `attrs.exec_dep` or `attrs.toolchain_dep` within the type is in no named execution group (Buck2's
    /// `uses_default_execution_group`).
    pub fn usesDefaultGroup(t: AttrType) bool {
        return switch (t) {
            .dep => |d| d.kind != .dep and d.group == null,
            .list, .option => |inner| inner.usesDefaultGroup(),
            .dict => |d| d.key.usesDefaultGroup() or d.value.usesDefaultGroup(),
            .tuple, .one_of => |xs| for (xs) |x| {
                if (x.usesDefaultGroup()) break true;
            } else false,
            else => false,
        };
    }

    /// The type's text with no default (Buck2's `Display for AttrType`).
    pub fn format(t: AttrType, w: *Writer) Writer.Error!void {
        return t.writeWithDefault(w, null);
    }

    /// The type's text with `default=` and the value's display when there is one (Buck2's `fmt_with_default`).
    pub fn writeWithDefault(t: AttrType, w: *Writer, default: ?NodeValue) Writer.Error!void {
        switch (t) {
            .any => try simple(w, "any", default),
            .bool => try simple(w, "bool", default),
            .int => try simple(w, "int", default),
            .string => try simple(w, "string", default),
            .list => |inner| {
                try w.writeAll("attrs.list(");
                try inner.format(w);
                try writeDefaultArg(w, default);
            },
            .dict => |d| {
                try w.writeAll("attrs.dict(");
                try d.key.format(w);
                try w.writeAll(", ");
                try d.value.format(w);
                try w.writeAll(if (d.sorted) ", sorted=True" else ", sorted=False");
                try writeDefaultArg(w, default);
            },
            .tuple => |xs| try writeTypes(w, "attrs.tuple(", xs, default),
            .one_of => |xs| try writeTypes(w, "attrs.one_of(", xs, default),
            .option => |inner| {
                try w.writeAll("attrs.option(");
                try inner.format(w);
                try writeDefaultArg(w, default);
            },
            // Each variant as Rust's `{:?}` writes a string, separated by a comma with no space (Buck2's `EnumAttrType::fmt_with_arg`).
            .enumeration => |variants| {
                try w.writeAll("attrs.enum([");
                for (variants, 0..) |v, i| {
                    if (i != 0) try w.writeByte(',');
                    try writeDebugString(w, v);
                }
                try w.writeByte(']');
                try writeDefaultArg(w, default);
            },
            .dep => try simple(w, "dep", default),
            .transition_dep => |d| try simple(w, if (d.split) "split_transition_dep" else "transition_dep", default),
            .configured_dep => try simple(w, "configured_dep", default),
            .source => try simple(w, "source", default),
            .label => try simple(w, "label", default),
            .arg => try simple(w, "arg", default),
            .query => try simple(w, "query", default),
            .plugin_dep => try simple(w, "plugin_dep", default),
        }
    }
};

/// An attribute: its type, its coerced default, its doc, and whether a target may not set it (`attrs.default_only`).
pub const Attr = struct {
    ty: *const AttrType,
    /// Coerced once, when the attribute was made; every target that does not set the attribute gets this value.
    default: ?NodeValue,
    doc: []const u8,
    /// Made by `attrs.default_only`: the target may not set it, and it always has a default.
    default_only: bool = false,
    /// Made by `attrs.set` or `attrs.named_set`: Buck2 documents the value as a set, so the order of its members means nothing, though
    /// the value is a list (or, for `named_set`, a dict) in the given order, as Buck2 keeps it.
    set: bool = false,
    /// How the dependencies and args within it name their execution group (`Marks`).
    marks: u8 = 0,
    /// Made by `attrs.exec_compatible_with`: the group whose execution platform its constraints apply to.
    exec_compatible_with: ?GroupRef = null,

    /// Buck2's display of the attribute (`Display for Attribute`): its type with its default.
    pub fn format(a: *const Attr, w: *Writer) Writer.Error!void {
        return a.ty.writeWithDefault(w, a.default);
    }

    /// The attribute as a value of the interpreter.
    pub fn toValue(a: *const Attr) Value {
        return .{ .host = .{ .kind = &kind, .ptr = a } };
    }

    /// The attribute `v` is, if it is one.
    pub fn fromValue(v: Value) ?*const Attr {
        if (v != .host or v.host.kind != &kind) return null;
        return @ptrCast(@alignCast(v.host.ptr));
    }
};

/// The type of an attribute as a value of the interpreter: `type(attrs.string())` is `Attr`, Buck2's name for it.
pub const kind: eval.value.HostKind = .{ .name = "Attr", .repr = writeAttr };

fn writeAttr(ptr: *const anyopaque, w: *Writer, _: usize) Writer.Error!void {
    const a: *const Attr = @ptrCast(@alignCast(ptr));
    return a.format(w);
}

fn simple(w: *Writer, name: []const u8, default: ?NodeValue) Writer.Error!void {
    try w.print("attrs.{s}(", .{name});
    if (default) |d| {
        try w.writeAll("default=");
        try d.writeDisplay(w);
    }
    try w.writeByte(')');
}

/// `, default=<display>)`, or `)` with no default.
fn writeDefaultArg(w: *Writer, default: ?NodeValue) Writer.Error!void {
    if (default) |d| {
        try w.writeAll(", default=");
        try d.writeDisplay(w);
    }
    try w.writeByte(')');
}

/// `<open><type>, <type>..., default=<display>)`: with no types and a default, `, default=` follows the open parenthesis, as Buck2
/// writes it (`attrs.tuple(, default=())`).
fn writeTypes(w: *Writer, open: []const u8, xs: []const *const AttrType, default: ?NodeValue) Writer.Error!void {
    try w.writeAll(open);
    for (xs, 0..) |x, i| {
        if (i != 0) try w.writeAll(", ");
        try x.format(w);
    }
    try writeDefaultArg(w, default);
}

/// A string as Rust's `Debug` for `str` writes it: in double quotes, with `\"`, `\\`, `\n`, `\r`, `\t`, `\0`, and `\u{..}` for the other
/// control characters. A variant is lowercase (namespace.zig refuses another), so nothing else of Rust's escaping applies to one that
/// is ASCII; a character past ASCII is written as it is.
fn writeDebugString(w: *Writer, s: []const u8) Writer.Error!void {
    try w.writeByte('"');
    for (s) |c| switch (c) {
        '"' => try w.writeAll("\\\""),
        '\\' => try w.writeAll("\\\\"),
        '\n' => try w.writeAll("\\n"),
        '\r' => try w.writeAll("\\r"),
        '\t' => try w.writeAll("\\t"),
        0 => try w.writeAll("\\0"),
        1...8, 11, 12, 14...31, 127 => try w.print("\\u{{{x}}}", .{c}),
        else => try w.writeByte(c),
    };
    try w.writeByte('"');
}
