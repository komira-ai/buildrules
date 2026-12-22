//! The predeclared names of every module (the universe): the constants `None`, `True` and `False`; the types that annotations name
//! (`bool`, `dict`, `float`, `int`, `list`, `range`, `set`, `str`, `tuple`, and `typing.Any`, `typing.Callable`, `typing.Iterable` and
//! `typing.Never`); the global functions of
//! starlark-rust (`stdlib/funcs/other.rs`, `min_max.rs`, `zip.rs`, `values/types/num/globals.rs`, `values/types/string/globals.rs`,
//! `values/typing/type_compiled/globals.rs`): `abs`, `all`, `any`, `chr`, `dir`, `enumerate`, `fail`, `getattr`, `hasattr`, `hash`,
//! `isinstance`, `len`, `max`, `min`, `ord`, `print`, `range`, `repr`, `reversed`, `sorted`, `type` and `zip`, with `set` and `struct`,
//! which are only made here (their methods are the builtins'); and the library extensions Buck2's dialects have: `record` and `field`
//! (record.zig), `enum` (enums.zig), `partial` (partial.zig), the namespace `json` (json.zig), and `filter`, `map` and `namespace`
//! (extra.zig).
//! Parameters are bound by args.zig; a text that starlark-go's scripts check (starlark/conformance/data/eval_go) is starlark-go's.

const std = @import("std");
const Allocator = std.mem.Allocator;
const big = std.math.big.int;
const Limb = std.math.big.Limb;
const value = @import("value.zig");
const Value = value.Value;
const Builtin = value.Builtin;
const Args = value.Args;
const args_mod = @import("args.zig");
const bind = args_mod.bind;
const wrongType = args_mod.wrongType;
const call = @import("call.zig");
const int = @import("int.zig");
const interp = @import("interp.zig");
const ops = @import("ops.zig");
const types = @import("types.zig");
const float = @import("float.zig");
const resolve = @import("resolve.zig");
const extensions = @import("extra.zig");
const Eval = interp.Eval;
const Error = interp.Error;

fn builtin(comptime name: []const u8, f: *const fn (ev: *Eval, self: ?Value, args: Args) Error!Value, as_type: ?*const types.Type) Builtin {
    return .{ .name = name, .call = f, .as_type = as_type };
}

const b_abs = builtin("abs", absFn, null);
const b_all = builtin("all", allFn, null);
const b_any = builtin("any", anyFn, null);
const b_bool = builtin("bool", boolFn, &types.bool);
const b_chr = builtin("chr", chrFn, null);
const b_dict = builtin("dict", dictFn, &types.dict);
const b_dir = builtin("dir", dirFn, null);
const b_enum = builtin("enum", @import("enums.zig").enumFn, null);
const b_enumerate = builtin("enumerate", enumerateFn, null);
const b_fail = builtin("fail", failFn, null);
const b_field = builtin("field", @import("record.zig").fieldFn, null);
const b_float = builtin("float", float.floatFn, &types.float);
const b_getattr = builtin("getattr", getattrFn, null);
const b_hasattr = builtin("hasattr", hasattrFn, null);
const b_hash = builtin("hash", hashFn, null);
const b_int = builtin("int", intFn, &types.int);
const b_isinstance = builtin("isinstance", isinstanceFn, null);
const b_len = builtin("len", lenFn, null);
const b_list = builtin("list", listFn, &types.list);
const b_max = builtin("max", maxFn, null);
const b_min = builtin("min", minFn, null);
const b_ord = builtin("ord", ordFn, null);
const b_partial = builtin("partial", @import("partial.zig").partialFn, null);
const b_print = builtin("print", printFn, null);
const b_range = builtin("range", rangeFn, &types.range);
const b_record = builtin("record", @import("record.zig").recordFn, null);
const b_repr = builtin("repr", reprFn, null);
const b_reversed = builtin("reversed", reversedFn, null);
const b_set = builtin("set", setFn, &types.set);
const b_sorted = builtin("sorted", sortedFn, null);
const b_str = builtin("str", strFn, &types.str);
const b_struct = builtin("struct", structFn, &types.structure);
const b_tuple = builtin("tuple", tupleFn, &types.tuple);
const b_type = builtin("type", typeFn, null);
const b_zip = builtin("zip", zipFn, null);

