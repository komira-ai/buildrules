//! The operators and the other operations the syntax has: arithmetic, comparisons and `in`, indexing, slicing, fields and methods,
//! iteration and unpacking, `%` and the formatting of f-strings.
//!
//! Error texts are starlark-go's where the conformance scripts (starlark/conformance/data/eval_go) check them, and starlark-rust's
//! otherwise (starlark/README.md, "The evaluator").

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const syntax = @import("starlark_syntax");
const ast = syntax.ast;
const value = @import("value.zig");
const Value = value.Value;
const int = @import("int.zig");
const interp = @import("interp.zig");
const methods = @import("methods.zig");
const Eval = interp.Eval;
const Error = interp.Error;

/// The most items `*` may make a list, a tuple or a string of.
pub const max_repeat: u64 = 1 << 28;

pub fn newList(ev: *Eval, capacity: usize) Error!*value.List {
    const l = try ev.arena.create(value.List);
    l.* = .{};
    try l.items.ensureTotalCapacity(ev.arena, capacity);
    return l;
}

pub fn newDict(ev: *Eval) Error!*value.Dict {
    const d = try ev.arena.create(value.Dict);
    d.* = .{};
    return d;
}

// ---------------------------------------------------------------------------------------------------------------------------------
// Iteration.

/// An iteration over a value. While it runs, the list, dict or set it reads cannot change (`checkMutable`); `end` lets it change again.
pub const Iter = struct {
    over: union(enum) {
        slice: []const Value,
        list: *value.List,
        dict: *value.Dict,
        set: *value.Set,
        range: value.Range,
    },
    i: usize = 0,

    pub fn next(it: *Iter) ?Value {
        const i = it.i;
        it.i += 1;
        return switch (it.over) {
            .slice => |s| if (i < s.len) s[i] else null,
            .list => |l| if (i < l.items.items.len) l.items.items[i] else null,
            .dict => |d| if (i < d.map.count()) d.map.keys()[i].value else null,
            .set => |s| if (i < s.map.count()) s.map.keys()[i].value else null,
            .range => |r| if (i < r.len()) Value.of(r.at(i)) else null,
        };
    }

    pub fn end(it: *Iter) void {
        switch (it.over) {
            .list => |l| l.iterating -= 1,
            .dict => |d| d.iterating -= 1,
            .set => |s| s.iterating -= 1,
            .slice, .range => {},
        }
    }
};

/// Starts an iteration over `v`; for a value that cannot be iterated, the error `<what>: got <type>, want iterable` (without `<what>: `
/// when `what` is null).
pub fn iterate(ev: *Eval, v: Value, what: ?[]const u8) Error!Iter {
    switch (v) {
        .tuple => |t| return .{ .over = .{ .slice = t } },
        .list => |l| {
            l.iterating += 1;
            return .{ .over = .{ .list = l } };
        },
        .dict => |d| {
            d.iterating += 1;
            return .{ .over = .{ .dict = d } };
        },
        .set => |s| {
            s.iterating += 1;
            return .{ .over = .{ .set = s } };
        },
        .range => |r| return .{ .over = .{ .range = r.* } },
        else => {
            if (what) |w| return ev.fail("{}: got {}, want iterable", &.{ .{ .s = w }, .{ .t = v } });
            return ev.fail("got {}, want iterable", &.{.{ .t = v }});
        },
    }
}

/// The items of `v`, a new slice (`what` as in `iterate`).
pub fn items(ev: *Eval, v: Value, what: ?[]const u8) Error![]const Value {
    var it = try iterate(ev, v, what);
    defer it.end();
    var out: std.ArrayList(Value) = .empty;
    while (it.next()) |x| try out.append(ev.arena, x);
    return out.items;
}

/// `v` unpacked into `n` values, for a tuple or list assignment.
pub fn unpack(ev: *Eval, v: Value, n: usize) Error![]const Value {
    const xs = switch (v) {
        .tuple, .list, .dict, .set, .range => try items(ev, v, null),
        else => return ev.fail("got {} in sequence assignment", &.{.{ .t = v }}),
    };
    if (xs.len < n) return ev.fail("too few values to unpack (got {}, want {})", &.{ .{ .u = xs.len }, .{ .u = n } });
    if (xs.len > n) return ev.fail("too many values to unpack (got {}, want {})", &.{ .{ .u = xs.len }, .{ .u = n } });
    return xs;
}

