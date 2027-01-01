//! The coercion of a literal value to an attribute's type (Buck2's `CoercedAttr::coerce` and the `coerce_item` of each value type, in
//! app/buck2_interpreter_for_build/src/attrs/coerce at the commit attrs.zig names): a Starlark value in, a node value (node_value.zig)
//! out, or the failure as Buck2 words it.
//!
//! - string, bool: a `str`, a `bool`; int: an `int` that fits in 64 bits (a bool or a float is not one).
//! - list: a list or a tuple, each element coerced to the element type; tuple: a list or a tuple of at most as many elements as the type
//!   has, a shorter one padded with `None` (each pad coerced to its element type, so it fails for a type that does not take `None`).
//! - dict: a dict, each key then its value coerced, in the dict's order; with `sorted`, in the order of the keys (Starlark's `<`, keys
//!   that do not compare kept in their order) first.
//! - option: `None`, or a value of the inner type; enum: a `str`, lowercased, that is a variant; one_of: the first alternative that takes
//!   the value; any: `None`, a bool, an int, a dict, a tuple, a list or a string, at any depth, and any other value as its `str` text.
//!
//! A failure is a chain of messages (`Failure`): the root, then each context around it, as Buck2's error has them. Each value reached
//! through `coerce` (the value itself, and each element of a list, a tuple or a dict) adds `Error coercing <repr>`; the inner value of an
//! option, an alternative of a `one_of` and the values inside an `any` add none (they are Buck2's `coerce_item`). The chain's text
//! (`Failure.write`) is Buck2's alternate (`{:#}`) text: every message from the outermost to the root, separated by `: `.
//!
//! `coerceAttribute` is Buck2's `Attribute::coerce`, the coercion of a target's value for one attribute: `None` takes the default, an
//! attribute with no default needs a value, and an `attrs.default_only` attribute takes none.
//!
//! A `select()`, and a sum of one with another value, is read by the context's `selector` (engine/select), which `coerce` asks first
//! about every value it meets: the value of an attribute, an element of a list or a tuple, a value of a dict; not a value inside an
//! `attrs.any`, as in Buck2. With no `selector` such a value is refused as any value of the wrong type.
//!
//! The dependency kinds (`dep`, `transition_dep`, `configured_dep`, `source`, `label`, `query`, `plugin_dep`) are coerced by deps.zig, and `arg` by
//! macros.zig, with the context's `labels`: where the value is read (its cell, and for a build file its package and the tree of the
//! package's files). A `query` is parsed, and its target literals read as labels there too.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const eval = @import("starlark_eval");
const Value = eval.value.Value;
const Eval = eval.interp.Eval;
const types = @import("types.zig");
const AttrType = types.AttrType;
const Attr = types.Attr;
const node_value = @import("node_value.zig");
const NodeValue = node_value.NodeValue;
const deps = @import("deps.zig");
const macros = @import("macros.zig");

/// `Coerce`: the value was refused, and the context's `failure` says why. The others are the interpreter's: a limit, or no memory.
pub const Error = error{Coerce} || eval.interp.Error;

/// The chain of messages of a refusal: `messages[0]` is the root, each later one a context around those before it.
pub const Failure = struct {
    messages: std.ArrayList([]const u8) = .empty,

    /// Buck2's alternate text of the chain: from the outermost message to the root, separated by `: `.
    pub fn write(f: *const Failure, w: *Writer) Writer.Error!void {
        const n = f.messages.items.len;
        for (0..n) |j| try w.print("{s}{s}", .{ if (j == 0) "" else ": ", f.messages.items[n - 1 - j] });
    }
};

