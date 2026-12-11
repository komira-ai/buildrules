//! The attribute types of the value kinds and the attribute objects the `attrs.*` constructors make (namespace.zig), as Buck2 has them
//! (`AttrType` and `Attribute` in app/buck2_node/src/attrs, at the commit attrs.zig names).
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

const std = @import("std");
const Writer = std.Io.Writer;
const eval = @import("starlark_eval");
const Value = eval.value.Value;
const node_value = @import("node_value.zig");
const NodeValue = node_value.NodeValue;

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

    pub const Dict = struct { key: *const AttrType, value: *const AttrType, sorted: bool };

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

fn writeAttr(ptr: *const anyopaque, w: *Writer) Writer.Error!void {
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