// ---------------------------------------------------------------------------------------------------------------------------------
// Operators.

pub const Unary = enum { minus, plus, bit_not };

pub fn unary(ev: *Eval, op: Unary, v: Value) Error!Value {
    switch (v) {
        .int => |i| return switch (op) {
            .minus => .{ .int = try int.neg(ev.arena, i) },
            .plus => v,
            .bit_not => .{ .int = try int.bitNot(ev.arena, i) },
        },
        .float => |f| switch (op) {
            .minus => return .{ .float = -f },
            .plus => return v,
            .bit_not => {},
        },
        else => {},
    }
    const text: []const u8 = switch (op) {
        .minus => "-",
        .plus => "+",
        .bit_not => "~",
    };
    return ev.fail("Operation `{}` not supported on type `{}`", &.{ .{ .s = text }, .{ .t = v } });
}

/// `lhs op rhs` for every operator but `and` and `or`, which interp.zig evaluates lazily.
pub fn binary(ev: *Eval, op: ast.BinOp, lhs: Value, rhs: Value) Error!Value {
    switch (op) {
        .equal => return .{ .bool = try value.equals(ev, lhs, rhs) },
        .not_equal => return .{ .bool = !try value.equals(ev, lhs, rhs) },
        .less, .greater, .less_or_equal, .greater_or_equal => {
            const order = try value.compare(ev, lhs, rhs, std.mem.trim(u8, op.text(), " ")) orelse return Value.false;
            return .{ .bool = switch (op) {
                .less => order == .lt,
                .greater => order == .gt,
                .less_or_equal => order != .gt,
                else => order != .lt,
            } };
        },
        .in => return .{ .bool = try contains(ev, rhs, lhs) },
        .not_in => return .{ .bool = !try contains(ev, rhs, lhs) },
        else => {},
    }
    if (lhs == .int and rhs == .int) return intOp(ev, op, lhs.int, rhs.int);
    if (number(lhs) and number(rhs)) if (try floatOp(ev, op, lhs, rhs)) |v| return v;
    switch (op) {
        .add => switch (lhs) {
            .string => |a| if (rhs == .string) return .{ .string = try std.mem.concat(ev.arena, u8, &.{ a, rhs.string }) },
            .tuple => |a| if (rhs == .tuple) return .{ .tuple = try std.mem.concat(ev.arena, Value, &.{ a, rhs.tuple }) },
            .list => |a| if (rhs == .list) {
                const l = try newList(ev, a.items.items.len + rhs.list.items.items.len);
                l.items.appendSliceAssumeCapacity(a.items.items);
                l.items.appendSliceAssumeCapacity(rhs.list.items.items);
                return .{ .list = l };
            },
            else => {},
        },
        .multiply => {
            if (rhs == .int and sequence(lhs)) return repeat(ev, lhs, rhs.int);
            if (lhs == .int and sequence(rhs)) return repeat(ev, rhs, lhs.int);
        },
        .percent => if (lhs == .string) return .{ .string = try percent(ev, lhs.string, rhs) },
        else => {},
    }
    return ev.fail("Operation `{}` not supported for types `{}` and `{}`", &.{ .{ .s = std.mem.trim(u8, op.text(), " ") }, .{ .t = lhs }, .{ .t = rhs } });
}

fn number(v: Value) bool {
    return v == .int or v == .float;
}

fn sequence(v: Value) bool {
    return v == .string or v == .tuple or v == .list;
}