var typing: value.Struct = .{
    .names = &.{ "Any", "Callable", "Iterable", "Never" },
    .values = &.{ .{ .type = &types.any }, .{ .type = &types.callable }, .{ .type = &types.iterable }, .{ .type = &types.never } },
    .kind = .namespace,
};

/// The universe, sorted by name.
pub const universe: resolve.Predeclared = .{
    .names = &.{
        "False",
        "None",
        "True",
        "abs",
        "all",
        "any",
        "bool",
        "chr",
        "dict",
        "dir",
        "enum",
        "enumerate",
        "fail",
        "field",
        "filter",
        "float",
        "getattr",
        "hasattr",
        "hash",
        "int",
        "isinstance",
        "json",
        "len",
        "list",
        "map",
        "max",
        "min",
        "namespace",
        "ord",
        "partial",
        "print",
        "range",
        "record",
        "repr",
        "reversed",
        "set",
        "sorted",
        "str",
        "struct",
        "tuple",
        "type",
        "typing",
        "zip",
    },
    .values = &.{
        Value.false,
        .none,
        Value.true,
        .{ .builtin = &b_abs },
        .{ .builtin = &b_all },
        .{ .builtin = &b_any },
        .{ .builtin = &b_bool },
        .{ .builtin = &b_chr },
        .{ .builtin = &b_dict },
        .{ .builtin = &b_dir },
        .{ .builtin = &b_enum },
        .{ .builtin = &b_enumerate },
        .{ .builtin = &b_fail },
        .{ .builtin = &b_field },
        .{ .builtin = &extensions.b_filter },
        .{ .builtin = &b_float },
        .{ .builtin = &b_getattr },
        .{ .builtin = &b_hasattr },
        .{ .builtin = &b_hash },
        .{ .builtin = &b_int },
        .{ .builtin = &b_isinstance },
        .{ .structure = &@import("json.zig").namespace },
        .{ .builtin = &b_len },
        .{ .builtin = &b_list },
        .{ .builtin = &extensions.b_map },
        .{ .builtin = &b_max },
        .{ .builtin = &b_min },
        .{ .builtin = &extensions.b_namespace },
        .{ .builtin = &b_ord },
        .{ .builtin = &b_partial },
        .{ .builtin = &b_print },
        .{ .builtin = &b_range },
        .{ .builtin = &b_record },
        .{ .builtin = &b_repr },
        .{ .builtin = &b_reversed },
        .{ .builtin = &b_set },
        .{ .builtin = &b_sorted },
        .{ .builtin = &b_str },
        .{ .builtin = &b_struct },
        .{ .builtin = &b_tuple },
        .{ .builtin = &b_type },
        .{ .structure = &typing },
        .{ .builtin = &b_zip },
    },
};

/// `base` and `extra` (each sorted by name, with no name in both) as one table sorted by name.
pub fn merge(arena: Allocator, base: resolve.Predeclared, extra: resolve.Predeclared) Allocator.Error!resolve.Predeclared {
    const n = base.names.len + extra.names.len;
    const names = try arena.alloc([]const u8, n);
    const values = try arena.alloc(Value, n);
    var i: usize = 0;
    var j: usize = 0;
    for (names, values) |*name, *v| {
        const from_base = j == extra.names.len or (i < base.names.len and std.mem.order(u8, base.names[i], extra.names[j]) == .lt);
        if (from_base) {
            name.* = base.names[i];
            v.* = base.values[i];
            i += 1;
        } else {
            name.* = extra.names[j];
            v.* = extra.values[j];
            j += 1;
        }
    }
    return .{ .names = names, .values = values };
}

/// The one positional-only argument `param` of a builtin (null when it is optional and not given).
fn one(ev: *Eval, name: []const u8, args: Args, comptime param: []const u8, comptime required: bool) Error!?Value {
    var out: [1]?Value = undefined;
    try bind(ev, name, args, &.{.{ .name = param, .positional_only = true, .required = required }}, &out);
    return out[0];
}

/// Whether `v` can be iterated over (ops.zig, `iterate`).
fn isIterable(v: Value) bool {
    var it = ops.iterator(v) orelse return false;
    it.end();
    return true;
}

/// Whether `v` can be called.
fn isCallable(v: Value) bool {
    return types.callable.matches(v);
}

/// The error of the parameter `param` of `func` given `v` when it is not an iterable.
fn requireIterable(ev: *Eval, func: []const u8, param: []const u8, v: Value) Error!void {
    if (!isIterable(v)) return wrongType(ev, func, param, v, "iterable");
}

