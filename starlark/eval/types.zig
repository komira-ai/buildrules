//! Type annotations, checked when the program runs (in a dialect whose `enable_types` is `enable`): a parameter's when the function is
//! called (and its default's when the `def` runs), a return value when the function returns, an annotated assignment's value when it
//! is assigned. The failure is starlark-rust's (values/typing/type_compiled/compiled.rs): `Value `1` of type `int` does not match the
//! type annotation `str` for argument `x`` (`for return type` for a return value, and also for an assignment, as upstream writes it).
//!
//! The types: `int`, `str`, `bool`, `float`, `None`, `list` and `list[T]`, `dict` and `dict[K, V]`, `tuple`, `tuple[A, B]` and
//! `tuple[T, ...]`, `set` and `set[T]`, `range`, `A | B` (a union; `T | None` is an optional T; also a value when the program runs,
//! `unionValue`), `typing.Any`, `typing.Never` (no value), `typing.Iterable` and `typing.Iterable[T]` (a list, tuple, dict, set or range,
//! of T), and `typing.Callable` (with or without its parameters and result, `typing.Callable[[A, B], R]`, which are not checked). A record
//! type and an enum type
//! that a global names (record.zig, enums.zig) are `Custom` types: a name, an identity and a test of a value. Only these run-time
//! checks are made: none of starlark-rust's static type checking is (starlark/README.md, "Types").

const std = @import("std");
const Writer = std.Io.Writer;
const syntax = @import("starlark_syntax");
const ast = syntax.ast;
const Expr = ast.Expr;
const value = @import("value.zig");
const Value = value.Value;
const interp = @import("interp.zig");
const Eval = interp.Eval;
const Error = interp.Error;

pub const Type = union(enum) {
    any,
    /// `typing.Never`: no value.
    never,
    none,
    bool,
    int,
    float,
    str,
    callable,
    /// `list[T]`; the bare `list` is `list[typing.Any]`.
    list: *const Type,
    dict: [2]*const Type,
    /// The bare `tuple`: any tuple.
    tuple,
    /// `tuple[A, B]`: a tuple of exactly these.
    tuple_of: []const *const Type,
    /// `tuple[T, ...]`: a tuple of any length, of T.
    tuple_variadic: *const Type,
    @"union": []const *const Type,
    /// `set[T]`; the bare `set` is `set[typing.Any]`.
    set: *const Type,
    /// `typing.Iterable[T]`; the bare `typing.Iterable` is `typing.Iterable[typing.Any]`.
    iterable: *const Type,
    custom: *const Custom,

    pub const any_type: Type = .any;

    /// The type as starlark-rust displays it.
    pub fn format(t: Type, w: *Writer) Writer.Error!void {
        switch (t) {
            .any => try w.writeAll("typing.Any"),
            .never => try w.writeAll("typing.Never"),
            .none => try w.writeAll("None"),
            .bool => try w.writeAll("bool"),
            .int => try w.writeAll("int"),
            .float => try w.writeAll("float"),
            .str => try w.writeAll("str"),
            .callable => try w.writeAll("typing.Callable"),
            .list => |x| if (x.* == .any) try w.writeAll("list") else {
                try w.writeAll("list[");
                try x.format(w);
                try w.writeByte(']');
            },
            .dict => |kv| if (kv[0].* == .any and kv[1].* == .any) try w.writeAll("dict") else {
                try w.writeAll("dict[");
                try kv[0].format(w);
                try w.writeAll(", ");
                try kv[1].format(w);
                try w.writeByte(']');
            },
            .tuple => try w.writeAll("tuple"),
            .tuple_of => |xs| {
                try w.writeAll("tuple[");
                for (xs, 0..) |x, i| {
                    if (i != 0) try w.writeAll(", ");
                    try x.format(w);
                }
                try w.writeByte(']');
            },
            .tuple_variadic => |x| {
                try w.writeAll("tuple[");
                try x.format(w);
                try w.writeAll(", ...]");
            },
            .@"union" => |xs| for (xs, 0..) |x, i| {
                if (i != 0) try w.writeAll(" | ");
                try x.format(w);
            },
            .set => |x| try applied1(w, "set", x),
            .iterable => |x| try applied1(w, "typing.Iterable", x),
            .custom => |c| try w.writeAll(c.name),
        }
    }

    /// `name`, or `name[x]` when `x` is not `typing.Any`.
    fn applied1(w: *Writer, name: []const u8, x: *const Type) Writer.Error!void {
        try w.writeAll(name);
        if (x.* == .any) return;
        try w.writeByte('[');
        try x.format(w);
        try w.writeByte(']');
    }

    /// Whether `v` is of this type.
    pub fn matches(t: Type, v: Value) bool {
        return switch (t) {
            .any => true,
            .never => false,
            .none => v == .none,
            .bool => v == .bool,
            .int => v == .int,
            .float => v == .float,
            .str => v == .string,
            .callable => switch (v) {
                .function, .builtin, .bound, .record_type, .enum_type, .partial => true,
                // A host value that can be called (a provider type of the host's, as the prelude's `ctor: typing.Callable` takes one).
                .host => |h| h.kind.call != null,
                else => false,
            },
            .list => |x| v == .list and all(x, v.list.items.items),
            .dict => |kv| v == .dict and for (v.dict.map.keys(), v.dict.map.values()) |k, x| {
                if (!kv[0].matches(k.value) or !kv[1].matches(x)) break false;
            } else true,
            .tuple => v == .tuple,
            .tuple_of => |xs| v == .tuple and v.tuple.len == xs.len and for (xs, v.tuple) |x, y| {
                if (!x.matches(y)) break false;
            } else true,
            .tuple_variadic => |x| v == .tuple and all(x, v.tuple),
            .@"union" => |xs| for (xs) |x| {
                if (x.matches(v)) break true;
            } else false,
            .set => |x| v == .set and for (v.set.map.keys()) |k| {
                if (!x.matches(k.value)) break false;
            } else true,
            .iterable => |x| switch (v) {
                .list => |l| all(x, l.items.items),
                .tuple => |items| all(x, items),
                .dict => |d| for (d.map.keys()) |k| {
                    if (!x.matches(k.value)) break false;
                } else true,
                .set => |st| for (st.map.keys()) |k| {
                    if (!x.matches(k.value)) break false;
                } else true,
                .range => x.* == .any or x.* == .int,
                else => false,
            },
            .custom => |c| c.matches(c.id, v),
        };
    }
};