/// A coercion: the evaluation whose values it reads, the arena the node values are made in, where a label is read (null: nowhere, and a
/// value of a dependency kind is refused), what reads a `select()`, whether the attribute takes one, and the failure of the last refusal.
pub const Ctx = struct {
    ev: *Eval,
    arena: Allocator,
    labels: ?*deps.Labels = null,
    /// What reads a value that is a `select()` or a sum of one, wherever `coerce` meets it (engine/select's coercion); null: none is
    /// read, and such a value is refused as a value of the wrong type.
    selector: ?*const Selector = null,
    /// Whether the attribute is configurable, so that it may hold a `select()` (Buck2's `AttrIsConfigurable`): every attribute a rule
    /// declares is; some of the attributes every target has (`name`, `visibility`) are not. Read by the `selector`.
    configurable: bool = true,
    failure: Failure = .{},
    /// Whether the failure is a label refused for its `#flavor` (Buck2's `Buck1Flavor` tag): a `one_of` stops at one.
    flavor: bool = false,

    /// Starts the failure with its root message (`fmt` with `args`, as `Eval.fail` takes them).
    pub fn fail(ctx: *Ctx, fmt: []const u8, args: []const eval.interp.Arg) Error {
        ctx.flavor = false;
        ctx.failure.messages.clearRetainingCapacity();
        try ctx.failure.messages.append(ctx.arena, try message(ctx.arena, fmt, args));
        return error.Coerce;
    }

    /// Adds a context around the failure.
    pub fn context(ctx: *Ctx, fmt: []const u8, args: []const eval.interp.Arg) Error {
        try ctx.failure.messages.append(ctx.arena, try message(ctx.arena, fmt, args));
        return error.Coerce;
    }

    /// The failure's text (`Failure.write`).
    pub fn text(ctx: *Ctx) Allocator.Error![]const u8 {
        var out: Writer.Allocating = .init(ctx.arena);
        ctx.failure.write(&out.writer) catch return error.OutOfMemory;
        return out.written();
    }
};

fn message(arena: Allocator, fmt: []const u8, args: []const eval.interp.Arg) Allocator.Error![]const u8 {
    var out: Writer.Allocating = .init(arena);
    eval.interp.writeMessage(&out.writer, fmt, args) catch return error.OutOfMemory;
    return out.written();
}

/// The coercion of a `select()`, which a later module of the engine owns (engine/select): `coerce` asks it first about every value it
/// meets.
pub const Selector = struct {
    /// `v` coerced to `ty` when `v` is a value this coercion reads (a `select()`, a sum of one), else null. `default` is the attribute's
    /// default when `v` is a target's value for the attribute itself, else null (Buck2's `default_attr`).
    coerce: *const fn (ctx: *Ctx, ty: *const AttrType, v: Value, default: ?NodeValue) Error!?NodeValue,
};

/// `v` coerced to `ty`, as Buck2's `CoercedAttr::coerce` (`coerceWithDefault` with no default).
pub fn coerce(ctx: *Ctx, ty: *const AttrType, v: Value) Error!NodeValue {
    return coerceWithDefault(ctx, ty, v, null);
}

/// `v` coerced to `ty`, as Buck2's `CoercedAttr::coerce` with its `default_attr`: a value the context's `selector` reads is its, with
/// `default`; any other value is coerced here, its refusal under the context `Error coercing <repr of v>`.
pub fn coerceWithDefault(ctx: *Ctx, ty: *const AttrType, v: Value, default: ?NodeValue) Error!NodeValue {
    if (ctx.selector) |s| if (try s.coerce(ctx, ty, v, default)) |n| return n;
    return coerceItem(ctx, ty, v) catch |e| {
        if (e != error.Coerce) return e;
        return ctx.context("Error coercing {}", &.{.{ .v = v }});
    };
}

