//! The `attrs` namespace of a `.bzl` file: the constructors of the attributes of the value kinds, each taking Buck2's parameters
//! (`attr_module` in app/buck2_interpreter_for_build/src/attrs/attrs_global.rs, at the commit attrs.zig names):
//!
//! | constructor | parameters | makes |
//! |---|---|---|
//! | `any` | `*, doc="", default` | `attrs.any()` |
//! | `bool` | `*, default, doc=""` | `attrs.bool()` |
//! | `default_only` | `inner, /, *, doc=""` | `inner` with its default, which a target may not set |
//! | `dict` | `key, value, *, sorted=False, default, doc=""` | `attrs.dict(key, value, sorted=...)` |
//! | `enum` | `variants, /, *, default, doc=""` | `attrs.enum([...])`: the variants a list or tuple of distinct lowercase strings |
//! | `int` | `*, default, doc=""` | `attrs.int()` |
//! | `list` | `inner, /, *, default, doc=""` | `attrs.list(inner)` |
//! | `named_set` | `value_type, /, *, sorted=False, default, doc=""` | `attrs.one_of(attrs.dict(attrs.string(), value_type, sorted=...), attrs.list(value_type))` |
//! | `one_of` | `*args, default, doc=""` | `attrs.one_of(args...)` |
//! | `option` | `inner, /, *, default, doc=""` | `attrs.option(inner)`; its default must be `None` |
//! | `regex` | `*, default, doc=""` | `attrs.string()` |
//! | `set` | `value_type, /, *, sorted=False, default, doc=""` | `attrs.list(value_type)` (`sorted` is checked and not used) |
//! | `string` | `*, default, validate, doc=""` | `attrs.string()` (`validate` is not used) |
//! | `tuple` | `*args, default, doc=""` | `attrs.tuple(args...)` |
//! | `versioned` | `value_type, *, doc=""` | `attrs.list(attrs.tuple(attrs.dict(attrs.string(), attrs.string(), sorted=False), value_type))`, default `[]` |
//!
//! A default is coerced once, when the attribute is made (coerce.zig), its refusal under the context `Error coercing attribute default`;
//! a refusal is the Starlark error of the call, the chain's alternate text. An argument of the wrong type is refused with starlark-rust's
//! words, ``Type of parameter `doc` doesn't match, expected `str`, actual `int (repr: 1)` ``; a missing, extra or repeated argument with
//! the evaluator's (starlark_eval's args.zig), the function named `attrs.<name>`. An `attrs.default_only` attribute inside another is
//! refused.
//!
//! The constructors of the other kinds of Buck2's namespace are not here: `arg`, `configuration_label`, `configured_dep`, `dep`,
//! `exec_dep`, `label`, `query`, `source`, `split_transition_dep`, `toolchain_dep`, `transition_dep` and `plugin_dep`.

const std = @import("std");
const Writer = std.Io.Writer;
const eval = @import("starlark_eval");
const Value = eval.value.Value;
const Args = eval.value.Args;
const Builtin = eval.value.Builtin;
const Eval = eval.interp.Eval;
const Error = eval.interp.Error;
const Param = eval.args.Param;
const types = @import("types.zig");
const AttrType = types.AttrType;
const Attr = types.Attr;
const attrs = @import("attrs.zig");
const coerce = @import("coerce.zig");
const NodeValue = @import("node_value.zig").NodeValue;

/// The constructors, sorted by name.
pub const names = [_][]const u8{
    "any",
    "bool",
    "default_only",
    "dict",
    "enum",
    "int",
    "list",
    "named_set",
    "one_of",
    "option",
    "regex",
    "set",
    "string",
    "tuple",
    "versioned",
};

const constructors = [names.len]Builtin{
    .{ .name = "any", .call = anyFn },
    .{ .name = "bool", .call = boolFn },
    .{ .name = "default_only", .call = defaultOnlyFn },
    .{ .name = "dict", .call = dictFn },
    .{ .name = "enum", .call = enumFn },
    .{ .name = "int", .call = intFn },
    .{ .name = "list", .call = listFn },
    .{ .name = "named_set", .call = namedSetFn },
    .{ .name = "one_of", .call = oneOfFn },
    .{ .name = "option", .call = optionFn },
    .{ .name = "regex", .call = regexFn },
    .{ .name = "set", .call = setFn },
    .{ .name = "string", .call = stringFn },
    .{ .name = "tuple", .call = tupleFn },
    .{ .name = "versioned", .call = versionedFn },
};

