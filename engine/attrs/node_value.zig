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
//! `SelectFail` and `SelectIncompatible`): the coercion of this module never makes one; the coercion of `select()` (engine/select)
//! fills them. `mayReturnNone` is Buck2's `may_return_none`: whether the value is `None`, or a `select()` one of whose values may be.
//!
//! The kinds of the dependency attributes (deps.zig makes them) display as Buck2 does: a label in double quotes (`"root//foo:bar[sub]"`),
//! a source file as its package and path (`"root//foo/a.c"`, and `"root///a.c"` in the root package, as Buck2 writes it), an arg as
//! Buck2's text of it in double quotes (its macros with their labels in full: macros.zig), a query as its reprint in double quotes (reprint.zig: the text of the parsed expression, which holds its literals), a
//! transition dependency as its label with no quotes, and a configured dependency as `(<label>, <platform>)` with no quotes. The canonical text names the kind, so a dependency is never equal to a label of the
//! same text: `dep("root//foo:bar")`, `exec_dep(...)` and `toolchain_dep(...)` with `providers = [...]` when it requires any,
//! `transition_dep(<label>, <transition label or None>, providers = [...])`, `configured_dep(<label>, <platform>, providers = [...])`, `label(...)`, `source_label(...)`, `source(<package>,
//! <path>)`, `source_dir(<package>, <path>, [<file>, ...])`, `arg(<part>, ...)` (macros.zig), `query(...)` and `plugin_dep(...)`.

const std = @import("std");
const Writer = std.Io.Writer;
const eval = @import("starlark_eval");
const labels = @import("labels");
const types = @import("types.zig");
const Transition = @import("transition.zig").Transition;
const macros = @import("macros.zig");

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
    /// A value of `attrs.dep`, `attrs.exec_dep` or `attrs.toolchain_dep`.
    dep: *const Dep,
    /// A value of `attrs.transition_dep`.
    transition_dep: *const TransitionDep,
    /// A value of `attrs.configured_dep`.
    configured_dep: *const ConfiguredDep,
    /// A value of `attrs.label`.
    label: *const LabelValue,
    /// A value of `attrs.source` that is the label of a target.
    source_label: *const LabelValue,
    /// A value of `attrs.source` that is a file or a directory of the package.
    source_file: *const SourceFile,
    /// A value of `attrs.arg`: its literals and macros (macros.zig).
    arg: *const macros.Arg,
    /// A value of `attrs.query`: the reprint of the query, and its target literals.
    query: *const Query,
    /// A value of `attrs.plugin_dep`: the label of a target, with no sub-target.
    plugin_dep: *const LabelValue,

    /// Whether the value may be `None` once configured (Buck2's `may_return_none`): `None`, or a `select()` one of whose values, its
    /// default too, may be. A `concat` never is.
    pub fn mayReturnNone(v: NodeValue) bool {
        return switch (v) {
            .none => true,
            .select => |s| for (s.branches) |b| {
                if (b.value.mayReturnNone()) break true;
            } else if (s.default) |d| d.mayReturnNone() else false,
            else => false,
        };
    }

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
            .dep => |x| x.kind == b.dep.kind and x.target.eql(b.dep.target) and providersEql(x.providers, b.dep.providers),
            .transition_dep => |x| x.target.eql(b.transition_dep.target) and optionalLabelEql(x.transition, b.transition_dep.transition) and
                providersEql(x.providers, b.transition_dep.providers),
            .configured_dep => |x| x.target.eql(b.configured_dep.target) and x.platform.eql(b.configured_dep.platform) and
                providersEql(x.providers, b.configured_dep.providers),
            .label => |x| x.eql(b.label.*),
            .source_label => |x| x.eql(b.source_label.*),
            .plugin_dep => |x| x.eql(b.plugin_dep.*),
            .source_file => |x| x.eql(b.source_file.*),
            .arg => |x| x.eql(b.arg),
            .query => |x| x.eql(b.query.*),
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
            .query => |q| q.feed(h),
            // Equal args have one text.
            .arg => |x| feedBytes(h, x.text),
            .dep => |d| {
                h.update(&.{@intFromEnum(d.kind)});
                feedBytes(h, d.target.text);
                feedProviders(h, d.providers);
            },
            .transition_dep => |d| {
                feedBytes(h, d.target.text);
                if (d.transition) |tr| {
                    h.update(&.{1});
                    feedBytes(h, tr.text);
                } else h.update(&.{0});
                feedProviders(h, d.providers);
            },
            .configured_dep => |d| {
                feedBytes(h, d.target.text);
                feedBytes(h, d.platform.text);
                feedProviders(h, d.providers);
            },
            .label, .source_label, .plugin_dep => |l| feedBytes(h, l.text),
            .source_file => |s| {
                feedBytes(h, s.package.cell);
                feedBytes(h, s.package.path);
                feedBytes(h, s.path);
                if (s.files) |fs| {
                    h.update(&.{1});
                    feedLen(h, fs.len);
                    for (fs) |f| feedBytes(h, f);
                } else h.update(&.{0});
            },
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
            .dep => |d| if (form == .canonical) {
                try w.print("{s}(", .{d.kind.word()});
                try writeString(w, d.target.text, form);
                try writeProviders(w, d.providers);
                try w.writeByte(')');
            } else try writeString(w, d.target.text, form),
            .transition_dep => |d| if (form == .canonical) {
                try w.writeAll("transition_dep(");
                try writeString(w, d.target.text, form);
                try w.writeAll(", ");
                if (d.transition) |tr| try writeString(w, tr.text, form) else try w.writeAll("None");
                try writeProviders(w, d.providers);
                try w.writeByte(')');
            } else try w.writeAll(d.target.text),
            .configured_dep => |d| if (form == .canonical) {
                try w.writeAll("configured_dep(");
                try writeString(w, d.target.text, form);
                try w.writeAll(", ");
                try writeString(w, d.platform.text, form);
                try writeProviders(w, d.providers);
                try w.writeByte(')');
            } else try w.print("({s}, {s})", .{ d.target.text, d.platform.text }),
            .label => |l| try writeKindLabel(w, "label", l.text, form),
            .source_label => |l| try writeKindLabel(w, "source_label", l.text, form),
            .plugin_dep => |l| try writeKindLabel(w, "plugin_dep", l.text, form),
            .source_file => |s| if (form == .canonical) {
                try w.writeAll(if (s.files == null) "source(" else "source_dir(");
                try writeString(w, s.package.cell, form);
                try w.writeAll(", ");
                try writeString(w, s.package.path, form);
                try w.writeAll(", ");
                try writeString(w, s.path, form);
                if (s.files) |fs| {
                    try w.writeAll(", [");
                    for (fs, 0..) |f, i| {
                        if (i != 0) try w.writeAll(", ");
                        try writeString(w, f, form);
                    }
                    try w.writeByte(']');
                }
                try w.writeByte(')');
            } else try w.print("\"{s}//{s}/{s}\"", .{ s.package.cell, s.package.path, s.path }),
            .arg => |x| if (form == .canonical) try x.writeCanonical(w) else try writeString(w, x.text, form),
            .query => |q| if (form == .canonical) {
                try w.writeAll("query(");
                try writeString(w, q.text, form);
                try w.writeByte(')');
            } else try writeString(w, q.text, form),
        }
    }
};

