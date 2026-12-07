//! Sets: their methods (`set().add(x)`) and their operators (`|`, `&`, `^`, `-`), as starlark-rust's `values/types/set/value.rs` has
//! them (the commit starlark/conformance/data/PINS.tsv pins). A set keeps its elements in the order they were first inserted; the methods
//! that combine sets take any iterable, the operators only a set. A change to a set that is frozen, or being iterated, is refused with
//! the name of the method in front (`add: cannot insert into frozen hash table`); a change that changes nothing (adding an element the
//! set has, discarding one it lacks, clearing an empty set) is allowed; `update`, as upstream's, always checks first.

const syntax = @import("starlark_syntax");
const value = @import("value.zig");
const Value = value.Value;
const Args = value.Args;
const interp = @import("interp.zig");
const ops = @import("ops.zig");
const args_ = @import("args.zig");
const methods = @import("methods.zig");
const Eval = interp.Eval;
const Error = interp.Error;
const Method = methods.Method;
const method = methods.method;

const ast = syntax.ast;

/// The methods, sorted by name.
pub const table = [_]Method{
    method("add", setAdd),
    method("clear", setClear),
    method("difference", setDifference),
    method("discard", setDiscard),
    method("intersection", setIntersection),
    method("issubset", setIssubset),
    method("issuperset", setIssuperset),
    method("pop", setPop),
    method("remove", setRemove),
    method("symmetric_difference", setSymmetricDifference),
    method("union", setUnion),
    method("update", setUpdate),
};

/// How two sets combine.
const Kind = enum { union_, intersection, symmetric_difference, difference };

/// `lhs op rhs` for a set `lhs`; null for an operator sets do not have with `rhs` (ops.zig then refuses it): `|`, `&`, `^` and `-` of two
/// sets are a new set. `&` keeps the order of `rhs`, as upstream's `bit_and` does.
pub fn binary(ev: *Eval, op: ast.BinOp, lhs: *value.Set, rhs: Value) Error!?Value {
    if (rhs != .set) return null;
    const r = rhs.set;
    return switch (op) {
        .bit_or => try combine(ev, .union_, lhs.map, r.map),
        .bit_and => try combine(ev, .intersection, r.map, lhs.map),
        .bit_xor => try combine(ev, .symmetric_difference, lhs.map, r.map),
        .subtract => try combine(ev, .difference, lhs.map, r.map),
        else => null,
    };
}

/// A new set of `a` and `b` combined as `kind` says: `a` first, then what only `b` adds.
fn combine(ev: *Eval, kind: Kind, a: value.KeySet, b: value.KeySet) Error!Value {
    const s = try ev.arena.create(value.Set);
    s.* = .{};
    switch (kind) {
        .union_ => {
            s.map = try a.clone(ev.arena);
            for (b.keys()) |k| try s.map.put(ev.arena, k, {});
        },
        .intersection => for (a.keys()) |k| {
            if (b.contains(k)) try s.map.put(ev.arena, k, {});
        },
        .symmetric_difference => {
            for (a.keys()) |k| if (!b.contains(k)) try s.map.put(ev.arena, k, {});
            for (b.keys()) |k| if (!a.contains(k)) try s.map.put(ev.arena, k, {});
        },
        .difference => for (a.keys()) |k| {
            if (!b.contains(k)) try s.map.put(ev.arena, k, {});
        },
    }
    return .{ .set = s };
}

/// The elements of the iterable `other` as a set's keys (a set's own); `name` is the method in the error of a value that is not iterable,
/// and an element that is not hashable is an error.
fn keysOf(ev: *Eval, name: []const u8, other: Value) Error!value.KeySet {
    if (other == .set) return other.set.map;
    var keys: value.KeySet = .empty;
    for (try ops.items(ev, other, name)) |x| try keys.put(ev.arena, try value.keyOf(ev, x), {});
    return keys;
}

/// The error of changing `s` (`change` as in `Dict.checkMutable`) when it is frozen or being iterated, with the name of the method in front.
fn checkMutable(ev: *Eval, s: *const value.Set, name: []const u8, change: []const u8) Error!void {
    if (s.frozen) return ev.fail("{}: cannot {} frozen hash table", &.{ .{ .s = name }, .{ .s = change } });
    if (s.iterating != 0) return ev.fail("{}: cannot {} hash table during iteration", &.{ .{ .s = name }, .{ .s = change } });
}

/// Adds `key` to `s` for the method `name`; a key the set has is no change.
fn insert(ev: *Eval, s: *value.Set, name: []const u8, key: value.Key) Error!void {
    if (s.map.contains(key)) return;
    try checkMutable(ev, s, name, "insert into");
    try s.map.put(ev.arena, key, {});
}

/// Binds the one parameter `other` (positional only) of a method taking an iterable.
fn bindOther(ev: *Eval, name: []const u8, args: Args) Error!Value {
    var out: [1]?Value = undefined;
    try args_.bind(ev, name, args, &.{.{ .name = "other", .required = true, .positional_only = true }}, &out);
    return out[0].?;
}