/// `f(x)`.
fn call1(ev: *Eval, f: Value, x: Value) Error!Value {
    const xs = [1]Value{x};
    return call.callValue(ev, f, .{ .positional = &xs });
}

/// `abs(x)`: the magnitude of an int or a float.
fn absFn(ev: *Eval, _: ?Value, args: Args) Error!Value {
    const x = (try one(ev, "abs", args, "x", true)).?;
    return switch (x) {
        .int => |i| if (int.sign(i) < 0) Value{ .int = try int.neg(ev.arena, i) } else x,
        .float => |f| Value{ .float = @abs(f) },
        else => wrongType(ev, "abs", "x", x, "int or float"),
    };
}

/// `all(iterable)` and `any(iterable)`: the first item whose truth is `stop_on` ends the iteration with `stop_on`; with none, the result
/// is `!stop_on`.
fn allAny(ev: *Eval, args: Args, comptime name: []const u8, comptime stop_on: bool) Error!Value {
    const x = (try one(ev, name, args, "iterable", true)).?;
    var it = ops.iterator(x) orelse return wrongType(ev, name, "iterable", x, "iterable");
    defer it.end();
    while (it.next()) |item| {
        // A range gives its items without allocating, so only the step limit bounds a long one.
        try ev.step();
        if (item.truth() == stop_on) return .{ .bool = stop_on };
    }
    return .{ .bool = !stop_on };
}

/// `all(iterable)`: whether every item is true (starlark-rust `other.rs`).
fn allFn(ev: *Eval, _: ?Value, args: Args) Error!Value {
    return allAny(ev, args, "all", false);
}

/// `any(iterable)`: whether some item is true (starlark-rust `other.rs`).
fn anyFn(ev: *Eval, _: ?Value, args: Args) Error!Value {
    return allAny(ev, args, "any", true);
}

fn boolFn(ev: *Eval, _: ?Value, args: Args) Error!Value {
    const x = try one(ev, "bool", args, "x", false) orelse return Value.false;
    return .{ .bool = x.truth() };
}

/// `chr(i)`: the string of the code point `i`.
fn chrFn(ev: *Eval, _: ?Value, args: Args) Error!Value {
    try args.count(ev, "chr", 1, 1);
    const x = args.positional[0];
    if (x != .int) return ev.fail("chr: got {}, want int", &.{.{ .t = x }});
    const c = int.toI64(x.int) orelse -1;
    if (c < 0 or c > 0x10ffff or (c >= 0xd800 and c <= 0xdfff)) return ev.fail("chr: Unicode code point {} out of range", &.{.{ .v = x }});
    var buf: [4]u8 = undefined;
    return .{ .string = try ev.arena.dupe(u8, utf8(@intCast(c), &buf)) };
}

/// The UTF-8 bytes of the code point `c` (not a surrogate: `chr` refuses those).
fn utf8(c: u21, buf: *[4]u8) []const u8 {
    if (c < 0x80) {
        buf[0] = @intCast(c);
        return buf[0..1];
    }
    const n: usize = if (c < 0x800) 2 else if (c < 0x10000) 3 else 4;
    const lead = [_]u8{ 0, 0, 0xc0, 0xe0, 0xf0 };
    var rest = c;
    var i = n;
    while (i > 1) {
        i -= 1;
        buf[i] = 0x80 | @as(u8, @intCast(rest & 0x3f));
        rest >>= 6;
    }
    buf[0] = lead[n] | @as(u8, @intCast(rest));
    return buf[0..n];
}

/// `dict(pairs={}, **kwargs)`: the pairs of an iterable (or the entries of a dict), then the named arguments.
fn dictFn(ev: *Eval, _: ?Value, args: Args) Error!Value {
    var out: [1]?Value = undefined;
    try bind(ev, "dict", .{ .positional = args.positional }, &.{.{ .name = "pairs", .positional_only = true }}, &out);
    const d = try ops.newDict(ev);
    if (out[0]) |from| {
        if (from == .dict) {
            for (from.dict.map.keys(), from.dict.map.values()) |k, v| try d.put(ev, k.value, v);
        } else {
            for (try ops.items(ev, from, "dict")) |pair| {
                const kv = ops.unpack(ev, pair, 2) catch |e| {
                    return if (e == error.Starlark) ev.fail("dict: got {}, want a pair", &.{.{ .v = pair }}) else e;
                };
                try d.put(ev, kv[0], kv[1]);
            }
        }
    }
    for (args.named) |n| try d.put(ev, .{ .string = n.name }, n.value);
    return .{ .dict = d };
}