fn intOp(ev: *Eval, op: ast.BinOp, a: int.Int, b: int.Int) Error!Value {
    const r = switch (op) {
        .add => int.add(ev.arena, a, b),
        .subtract => int.sub(ev.arena, a, b),
        .multiply => int.mul(ev.arena, a, b),
        .floor_divide => int.floorDiv(ev.arena, a, b),
        .percent => int.mod(ev.arena, a, b),
        .bit_and => int.bitAnd(ev.arena, a, b),
        .bit_or => int.bitOr(ev.arena, a, b),
        .bit_xor => int.bitXor(ev.arena, a, b),
        .left_shift => int.shl(ev.arena, a, b),
        .right_shift => int.shr(ev.arena, a, b),
        // `/` is a float division (floatOp).
        else => {
            const x = int.toFloat(a) orelse return tooLarge(ev);
            const y = int.toFloat(b) orelse return tooLarge(ev);
            return divide(ev, x, y);
        },
    } catch |e| return switch (e) {
        error.OutOfMemory => ev.oom(),
        error.DivisionByZero => ev.fail(if (op == .percent) "integer modulo by zero" else "floored division by zero", &.{}),
        error.NegativeShift => ev.fail("negative shift count", &.{}),
        error.ShiftTooLarge => ev.fail("shift count too large", &.{}),
    };
    return .{ .int = r };
}

fn tooLarge(ev: *Eval) Error {
    return ev.fail("int too large to convert to float", &.{});
}

fn toFloat(ev: *Eval, v: Value) Error!f64 {
    return switch (v) {
        .float => |f| f,
        else => int.toFloat(v.int) orelse tooLarge(ev),
    };
}

fn divide(ev: *Eval, x: f64, y: f64) Error!Value {
    if (y == 0) return ev.fail("floating-point division by zero", &.{});
    return .{ .float = x / y };
}

/// An arithmetic operator on two numbers, one of them a float (or `/` on two ints); null for an operator floats do not have.
fn floatOp(ev: *Eval, op: ast.BinOp, lhs: Value, rhs: Value) Error!?Value {
    switch (op) {
        .add, .subtract, .multiply, .divide, .floor_divide, .percent => {},
        else => return null,
    }
    const x = try toFloat(ev, lhs);
    const y = try toFloat(ev, rhs);
    return switch (op) {
        .add => .{ .float = x + y },
        .subtract => .{ .float = x - y },
        .multiply => .{ .float = x * y },
        .divide => try divide(ev, x, y),
        .floor_divide => if (y == 0) ev.fail("floored division by zero", &.{}) else .{ .float = @floor(x / y) },
        else => if (y == 0) ev.fail("floating-point modulo by zero", &.{}) else .{ .float = x - y * @floor(x / y) },
    };
}

/// `seq * n`: `seq` repeated `n` times; empty for `n <= 0`.
fn repeat(ev: *Eval, seq: Value, n: int.Int) Error!Value {
    const times: u64 = switch (int.sign(n)) {
        -1, 0 => 0,
        else => if (int.toI64(n)) |t| @intCast(t) else return ev.fail("repeat count {} too large", &.{.{ .v = .{ .int = n } }}),
    };
    const len: u64 = switch (seq) {
        .string => |s| s.len,
        .tuple => |t| t.len,
        else => seq.list.items.items.len,
    };
    if (len != 0 and times > max_repeat / len) return ev.fail("excessive repeat ({} * {} elements)", &.{ .{ .u = len }, .{ .u = times } });
    const total: usize = @intCast(len * times);
    // An empty sequence repeated is empty, however large the count: no copies to make.
    const copies: u64 = if (len == 0) 0 else times;
    switch (seq) {
        .string => |s| {
            const out = try ev.arena.alloc(u8, total);
            for (0..copies) |i| @memcpy(out[i * s.len ..][0..s.len], s);
            return .{ .string = out };
        },
        .tuple => |t| {
            const out = try ev.arena.alloc(Value, total);
            for (0..copies) |i| @memcpy(out[i * t.len ..][0..t.len], t);
            return .{ .tuple = out };
        },
        else => {
            const l = try newList(ev, total);
            for (0..copies) |_| l.items.appendSliceAssumeCapacity(seq.list.items.items);
            return .{ .list = l };
        },
    }
}