/// Binds the one parameter `value` (positional only) of a method taking an element.
fn bindElement(ev: *Eval, name: []const u8, args: Args) Error!value.Key {
    var out: [1]?Value = undefined;
    try args_.bind(ev, name, args, &.{.{ .name = "value", .required = true, .positional_only = true }}, &out);
    return value.keyOf(ev, out[0].?);
}

/// `set.add(x)`.
fn setAdd(ev: *Eval, self: ?Value, args: Args) Error!Value {
    try insert(ev, self.?.set, "add", try bindElement(ev, "add", args));
    return .none;
}

/// `set.clear()`.
fn setClear(ev: *Eval, self: ?Value, args: Args) Error!Value {
    var out: [0]?Value = undefined;
    try args_.bind(ev, "clear", args, &.{}, &out);
    const s = self.?.set;
    if (s.map.count() == 0) return .none;
    try checkMutable(ev, s, "clear", "clear");
    s.map.clearRetainingCapacity();
    return .none;
}

/// `set.difference(iterable)`: the elements not in `iterable`.
fn setDifference(ev: *Eval, self: ?Value, args: Args) Error!Value {
    const other = try keysOf(ev, "difference", try bindOther(ev, "difference", args));
    return combine(ev, .difference, self.?.set.map, other);
}

/// `set.discard(x)`: removes `x` if the set has it.
fn setDiscard(ev: *Eval, self: ?Value, args: Args) Error!Value {
    const s = self.?.set;
    const key = try bindElement(ev, "discard", args);
    if (!s.map.contains(key)) return .none;
    try checkMutable(ev, s, "discard", "delete from");
    _ = s.map.orderedRemove(key);
    return .none;
}

/// `set.intersection(iterable)`: the elements also in `iterable`.
fn setIntersection(ev: *Eval, self: ?Value, args: Args) Error!Value {
    const other = try keysOf(ev, "intersection", try bindOther(ev, "intersection", args));
    return combine(ev, .intersection, self.?.set.map, other);
}

/// `set.issubset(iterable)`: whether every element of the set is in `iterable`.
fn setIssubset(ev: *Eval, self: ?Value, args: Args) Error!Value {
    const s = self.?.set;
    const given = try bindOther(ev, "issubset", args);
    if (s.map.count() == 0) {
        _ = try ops.items(ev, given, "issubset");
        return Value.true;
    }
    const other = try keysOf(ev, "issubset", given);
    if (s.map.count() > other.count()) return Value.false;
    for (s.map.keys()) |k| if (!other.contains(k)) return Value.false;
    return Value.true;
}

/// `set.issuperset(iterable)`: whether every element of `iterable` is in the set; it stops at the first that is not.
fn setIssuperset(ev: *Eval, self: ?Value, args: Args) Error!Value {
    const s = self.?.set;
    for (try ops.items(ev, try bindOther(ev, "issuperset", args), "issuperset")) |x| {
        if (!s.map.contains(try value.keyOf(ev, x))) return Value.false;
    }
    return Value.true;
}

/// `set.pop()`: removes and gives back the last element.
fn setPop(ev: *Eval, self: ?Value, args: Args) Error!Value {
    var out: [0]?Value = undefined;
    try args_.bind(ev, "pop", args, &.{}, &out);
    const s = self.?.set;
    try checkMutable(ev, s, "pop", "delete from");
    const kv = s.map.pop() orelse return ev.fail("pop from an empty set", &.{});
    return kv.key.value;
}

/// `set.remove(x)`: removes `x`; the set not having it is an error.
fn setRemove(ev: *Eval, self: ?Value, args: Args) Error!Value {
    const s = self.?.set;
    try checkMutable(ev, s, "remove", "delete from");
    const key = try bindElement(ev, "remove", args);
    if (!s.map.orderedRemove(key)) return ev.fail("remove: missing key", &.{});
    return .none;
}

/// `set.symmetric_difference(iterable)`: the elements in exactly one of the set and `iterable`.
fn setSymmetricDifference(ev: *Eval, self: ?Value, args: Args) Error!Value {
    const other = try keysOf(ev, "symmetric_difference", try bindOther(ev, "symmetric_difference", args));
    return combine(ev, .symmetric_difference, self.?.set.map, other);
}

/// `set.union(iterable)`: the elements of either.
fn setUnion(ev: *Eval, self: ?Value, args: Args) Error!Value {
    const other = try keysOf(ev, "union", try bindOther(ev, "union", args));
    return combine(ev, .union_, self.?.set.map, other);
}

/// `set.update(iterable)`: adds the elements of `iterable`; a frozen set, or one being iterated, is refused even when nothing would be added.
fn setUpdate(ev: *Eval, self: ?Value, args: Args) Error!Value {
    const s = self.?.set;
    const xs = try ops.items(ev, try bindOther(ev, "update", args), "update");
    try checkMutable(ev, s, "update", "insert into");
    for (xs) |x| try s.map.put(ev.arena, try value.keyOf(ev, x), {});
    return .none;
}