const values = blk: {
    var vs: [names.len]Value = undefined;
    for (&vs, &constructors) |*v, *c| v.* = .{ .builtin = c };
    break :blk vs;
};

/// The namespace of the constructors (`type(attrs)` is `namespace`), shared by every session as the interpreter's own namespaces are.
pub var namespace: eval.value.Struct = .{ .names = &names, .values = &values, .kind = .namespace };

/// The names a `.bzl` file of the build engine predeclares from this module: `attrs`.
pub const predeclared: eval.resolve.Predeclared = .{ .names = &.{"attrs"}, .values = &.{.{ .structure = &namespace }} };

// ---------------------------------------------------------------------------------------------------------------------------------
// The constructors.

const default_param: Param = .{ .name = "default", .named_only = true };
const doc_param: Param = .{ .name = "doc", .named_only = true };
const sorted_param: Param = .{ .name = "sorted", .named_only = true };

fn anyFn(ev: *Eval, _: ?Value, args: Args) Error!Value {
    var out: [2]?Value = undefined;
    try eval.args.bind(ev, "attrs.any", args, &.{ doc_param, default_param }, &out);
    return make(ev, .any, out[1], try docOf(ev, out[0]));
}

fn boolFn(ev: *Eval, _: ?Value, args: Args) Error!Value {
    return simple(ev, "attrs.bool", args, .bool);
}

fn intFn(ev: *Eval, _: ?Value, args: Args) Error!Value {
    return simple(ev, "attrs.int", args, .int);
}

fn regexFn(ev: *Eval, _: ?Value, args: Args) Error!Value {
    return simple(ev, "attrs.regex", args, .string);
}

fn stringFn(ev: *Eval, _: ?Value, args: Args) Error!Value {
    var out: [3]?Value = undefined;
    try eval.args.bind(ev, "attrs.string", args, &.{ default_param, .{ .name = "validate", .named_only = true }, doc_param }, &out);
    return make(ev, .string, out[0], try docOf(ev, out[2]));
}

/// A constructor of `default` and `doc` only.
fn simple(ev: *Eval, func: []const u8, args: Args, ty: AttrType) Error!Value {
    var out: [2]?Value = undefined;
    try eval.args.bind(ev, func, args, &.{ default_param, doc_param }, &out);
    return make(ev, ty, out[0], try docOf(ev, out[1]));
}

// The constructors below unpack every argument in the order of their parameters, as starlark-rust does before the body runs, and only
// then check that an attribute put inside another is not an `attrs.default_only` one.

fn listFn(ev: *Eval, _: ?Value, args: Args) Error!Value {
    var out: [3]?Value = undefined;
    try eval.args.bind(ev, "attrs.list", args, &.{ .{ .name = "inner", .required = true, .positional_only = true }, default_param, doc_param }, &out);
    const inner = try attrOf(ev, "inner", out[0].?);
    const doc = try docOf(ev, out[2]);
    return make(ev, .{ .list = try nested(ev, inner) }, out[1], doc);
}

fn setFn(ev: *Eval, _: ?Value, args: Args) Error!Value {
    var out: [4]?Value = undefined;
    try eval.args.bind(ev, "attrs.set", args, &.{ .{ .name = "value_type", .required = true, .positional_only = true }, sorted_param, default_param, doc_param }, &out);
    const inner = try attrOf(ev, "value_type", out[0].?);
    _ = try boolOf(ev, "sorted", out[1]);
    const doc = try docOf(ev, out[3]);
    return make(ev, .{ .list = try nested(ev, inner) }, out[2], doc);
}

fn namedSetFn(ev: *Eval, _: ?Value, args: Args) Error!Value {
    var out: [4]?Value = undefined;
    try eval.args.bind(ev, "attrs.named_set", args, &.{ .{ .name = "value_type", .required = true, .positional_only = true }, sorted_param, default_param, doc_param }, &out);
    const value_type = try attrOf(ev, "value_type", out[0].?);
    const sorted = try boolOf(ev, "sorted", out[1]);
    const doc = try docOf(ev, out[3]);
    const inner = try nested(ev, value_type);
    const alternatives = try ev.arena.alloc(*const AttrType, 2);
    alternatives[0] = try new(ev, .{ .dict = .{ .key = try new(ev, .string), .value = inner, .sorted = sorted } });
    alternatives[1] = try new(ev, .{ .list = inner });
    return make(ev, .{ .one_of = alternatives }, out[2], doc);
}