/// `t op= rhs`: as `t = t op rhs`, but a list's `+=` extends the list itself (and gives it back).
pub fn augmented(ev: *Eval, old: Value, op: ast.AssignOp, rhs: Value) Error!Value {
    if (op == .add and old == .list) {
        try old.list.checkMutable(ev, "apply += to");
        const xs = try items(ev, rhs, "+=");
        try old.list.items.appendSlice(ev.arena, xs);
        return old;
    }
    const bin: ast.BinOp = switch (op) {
        .add => .add,
        .subtract => .subtract,
        .multiply => .multiply,
        .divide => .divide,
        .floor_divide => .floor_divide,
        .percent => .percent,
        .bit_and => .bit_and,
        .bit_or => .bit_or,
        .bit_xor => .bit_xor,
        .left_shift => .left_shift,
        .right_shift => .right_shift,
    };
    return binary(ev, bin, old, rhs);
}

/// `x in container`.
pub fn contains(ev: *Eval, container: Value, x: Value) Error!bool {
    switch (container) {
        .tuple => |t| return containsIn(ev, t, x),
        .list => |l| return containsIn(ev, l.items.items, x),
        .dict => |d| return d.map.contains(try value.keyOf(ev, x)),
        .set => |s| return s.map.contains(try value.keyOf(ev, x)),
        .string => |s| {
            if (x != .string) return ev.fail("'in <string>' requires string as left operand, not {}", &.{.{ .t = x }});
            return std.mem.indexOf(u8, s, x.string) != null;
        },
        .range => |r| {
            // starlark-rust: anything but an int is simply not in a range (go.rs, test_in_range).
            const i = (if (x == .int) int.toI64(x.int) else null) orelse return false;
            const n = r.len();
            if (n == 0) return false;
            const offset = @as(i128, i) - r.start;
            if (@rem(offset, r.step) != 0) return false;
            const k = @divTrunc(offset, r.step);
            return k >= 0 and k < n;
        },
        else => return ev.fail("Operation `in` not supported for types `{}` and `{}`", &.{ .{ .t = x }, .{ .t = container } }),
    }
}

fn containsIn(ev: *Eval, xs: []const Value, x: Value) Error!bool {
    for (xs) |y| if (try value.equals(ev, x, y)) return true;
    return false;
}

// ---------------------------------------------------------------------------------------------------------------------------------
// Indexes, slices and fields.

/// The index `i` of a sequence of `len` items: negative counts from the end. `Index `i` is out of bound` otherwise.
fn indexOf(ev: *Eval, i: Value, len: usize) Error!usize {
    if (i != .int) return ev.fail("Indices must be integers, not {}", &.{.{ .t = i }});
    const n = int.toI64(i.int) orelse return ev.fail("Index `{}` is out of bound", &.{.{ .v = i }});
    const at = if (n < 0) @as(i128, n) + len else n;
    if (at < 0 or at >= len) return ev.fail("Index `{}` is out of bound", &.{.{ .v = i }});
    return @intCast(at);
}

/// `object[index]`.
pub fn getIndex(ev: *Eval, object: Value, index: Value) Error!Value {
    switch (object) {
        .tuple => |t| return t[try indexOf(ev, index, t.len)],
        .list => |l| return l.items.items[try indexOf(ev, index, l.items.items.len)],
        .string => |s| {
            const at = try indexOf(ev, index, syntax.token.charCount(s));
            const begin = charOffset(s, at);
            return .{ .string = s[begin .. begin + syntax.token.charLen(s[begin..])] };
        },
        .range => |r| return Value.of(r.at(try indexOf(ev, index, @intCast(r.len())))),
        .dict => |d| return try d.get(ev, index) orelse ev.fail("Key `{}` was not found", &.{.{ .v = index }}),
        else => return ev.fail("Operation `[]` not supported on type `{}`", &.{.{ .t = object }}),
    }
}

/// The byte offset of the `n`th character of `s`.
fn charOffset(s: []const u8, n: usize) usize {
    var at: usize = 0;
    for (0..n) |_| at += syntax.token.charLen(s[at..]);
    return at;
}

/// `object[index] = v`.
pub fn setIndex(ev: *Eval, object: Value, index: Value, v: Value) Error!void {
    switch (object) {
        .list => |l| {
            try l.checkMutable(ev, "assign to element of");
            l.items.items[try indexOf(ev, index, l.items.items.len)] = v;
        },
        .dict => |d| try d.put(ev, index, v),
        else => return ev.fail("Operation `[]=` not supported on type `{}`", &.{.{ .t = object }}),
    }
}