fn all(t: *const Type, xs: []const Value) bool {
    for (xs) |x| if (!t.matches(x)) return false;
    return true;
}

/// A type the host defines (a record type or an enum type of the builtins): its name, its identity, and the test of a value, which is
/// given the identity.
pub const Custom = struct {
    name: []const u8,
    id: u64,
    matches: *const fn (id: u64, v: Value) bool,
};

pub const any: Type = .any;
pub const int: Type = .int;
pub const float: Type = .float;
pub const str: Type = .str;
pub const @"bool": Type = .bool;
pub const callable: Type = .callable;
pub const list: Type = .{ .list = &any };
pub const dict: Type = .{ .dict = .{ &any, &any } };
pub const tuple: Type = .tuple;
pub const never: Type = .never;
pub const set: Type = .{ .set = &any };
pub const iterable: Type = .{ .iterable = &any };
/// `range`: a range value, as upstream's `range` is declared `as_type = Range`.
pub const range: Type = .{ .custom = &range_custom };
const range_custom: Custom = .{ .name = "range", .id = 0, .matches = isRange };

fn isRange(_: u64, v: Value) bool {
    return v == .range;
}
/// `struct`: a struct (not a namespace such as `typing`), as upstream's `struct` is declared `as_type = Struct`
/// (starlark-rust/starlark/src/values/types/structs/structs.rs).
pub const structure: Type = .{ .custom = &struct_custom };
const struct_custom: Custom = .{ .name = "struct", .id = 0, .matches = isStruct };

fn isStruct(_: u64, v: Value) bool {
    return v == .structure and v.structure.kind == .structure;
}

/// Checks `v` against `t`: the error names the value, its type, the annotation and the parameter (`param`), or the return type.
pub fn check(ev: *Eval, t: *const Type, v: Value, param: ?[]const u8) Error!void {
    if (t.matches(v)) return;
    const text = try value.toStr(ev, v);
    var annotation: std.Io.Writer.Allocating = .init(ev.arena);
    t.format(&annotation.writer) catch return ev.oom();
    const what = if (param) |p| try std.mem.concat(ev.arena, u8, &.{ "argument `", p, "`" }) else "return type";
    return ev.fail("Value `{}` of type `{}` does not match the type annotation `{}` for {}", &.{ .{ .s = text }, .{ .t = v }, .{ .s = annotation.written() }, .{ .s = what } });
}