fn lessName(_: void, a: Value, b: Value) bool {
    return std.mem.order(u8, a.string, b.string) == .lt;
}

/// `dir(x)`: a new list of the names of the attributes of `x` (ops.zig, `attrNames`), sorted.
fn dirFn(ev: *Eval, _: ?Value, args: Args) Error!Value {
    const x = (try one(ev, "dir", args, "a", true)).?;
    const names = try ops.attrNames(ev, x);
    const l = try ops.newList(ev, names.len);
    for (names) |n| l.items.appendAssumeCapacity(.{ .string = n });
    std.mem.sort(Value, l.items.items, {}, lessName);
    return .{ .list = l };
}

/// `enumerate(iterable, start=0)`: a new list of `(index, item)` pairs, the first index being `start`.
fn enumerateFn(ev: *Eval, _: ?Value, args: Args) Error!Value {
    var out: [2]?Value = undefined;
    try bind(ev, "enumerate", args, &.{ .{ .name = "iterable", .required = true, .positional_only = true }, .{ .name = "start" } }, &out);
    try requireIterable(ev, "enumerate", "iterable", out[0].?);
    var start = int.fromI64(0);
    if (out[1]) |s| {
        if (s != .int) return wrongType(ev, "enumerate", "start", s, "int");
        start = s.int;
    }
    const xs = try ops.items(ev, out[0].?, null);
    const l = try ops.newList(ev, xs.len);
    for (xs, 0..) |x, k| {
        const pair = try ev.arena.alloc(Value, 2);
        pair[0] = .{ .int = try int.add(ev.arena, start, int.fromI64(@intCast(k))) };
        pair[1] = x;
        l.items.appendAssumeCapacity(.{ .tuple = pair });
    }
    return .{ .list = l };
}

/// `fail(*args, sep=" ")`: stops the evaluation with `fail: ` and the `str` of each argument, separated by `sep`.
fn failFn(ev: *Eval, _: ?Value, args: Args) Error!Value {
    var sep: []const u8 = " ";
    for (args.named) |n| {
        if (!std.mem.eql(u8, n.name, "sep")) return ev.fail("fail: unexpected keyword argument \"{}\"", &.{.{ .s = n.name }});
        if (n.value != .string) return wrongType(ev, "fail", "sep", n.value, "string");
        sep = n.value.string;
    }
    var out: std.Io.Writer.Allocating = .init(ev.arena);
    out.writer.writeAll("fail: ") catch return ev.oom();
    for (args.positional, 0..) |x, i| {
        if (i != 0) out.writer.writeAll(sep) catch return ev.oom();
        value.writeStr(&out.writer, x) catch return ev.oom();
    }
    return ev.fail("{}", &.{.{ .s = out.written() }});
}

/// The name of an attribute: the argument `v` of the parameter `attr` of `func`, which must be a string.
fn attrName(ev: *Eval, func: []const u8, v: Value) Error![]const u8 {
    if (v != .string) return wrongType(ev, func, "attr", v, "string");
    return v.string;
}

const attr_params = [_]args_mod.Param{
    .{ .name = "a", .required = true, .positional_only = true },
    .{ .name = "attr", .required = true, .positional_only = true },
    .{ .name = "default", .positional_only = true },
};

/// `getattr(a, attr, default)`: the attribute of `a`; `default` when `a` has none, and the error of `a.attr` when there is no default.
fn getattrFn(ev: *Eval, _: ?Value, args: Args) Error!Value {
    var out: [3]?Value = undefined;
    try bind(ev, "getattr", args, &attr_params, &out);
    const name = try attrName(ev, "getattr", out[1].?);
    if (try ops.attr(ev, out[0].?, name)) |v| return v;
    if (out[2]) |default| return default;
    return ops.getAttr(ev, out[0].?, name);
}

/// `hasattr(a, attr)`: whether `a` has the attribute.
fn hasattrFn(ev: *Eval, _: ?Value, args: Args) Error!Value {
    var out: [2]?Value = undefined;
    try bind(ev, "hasattr", args, attr_params[0..2], &out);
    const name = try attrName(ev, "hasattr", out[1].?);
    return .{ .bool = try ops.attr(ev, out[0].?, name) != null };
}