/// A label in a value: the label, and its text (`labels.Label.text`), which equality, the hash and both texts read.
pub const LabelValue = struct {
    label: labels.Label,
    text: []const u8,

    pub fn eql(a: LabelValue, b: LabelValue) bool {
        return std.mem.eql(u8, a.text, b.text);
    }
};

/// A query as Buck2 keeps it, the reprint of its parsed expression (reprint.zig), and the target literals in it: what `attrs.query` and a
/// query macro (macros.zig) keep. Equality and the hash read the reprint and its literals, as Buck2's do; both texts of a value are the
/// reprint.
pub const Query = struct {
    text: []const u8,
    /// Each occurrence of a target literal in `text`, in the order they stand, as Buck2's `ResolvedQueryLiterals` keeps them.
    literals: []const QueryLiteral = &.{},

    pub fn eql(a: Query, b: Query) bool {
        return std.mem.eql(u8, a.text, b.text) and literalsEql(a.literals, b.literals);
    }

    fn feed(q: Query, h: *std.hash.Wyhash) void {
        feedBytes(h, q.text);
        for (q.literals) |l| {
            h.update(std.mem.asBytes(&l.start));
            h.update(std.mem.asBytes(&l.end));
            feedBytes(h, l.target.text);
        }
    }
};

/// Whether the literals `a` and `b` stand at the same ranges and read as the same labels.
pub fn literalsEql(a: []const QueryLiteral, b: []const QueryLiteral) bool {
    if (a.len != b.len) return false;
    return for (a, b) |x, y| {
        if (x.start != y.start or x.end != y.end or !x.target.eql(y.target)) break false;
    } else true;
}