/// `v` coerced to `ty` with no context of its own (Buck2's `coerce_item`).
fn coerceItem(ctx: *Ctx, ty: *const AttrType, v: Value) Error!NodeValue {
    return switch (ty.*) {
        .any => toLiteral(ctx, v),
        .bool => if (v == .bool) .{ .bool = v.bool } else expected(ctx, "bool", v),
        .int => .{ .int = try toInt(ctx, v) orelse return expected(ctx, "int", v) },
        .string => if (v == .string) .{ .string = try ctx.arena.dupe(u8, v.string) } else expected(ctx, "str", v),
        .list => |inner| {
            const xs = switch (v) {
                .tuple => |t| t,
                .list => |l| l.items.items,
                else => return expected(ctx, "list", v),
            };
            return .{ .list = try coerceAll(ctx, inner, xs) };
        },
        .tuple => |elements| {
            const xs = switch (v) {
                .list => |l| l.items.items,
                .tuple => |t| t,
                else => return expected(ctx, "tuple", v),
            };
            if (xs.len > elements.len) return ctx.fail("Expected tuple of at most {} elements", &.{.{ .u = elements.len }});
            const out = try ctx.arena.alloc(NodeValue, elements.len);
            for (out, elements, 0..) |*o, e, i| o.* = try coerce(ctx, e, if (i < xs.len) xs[i] else .none);
            return .{ .tuple = out };
        },
        .dict => |d| {
            if (v != .dict) return expected(ctx, "dict", v);
            const keys = v.dict.map.keys();
            const pairs = try ctx.arena.alloc([2]Value, keys.len);
            for (pairs, keys, v.dict.map.values()) |*p, k, x| p.* = .{ k.value, x };
            if (d.sorted) {
                var order: KeyOrder = .{ .ev = ctx.ev };
                std.mem.sort([2]Value, pairs, &order, KeyOrder.less);
                if (order.err) |e| return e;
            }
            const out = try ctx.arena.alloc(node_value.Entry, pairs.len);
            for (out, pairs) |*o, p| o.* = .{ .key = try coerce(ctx, d.key, p[0]), .value = try coerce(ctx, d.value, p[1]) };
            return .{ .dict = out };
        },
        .option => |inner| if (v == .none) .none else coerceItem(ctx, inner, v),
        .enumeration => |variants| {
            if (v != .string) return expected(ctx, "str", v);
            const lower = try lowercase(ctx.ev, v.string);
            for (variants) |variant| if (std.mem.eql(u8, variant, lower)) return .{ .enum_variant = variant };
            var allowed: Writer.Allocating = .init(ctx.arena);
            for (variants, 0..) |variant, i| {
                allowed.writer.print("{s}`{s}`", .{ if (i == 0) "" else ", ", variant }) catch return error.OutOfMemory;
            }
            return ctx.fail("enum called with `{}`, only allowed: {}", &.{ .{ .s = lower }, .{ .s = allowed.written() } });
        },
        .one_of => |alternatives| oneOf(ctx, alternatives, v),
        .dep => |d| deps.dep(ctx, d, v),
        .transition_dep => |d| deps.transitionDep(ctx, d, v),
        .configured_dep => |d| deps.configuredDep(ctx, d, v),
        .source => |s| deps.source(ctx, s.allow_directory, v),
        .label => .{ .label = try deps.labelValue(ctx, try deps.str(ctx, v)) },
        .plugin_dep => .{ .plugin_dep = try deps.targetLabel(ctx, try deps.str(ctx, v)) },
        .arg => .{ .arg = try macros.coerce(ctx, try ctx.arena.dupe(u8, try deps.str(ctx, v))) },
        .query => .{ .query = try deps.query(ctx, try deps.str(ctx, v)) },
    };
}

fn coerceAll(ctx: *Ctx, ty: *const AttrType, xs: []const Value) Error![]const NodeValue {
    const out = try ctx.arena.alloc(NodeValue, xs.len);
    for (out, xs) |*o, x| o.* = try coerce(ctx, ty, x);
    return out;
}