/// `hash(a)`: the hash of a string as Java's `String.hashCode` (the spec's): a polynomial of its UTF-16 code units, in 32 bits.
fn hashFn(ev: *Eval, _: ?Value, args: Args) Error!Value {
    const a = (try one(ev, "hash", args, "a", true)).?;
    if (a != .string) return wrongType(ev, "hash", "a", a, "string");
    var h: u32 = 0;
    var it = std.unicode.Utf8View.initUnchecked(a.string).iterator();
    while (it.nextCodepoint()) |c| {
        if (c < 0x10000) {
            h = h *% 31 +% c;
        } else {
            h = (h *% 31 +% (0xd7c0 + (c >> 10))) *% 31 +% (0xdc00 + (c & 0x3ff));
        }
    }
    return Value.of(@as(i32, @bitCast(h)));
}

/// `int(s, base)` of a string (starlark-rust `values/types/int/view.rs`): an optional sign, then digits in `base`, with the prefix `0b`,
/// `0o` or `0x` of the base dropped. `base` 0 takes the base from the prefix (10 without one) and refuses a decimal with a leading 0; a
/// `base` that is not given reads the same but allows the leading 0 (`int("0755")` is 755).
pub fn parseInt(ev: *Eval, s: []const u8, base: ?i32) Error!Value {
    var b: i32 = base orelse 0;
    if (b == 1 or b < 0 or b > 36) return ev.fail("{} is not a valid base, int() base must be >= 2 and <= 36", &.{.{ .n = b }});
    var digits = s;
    var negate = false;
    if (digits.len > 0 and (digits[0] == '+' or digits[0] == '-')) {
        negate = digits[0] == '-';
        digits = digits[1..];
    }
    const prefix: u8 = if (digits.len >= 2 and digits[0] == '0') std.ascii.toLower(digits[1]) else 0;
    if (b == 0) {
        b = switch (prefix) {
            'b' => 2,
            'o' => 8,
            'x' => 16,
            else => 10,
        };
        if (b == 10 and base != null and digits.len > 1 and digits[0] == '0' and std.mem.indexOfNone(u8, digits, "0") != null) {
            return ev.fail("Cannot parse `{}` as an integer with base 0, integer cannot have leading 0", &.{.{ .s = digits }});
        }
    }
    if ((b == 2 and prefix == 'b') or (b == 8 and prefix == 'o') or (b == 16 and prefix == 'x')) digits = digits[2..];
    if (digits.len > 0 and (digits[0] == '+' or digits[0] == '-')) return ev.fail("Cannot parse `{}` as an integer", &.{.{ .s = digits }});
    const base_u8: u8 = @intCast(b);
    const limbs = try ev.arena.alloc(Limb, big.calcSetStringLimbCount(base_u8, digits.len));
    const scratch = try ev.arena.alloc(Limb, big.calcSetStringLimbsBufferLen(base_u8, digits.len));
    var m = big.Mutable.init(limbs, 0);
    const parsed = digits.len != 0 and std.mem.indexOfScalar(u8, digits, '_') == null;
    if (!parsed or std.meta.isError(m.setString(base_u8, digits, scratch, null))) {
        return ev.fail("Cannot parse `{}` as an integer in base {}", &.{ .{ .s = digits }, .{ .n = b } });
    }
    m.positive = !negate or m.eqlZero();
    const c = m.toConst();
    return .{ .int = if (c.toInt(i64)) |v| int.fromI64(v) else |_| .{ .big = c } };
}

/// `int(a=0, base=...)`: an int, a float truncated toward zero, a bool as 0 or 1, or a string read in `base`.
fn intFn(ev: *Eval, _: ?Value, args: Args) Error!Value {
    var out: [2]?Value = undefined;
    try bind(ev, "int", args, &.{ .{ .name = "a", .positional_only = true }, .{ .name = "base" } }, &out);
    var base: ?i32 = null;
    if (out[1]) |b| base = try args_mod.int32(ev, "int", "base", b, "int");
    const x = out[0] orelse Value.of(0);
    if (x == .string) return parseInt(ev, x.string, base);
    if (base) |b| return ev.fail("int() cannot convert non-string with explicit base '{}'", &.{.{ .n = b }});
    return switch (x) {
        .int => x,
        .bool => |b| Value.of(@intFromBool(b)),
        .float => |f| if (std.math.isFinite(f)) Value{ .int = try int.fromFloat(ev.arena, f) } else if (std.math.isNan(f))
            ev.fail("int: cannot convert float NaN to integer", &.{})
        else
            ev.fail("int: cannot convert float infinity to integer", &.{}),
        else => wrongType(ev, "int", "a", x, "int, float, bool or string"),
    };
}