/// A target literal of a query: its byte range in the query's text (`end` excluded, the quotes of a quoted label left out), and the label it
/// reads as, in full. Once configured, the label's text is the configured label's.
pub const QueryLiteral = struct {
    start: usize,
    end: usize,
    target: LabelValue,
};

/// A value of `attrs.dep`, `attrs.exec_dep` or `attrs.toolchain_dep`: the label, the kind of the attribute, and the providers it
/// requires, so the value alone says how the dependency is configured and what it must give.
pub const Dep = struct {
    target: LabelValue,
    kind: types.DepKind,
    providers: []const types.ProviderId = &.{},
};

/// A value of `attrs.transition_dep` or `attrs.split_transition_dep`: the label, the transition the value names (`(dep, transition)`,
/// when the attribute names none), and the providers it requires; and the transition object the attribute names (its `cfg`), if it
/// names one, with whether it is split, or the label of the target whose `TransitionInfo` it names. The object and the label are the
/// attribute's, not part of the value: equality, hashing and the texts leave them out.
pub const TransitionDep = struct {
    target: LabelValue,
    transition: ?LabelValue = null,
    providers: []const types.ProviderId = &.{},
    object: ?*const Transition = null,
    split: bool = false,
    /// The target whose `TransitionInfo` is the transition, when the attribute's `cfg` is a label.
    cfg: ?labels.Label = null,
};

/// A value of `attrs.configured_dep`: the label of the dependency (a sub-target too), the label of the target of the platform it is built
/// for (no sub-target), and the providers the dependency must give. Once configured it is a `Dep` of the kind `dep`, its label the
/// dependency's configured label (engine/config).
pub const ConfiguredDep = struct {
    target: LabelValue,
    platform: LabelValue,
    providers: []const types.ProviderId = &.{},
};

/// A file or a directory of a package, a value of `attrs.source`: its package (`cell//path`), its path below the package (empty for the
/// package's own directory), and for a directory the files below it, their paths below the package, in the order of a walk by name.
pub const SourceFile = struct {
    package: labels.CellPath,
    path: []const u8,
    /// null: a file.
    files: ?[]const []const u8 = null,

    fn eql(a: SourceFile, b: SourceFile) bool {
        if (!a.package.eql(b.package) or !std.mem.eql(u8, a.path, b.path)) return false;
        const x = a.files orelse return b.files == null;
        const y = b.files orelse return false;
        if (x.len != y.len) return false;
        for (x, y) |p, q| if (!std.mem.eql(u8, p, q)) return false;
        return true;
    }
};

fn providersEql(a: []const types.ProviderId, b: []const types.ProviderId) bool {
    if (a.len != b.len) return false;
    for (a, b) |p, q| if (!p.eql(q)) return false;
    return true;
}

fn optionalLabelEql(a: ?LabelValue, b: ?LabelValue) bool {
    const x = a orelse return b == null;
    const y = b orelse return false;
    return x.eql(y);
}

fn feedProviders(h: *std.hash.Wyhash, ps: []const types.ProviderId) void {
    feedLen(h, ps.len);
    for (ps) |p| {
        feedBytes(h, p.name);
        feedBytes(h, p.file);
    }
}

/// `<word>(<label>)` in the canonical form, the label in double quotes in the display.
fn writeKindLabel(w: *Writer, word: []const u8, text: []const u8, form: NodeValue.Form) Writer.Error!void {
    if (form == .display) return writeString(w, text, form);
    try w.print("{s}(", .{word});
    try writeString(w, text, form);
    try w.writeByte(')');
}

/// `, providers = [("<file>", "<name>"), ...]` when there are any.
fn writeProviders(w: *Writer, ps: []const types.ProviderId) Writer.Error!void {
    if (ps.len == 0) return;
    try w.writeAll(", providers = [");
    for (ps, 0..) |p, i| {
        if (i != 0) try w.writeAll(", ");
        try w.writeByte('(');
        try eval.value.writeQuoted(w, p.file);
        try w.writeAll(", ");
        try eval.value.writeQuoted(w, p.name);
        try w.writeByte(')');
    }
    try w.writeByte(']');
}

/// An entry of a dict value.
pub const Entry = struct { key: NodeValue, value: NodeValue };

/// The value an `attrs.one_of` took, and the index of the alternative that took it.
pub const OneOf = struct { value: *const NodeValue, index: u32 };

/// A `select()`: its branches in the order they were written, each a condition (the text of the label of a configuration setting,
/// resolved where the value was read: `root//cfg:linux` for `":linux"` in the package `root//cfg`) and its value, and the value of its
/// `"DEFAULT"` branch.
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
