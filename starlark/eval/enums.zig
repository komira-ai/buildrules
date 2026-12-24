//! `enum(...)`, as starlark-rust has it (values/types/enumeration/ at the commit starlark/conformance/data/PINS.tsv pins).
//!
//! - `enum("a", "b")` makes an enum type of the distinct strings it is given, each made a value of it at once. Its type is "function";
//!   it is written `enum("a", "b")`. Like a record type, it is named by the first global it is assigned to, and its identity as a type
//!   is the place of the `enum(...)` call (record.zig, `siteId` and `exportAs`).
//! - `E("a")` gives the value of the string `"a"` (the same value each time), `E[i]` the value at `i`, `len(E)` their number; iterating
//!   over `E` gives its values in order; `E.values()` is a new list of their strings; `E.a` is the value of `"a"`; `E.type` is its name
//!   (`"enum"` while it has none).
//! - A value has the attributes `index` and `value`, is of the type "enum", is written `E("a")` (`enum()("a")` while `E` has no name),
//!   is equal to itself, and to the value of the same index of a frozen enum type of the same identity (value.zig, `enumTypeEql`), and
//!   hashes as its string.

const std = @import("std");
const value = @import("value.zig");
const Value = value.Value;
const Args = value.Args;
const args_mod = @import("args.zig");
const interp = @import("interp.zig");
const methods = @import("methods.zig");
const record = @import("record.zig");
const Eval = interp.Eval;
const Error = interp.Error;

/// `enum(*values)`: each a string, none repeated.
pub fn enumFn(ev: *Eval, _: ?Value, args: Args) Error!Value {
    try args.noNamed(ev, "enum");
    const t = try ev.arena.create(value.EnumType);
    const values = try ev.arena.alloc(Value, args.positional.len);
    for (args.positional, values, 0..) |x, *v, i| {
        if (x != .string) return args_mod.wrongType(ev, "enum", "args", x, "string");
        for (args.positional[0..i]) |y| {
            if (std.mem.eql(u8, y.string, x.string)) return ev.fail("enum values must all be distinct, but repeated `{}`", &.{.{ .s = x.string }});
        }
        const e = try ev.arena.create(value.EnumValue);
        e.* = .{ .ty = t, .index = i, .value = x.string };
        v.* = .{ .enum_value = e };
    }
    t.* = .{ .id = record.siteId(ev, "enum"), .values = values };
    return .{ .enum_type = t };
}

/// The value of the string `s` of `t`, if it has one.
fn find(t: *const value.EnumType, s: []const u8) ?Value {
    for (t.values) |v| if (std.mem.eql(u8, v.enum_value.value, s)) return v;
    return null;
}

/// A call of the enum type `t`: `E(x)`, the value whose string `x` is.
pub fn call(ev: *Eval, t: *value.EnumType, args: Args) Error!Value {
    const name = t.name orelse "enum";
    try args.count(ev, name, 1, 1);
    const x = args.positional[0];
    // Upstream finds the value by the hash of `x`: an unhashable one fails as it fails to hash.
    _ = try value.hashOf(ev, x);
    if (x == .string) if (find(t, x.string)) |v| return v;
    return ev.fail("Unknown enum element `{}`, given to `{}`", &.{ .{ .s = try value.toStr(ev, x) }, .{ .v = .{ .enum_type = t } } });
}

/// The attribute `name` of an enum type (a value by its string, or `type`) or of an enum value (`index`, `value`), if it has one. An
/// enum type's method `values` is methods.zig's.
pub fn attr(v: Value, name: []const u8) ?Value {
    switch (v) {
        // Upstream's members (`type`, and the method `values` that ops.attr finds after this) come before the values.
        .enum_type => |t| {
            if (std.mem.eql(u8, name, "type")) return .{ .string = t.name orelse "enum" };
            if (std.mem.eql(u8, name, "values")) return null;
            if (find(t, name)) |x| return x;
        },
        .enum_value => |e| {
            if (std.mem.eql(u8, name, "index")) return Value.of(@intCast(e.index));
            if (std.mem.eql(u8, name, "value")) return .{ .string = e.value };
        },
        else => {},
    }
    return null;
}

/// The names of the attributes `attr` reads: an enum type's strings and `type` (its method is listed by methods.zig), and an enum
/// value's `index` and `value`.
pub fn attrNames(ev: *Eval, v: Value) Error![]const []const u8 {
    switch (v) {
        .enum_type => |t| {
            const out = try ev.arena.alloc([]const u8, t.values.len + 1);
            for (t.values, out[0..t.values.len]) |x, *o| o.* = x.enum_value.value;
            out[t.values.len] = "type";
            return out;
        },
        .enum_value => return &.{ "index", "value" },
        else => return &.{},
    }
}

/// `E.values()`: a new list of the strings of `E`'s values, in order.
fn valuesMethod(ev: *Eval, self: ?Value, args: Args) Error!Value {
    try args.count(ev, "values", 0, 0);
    const t = self.?.enum_type;
    const l = try ev.arena.create(value.List);
    l.* = .{};
    try l.items.ensureTotalCapacity(ev.arena, t.values.len);
    for (t.values) |x| l.items.appendAssumeCapacity(.{ .string = x.enum_value.value });
    return .{ .list = l };
}

/// The methods of an enum type, sorted by name.
pub const table = [_]methods.Method{
    methods.method("values", valuesMethod),
};