/// `len(a)`: the characters of a string, the items of a collection.
fn lenFn(ev: *Eval, _: ?Value, args: Args) Error!Value {
    const x = (try one(ev, "len", args, "a", true)).?;
    const n: u64 = switch (x) {
        .string => |s| @import("starlark_syntax").token.charCount(s),
        .tuple => |t| t.len,
        .list => |l| l.items.items.len,
        .dict => |d| d.map.count(),
        .set => |s| s.map.count(),
        .range => |r| r.len(),
        .enum_type => |t| t.values.len,
        .host => |h| if (h.kind.len) |f| try f(ev, h.ptr) else return ev.fail("len: value of type {} has no len", &.{.{ .t = x }}),
        else => return ev.fail("len: value of type {} has no len", &.{.{ .t = x }}),
    };
    // Only a range holds more than the largest i64 (`range(-2**63, 2**63 - 1)`).
    return .{ .int = try int.fromU64(ev.arena, n) };
}

/// `list(a=[])`: a new list of the items.
fn listFn(ev: *Eval, _: ?Value, args: Args) Error!Value {
    const l = try ops.newList(ev, 0);
    if (try one(ev, "list", args, "a", false)) |x| try l.items.appendSlice(ev.arena, try ops.items(ev, x, "list"));
    return .{ .list = l };
}

/// `min` and `max`: the item of the one iterable or of the arguments that no other item is before (`min`) or after (`max`), by the
/// ordering of `key(item)` when `key` is given. Of equal items the first wins. `want` is the order of the best so far to the next that
/// replaces it.
fn minMax(ev: *Eval, args: Args, comptime name: []const u8, want: std.math.Order) Error!Value {
    var key: ?Value = null;
    for (args.named) |n| {
        if (!std.mem.eql(u8, n.name, "key")) return ev.fail(name ++ ": unexpected keyword argument \"{}\"", &.{.{ .s = n.name }});
        if (!isCallable(n.value)) return wrongType(ev, name, "key", n.value, "callable");
        key = n.value;
    }
    if (args.positional.len == 0) return ev.fail(name ++ " requires at least one positional argument", &.{});
    var xs = args.positional;
    if (xs.len == 1) {
        if (!isIterable(xs[0])) return ev.fail(name ++ ": {} value is not iterable", &.{.{ .t = xs[0] }});
        xs = try ops.items(ev, xs[0], null);
    }
    if (xs.len == 0) return ev.fail(name ++ ": argument is an empty sequence", &.{});
    var best = xs[0];
    var best_key = if (key) |k| try call1(ev, k, best) else best;
    for (xs[1..]) |x| {
        const x_key = if (key) |k| try call1(ev, k, x) else x;
        if (try value.compare(ev, best_key, x_key, "<") == want) {
            best = x;
            best_key = x_key;
        }
    }
    return best;
}

/// `max(*args, key=None)` (starlark-rust `min_max.rs`).
fn maxFn(ev: *Eval, _: ?Value, args: Args) Error!Value {
    return minMax(ev, args, "max", .lt);
}

/// `min(*args, key=None)` (starlark-rust `min_max.rs`).
fn minFn(ev: *Eval, _: ?Value, args: Args) Error!Value {
    return minMax(ev, args, "min", .gt);
}

/// `ord(a)`: the code point of a string of one character (starlark-rust `string/globals.rs`).
fn ordFn(ev: *Eval, _: ?Value, args: Args) Error!Value {
    const a = (try one(ev, "ord", args, "a", true)).?;
    if (a != .string) return ev.fail("ord(): expected string or bytes, got '{}'", &.{.{ .t = a }});
    if (@import("starlark_syntax").token.charCount(a.string) != 1) return ev.fail("ord(): {} is not a single character string", &.{.{ .v = a }});
    var it = std.unicode.Utf8View.initUnchecked(a.string).iterator();
    return Value.of(it.nextCodepoint().?);
}

