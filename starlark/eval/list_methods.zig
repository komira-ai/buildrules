//! The methods of lists (`[].append(x)`), as starlark-rust's `values/types/list/value.rs` has them (the commit
//! starlark/conformance/data/PINS.tsv pins): `append`, `clear`, `extend`, `index`, `insert`, `pop` and `remove`. A change to a list that
//! is frozen, or being iterated, is refused by `List.checkMutable`.

const std = @import("std");
const value = @import("value.zig");
const Value = value.Value;
const Args = value.Args;
const int = @import("int.zig");
const interp = @import("interp.zig");
const ops = @import("ops.zig");
const args_ = @import("args.zig");
const methods = @import("methods.zig");
const Eval = interp.Eval;
const Error = interp.Error;
const Method = methods.Method;
const method = methods.method;

/// The methods, sorted by name.
pub const table = [_]Method{
    method("append", listAppend),
    method("clear", listClear),
    method("extend", listExtend),
    method("index", listIndex),
    method("insert", listInsert),
    method("pop", listPop),
    method("remove", listRemove),
};

/// `list.append(x)`.
fn listAppend(ev: *Eval, self: ?Value, args: Args) Error!Value {
    var out: [1]?Value = undefined;
    try args_.bind(ev, "append", args, &.{.{ .name = "el", .required = true, .positional_only = true }}, &out);
    const l = self.?.list;
    try l.checkMutable(ev, "append to");
    try l.items.append(ev.arena, out[0].?);
    return .none;
}

/// `list.clear()`.
fn listClear(ev: *Eval, self: ?Value, args: Args) Error!Value {
    var out: [0]?Value = undefined;
    try args_.bind(ev, "clear", args, &.{}, &out);
    const l = self.?.list;
    try l.checkMutable(ev, "clear");
    l.items.clearRetainingCapacity();
    return .none;
}

/// `list.extend(iterable)`; a list extended with itself doubles.
fn listExtend(ev: *Eval, self: ?Value, args: Args) Error!Value {
    var out: [1]?Value = undefined;
    try args_.bind(ev, "extend", args, &.{.{ .name = "other", .required = true, .positional_only = true }}, &out);
    const l = self.?.list;
    try l.checkMutable(ev, "extend");
    const xs = try ops.items(ev, out[0].?, "extend");
    try l.items.appendSlice(ev.arena, xs);
    return .none;
}

/// An optional index (`None` or absent: null).
fn optionalIndex(ev: *Eval, func: []const u8, param: []const u8, v: ?Value) Error!?i32 {
    const x = v orelse return null;
    if (x == .none) return null;
    return try args_.int32(ev, func, param, x, "int or NoneType");
}

/// `index` clamped into `0..len`, a negative one counted from the end (starlark_syntax's `convert_indices`).
fn clamp(index: i32, len: usize) usize {
    const n: i64 = @intCast(len);
    var i: i64 = index;
    if (i < 0) i += n;
    return @intCast(std.math.clamp(i, 0, n));
}

/// `list.index(x, start=None, end=None)`: the position of the first item equal to `x` in `start..end`.
fn listIndex(ev: *Eval, self: ?Value, args: Args) Error!Value {
    var out: [3]?Value = undefined;
    try args_.bind(ev, "index", args, &.{
        .{ .name = "needle", .required = true, .positional_only = true },
        .{ .name = "start", .positional_only = true },
        .{ .name = "end", .positional_only = true },
    }, &out);
    const l = self.?.list;
    const len = l.items.items.len;
    const start = if (try optionalIndex(ev, "index", "start", out[1])) |i| clamp(i, len) else 0;
    const end = if (try optionalIndex(ev, "index", "end", out[2])) |i| clamp(i, len) else len;
    if (start < end) {
        for (l.items.items[start..end], start..) |x, i| {
            if (try value.equals(ev, x, out[0].?)) return Value.of(@intCast(i));
        }
    }
    return ev.fail("Element '{}' not found in '{}'", &.{ .{ .s = try value.toStr(ev, out[0].?) }, .{ .s = try value.toRepr(ev, self.?) } });
}

/// `list.insert(index, x)`: `index` counts from the end when negative and is clamped into the list.
fn listInsert(ev: *Eval, self: ?Value, args: Args) Error!Value {
    var out: [2]?Value = undefined;
    try args_.bind(ev, "insert", args, &.{
        .{ .name = "index", .required = true, .positional_only = true },
        .{ .name = "el", .required = true, .positional_only = true },
    }, &out);
    const l = self.?.list;
    const index = try args_.int32(ev, "insert", "index", out[0].?, "int");
    try l.checkMutable(ev, "insert into");
    try l.items.insert(ev.arena, clamp(index, l.items.items.len), out[1].?);
    return .none;
}

/// `list.pop(index=-1)`: removes and gives back the item at `index` (the last by default); an index out of the list is an error.
fn listPop(ev: *Eval, self: ?Value, args: Args) Error!Value {
    var out: [1]?Value = undefined;
    try args_.bind(ev, "pop", args, &.{.{ .name = "index", .positional_only = true }}, &out);
    const l = self.?.list;
    const len: i64 = @intCast(l.items.items.len);
    const index: i64 = if (out[0]) |v| try args_.int32(ev, "pop", "index", v, "int") else len - 1;
    try l.checkMutable(ev, "pop from");
    if (index < 0 or index >= len) return ev.fail("Index `{}` is out of bound", &.{.{ .n = index }});
    return l.items.orderedRemove(@intCast(index));
}

/// `list.remove(x)`: removes the first item equal to `x`.
fn listRemove(ev: *Eval, self: ?Value, args: Args) Error!Value {
    var out: [1]?Value = undefined;
    try args_.bind(ev, "remove", args, &.{.{ .name = "needle", .required = true, .positional_only = true }}, &out);
    const l = self.?.list;
    const at = for (l.items.items, 0..) |x, i| {
        if (try value.equals(ev, x, out[0].?)) break i;
    } else {
        const needle = try value.toStr(ev, out[0].?);
        return ev.fail("Element '{}' not found in list '{}'", &.{ .{ .s = needle }, .{ .s = try value.toRepr(ev, self.?) } });
    };
    try l.checkMutable(ev, "remove from");
    _ = l.items.orderedRemove(at);
    return .none;
}