/// The order of the keys of a sorted dict: Starlark's `<`, and equal when they do not compare, a Starlark error (Buck2 sorts with
/// `compare(..).unwrap_or(Equal)`, a stable sort). Any other error of the interpreter (out of memory, a limit) is kept in `err`, and the
/// coercion stops with it once the sort ends.
const KeyOrder = struct {
    ev: *Eval,
    err: ?eval.interp.Error = null,

    fn less(o: *KeyOrder, a: [2]Value, b: [2]Value) bool {
        const order = eval.value.compare(o.ev, a[0], b[0], "<") catch |e| {
            if (e != error.Starlark and o.err == null) o.err = e;
            return false;
        };
        return order == .lt;
    }
};

/// `firstOf`. In a package whose missing sources are kept (deps.zig, `Package.missing_sources`), an alternative that takes `v` without
/// one comes first, so a string no source was ever at is still the string it is in the whole tree.
fn oneOf(ctx: *Ctx, alternatives: []const *const AttrType, v: Value) Error!NodeValue {
    const package = if (ctx.labels) |l| l.package else null;
    if (package) |p| if (p.missing_sources) {
        p.missing_sources = false;
        defer p.missing_sources = true;
        if (firstOf(ctx, alternatives, v)) |held| return held else |e| if (e != error.Coerce) return e;
    };
    return firstOf(ctx, alternatives, v);
}

/// The first alternative that takes `v`, with its index. None: `Used one_of with an empty list.`; one: that alternative's refusal as it
/// is; more: one message holding each alternative's refusal, in its alternate text, one to a line. An alternative that refuses a label for
/// its `#flavor` ends it with that refusal as it is: the label is not a value of a later alternative (a `str` would take it as text).
fn firstOf(ctx: *Ctx, alternatives: []const *const AttrType, v: Value) Error!NodeValue {
    if (alternatives.len == 0) return ctx.fail("Used one_of with an empty list.", &.{});
    var refusals: Writer.Allocating = .init(ctx.arena);
    for (alternatives, 0..) |alternative, i| {
        const got = coerceItem(ctx, alternative, v) catch |e| {
            if (e != error.Coerce) return e;
            if (alternatives.len == 1 or ctx.flavor) return e;
            refusals.writer.print("\n{s}", .{try ctx.text()}) catch return error.OutOfMemory;
            continue;
        };
        const held = try ctx.arena.create(NodeValue);
        held.* = got;
        return .{ .one_of = .{ .value = held, .index = @intCast(i) } };
    }
    return ctx.fail("one_of fails, the errors against each alternative in turn were:{}", &.{.{ .s = refusals.written() }});
}

/// `attrs.any`: `v` as the literal it is (Buck2's `to_literal`), with no context around the values inside it. A value of another type is
/// its `str` text (Buck2 reports `Cannot coerce value of type ... to any` as a deprecation only, and takes the text).
fn toLiteral(ctx: *Ctx, v: Value) Error!NodeValue {
    switch (v) {
        .none => return .none,
        .bool => |b| return .{ .bool = b },
        .int => return .{ .int = (try toInt(ctx, v)).? },
        .dict => |d| {
            const out = try ctx.arena.alloc(node_value.Entry, d.map.count());
            for (out, d.map.keys(), d.map.values()) |*o, k, x| o.* = .{ .key = try toLiteral(ctx, k.value), .value = try toLiteral(ctx, x) };
            return .{ .dict = out };
        },
        .tuple => |t| return .{ .tuple = try literals(ctx, t) },
        .list => |l| return .{ .list = try literals(ctx, l.items.items) },
        .string => |s| return .{ .string = try ctx.arena.dupe(u8, s) },
        else => return .{ .string = try ctx.arena.dupe(u8, try eval.value.toStr(ctx.ev, v)) },
    }
}

fn literals(ctx: *Ctx, xs: []const Value) Error![]const NodeValue {
    const out = try ctx.arena.alloc(NodeValue, xs.len);
    for (out, xs) |*o, x| o.* = try toLiteral(ctx, x);
    return out;
}

