//! The predeclared names of every module (the universe) that the core of the language needs: the constants `None`, `True` and `False`,
//! the types that annotations name (`bool`, `dict`, `float`, `int`, `list`, `str`, `tuple`, and `typing.Any` and `typing.Callable`), and
//! `chr`, `fail`, `len`, `print`, `range`, `repr`, `set`, `struct` and `type`. The rest of starlark-rust's globals and their arguments are
//! the builtins' (starlark/README.md, "The evaluator"); `set` and `struct` are only made here, with no methods.

const std = @import("std");
const Allocator = std.mem.Allocator;
const value = @import("value.zig");
const Value = value.Value;
const Builtin = value.Builtin;
const Args = value.Args;
const int = @import("int.zig");
const interp = @import("interp.zig");
const ops = @import("ops.zig");
const types = @import("types.zig");
const resolve = @import("resolve.zig");
const Eval = interp.Eval;
const Error = interp.Error;

fn builtin(comptime name: []const u8, f: *const fn (ev: *Eval, self: ?Value, args: Args) Error!Value, as_type: ?*const types.Type) Builtin {
    return .{ .name = name, .call = f, .as_type = as_type };
}

const b_bool = builtin("bool", boolFn, &types.bool);
const b_chr = builtin("chr", chrFn, null);
const b_dict = builtin("dict", dictFn, &types.dict);
const b_fail = builtin("fail", failFn, null);
const b_float = builtin("float", floatFn, &types.float);
const b_int = builtin("int", intFn, &types.int);
const b_len = builtin("len", lenFn, null);
const b_list = builtin("list", listFn, &types.list);
const b_print = builtin("print", printFn, null);
const b_range = builtin("range", rangeFn, null);
const b_repr = builtin("repr", reprFn, null);
const b_set = builtin("set", setFn, null);
const b_str = builtin("str", strFn, &types.str);
const b_struct = builtin("struct", structFn, null);
const b_tuple = builtin("tuple", tupleFn, &types.tuple);
const b_type = builtin("type", typeFn, null);

const typing: value.Struct = .{ .names = &.{ "Any", "Callable" }, .values = &.{ .{ .type = &types.any }, .{ .type = &types.callable } } };