/// `print(*args)`: the `str` of each argument, separated by spaces, as a line of the session's output.
fn printFn(ev: *Eval, _: ?Value, args: Args) Error!Value {
    try args.noNamed(ev, "print");
    var out: std.Io.Writer.Allocating = .init(ev.arena);
    for (args.positional, 0..) |x, i| {
        if (i != 0) out.writer.writeByte(' ') catch return ev.oom();
        value.writeStr(&out.writer, x) catch return ev.oom();
    }
    out.writer.writeByte('\n') catch return ev.oom();
    try ev.session.print(out.written());
    return .none;
}

/// A bound of a range: the int `v` of the parameter `param` of `range`, which must fit an i64.
fn rangeBound(ev: *Eval, param: []const u8, v: Value) Error!i64 {
    if (v != .int) return wrongType(ev, "range", param, v, "int");
    return int.toI64(v.int) orelse return ev.fail("range: value {} out of range (want value in signed 64-bit range)", &.{.{ .v = v }});
}

/// `range(stop)`, `range(start, stop)`, `range(start, stop, step)`: step is not 0.
fn rangeFn(ev: *Eval, _: ?Value, args: Args) Error!Value {
    var out: [3]?Value = undefined;
    try bind(ev, "range", args, &.{
        .{ .name = "a1", .required = true, .positional_only = true },
        .{ .name = "a2", .positional_only = true },
        .{ .name = "step", .positional_only = true },
    }, &out);
    var start: i64 = 0;
    var stop = try rangeBound(ev, "a1", out[0].?);
    if (out[1]) |v| {
        start = stop;
        stop = try rangeBound(ev, "a2", v);
    }
    const step = if (out[2]) |v| try rangeBound(ev, "step", v) else 1;
    if (step == 0) return ev.fail("Third argument of range (step) cannot be zero", &.{});
    const r = try ev.arena.create(value.Range);
    r.* = .{ .start = start, .stop = stop, .step = step };
    return .{ .range = r };
}

fn reprFn(ev: *Eval, _: ?Value, args: Args) Error!Value {
    return .{ .string = try value.toRepr(ev, (try one(ev, "repr", args, "a", true)).?) };
}

/// `reversed(iterable)`: a new list of the items, last first.
fn reversedFn(ev: *Eval, _: ?Value, args: Args) Error!Value {
    const x = (try one(ev, "reversed", args, "iterable", true)).?;
    try requireIterable(ev, "reversed", "iterable", x);
    const xs = try ops.items(ev, x, null);
    const l = try ops.newList(ev, xs.len);
    var i = xs.len;
    while (i > 0) {
        i -= 1;
        l.items.appendAssumeCapacity(xs[i]);
    }
    return .{ .list = l };
}

/// `set(a=[])`: a new set of the items (each hashable).
fn setFn(ev: *Eval, _: ?Value, args: Args) Error!Value {
    const s = try ev.arena.create(value.Set);
    s.* = .{};
    if (try one(ev, "set", args, "a", false)) |x| {
        for (try ops.items(ev, x, "set")) |item| try s.map.put(ev.arena, try value.keyOf(ev, item), {});
    }
    return .{ .set = s };
}

/// An item to sort and the value it is ordered by.
const Keyed = struct { item: Value, key: Value };

/// Whether the merge of two runs takes `right` before `left`: when `right` is before `left` (after it with `reverse`); equal keys keep
/// their order, so the sort is stable. The order is asked of `compare` with the right key first, so a pair that cannot be ordered
/// names its types in that order (`string < int not implemented`).
fn takesRight(ev: *Eval, left: Value, right: Value, reverse: bool) Error!bool {
    const o = if (reverse) try value.compare(ev, left, right, "<") else try value.compare(ev, right, left, "<");
    return o == .lt;
}

