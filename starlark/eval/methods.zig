//! The methods of the built-in types: `x.name` of a string, a list, a dict, a set or an enum type is the method `name` of its type's
//! table, bound to `x` (ops.zig, `getAttr`), and `dir(x)` lists the table's names. The tables are str_methods.zig's, list_methods.zig's,
//! dict_methods.zig's, set_methods.zig's and enums.zig's, each sorted by name.

const std = @import("std");
const value = @import("value.zig");
const Value = value.Value;
const Builtin = value.Builtin;
const Args = value.Args;
const interp = @import("interp.zig");
const Eval = interp.Eval;
const Error = interp.Error;

pub const Method = struct { name: []const u8, builtin: Builtin };

pub fn method(name: []const u8, f: *const fn (ev: *Eval, self: ?Value, args: Args) Error!Value) Method {
    return .{ .name = name, .builtin = .{ .name = name, .call = f } };
}

/// The methods of `v`'s type, sorted by name.
pub fn table(v: Value) []const Method {
    return switch (v) {
        .string => &@import("str_methods.zig").table,
        .list => &@import("list_methods.zig").table,
        .dict => &@import("dict_methods.zig").table,
        .set => &@import("set_methods.zig").table,
        .enum_type => &@import("enums.zig").table,
        else => &.{},
    };
}

/// The method `name` of `v`'s type, if it has one.
pub fn find(v: Value, name: []const u8) ?*const Builtin {
    for (table(v)) |*m| if (std.mem.eql(u8, m.name, name)) return &m.builtin;
    return null;
}
