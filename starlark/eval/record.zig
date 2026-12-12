//! `record(...)` and `field(...)`, as starlark-rust has them (values/types/record/ at the commit starlark/conformance/data/PINS.tsv pins).
//!
//! - `record(**fields)` makes a record type: each named argument is a field, a type (`str`) or a `field(type, default)`. Its type is
//!   "function"; it is written `record(host=field(str), port=field(int, 80))`; its one attribute is `type`, the name it was given.
//! - A record type is named by the first global it is assigned to (`exportAs`, from interp.zig): `R = record(...)` names it `R`, and so
//!   does `R2 = v[0]` for one held in a list. Only a named record type makes records, and only a named one is a type annotation.
//! - Its identity as a type is the place of the `record(...)` call that made it (`siteId`: the module's path and the call's span): two
//!   record types made by one call, in a function called twice or in two modules, match the same annotations and `isinstance`. Records
//!   are equal only when they are of one record type object (value.zig).
//! - A record type is called with named arguments only, one per field: a field without a default must be given; a default is checked
//!   against the field's type again each time it is used, as it may have changed since; each value is checked against its field's type
//!   (types.zig), with upstream's message naming the field.
//! - A record is written `record[R](host="h", port=80)`; its type is "record"; its fields are its attributes, and `dir` lists them in
//!   their order.

const std = @import("std");
const value = @import("value.zig");
const Value = value.Value;
const Args = value.Args;
const args_mod = @import("args.zig");
const interp = @import("interp.zig");
const types = @import("types.zig");
const Eval = interp.Eval;
const Error = interp.Error;

/// The identity of a type made by the call that is running: of the module's path and the span of the call (upstream's
/// `TypeInstanceId::from_def_site`), and of `domain`, which keeps record types and enum types apart.
pub fn siteId(ev: *const Eval, domain: []const u8) u64 {
    var h = std.hash.Wyhash.init(0);
    h.update(domain);
    h.update(&.{0});
    h.update(ev.module.path);
    h.update(std.mem.asBytes(&ev.call_span.begin));
    h.update(std.mem.asBytes(&ev.call_span.end));
    return h.final();
}

/// Names a record type or an enum type `v` that has no name yet and is not frozen: a global was just assigned it (upstream's
/// `export_as`). A value of the host's type is told the name when its kind takes one (`HostKind.export_as`). Any other value is left
/// as it is.
pub fn exportAs(v: Value, name: []const u8) void {
    switch (v) {
        .host => |h| if (h.kind.export_as) |f| f(h.ptr, name),
        .record_type => |t| if (t.name == null and !t.frozen) {
            t.name = name;
        },
        .enum_type => |t| if (t.name == null and !t.frozen) {
            t.name = name;
        },
        else => {},
    }
}

/// `record(**fields)`.
pub fn recordFn(ev: *Eval, _: ?Value, args: Args) Error!Value {
    if (args.positional.len != 0) return extraPositional(ev, "record", args.positional.len);
    const names = try ev.arena.alloc([]const u8, args.named.len);
    const fields = try ev.arena.alloc(*const value.Field, args.named.len);
    for (args.named, names, fields) |n, *name, *f| {
        name.* = n.name;
        f.* = if (n.value == .field) n.value.field else try newField(ev, try types.fromValue(ev, n.value), null);
    }
    const t = try ev.arena.create(value.RecordType);
    t.* = .{ .id = siteId(ev, "record"), .names = names, .fields = fields };
    return .{ .record_type = t };
}

fn newField(ev: *Eval, ty: *const types.Type, default: ?Value) Error!*const value.Field {
    const f = try ev.arena.create(value.Field);
    f.* = .{ .ty = ty, .default = default };
    return f;
}

/// `field(typ, /, default=...)`: the type is read at once, and a default is checked against it.
pub fn fieldFn(ev: *Eval, _: ?Value, args: Args) Error!Value {
    var out: [2]?Value = undefined;
    try args_mod.bind(ev, "field", args, &.{ .{ .name = "typ", .required = true, .positional_only = true }, .{ .name = "default" } }, &out);
    const ty = try types.fromValue(ev, out[0].?);
    if (out[1]) |d| try types.check(ev, ty, d, "default");
    return .{ .field = try newField(ev, ty, out[1]) };
}

fn extraPositional(ev: *Eval, name: []const u8, n: usize) Error {
    return ev.fail("Found {} extra positional argument(s) for call to {}", &.{ .{ .u = n }, .{ .s = name } });
}

/// A call of the record type `t`: a record of the named arguments, each field's default where it is not given.
pub fn call(ev: *Eval, t: *value.RecordType, args: Args) Error!Value {
    const name = t.name orelse return ev.fail("Record instance cannot be created if record type is not assigned to a global variable", &.{});
    if (args.positional.len != 0) return extraPositional(ev, name, args.positional.len);
    const values = try ev.arena.alloc(?Value, t.names.len);
    @memset(values, null);
    var extra: std.ArrayList(u8) = .empty;
    for (args.named) |a| {
        const i = for (t.names, 0..) |n, i| {
            if (std.mem.eql(u8, n, a.name)) break i;
        } else {
            if (extra.items.len != 0) try extra.append(ev.arena, ' ');
            try extra.print(ev.arena, "`{s}`", .{a.name});
            continue;
        };
        if (values[i] != null) return ev.fail("Argument `{}` occurs more than once", &.{.{ .s = a.name }});
        values[i] = a.value;
    }
    for (t.names, t.fields, values) |n, f, v| {
        if (v == null and f.default == null) return ev.fail("Missing named-only parameter `{}` for call to `{}`", &.{ .{ .s = n }, .{ .s = name } });
    }
    if (extra.items.len != 0) return ev.fail("Found {} extra named parameter(s) for call to {}", &.{ .{ .s = extra.items }, .{ .s = name } });
    const out = try ev.arena.alloc(Value, t.names.len);
    for (t.names, t.fields, values, out) |n, f, v, *o| {
        o.* = v orelse f.default.?;
        try types.check(ev, f.ty, o.*, n);
    }
    const r = try ev.arena.create(value.Record);
    r.* = .{ .ty = t, .values = out };
    return .{ .record = r };
}

/// The attribute `name` of a record type (its `type`) or of a record (a field), if it has one.
pub fn attr(v: Value, name: []const u8) ?Value {
    switch (v) {
        .record_type => |t| if (std.mem.eql(u8, name, "type")) return .{ .string = t.name orelse "record" },
        .record => |r| for (r.ty.names, r.values) |n, x| {
            if (std.mem.eql(u8, n, name)) return x;
        },
        else => {},
    }
    return null;
}

/// The names of the attributes of a record type or a record, as `attr` reads them.
pub fn attrNames(v: Value) []const []const u8 {
    return switch (v) {
        .record_type => &.{"type"},
        .record => |r| r.ty.names,
        else => &.{},
    };
}