fn optionFn(ev: *Eval, _: ?Value, args: Args) Error!Value {
    var out: [3]?Value = undefined;
    try eval.args.bind(ev, "attrs.option", args, &.{ .{ .name = "inner", .required = true, .positional_only = true }, default_param, doc_param }, &out);
    const inner = try attrOf(ev, "inner", out[0].?);
    const doc = try docOf(ev, out[2]);
    const attr = try build(ev, .{ .option = try nested(ev, inner) }, out[1], doc);
    if (attr.default) |d| if (d != .none) {
        var shown: Writer.Allocating = .init(ev.arena);
        d.writeDisplay(&shown.writer) catch return ev.oom();
        return ev.fail("`attrs.option` `default` parameter must be `None` or absent, got `{}`.\n`None` as an attribute value always picks the default. For `attrs.option`, if the default isn't `None`, there is no way to express `None`.", &.{.{ .s = shown.written() }});
    };
    return attr.toValue();
}

fn defaultOnlyFn(ev: *Eval, _: ?Value, args: Args) Error!Value {
    var out: [2]?Value = undefined;
    try eval.args.bind(ev, "attrs.default_only", args, &.{ .{ .name = "inner", .required = true, .positional_only = true }, doc_param }, &out);
    const inner = try attrOf(ev, "inner", out[0].?);
    const doc = try docOf(ev, out[1]);
    const default = inner.default orelse return ev.fail("`attrs.default_only` argument must have a default", &.{});
    const attr = try ev.arena.create(Attr);
    attr.* = .{ .ty = inner.ty, .default = default, .doc = doc, .default_only = true };
    return attr.toValue();
}

fn dictFn(ev: *Eval, _: ?Value, args: Args) Error!Value {
    var out: [5]?Value = undefined;
    try eval.args.bind(ev, "attrs.dict", args, &.{ .{ .name = "key", .required = true }, .{ .name = "value", .required = true }, sorted_param, default_param, doc_param }, &out);
    const key = try attrOf(ev, "key", out[0].?);
    const value = try attrOf(ev, "value", out[1].?);
    const sorted = try boolOf(ev, "sorted", out[2]);
    const doc = try docOf(ev, out[4]);
    return make(ev, .{ .dict = .{ .key = try nested(ev, key), .value = try nested(ev, value), .sorted = sorted } }, out[3], doc);
}

fn versionedFn(ev: *Eval, _: ?Value, args: Args) Error!Value {
    var out: [2]?Value = undefined;
    try eval.args.bind(ev, "attrs.versioned", args, &.{ .{ .name = "value_type", .required = true }, doc_param }, &out);
    const value_type = try attrOf(ev, "value_type", out[0].?);
    const doc = try docOf(ev, out[1]);
    const string = try new(ev, .string);
    const elements = try ev.arena.alloc(*const AttrType, 2);
    elements[0] = try new(ev, .{ .dict = .{ .key = string, .value = string, .sorted = false } });
    elements[1] = try nested(ev, value_type);
    const attr = try ev.arena.create(Attr);
    attr.* = .{ .ty = try new(ev, .{ .list = try new(ev, .{ .tuple = elements }) }), .default = .{ .list = &.{} }, .doc = doc };
    return attr.toValue();
}

fn oneOfFn(ev: *Eval, _: ?Value, args: Args) Error!Value {
    var out: [2]?Value = undefined;
    const got = try argsOf(ev, "attrs.one_of", args, &out);
    return make(ev, .{ .one_of = got.elements }, out[0], got.doc);
}

fn tupleFn(ev: *Eval, _: ?Value, args: Args) Error!Value {
    var out: [2]?Value = undefined;
    const got = try argsOf(ev, "attrs.tuple", args, &out);
    return make(ev, .{ .tuple = got.elements }, out[0], got.doc);
}

/// The attribute types of `*args` and the `doc`, with `default` in `out`: a positional argument that is not an attribute refuses the
/// tuple of all of them (starlark-rust's `UnpackTuple<&StarlarkAttribute>`), and `doc` is checked before any of them is put inside.
fn argsOf(ev: *Eval, func: []const u8, args: Args, out: *[2]?Value) Error!struct { elements: []const *const AttrType, doc: []const u8 } {
    try eval.args.bind(ev, func, .{ .positional = &.{}, .named = args.named }, &.{ default_param, doc_param }, out);
    for (args.positional) |v| if (Attr.fromValue(v) == null) return paramType(ev, "args", "tuple[Attr, ...]", .{ .tuple = args.positional });
    const doc = try docOf(ev, out[1]);
    const elements = try ev.arena.alloc(*const AttrType, args.positional.len);
    for (elements, args.positional) |*e, v| e.* = try nested(ev, Attr.fromValue(v).?);
    return .{ .elements = elements, .doc = doc };
}