/// A bound of a slice: an int, or None for the default.
fn sliceBound(ev: *Eval, v: Value, default: i64, len: i64, step_positive: bool) Error!i64 {
    if (v == .none) return default;
    if (v != .int) return ev.fail("Slice indices must be integers or None, not {}", &.{.{ .t = v }});
    // A bound past the ends is clamped (`-1` past the start for a negative step).
    const lo: i64 = if (step_positive) 0 else -1;
    const hi: i64 = if (step_positive) len else len - 1;
    const n = int.toI64(v.int) orelse return if (int.sign(v.int) < 0) lo else hi;
    const at = if (n < 0) n +| len else n;
    return std.math.clamp(at, lo, hi);
}

/// `object[start:stop:step]` for a string, a tuple or a list (Python's rules for the bounds).
pub fn slice(ev: *Eval, object: Value, start: Value, stop: Value, stride: Value) Error!Value {
    const len: i64 = switch (object) {
        .string => |s| @intCast(syntax.token.charCount(s)),
        .tuple => |t| @intCast(t.len),
        .list => |l| @intCast(l.items.items.len),
        else => return ev.fail("Operation `[::]` not supported on type `{}`", &.{.{ .t = object }}),
    };
    var step: i64 = 1;
    if (stride != .none) {
        if (stride != .int) return ev.fail("Slice indices must be integers or None, not {}", &.{.{ .t = stride }});
        step = int.toI64(stride.int) orelse if (int.sign(stride.int) < 0) -len - 1 else len + 1;
        if (step == 0) return ev.fail("slice step cannot be zero", &.{});
    }
    const positive = step > 0;
    const from = try sliceBound(ev, start, if (positive) 0 else len - 1, len, positive);
    const to = try sliceBound(ev, stop, if (positive) len else -1, len, positive);
    var picked: std.ArrayList(usize) = .empty;
    var i = from;
    while (if (positive) i < to else i > to) : (i += step) try picked.append(ev.arena, @intCast(i));
    switch (object) {
        .string => |s| {
            var out: std.ArrayList(u8) = .empty;
            for (picked.items) |k| {
                const b = charOffset(s, k);
                try out.appendSlice(ev.arena, s[b .. b + syntax.token.charLen(s[b..])]);
            }
            return .{ .string = out.items };
        },
        .tuple => |t| {
            const out = try ev.arena.alloc(Value, picked.items.len);
            for (out, picked.items) |*o, k| o.* = t[k];
            return .{ .tuple = out };
        },
        else => {
            const l = try newList(ev, picked.items.len);
            for (picked.items) |k| l.items.appendAssumeCapacity(object.list.items.items[k]);
            return .{ .list = l };
        },
    }
}

/// `object.name`: a field of a struct, or a method of the value bound to it.
pub fn getAttr(ev: *Eval, object: Value, name: []const u8) Error!Value {
    if (object == .structure) if (object.structure.field(name)) |v| return v;
    if (methods.find(object, name)) |m| {
        const b = try ev.arena.create(value.Bound);
        b.* = .{ .receiver = object, .method = m };
        return .{ .bound = b };
    }
    return ev.fail("Object of type `{}` has no attribute `{}`", &.{ .{ .t = object }, .{ .s = name } });
}

// ---------------------------------------------------------------------------------------------------------------------------------
// Formatting.