/// `sorted(iterable, *, key=None, reverse=False)`: a new list of the items in ascending order (descending with `reverse`), stable. The sort
/// is a bottom-up merge sort: runs of width 1, 2, 4, ... are merged in pairs (starlark-rust `other.rs` sorts by the same merge).
fn sortedFn(ev: *Eval, _: ?Value, args: Args) Error!Value {
    var out: [3]?Value = undefined;
    try bind(ev, "sorted", args, &.{
        .{ .name = "iterable", .required = true, .positional_only = true },
        .{ .name = "key", .named_only = true },
        .{ .name = "reverse", .named_only = true },
    }, &out);
    try requireIterable(ev, "sorted", "iterable", out[0].?);
    if (out[1]) |k| if (!isCallable(k)) return wrongType(ev, "sorted", "key", k, "callable");
    var reverse = false;
    if (out[2]) |r| {
        if (r != .bool) return wrongType(ev, "sorted", "reverse", r, "bool");
        reverse = r.bool;
    }
    const xs = try ops.items(ev, out[0].?, null);
    var src = try ev.arena.alloc(Keyed, xs.len);
    var dst = try ev.arena.alloc(Keyed, xs.len);
    for (xs, src) |x, *p| p.* = .{ .item = x, .key = if (out[1]) |k| try call1(ev, k, x) else x };
    var width: usize = 1;
    while (width < xs.len) : (width *= 2) {
        var lo: usize = 0;
        while (lo < xs.len) : (lo += 2 * width) {
            const mid = @min(lo + width, xs.len);
            const hi = @min(lo + 2 * width, xs.len);
            var i = lo;
            var j = mid;
            for (dst[lo..hi]) |*slot| {
                const right = if (i == mid) true else if (j == hi) false else try takesRight(ev, src[i].key, src[j].key, reverse);
                if (right) {
                    slot.* = src[j];
                    j += 1;
                } else {
                    slot.* = src[i];
                    i += 1;
                }
            }
        }
        std.mem.swap([]Keyed, &src, &dst);
    }
    const l = try ops.newList(ev, xs.len);
    for (src) |p| l.items.appendAssumeCapacity(p.item);
    return .{ .list = l };
}

fn strFn(ev: *Eval, _: ?Value, args: Args) Error!Value {
    return .{ .string = try value.toStr(ev, (try one(ev, "str", args, "a", true)).?) };
}

/// `struct(**kwargs)`: a struct of the named arguments, in order (starlark-rust `values/types/structs/structs.rs`).
fn structFn(ev: *Eval, _: ?Value, args: Args) Error!Value {
    if (args.positional.len != 0) return ev.fail("Wrong number of positional arguments, expected 0, got {}", &.{.{ .u = args.positional.len }});
    const names = try ev.arena.alloc([]const u8, args.named.len);
    const values = try ev.arena.alloc(Value, args.named.len);
    for (args.named, names, values) |n, *name, *v| {
        name.* = n.name;
        v.* = n.value;
    }
    const s = try ev.arena.create(value.Struct);
    s.* = .{ .names = names, .values = values };
    return .{ .structure = s };
}

/// `tuple(a=())`: a tuple of the items.
fn tupleFn(ev: *Eval, _: ?Value, args: Args) Error!Value {
    const x = try one(ev, "tuple", args, "a", false) orelse return .{ .tuple = &.{} };
    if (x == .tuple) return x;
    return .{ .tuple = try ops.items(ev, x, "tuple") };
}

/// `isinstance(value, ty)`: whether `value` is of the type `ty` names, as an annotation reads it (types.zig).
fn isinstanceFn(ev: *Eval, _: ?Value, args: Args) Error!Value {
    var out: [2]?Value = undefined;
    try bind(ev, "isinstance", args, &.{ .{ .name = "value", .required = true, .positional_only = true }, .{ .name = "ty", .required = true, .positional_only = true } }, &out);
    const t = try types.fromValue(ev, out[1].?);
    return .{ .bool = t.matches(out[0].?) };
}

fn typeFn(ev: *Eval, _: ?Value, args: Args) Error!Value {
    return .{ .string = (try one(ev, "type", args, "a", true)).?.typeName() };
}

/// `zip(*iterables)`: a new list of tuples of the items at each index, as long as the shortest iterable.
fn zipFn(ev: *Eval, _: ?Value, args: Args) Error!Value {
    try args.noNamed(ev, "zip");
    const seqs = try ev.arena.alloc([]const Value, args.positional.len);
    var n: usize = if (seqs.len == 0) 0 else std.math.maxInt(usize);
    for (args.positional, seqs, 1..) |a, *seq, k| {
        if (!isIterable(a)) return ev.fail("zip: argument #{} is not iterable: {}", &.{ .{ .u = k }, .{ .t = a } });
        seq.* = try ops.items(ev, a, null);
        n = @min(n, seq.len);
    }
    const l = try ops.newList(ev, n);
    for (0..n) |i| {
        const row = try ev.arena.alloc(Value, seqs.len);
        for (seqs, row) |seq, *slot| slot.* = seq[i];
        l.items.appendAssumeCapacity(.{ .tuple = row });
    }
    return .{ .list = l };
}