fn enumFn(ev: *Eval, _: ?Value, args: Args) Error!Value {
    var out: [3]?Value = undefined;
    try eval.args.bind(ev, "attrs.enum", args, &.{ .{ .name = "variants", .required = true, .positional_only = true }, default_param, doc_param }, &out);
    const given = out[0].?;
    const items: []const Value = switch (given) {
        .list => |l| l.items.items,
        .tuple => |t| t,
        else => return paramType(ev, "variants", "list[str] | tuple[str, ...]", given),
    };
    for (items) |x| if (x != .string) return paramType(ev, "variants", "list[str] | tuple[str, ...]", given);
    if (out[1]) |d| if (d != .string) return paramType(ev, "default", "str | Select", d);
    const doc = try docOf(ev, out[2]);
    const variants = try ev.arena.alloc([]const u8, items.len);
    for (variants, items, 0..) |*v, x, i| {
        const lower = try coerce.lowercase(ev, x.string);
        if (!std.mem.eql(u8, lower, x.string)) return ev.fail("enum.attr() variant names must all be lowercase, got `{}`", &.{.{ .s = x.string }});
        for (variants[0..i]) |earlier| {
            if (std.mem.eql(u8, earlier, x.string)) return ev.fail("enum.attr() variant names must all be distinct, got repeated `{}`", &.{.{ .s = x.string }});
        }
        v.* = try ev.arena.dupe(u8, x.string);
    }
    return make(ev, .{ .enumeration = variants }, out[1], doc);
}

// ---------------------------------------------------------------------------------------------------------------------------------
// Parts.

/// The attribute of `ty`, its default coerced, as a value.
fn make(ev: *Eval, ty: AttrType, default: ?Value, doc: []const u8) Error!Value {
    return (try build(ev, ty, default, doc)).toValue();
}

/// The attribute of `ty` with `default` coerced to it (Buck2's `Attribute::attr`).
fn build(ev: *Eval, ty: AttrType, default: ?Value, doc: []const u8) Error!*const Attr {
    const t = try new(ev, ty);
    var coerced: ?NodeValue = null;
    if (default) |d| {
        var ctx: coerce.Ctx = .{ .ev = ev, .arena = ev.arena };
        coerced = coerce.coerce(&ctx, t, d) catch |e| return attrs.raise(&ctx, switch (e) {
            error.Coerce => ctx.context("Error coercing attribute default", &.{}),
            else => e,
        });
    }
    const attr = try ev.arena.create(Attr);
    attr.* = .{ .ty = t, .default = coerced, .doc = doc };
    return attr;
}

fn new(ev: *Eval, ty: AttrType) Error!*const AttrType {
    const t = try ev.arena.create(AttrType);
    t.* = ty;
    return t;
}

/// The attribute the argument `v` of `param` is.
fn attrOf(ev: *Eval, param: []const u8, v: Value) Error!*const Attr {
    return Attr.fromValue(v) orelse paramType(ev, param, "Attr", v);
}

/// The type of the attribute `a`, to be put inside another (Buck2's `coercer_for_inner`): not an `attrs.default_only` one.
fn nested(ev: *Eval, a: *const Attr) Error!*const AttrType {
    if (a.default_only) return ev.fail("`attrs.default_only()` cannot be used in nested attributes", &.{});
    return a.ty;
}

/// The `doc` argument: `""` when not given.
fn docOf(ev: *Eval, v: ?Value) Error![]const u8 {
    const d = v orelse return "";
    if (d != .string) return paramType(ev, "doc", "str", d);
    return d.string;
}

/// A `bool` argument: `False` when not given.
fn boolOf(ev: *Eval, param: []const u8, v: ?Value) Error!bool {
    const b = v orelse return false;
    if (b != .bool) return paramType(ev, param, "bool", b);
    return b.bool;
}

/// starlark-rust's refusal of an argument of the wrong type (`unpack_named_param`).
fn paramType(ev: *Eval, param: []const u8, want: []const u8, v: Value) Error {
    const actual = try coerce.typeError(ev, ev.arena, v);
    return ev.fail("Type of parameter `{}` doesn't match, expected `{}`, actual `{}`", &.{ .{ .s = param }, .{ .s = want }, .{ .s = actual } });
}