/// `fmt % args`: `%s` (str), `%r` (repr), `%d` and `%i` (an int, or a float truncated), `%x`, `%X` and `%o`, and `%%`. `args` is a
/// tuple of the values, or one value that is not a tuple.
pub fn percent(ev: *Eval, fmt: []const u8, args: Value) Error![]const u8 {
    const xs: []const Value = if (args == .tuple) args.tuple else &.{args};
    var out: Writer.Allocating = .init(ev.arena);
    const w = &out.writer;
    var next: usize = 0;
    var i: usize = 0;
    while (i < fmt.len) : (i += 1) {
        if (fmt[i] != '%') {
            w.writeByte(fmt[i]) catch return ev.oom();
            continue;
        }
        i += 1;
        if (i == fmt.len) return ev.fail("incomplete format", &.{});
        const c = fmt[i];
        if (c == '%') {
            w.writeByte('%') catch return ev.oom();
            continue;
        }
        if (next == xs.len) return ev.fail("not enough arguments for format string", &.{});
        const x = xs[next];
        next += 1;
        switch (c) {
            's' => value.writeStr(w, x) catch return ev.oom(),
            'r' => value.writeRepr(w, x, 0) catch return ev.oom(),
            'd', 'i', 'x', 'X', 'o' => {
                const n: int.Int = switch (x) {
                    .int => |n| n,
                    .float => |f| if (std.math.isFinite(f)) try int.fromFloat(ev.arena, f) else return ev.fail("cannot convert float {} to integer", &.{.{ .v = x }}),
                    else => return ev.fail("%{} format requires integer: {}", &.{ .{ .s = fmt[i .. i + 1] }, .{ .t = x } }),
                };
                const text = try intText(ev, n, c);
                w.writeAll(text) catch return ev.oom();
            },
            else => return ev.fail("unsupported format character '{}'", &.{.{ .s = fmt[i .. i + 1] }}),
        }
    }
    if (next != xs.len) return ev.fail("not all arguments converted during string formatting", &.{});
    return out.written();
}

/// `n` in decimal (`d`, `i`), hexadecimal (`x`, `X`) or octal (`o`).
fn intText(ev: *Eval, n: int.Int, c: u8) Error![]const u8 {
    var out: Writer.Allocating = .init(ev.arena);
    int.format(n, &out.writer) catch return ev.oom();
    const decimal = out.written();
    if (c == 'd' or c == 'i') return decimal;
    const base: u8 = if (c == 'o') 8 else 16;
    const negative = decimal[0] == '-';
    var big = std.math.big.int.Managed.init(ev.arena) catch return ev.oom();
    big.setString(10, decimal[@intFromBool(negative)..]) catch return ev.oom();
    const digits = big.toString(ev.arena, base, if (c == 'X') .upper else .lower) catch return ev.oom();
    return if (negative) std.mem.concat(ev.arena, u8, &.{ "-", digits }) else digits;
}

/// The f-string `format` (upstream's desugaring: `{}` for each expression, `{!r}` for one with `!r`, `{{` and `}}` for braces) with
/// `args` in its fields. Also `str.format`'s positional fields (methods.zig).
pub fn format(ev: *Eval, fmt: []const u8, args: []const Value) Error![]const u8 {
    var out: Writer.Allocating = .init(ev.arena);
    const w = &out.writer;
    var next: usize = 0;
    var i: usize = 0;
    while (i < fmt.len) : (i += 1) {
        const c = fmt[i];
        if (c == '}') {
            if (i + 1 < fmt.len and fmt[i + 1] == '}') i += 1 else return ev.fail("Standalone '}' in format string `{}`", &.{.{ .s = fmt }});
            w.writeByte('}') catch return ev.oom();
            continue;
        }
        if (c != '{') {
            w.writeByte(c) catch return ev.oom();
            continue;
        }
        if (i + 1 < fmt.len and fmt[i + 1] == '{') {
            i += 1;
            w.writeByte('{') catch return ev.oom();
            continue;
        }
        const close = std.mem.indexOfScalarPos(u8, fmt, i, '}') orelse return ev.fail("Unmatched '{' in format string `{}`", &.{.{ .s = fmt }});
        const field = fmt[i + 1 .. close];
        i = close;
        var name = field;
        var conversion: u8 = 's';
        if (std.mem.indexOfScalar(u8, field, '!')) |bang| {
            name = field[0..bang];
            if (field.len != bang + 2 or (field[bang + 1] != 'r' and field[bang + 1] != 's')) return ev.fail("Invalid format string specifier `{}`", &.{.{ .s = field }});
            conversion = field[bang + 1];
        }
        const index = if (name.len == 0) blk: {
            next += 1;
            break :blk next - 1;
        } else std.fmt.parseInt(usize, name, 10) catch return ev.fail("Invalid format string field `{}`", &.{.{ .s = name }});
        if (index >= args.len) return ev.fail("Not enough parameters in format string", &.{});
        const x = args[index];
        (if (conversion == 'r') value.writeRepr(w, x, 0) else value.writeStr(w, x)) catch return ev.oom();
    }
    return out.written();
}