/// The type the annotation `e` names. The parser lets only type shapes through (validate.zig, `typeExpr`): names and dotted names, which
/// are evaluated (they are globals or builtins: resolve.zig) and their values read as types (`fromValue`); `A | B`; `T[...]`; a tuple of
/// types; a list of types (a union); and `...`.
pub fn compile(ev: *Eval, e: *const Expr) Error!*const Type {
    switch (e.node) {
        // The parser lets no other operator through.
        .op => |o| return union2(ev, try compile(ev, o.lhs), try compile(ev, o.rhs)),
        .index => |x| {
            const base = try compile(ev, x.object);
            const args: []const *Expr = if (x.index.node == .tuple) x.index.node.tuple else &.{x.index};
            return applied(ev, e, base, args, x.index.node == .tuple);
        },
        .index2 => |x| {
            const base = try compile(ev, x.object);
            return applied(ev, e, base, &.{ x.first, x.second }, false);
        },
        .tuple => |xs| {
            const members = try ev.arena.alloc(*const Type, xs.len);
            for (xs, members) |x, *m| m.* = try compile(ev, x);
            return new(ev, .{ .tuple_of = members });
        },
        // The parser refuses a list of fewer than two.
        .list => |xs| {
            var u = try compile(ev, xs[0]);
            for (xs[1..]) |x| u = try union2(ev, u, try compile(ev, x));
            return u;
        },
        // `...` alone: the parser refuses every other literal.
        .literal => return invalid(ev, "..."),
        else => return fromValue(ev, try ev.eval(e)),
    }
}

fn invalid(ev: *Eval, text: []const u8) Error {
    return ev.fail("Type `{}` is not a valid type annotation", &.{.{ .s = text }});
}

fn new(ev: *Eval, t: Type) Error!*const Type {
    const p = try ev.arena.create(Type);
    p.* = t;
    return p;
}

/// `a | b`, with the members of a union that is either one in it.
fn union2(ev: *Eval, a: *const Type, b: *const Type) Error!*const Type {
    var members: std.ArrayList(*const Type) = .empty;
    for ([_]*const Type{ a, b }) |x| switch (x.*) {
        .@"union" => |xs| try members.appendSlice(ev.arena, xs),
        else => try members.append(ev.arena, x),
    };
    return new(ev, .{ .@"union" = members.items });
}

/// The type a value names, as starlark-rust's `TypeCompiled::new` reads one: `None`; a builtin that is a type (`int`, `list`, `struct`);
/// a type value (`typing.Any`); a record type or an enum type a global names (its records, its values); a host value whose kind names a
/// type (value.zig, `HostKind.as_type`); a tuple of types; a list of two or more types (a union). Anything else is refused, a string, a dict and a short list with upstream's hint.
pub fn fromValue(ev: *Eval, v: Value) Error!*const Type {
    switch (v) {
        .none => return new(ev, .none),
        .type => |t| return t,
        .builtin => |b| if (b.as_type) |t| return t,
        .record_type => |r| if (r.name) |n| return custom(ev, n, r.id, isRecordOf),
        .enum_type => |e| if (e.name) |n| return custom(ev, n, e.id, isEnumOf),
        .host => |h| if (h.kind.as_type) |f| if (f(h.ptr)) |t| return t,
        .string => |s| return ev.fail("String literals are not allowed in type expressions: `{}`", &.{.{ .s = s }}),
        .tuple => |xs| {
            const members = try ev.arena.alloc(*const Type, xs.len);
            for (xs, members) |x, *m| m.* = try fromValue(ev, x);
            return new(ev, .{ .tuple_of = members });
        },
        .list => |l| {
            const xs = l.items.items;
            if (xs.len < 2) return ev.fail("`[X]` cannot be used as type, perhaps you meant `list[X]`", &.{});
            var u = try fromValue(ev, xs[0]);
            for (xs[1..]) |x| u = try union2(ev, u, try fromValue(ev, x));
            return u;
        },
        .dict => return ev.fail("`{A: B}` cannot be used as type, perhaps you meant `dict[A, B]`", &.{}),
        else => {},
    }
    return invalid(ev, try value.toStr(ev, v));
}

/// `a | b` of two values that name types (`int | None`, `Artifact | None`, a record type `| None`), as starlark-rust's `|` on types
/// makes a union when the program runs: the type value of their union. Null when either names no type, so `|` on other values is
/// refused as before.
pub fn unionValue(ev: *Eval, a: Value, b: Value) Error!?Value {
    if (!namesType(a) or !namesType(b)) return null;
    return .{ .type = try union2(ev, try fromValue(ev, a), try fromValue(ev, b)) };
}

