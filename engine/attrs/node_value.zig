//! A coerced attribute value (Buck2's `CoercedAttr`, the kinds of a value type): what an attribute of a target node holds once its
//! literal is coerced to the attribute's type (coerce.zig). It never changes after it is made: its lists, tuples and dicts are slices of
//! the arena it was made in, copied from the Starlark value, so a change to that value later reaches no node.
//!
//! - `eql` and `hash`: two values are equal when they are the same kind with equal parts (a string is not an enum variant, a list is not
//!   a tuple, two `one_of` values are equal only for the same alternative); equal values hash alike.
//! - `writeDisplay`: Buck2's text of the value (`as_display_no_ctx`), what `repr` of an attribute shows as its default and what Buck2's
//!   messages quote: a string in double quotes as it is, with no escape; a 1-tuple `(a)`; a `one_of` as the value it holds.
//! - `writeCanonical`: the text a target's key and the stored graph are to read: one text for each value, and a different text for each
//!   two values that are not equal. It is the display, except that a string is written as Starlark's `repr` writes it (so a quote in it
//!   cannot end it), a 1-tuple is `(a,)`, an enum variant is `enum("a")`, a `one_of` is `one_of(<index>, <value>)`, the default of a
//!   `select` is keyed by the bare word `DEFAULT` (a condition is always quoted) and a `concat` is `concat(<value>, ...)`.
//!
//! The kinds `select`, `concat`, `select_fail` and `select_incompatible` are the slot of a `select()` (Buck2's `Selector`, `Concat`,
//! `SelectFail` and `SelectIncompatible`): the coercion of this module never makes one; the coercion of `select()` fills them.

const std = @import("std");
const Writer = std.Io.Writer;
const eval = @import("starlark_eval");

pub const NodeValue = union(enum) {
    none,
    bool: bool,
    int: i64,
    string: []const u8,
    /// A value of `attrs.enum`: one of its variants, as the attribute declares it (lowercase).
    enum_variant: []const u8,
    list: []const NodeValue,
    tuple: []const NodeValue,
    /// The entries in the order of the dict the value was coerced from (by key with `sorted = True`).
    dict: []const Entry,
    /// The value of the first alternative of an `attrs.one_of` that took it, and that alternative's index.
    one_of: OneOf,
    select: *const Select,
    /// A `select()` added to a value or another `select()`: the values in order, none of them a `concat`.
    concat: []const NodeValue,
    /// The message of a `select_fail(...)` branch.
    select_fail: []const u8,
    /// The message of a `select_incompatible(...)` branch.
    select_incompatible: []const u8,

    pub fn eql(a: NodeValue, b: NodeValue) bool {
        if (std.meta.activeTag(a) != std.meta.activeTag(b)) return false;
        return switch (a) {
            .none => true,
            .bool => |x| x == b.bool,
            .int => |x| x == b.int,
            .string => |x| std.mem.eql(u8, x, b.string),
            .enum_variant => |x| std.mem.eql(u8, x, b.enum_variant),
            .select_fail => |x| std.mem.eql(u8, x, b.select_fail),
            .select_incompatible => |x| std.mem.eql(u8, x, b.select_incompatible),
            .list => |x| sliceEql(x, b.list),
            .tuple => |x| sliceEql(x, b.tuple),
            .concat => |x| sliceEql(x, b.concat),
            .dict => |x| x.len == b.dict.len and for (x, b.dict) |p, q| {
                if (!p.key.eql(q.key) or !p.value.eql(q.value)) break false;
            } else true,
            .one_of => |x| x.index == b.one_of.index and x.value.eql(b.one_of.value.*),
            .select => |x| x.eql(b.select.*),
        };
    }

    /// A hash of the value: equal values hash alike.
    pub fn hash(v: NodeValue) u64 {
        var h = std.hash.Wyhash.init(0);
        v.feed(&h);
        return h.final();
    }

    fn feed(v: NodeValue, h: *std.hash.Wyhash) void {
        h.update(&.{@intFromEnum(std.meta.activeTag(v))});
        switch (v) {
            .none => {},
            .bool => |x| h.update(&.{@intFromBool(x)}),
            .int => |x| h.update(std.mem.asBytes(&x)),
            .string, .enum_variant, .select_fail, .select_incompatible => |s| feedBytes(h, s),
            .list, .tuple, .concat => |xs| feedSlice(h, xs),
            .dict => |es| {
                feedLen(h, es.len);
                for (es) |e| {
                    e.key.feed(h);
                    e.value.feed(h);
                }
            },
            .one_of => |o| {
                h.update(std.mem.asBytes(&o.index));
                o.value.feed(h);
            },
            .select => |s| {
                feedLen(h, s.branches.len);
                for (s.branches) |b| {
                    feedBytes(h, b.condition);
                    b.value.feed(h);
                }
                if (s.default) |d| {
                    h.update(&.{1});
                    d.feed(h);
                } else h.update(&.{0});
            },
        }
    }

    /// Buck2's text of the value (the module comment says how it reads).
    pub fn writeDisplay(v: NodeValue, w: *Writer) Writer.Error!void {
        return v.write(w, .display);
    }

    /// The canonical text of the value (the module comment says how it reads).
    pub fn writeCanonical(v: NodeValue, w: *Writer) Writer.Error!void {
        return v.write(w, .canonical);
    }

    const Form = enum { display, canonical };

    fn write(v: NodeValue, w: *Writer, form: Form) Writer.Error!void {
        switch (v) {
            .none => try w.writeAll("None"),
            .bool => |b| try w.writeAll(if (b) "True" else "False"),
            .int => |i| try w.print("{d}", .{i}),
            .string => |s| try writeString(w, s, form),
            .enum_variant => |s| if (form == .canonical) {
                try w.writeAll("enum(");
                try writeString(w, s, form);
                try w.writeByte(')');
            } else try writeString(w, s, form),
            .list => |xs| try writeItems(w, "[", "]", xs, form),
            .tuple => |xs| if (xs.len == 1 and form == .canonical) {
                try w.writeByte('(');
                try xs[0].write(w, form);
                try w.writeAll(",)");
            } else try writeItems(w, "(", ")", xs, form),
            .dict => |es| {
                try w.writeByte('{');
                for (es, 0..) |e, i| {
                    if (i != 0) try w.writeAll(", ");
                    try e.key.write(w, form);
                    try w.writeAll(": ");
                    try e.value.write(w, form);
                }
                try w.writeByte('}');
            },
            .one_of => |o| if (form == .canonical) {
                try w.print("one_of({d}, ", .{o.index});
                try o.value.write(w, form);
                try w.writeByte(')');
            } else try o.value.write(w, form),
            .select => |s| {
                try w.writeAll("select({");
                for (s.branches, 0..) |b, i| {
                    if (i != 0) try w.writeAll(", ");
                    try writeString(w, b.condition, form);
                    try w.writeAll(": ");
                    try b.value.write(w, form);
                }
                if (s.default) |d| {
                    if (s.branches.len != 0) try w.writeAll(", ");
                    if (form == .canonical) try w.writeAll("DEFAULT") else try writeString(w, "DEFAULT", form);
                    try w.writeAll(": ");
                    try d.write(w, form);
                }
                try w.writeAll("})");
            },
            .concat => |xs| if (form == .canonical) try writeItems(w, "concat(", ")", xs, form) else for (xs, 0..) |x, i| {
                if (i != 0) try w.writeByte('+');
                try x.write(w, form);
            },
            .select_fail => |s| {
                try w.writeAll("select_fail(");
                try writeString(w, s, form);
                try w.writeByte(')');
            },
            .select_incompatible => |s| {
                try w.writeAll("select_incompatible(");
                try writeString(w, s, form);
                try w.writeByte(')');
            },
        }
    }
};

