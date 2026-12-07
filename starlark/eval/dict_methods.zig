//! The methods of dicts (`{}.get(k)`), as starlark-rust's `values/types/dict/value.rs` has them (the commit
//! starlark/conformance/data/PINS.tsv pins): `clear`, `get`, `items`, `keys`, `pop`, `popitem`, `setdefault`, `update` and `values`, and
//! the operator `|`. Entries keep the order they were first inserted in; a change to a dict that is frozen, or being iterated, is refused
//! by `Dict.checkMutable`.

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
    method("clear", dictClear),
    method("get", dictGet),
    method("items", dictItems),
    method("keys", dictKeys),
    method("pop", dictPop),
    method("popitem", dictPopitem),
    method("setdefault", dictSetdefault),
    method("update", dictUpdate),
    method("values", dictValues),
};

/// `lhs op rhs` for a dict `lhs`; null for an operator dicts do not have with `rhs` (ops.zig then refuses it). `|` of two dicts is a new
/// dict with the entries of `lhs` and then those of `rhs`, which win a key both have.
pub fn binary(ev: *Eval, op: ast.BinOp, lhs: *value.Dict, rhs: Value) Error!?Value {
    if (op != .bit_or or rhs != .dict) return null;
    const d = try ops.newDict(ev);
    d.map = try lhs.map.clone(ev.arena);
    for (rhs.dict.map.keys(), rhs.dict.map.values()) |k, v| try d.map.put(ev.arena, k, v);
    return .{ .dict = d };
}

/// `dict.clear()`.
fn dictClear(ev: *Eval, self: ?Value, args: Args) Error!Value {
    var out: [0]?Value = undefined;
    try args_.bind(ev, "clear", args, &.{}, &out);
    const d = self.?.dict;
    try d.checkMutable(ev, "clear");
    d.map.clearRetainingCapacity();
    return .none;
}

/// `dict.get(key, default=None)`; neither parameter takes a name, and a named argument is refused as starlark-go words it.
fn dictGet(ev: *Eval, self: ?Value, args: Args) Error!Value {
    if (args.named.len != 0) return ev.fail("get: unexpected keyword arguments", &.{});
    var out: [2]?Value = undefined;
    try args_.bind(ev, "get", args, &.{
        .{ .name = "key", .required = true, .positional_only = true },
        .{ .name = "default", .positional_only = true },
    }, &out);
    if (try self.?.dict.get(ev, out[0].?)) |v| return v;
    return out[1] orelse .none;
}

/// `dict.items()`: a list of `(key, value)` tuples.
fn dictItems(ev: *Eval, self: ?Value, args: Args) Error!Value {
    var out: [0]?Value = undefined;
    try args_.bind(ev, "items", args, &.{}, &out);
    const d = self.?.dict;
    const l = try ops.newList(ev, d.map.count());
    for (d.map.keys(), d.map.values()) |k, v| {
        const pair = try ev.arena.alloc(Value, 2);
        pair[0] = k.value;
        pair[1] = v;
        l.items.appendAssumeCapacity(.{ .tuple = pair });
    }
    return .{ .list = l };
}

/// `dict.keys()`: a list of the keys.
fn dictKeys(ev: *Eval, self: ?Value, args: Args) Error!Value {
    var out: [0]?Value = undefined;
    try args_.bind(ev, "keys", args, &.{}, &out);
    const d = self.?.dict;
    const l = try ops.newList(ev, d.map.count());
    for (d.map.keys()) |k| l.items.appendAssumeCapacity(k.value);
    return .{ .list = l };
}

/// `dict.pop(key, default)`: removes `key` and gives back its value; without `default`, a missing key is an error.
fn dictPop(ev: *Eval, self: ?Value, args: Args) Error!Value {
    var out: [2]?Value = undefined;
    try args_.bind(ev, "pop", args, &.{
        .{ .name = "key", .required = true, .positional_only = true },
        .{ .name = "default" },
    }, &out);
    const d = self.?.dict;
    try d.checkMutable(ev, "delete from");
    const key = try value.keyOf(ev, out[0].?);
    if (d.map.fetchOrderedRemove(key)) |kv| return kv.value;
    return out[1] orelse return ev.fail("pop: missing key", &.{});
}

/// `dict.popitem()`: removes the first entry and gives it back as a `(key, value)` tuple.
fn dictPopitem(ev: *Eval, self: ?Value, args: Args) Error!Value {
    var out: [0]?Value = undefined;
    try args_.bind(ev, "popitem", args, &.{}, &out);
    const d = self.?.dict;
    try d.checkMutable(ev, "delete from");
    if (d.map.count() == 0) return ev.fail("popitem: empty dict", &.{});
    const pair = try ev.arena.alloc(Value, 2);
    pair[0] = d.map.keys()[0].value;
    pair[1] = d.map.values()[0];
    d.map.orderedRemoveAt(0);
    return .{ .tuple = pair };
}

/// `dict.setdefault(key, default=None)`: the value of `key`, which a key the dict lacks is first given `default` for; a key the dict has
/// changes nothing, so a frozen dict answers it.
fn dictSetdefault(ev: *Eval, self: ?Value, args: Args) Error!Value {
    var out: [2]?Value = undefined;
    try args_.bind(ev, "setdefault", args, &.{
        .{ .name = "key", .required = true, .positional_only = true },
        .{ .name = "default", .positional_only = true },
    }, &out);
    const d = self.?.dict;
    if (try d.get(ev, out[0].?)) |v| return v;
    const default = out[1] orelse .none;
    try d.put(ev, out[0].?, default);
    return default;
}

/// `dict.update(pairs, **kwargs)`: sets each entry of the dict `pairs`, or each `(key, value)` pair of the iterable `pairs`, and then
/// each named argument.
fn dictUpdate(ev: *Eval, self: ?Value, args: Args) Error!Value {
    if (args.positional.len > 1) return ev.fail("update: got {} arguments, want at most 1", &.{.{ .u = args.positional.len }});
    const d = self.?.dict;
    try d.checkMutable(ev, "insert into");
    if (args.positional.len == 1) {
        const pairs = args.positional[0];
        if (pairs == .dict) {
            if (pairs.dict != d) for (pairs.dict.map.keys(), pairs.dict.map.values()) |k, v| try d.map.put(ev.arena, k, v);
        } else for (try ops.items(ev, pairs, "update")) |pair| {
            // Upstream holds the dict for writing while it reads each pair, so a pair that is the dict itself is a read during the write.
            if (pair == .dict and pair.dict == d) return ev.fail("This operation mutates an iterable for an iterator while iterating.", &.{});
            const kv = try ops.items(ev, pair, "update");
            if (kv.len != 2) return ev.fail("dict.update expect a list of pairs or a dictionary as first argument, got a list of non-pairs.", &.{});
            try d.put(ev, kv[0], kv[1]);
        }
    }
    for (args.named) |n| try d.put(ev, .{ .string = n.name }, n.value);
    return .none;
}

/// `dict.values()`: a list of the values.
fn dictValues(ev: *Eval, self: ?Value, args: Args) Error!Value {
    var out: [0]?Value = undefined;
    try args_.bind(ev, "values", args, &.{}, &out);
    const d = self.?.dict;
    const l = try ops.newList(ev, d.map.count());
    l.items.appendSliceAssumeCapacity(d.map.values());
    return .{ .list = l };
}