/// Whether `fromValue` reads `v` as a type without refusing it: None, a type value, a builtin that is a type, a record or enum type a
/// global names, or a host value whose kind names a type. A tuple or list of types is not an operand of `|`.
fn namesType(v: Value) bool {
    return switch (v) {
        .none, .type => true,
        .builtin => |b| b.as_type != null,
        .record_type => |r| r.name != null,
        .enum_type => |e| e.name != null,
        .host => |h| if (h.kind.as_type) |f| f(h.ptr) != null else false,
        else => false,
    };
}

fn custom(ev: *Eval, name: []const u8, id: u64, matches: *const fn (id: u64, v: Value) bool) Error!*const Type {
    const c = try ev.arena.create(Custom);
    c.* = .{ .name = name, .id = id, .matches = matches };
    return new(ev, .{ .custom = c });
}

/// Whether `v` is a record of a record type of the identity `id` (upstream's `RecordTypeMatcher`).
fn isRecordOf(id: u64, v: Value) bool {
    return v == .record and v.record.ty.id == id;
}

/// Whether `v` is a value of an enum type of the identity `id` (upstream's `EnumTypeMatcher`).
fn isEnumOf(id: u64, v: Value) bool {
    return v == .enum_value and v.enum_value.ty.id == id;
}

/// `list[T]`, `dict[K, V]` and `tuple[A, B]` evaluated as values, as `field(list[int])` does: the type the annotation compiles to, or null
/// for any other base or a `dict` not given two types.
pub fn appliedValue(ev: *Eval, base: *const Type, index: Value) Error!?*const Type {
    switch (base.*) {
        .list => return try new(ev, .{ .list = try fromValue(ev, index) }),
        .dict => if (index == .tuple and index.tuple.len == 2) {
            return try new(ev, .{ .dict = .{ try fromValue(ev, index.tuple[0]), try fromValue(ev, index.tuple[1]) } });
        },
        .tuple => return try fromValue(ev, if (index == .tuple) index else Value{ .tuple = &.{index} }),
        .set => return try new(ev, .{ .set = try fromValue(ev, index) }),
        .iterable => return try new(ev, .{ .iterable = try fromValue(ev, index) }),
        // `typing.Callable[[A, B], R]`: its parameters and result are not checked (the module comment).
        .callable => return &callable,
        else => {},
    }
    return null;
}

/// `base[args]`: `list[T]`, `set[T]`, `typing.Iterable[T]`, `typing.Callable[[A, B], R]`, `dict[K, V]`, `tuple[A, B, ...]` or
/// `tuple[T, ...]`; `paren`: the index is one tuple in parentheses (`list[(A, B)]`, the only way the parser reads more than two
/// expressions). Anything else is refused, named by its text.
fn applied(ev: *Eval, e: *const Expr, base: *const Type, args: []const *Expr, paren: bool) Error!*const Type {
    switch (base.*) {
        // `list[(A, B)]`: the index is one expression, a tuple, so the items are of that tuple type (as `x[a, b, c]` is `x[(a, b, c)]`).
        .list => if (args.len == 1) return new(ev, .{ .list = try compile(ev, args[0]) }) else if (paren) return new(ev, .{ .list = try compile(ev, e.node.index.index) }),
        .set => if (args.len == 1) return new(ev, .{ .set = try compile(ev, args[0]) }) else if (paren) return new(ev, .{ .set = try compile(ev, e.node.index.index) }),
        .iterable => if (args.len == 1) return new(ev, .{ .iterable = try compile(ev, args[0]) }),
        // `typing.Callable[[A, B], R]`: its parameters and result are not checked (the module comment).
        .callable => if (args.len == 2) return &callable,
        .dict => if (args.len == 2) return new(ev, .{ .dict = .{ try compile(ev, args[0]), try compile(ev, args[1]) } }),
        .tuple => {
            const last = args[args.len - 1];
            if (args.len == 2 and last.node == .literal) return new(ev, .{ .tuple_variadic = try compile(ev, args[0]) });
            const xs = try ev.arena.alloc(*const Type, args.len);
            for (args, xs) |a, *x| x.* = try compile(ev, a);
            return new(ev, .{ .tuple_of = xs });
        },
        else => {},
    }
    return invalid(ev, std.fmt.allocPrint(ev.arena, "{f}", .{e.*}) catch return ev.oom());
}