/// An entry of a dict value.
pub const Entry = struct { key: NodeValue, value: NodeValue };

/// The value an `attrs.one_of` took, and the index of the alternative that took it.
pub const OneOf = struct { value: *const NodeValue, index: u32 };

/// A `select()`: its branches in the order they were written, each a condition (the label of a configuration setting, as written) and
/// its value, and the value of its `"DEFAULT"` branch.
pub const Select = struct {
    branches: []const Branch,
    default: ?*const NodeValue,

    pub const Branch = struct { condition: []const u8, value: NodeValue };

    fn eql(a: Select, b: Select) bool {
        if (a.branches.len != b.branches.len) return false;
        for (a.branches, b.branches) |p, q| {
            if (!std.mem.eql(u8, p.condition, q.condition) or !p.value.eql(q.value)) return false;
        }
        const x = a.default orelse return b.default == null;
        const y = b.default orelse return false;
        return x.eql(y.*);
    }
};

fn sliceEql(a: []const NodeValue, b: []const NodeValue) bool {
    if (a.len != b.len) return false;
    for (a, b) |p, q| if (!p.eql(q)) return false;
    return true;
}

fn feedLen(h: *std.hash.Wyhash, n: usize) void {
    const len: u64 = n;
    h.update(std.mem.asBytes(&len));
}

fn feedBytes(h: *std.hash.Wyhash, s: []const u8) void {
    feedLen(h, s.len);
    h.update(s);
}

fn feedSlice(h: *std.hash.Wyhash, xs: []const NodeValue) void {
    feedLen(h, xs.len);
    for (xs) |x| x.feed(h);
}

/// A string as the form writes it: in double quotes as it is (Buck2's display), or as Starlark's `repr` writes it (canonical).
fn writeString(w: *Writer, s: []const u8, form: NodeValue.Form) Writer.Error!void {
    if (form == .canonical) return eval.value.writeQuoted(w, s);
    try w.writeByte('"');
    try w.writeAll(s);
    try w.writeByte('"');
}

fn writeItems(w: *Writer, open: []const u8, close: []const u8, xs: []const NodeValue, form: NodeValue.Form) Writer.Error!void {
    try w.writeAll(open);
    for (xs, 0..) |x, i| {
        if (i != 0) try w.writeAll(", ");
        try x.write(w, form);
    }
    try w.writeAll(close);
}