/// The universe, sorted by name.
pub const universe: resolve.Predeclared = .{
    .names = &.{ "False", "None", "True", "bool", "chr", "dict", "fail", "float", "int", "len", "list", "print", "range", "repr", "set", "str", "struct", "tuple", "type", "typing" },
    .values = &.{
        Value.false,           .none,                  Value.true,             .{ .builtin = &b_bool }, .{ .builtin = &b_chr },
        .{ .builtin = &b_dict }, .{ .builtin = &b_fail },  .{ .builtin = &b_float }, .{ .builtin = &b_int },  .{ .builtin = &b_len },
        .{ .builtin = &b_list }, .{ .builtin = &b_print }, .{ .builtin = &b_range }, .{ .builtin = &b_repr }, .{ .builtin = &b_set },
        .{ .builtin = &b_str },  .{ .builtin = &b_struct }, .{ .builtin = &b_tuple }, .{ .builtin = &b_type }, .{ .structure = &typing },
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

/// The one positional argument of a builtin that takes at most one, or null.
fn optional(ev: *Eval, name: []const u8, args: Args) Error!?Value {
    try args.count(ev, name, 0, 1);
    return if (args.positional.len == 1) args.positional[0] else null;
}

fn boolFn(ev: *Eval, _: ?Value, args: Args) Error!Value {
    const x = try optional(ev, "bool", args) orelse return Value.false;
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
    if (args.positional.len > 1) return ev.fail("dict: got {} arguments, want at most 1", &.{.{ .u = args.positional.len }});
    const d = try ops.newDict(ev);
    if (args.positional.len == 1) {
        const from = args.positional[0];
        if (from == .dict) {
            for (from.dict.map.keys(), from.dict.map.values()) |k, v| try d.put(ev, k.value, v);
        } else {
            for (try ops.items(ev, from, "dict")) |pair| {
                const kv = ops.unpack(ev, pair, 2) catch |e| return if (e == error.Starlark) ev.fail("dict: got {}, want a pair", &.{.{ .v = pair }}) else e;
                try d.put(ev, kv[0], kv[1]);
            }
        }
    }
    for (args.named) |n| try d.put(ev, .{ .string = n.name }, n.value);
    return .{ .dict = d };
}

/// `fail(*args)`: stops the evaluation with `fail: ` and the `str` of each argument, separated by spaces.
fn failFn(ev: *Eval, _: ?Value, args: Args) Error!Value {
    try args.noNamed(ev, "fail");
    var out: std.Io.Writer.Allocating = .init(ev.arena);
    out.writer.writeAll("fail:") catch return ev.oom();
    for (args.positional) |x| {
        out.writer.writeByte(' ') catch return ev.oom();
        value.writeStr(&out.writer, x) catch return ev.oom();
    }
    return ev.fail("{}", &.{.{ .s = out.written() }});
}

/// `float(x=0.0)`: a float, an int converted, or a bool as 0.0 or 1.0.
fn floatFn(ev: *Eval, _: ?Value, args: Args) Error!Value {
    const x = try optional(ev, "float", args) orelse return .{ .float = 0 };
    return switch (x) {
        .float => x,
        .bool => |b| .{ .float = if (b) 1 else 0 },
        .int => |i| .{ .float = int.toFloat(i) orelse return ev.fail("int too large to convert to float", &.{}) },
        else => ev.fail("float: got {}, want int or float", &.{.{ .t = x }}),
    };
}

/// `int(x=0)`: an int, a float truncated toward zero, or a bool as 0 or 1.
fn intFn(ev: *Eval, _: ?Value, args: Args) Error!Value {
    const x = try optional(ev, "int", args) orelse return Value.of(0);
    return switch (x) {
        .int => x,
        .bool => |b| Value.of(@intFromBool(b)),
        .float => |f| if (std.math.isFinite(f)) .{ .int = try int.fromFloat(ev.arena, f) } else ev.fail("int: cannot convert {} to integer", &.{.{ .v = x }}),
        else => ev.fail("int: got {}, want int or float", &.{.{ .t = x }}),
    };
}

/// `len(x)`: the characters of a string, the items of a collection.
fn lenFn(ev: *Eval, _: ?Value, args: Args) Error!Value {
    try args.count(ev, "len", 1, 1);
    const x = args.positional[0];
    const n: u64 = switch (x) {
        .string => |s| @import("starlark_syntax").token.charCount(s),
        .tuple => |t| t.len,
        .list => |l| l.items.items.len,
        .dict => |d| d.map.count(),
        .set => |s| s.map.count(),
        .range => |r| r.len(),
        else => return ev.fail("len: value of type {} has no len", &.{.{ .t = x }}),
    };
    // Only a range holds more than the largest i64 (`range(-2**63, 2**63 - 1)`).
    return .{ .int = try int.fromU64(ev.arena, n) };
}

/// `list(iterable=[])`: a new list of the items.
fn listFn(ev: *Eval, _: ?Value, args: Args) Error!Value {
    const l = try ops.newList(ev, 0);
    if (try optional(ev, "list", args)) |x| try l.items.appendSlice(ev.arena, try ops.items(ev, x, "list"));
    return .{ .list = l };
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

/// `range(stop)`, `range(start, stop)`, `range(start, stop, step)`: step is not 0.
fn rangeFn(ev: *Eval, _: ?Value, args: Args) Error!Value {
    try args.count(ev, "range", 1, 3);
    var bounds: [3]i64 = .{ 0, 0, 1 };
    for (args.positional, 0..) |x, i| {
        if (x != .int) return ev.fail("range: got {}, want int", &.{.{ .t = x }});
        bounds[i] = int.toI64(x.int) orelse return ev.fail("range: {} is out of the range of a 64-bit integer", &.{.{ .v = x }});
    }
    if (args.positional.len == 1) {
        bounds[1] = bounds[0];
        bounds[0] = 0;
    }
    if (bounds[2] == 0) return ev.fail("range: step argument must not be zero", &.{});
    const r = try ev.arena.create(value.Range);
    r.* = .{ .start = bounds[0], .stop = bounds[1], .step = bounds[2] };
    return .{ .range = r };
}

fn reprFn(ev: *Eval, _: ?Value, args: Args) Error!Value {
    try args.count(ev, "repr", 1, 1);
    return .{ .string = try value.toRepr(ev, args.positional[0]) };
}

/// `set(iterable=[])`: a new set of the items (each hashable).
fn setFn(ev: *Eval, _: ?Value, args: Args) Error!Value {
    const s = try ev.arena.create(value.Set);
    s.* = .{};
    if (try optional(ev, "set", args)) |x| {
        for (try ops.items(ev, x, "set")) |item| try s.map.put(ev.arena, try value.keyOf(ev, item), {});
    }
    return .{ .set = s };
}

fn strFn(ev: *Eval, _: ?Value, args: Args) Error!Value {
    try args.count(ev, "str", 1, 1);
    return .{ .string = try value.toStr(ev, args.positional[0]) };
}

/// `struct(**kwargs)`: a struct of the named arguments, in order.
fn structFn(ev: *Eval, _: ?Value, args: Args) Error!Value {
    if (args.positional.len != 0) return ev.fail("struct: got {} positional arguments, want none", &.{.{ .u = args.positional.len }});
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

/// `tuple(iterable=())`: a tuple of the items.
fn tupleFn(ev: *Eval, _: ?Value, args: Args) Error!Value {
    const x = try optional(ev, "tuple", args) orelse return .{ .tuple = &.{} };
    if (x == .tuple) return x;
    return .{ .tuple = try ops.items(ev, x, "tuple") };
}

fn typeFn(ev: *Eval, _: ?Value, args: Args) Error!Value {
    try args.count(ev, "type", 1, 1);
    return .{ .string = args.positional[0].typeName() };
}