/// The int `v` holds, if it is an int: an int past 64 bits is refused with starlark-rust's message.
fn toInt(ctx: *Ctx, v: Value) Error!?i64 {
    if (v != .int) return null;
    return eval.int.toI64(v.int) orelse ctx.fail("Integer value is too big to fit in i64: {}", &.{.{ .v = v }});
}

/// starlark-rust's refusal of a value that is not a `want` (`unpack_value_err`): `Expected `<want>`, but got `<type> (repr: <repr>)``.
pub fn expected(ctx: *Ctx, want: []const u8, v: Value) Error {
    return ctx.fail("Expected `{}`, but got `{}`", &.{ .{ .s = want }, .{ .s = try typeError(ctx.ev, ctx.arena, v) } });
}

/// starlark-rust's `to_string_for_type_error`: `<type> (repr: <repr>)`, a repr of more than 60 bytes and characters cut to its first 34
/// bytes, `<<...>>` and its last 17 (each cut moved forward to the start of a character).
pub fn typeError(ev: *Eval, arena: Allocator, v: Value) eval.interp.Error![]const u8 {
    const repr = try eval.value.toRepr(ev, v);
    const max = 60;
    var shown = repr;
    if (repr.len > max and characters(repr) > max) {
        const back = (max - "<<...>>".len) / 3;
        const front = boundary(repr, back * 2);
        const tail = boundary(repr, repr.len - back);
        shown = try std.fmt.allocPrint(arena, "{s}<<...>>{s}", .{ repr[0..front], repr[tail..] });
    }
    return std.fmt.allocPrint(arena, "{s} (repr: {s})", .{ v.typeName(), shown });
}

/// The characters of the UTF-8 text `s` (every string of the interpreter is UTF-8): its bytes that are not continuation bytes.
fn characters(s: []const u8) usize {
    var n: usize = 0;
    for (s) |c| n += @intFromBool(c & 0xC0 != 0x80);
    return n;
}

/// The first start of a character at or after `i` (the length of `s` when there is none).
fn boundary(s: []const u8, i: usize) usize {
    var j = i;
    while (j < s.len and s[j] & 0xC0 == 0x80) j += 1;
    return j;
}

/// `s` lowercased by the interpreter's `str.lower`.
pub fn lowercase(ev: *Eval, s: []const u8) eval.interp.Error![]const u8 {
    const receiver: Value = .{ .string = s };
    const lower = eval.methods.find(receiver, "lower").?;
    return (try lower.call(ev, receiver, .{ .positional = &.{} })).string;
}

/// What a target's value for an attribute is (Buck2's `Attribute::coerce`), `name` naming the attribute: `None` with a default is the
/// default (the same value for every target); `None` with no default is refused; any other value is coerced with the attribute's
/// default (`coerceWithDefault`: a `None` branch of a `select()` is the default), its refusal under the context
/// ``Error coercing attribute `<name>` of type `<attr>` ``. An `attrs.default_only` attribute takes `None` only.
pub fn coerceAttribute(ctx: *Ctx, attr: *const Attr, name: []const u8, v: Value) Error!NodeValue {
    if (attr.default_only) {
        if (v == .none) return attr.default.?;
        return ctx.fail("default_only is not allowed to be specified, but got `{}`", &.{.{ .v = v }});
    }
    if (v == .none) {
        return attr.default orelse ctx.fail("Parameter `{}` had no value provided, but it is mandatory", &.{.{ .s = name }});
    }
    return coerceWithDefault(ctx, attr.ty, v, attr.default) catch |e| {
        if (e != error.Coerce) return e;
        var shown: Writer.Allocating = .init(ctx.arena);
        attr.format(&shown.writer) catch return error.OutOfMemory;
        return ctx.context("Error coercing attribute `{}` of type `{}`", &.{ .{ .s = name }, .{ .s = shown.written() } });
    };
}
