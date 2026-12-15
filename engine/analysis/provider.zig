//! Providers as Buck2 has them (app/buck2_build_api/src/interpreter/rule_defs/provider: callable.rs and user.rs, at the commit
//! analysis.zig names): `provider(doc="", fields=...)`, `provider_field(ty, default=...)`, the provider types they make and the
//! instances a call of one makes; and the builtin providers of engine/config (`DefaultInfo`, `ConfigurationInfo`, ...) as provider types
//! of the same kind, each field of any type.
//!
//! `provider(fields = ["a", "b"])` (a list or a tuple of names) gives each field any type and the default `None`; `provider(fields =
//! {"a": provider_field(int, default = 0), "b": str})` gives each field its type, and a default only through `provider_field` (a field
//! given a bare type is required). A provider type takes its name from the first global it is assigned to (`export_as`), and its
//! identity is that name and the file of the `provider()` call. A call of it binds named arguments only (a builtin's field may also be given by position: `RunInfo(args)`), with the evaluator's words
//! (`FooInfo: missing argument for a`, `FooInfo: unexpected keyword argument "c"`), checks each argument against its field's type and
//! gives an instance: immutable (a field cannot be assigned), equal to an instance of the same provider with equal fields, written to
//! JSON as an object of its fields, and written as Buck2 writes it, `FooInfo(a=1, b="x")`.
//!
//! The refusals, in Buck2's words:
//!
//! | case | message |
//! |---|---|
//! | a call before a global names the type | ``The result of `provider()` must be assigned to a top-level variable before it can be called`` |
//! | an argument of another type | ``Value for parameter `a` mismatches type `int`: `"x"` `` |
//! | a name twice in the list form | ``non-unique field names: [`a`, `b`, `a`]`` |
//! | a default that can change | ``Field default value can be either frozen value or an empty list or dict`` |
//! | a default of another type | ``Default value `"x"` (type `string`) does not match field type `int` `` |
//! | a dict value that is no type | ``Field `a` type `1` is not created with `provider_field`, and cannot be evaluated as a type``, then the type's refusal under `Caused by:` |
//!
//! A default is shared by every instance, so it must not change: it is a value no mutation reaches (None, a bool, a number, a string, a
//! function or container frozen with its module, a tuple or a struct of such), or an empty list or dict, which the field keeps as a
//! frozen empty one.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const eval = @import("starlark_eval");
const attrs = @import("attrs");
const config = @import("config");
const rule = @import("rule");
const cmd_args = @import("cmd_args.zig");
const Value = eval.value.Value;
const Args = eval.value.Args;
const Eval = eval.interp.Eval;
const Error = eval.interp.Error;
const Type = eval.types.Type;

/// A field of a provider type: its name, its type and its default (null: a call must give it); of a builtin, what the call makes of
/// the value given or of the default (`coerce`), and whether the call takes it by position too.
pub const Field = struct {
    name: []const u8,
    ty: *const Type,
    default: ?Value,
    coerce: ?*const fn (ev: *Eval, v: Value) Error!Value = null,
    positional: bool = false,
};

/// A provider type: what `provider()` makes, or a builtin provider.
pub const Provider = struct {
    /// The global that named it (`export_as`); a builtin's own name. Null until a global names it.
    name: ?[]const u8 = null,
    /// The file of the `provider()` call (`cell//path`); empty for a builtin.
    file: []const u8,
    fields: []const Field,
    builtin: bool = false,

    /// Its identity, as `attrs.dep(providers = [...])` keeps it; null until a global names it.
    pub fn id(p: *const Provider) ?attrs.types.ProviderId {
        return .{ .name = p.name orelse return null, .file = p.file };
    }

    /// Whether `q` is the same provider (one name and one file).
    pub fn same(p: *const Provider, q: *const Provider) bool {
        return std.mem.eql(u8, p.name.?, q.name.?) and std.mem.eql(u8, p.file, q.file);
    }

    pub fn toValue(p: *const Provider) Value {
        return .{ .host = .{ .kind = &kind, .ptr = p } };
    }

    /// The provider type `v` is, or null.
    pub fn fromValue(v: Value) ?*const Provider {
        if (v != .host or v.host.kind != &kind) return null;
        return @ptrCast(@alignCast(v.host.ptr));
    }
};

/// Buck2's refusal of a call of a provider type no global has named yet (`ProviderCallableError::NotBound`), also of a collection
/// indexed with one.
pub const not_bound = "The result of `provider()` must be assigned to a top-level variable before it can be called";

/// A provider type as a value: `type(FooInfo)` is `ProviderCallable`; called, it makes an instance.
pub const kind: eval.value.HostKind = .{ .name = "ProviderCallable", .repr = writeProvider, .call = callProvider, .export_as = exportProvider };

fn providerOf(ptr: *const anyopaque) *const Provider {
    return @ptrCast(@alignCast(ptr));
}

/// `provider[FooInfo](fields={"a": provider_field(int, default=0)})`, as Buck2 writes a user provider type (`[FooInfo]` only once it
/// is named); a builtin is written as its name.
fn writeProvider(ptr: *const anyopaque, w: *Writer, depth: usize) Writer.Error!void {
    const p = providerOf(ptr);
    if (p.builtin) return w.writeAll(p.name.?);
    try w.writeAll("provider");
    if (p.name) |n| try w.print("[{s}]", .{n});
    try w.writeAll("(fields={");
    for (p.fields, 0..) |f, i| {
        if (i != 0) try w.writeAll(", ");
        try w.print("\"{s}\": provider_field(", .{f.name});
        try f.ty.format(w);
        if (f.default) |d| {
            try w.writeAll(", default=");
            try eval.value.writeRepr(w, d, depth + 1);
        }
        try w.writeAll(")");
    }
    try w.writeAll("})");
}

/// The first global a user provider type is assigned to names it; a later one does not rename it (Buck2: the first export wins).
fn exportProvider(ptr: *const anyopaque, name: []const u8) void {
    const p: *Provider = @ptrCast(@alignCast(@constCast(ptr)));
    if (p.name == null) p.name = name;
}

fn callProvider(ev: *Eval, ptr: *const anyopaque, args: Args) Error!Value {
    const p = providerOf(ptr);
    const name = p.name orelse return ev.fail(not_bound, &.{});
    const params = try ev.arena.alloc(eval.args.Param, p.fields.len);
    for (p.fields, params) |f, *q| q.* = .{ .name = f.name, .required = f.default == null, .named_only = !f.positional };
    const given = try ev.arena.alloc(?Value, p.fields.len);
    try eval.args.bind(ev, name, args, params, given);
    const values = try ev.arena.alloc(Value, p.fields.len);
    for (p.fields, given, values) |f, g, *v| {
        const x = g orelse f.default.?;
        if (g != null and !f.ty.matches(x)) {
            return ev.fail("Value for parameter `{}` mismatches type `{}`: `{}`", &.{ .{ .s = f.name }, .{ .s = try typeText(ev, f.ty) }, .{ .v = x } });
        }
        v.* = if (f.coerce) |c| try c(ev, x) else x;
    }
    const i = try ev.arena.create(Instance);
    i.* = .{ .provider = p, .values = values };
    return i.toValue();
}

/// The text of the type `t`, as an annotation writes it.
fn typeText(ev: *Eval, t: *const Type) Error![]const u8 {
    var out: Writer.Allocating = .init(ev.arena);
    t.format(&out.writer) catch return ev.oom();
    return out.written();
}

// ---------------------------------------------------------------------------------------------------------------------------------
// Instances.

/// A value a provider type made: its provider and the value of each of its fields, in the provider's order.
pub const Instance = struct {
    provider: *const Provider,
    values: []const Value,
    /// Whether the instance holds only what a store can keep (storable.zig): set when a collection that holds it is made, after its
    /// analysis froze it; false until then.
    storable: bool = false,

    /// The value of the field `name`, or null when its provider has no such field.
    pub fn get(i: *const Instance, name: []const u8) ?Value {
        for (i.provider.fields, i.values) |f, v| {
            if (std.mem.eql(u8, f.name, name)) return v;
        }
        return null;
    }

    pub fn toValue(i: *const Instance) Value {
        return .{ .host = .{ .kind = &instance_kind, .ptr = i } };
    }

    /// The instance `v` is, or null.
    pub fn fromValue(v: Value) ?*Instance {
        if (v != .host or v.host.kind != &instance_kind) return null;
        return @ptrCast(@alignCast(@constCast(v.host.ptr)));
    }
};

/// An instance as a value: `type(FooInfo(...))` is `Provider`, as in Buck2.
pub const instance_kind: eval.value.HostKind = .{
    .name = "Provider",
    .repr = writeInstance,
    .freeze = freezeInstance,
    .attr = instanceAttr,
    .attr_names = instanceAttrNames,
    .equals = instanceEquals,
    .json = instanceJson,
};

fn instanceOf(ptr: *const anyopaque) *const Instance {
    return @ptrCast(@alignCast(ptr));
}

/// `FooInfo(a=1, b="x")` (Buck2's `fmt_keyed_container`).
fn writeInstance(ptr: *const anyopaque, w: *Writer, depth: usize) Writer.Error!void {
    const i = instanceOf(ptr);
    try w.print("{s}(", .{i.provider.name.?});
    for (i.provider.fields, i.values, 0..) |f, v, k| {
        if (k != 0) try w.writeAll(", ");
        try w.print("{s}=", .{f.name});
        try eval.value.writeRepr(w, v, depth + 1);
    }
    try w.writeAll(")");
}

fn freezeInstance(ptr: *const anyopaque) void {
    for (instanceOf(ptr).values) |v| eval.value.freeze(v);
}

fn instanceAttr(_: *Eval, ptr: *const anyopaque, name: []const u8) Error!?Value {
    return instanceOf(ptr).get(name);
}

fn instanceAttrNames(ev: *Eval, ptr: *const anyopaque) Error![]const []const u8 {
    return fieldNames(ev.arena, instanceOf(ptr).provider);
}

fn fieldNames(a: Allocator, p: *const Provider) Allocator.Error![]const []const u8 {
    const names = try a.alloc([]const u8, p.fields.len);
    for (p.fields, names) |f, *n| n.* = f.name;
    return names;
}

/// Equal to an instance of the same provider whose fields are equal, one by one (Buck2's `UserProvider::equals`).
fn instanceEquals(ev: *Eval, ptr: *const anyopaque, other: Value) Error!bool {
    const i = instanceOf(ptr);
    const j = Instance.fromValue(other) orelse return false;
    if (!i.provider.same(j.provider)) return false;
    for (i.values, j.values) |x, y| {
        if (!try eval.value.equals(ev, x, y)) return false;
    }
    return true;
}

/// An object of its fields, in order (Buck2 serializes an instance as a map of its fields).
fn instanceJson(ev: *Eval, ptr: *const anyopaque) Error!Value {
    const i = instanceOf(ptr);
    const s = try ev.arena.create(eval.value.Struct);
    s.* = .{ .names = try fieldNames(ev.arena, i.provider), .values = i.values };
    return .{ .structure = s };
}

// ---------------------------------------------------------------------------------------------------------------------------------
// provider_field() and provider().

/// What `provider_field(ty, default=...)` gives: a field's type and default, waiting for the `provider()` call that names it.
pub const FieldSpec = struct {
    ty: *const Type,
    default: ?Value,

    pub fn fromValue(v: Value) ?*const FieldSpec {
        if (v != .host or v.host.kind != &field_kind) return null;
        return @ptrCast(@alignCast(v.host.ptr));
    }
};

/// `type(provider_field(int))` is `ProviderField`; it is written `ProviderField(int, default = 0)` or `ProviderField(int, required)`.
pub const field_kind: eval.value.HostKind = .{ .name = "ProviderField", .repr = writeField, .freeze = freezeField };

fn writeField(ptr: *const anyopaque, w: *Writer, depth: usize) Writer.Error!void {
    const f: *const FieldSpec = @ptrCast(@alignCast(ptr));
    try w.writeAll("ProviderField(");
    try f.ty.format(w);
    if (f.default) |d| {
        try w.writeAll(", default = ");
        try eval.value.writeRepr(w, d, depth + 1);
    } else try w.writeAll(", required");
    try w.writeAll(")");
}

fn freezeField(ptr: *const anyopaque) void {
    const f: *const FieldSpec = @ptrCast(@alignCast(ptr));
    if (f.default) |d| eval.value.freeze(d);
}

const b_provider_field: eval.value.Builtin = .{ .name = "provider_field", .call = providerFieldFn };
const b_provider: eval.value.Builtin = .{ .name = "provider", .call = providerFn };

fn providerFieldFn(ev: *Eval, _: ?Value, args: Args) Error!Value {
    var out: [2]?Value = undefined;
    try eval.args.bind(ev, "provider_field", args, &.{ .{ .name = "ty", .required = true, .positional_only = true }, .{ .name = "default", .named_only = true } }, &out);
    const ty = try eval.types.fromValue(ev, out[0].?);
    var default: ?Value = null;
    if (out[1]) |d| {
        const kept = try sharedDefault(ev, d);
        if (!ty.matches(kept)) {
            return ev.fail("Default value `{}` (type `{}`) does not match field type `{}`", &.{ .{ .v = d }, .{ .t = d }, .{ .s = try typeText(ev, ty) } });
        }
        default = kept;
    }
    const f = try ev.arena.create(FieldSpec);
    f.* = .{ .ty = ty, .default = default };
    return .{ .host = .{ .kind = &field_kind, .ptr = f } };
}

/// The default `d` as every instance shares it: `d` when nothing can change it, a frozen empty list or dict for an empty one, or the
/// refusal (Buck2's `InvalidDefaultValue`).
fn sharedDefault(ev: *Eval, d: Value) Error!Value {
    if (unchanging(d, 0)) return d;
    switch (d) {
        .list => |l| if (l.items.items.len == 0) {
            const e = try ev.arena.create(eval.value.List);
            e.* = .{ .frozen = true };
            return .{ .list = e };
        },
        .dict => |x| if (x.map.count() == 0) {
            const e = try ev.arena.create(eval.value.Dict);
            e.* = .{ .frozen = true };
            return .{ .dict = e };
        },
        else => {},
    }
    return ev.fail("Field default value can be either frozen value or an empty list or dict", &.{});
}

/// Whether no mutation can reach `v`: a list, a dict, a set or a function only once frozen; a tuple, a struct, a record or an instance
/// when what it holds is unchanging; every other value always. Past `max_nesting`, a value is taken to change.
fn unchanging(v: Value, depth: usize) bool {
    if (depth == eval.value.max_nesting) return false;
    return switch (v) {
        .list => |l| l.frozen,
        .dict => |d| d.frozen,
        .set => |s| s.frozen,
        .function => |f| f.frozen,
        .tuple => |t| all(t, depth),
        .structure => |s| all(s.values, depth),
        .record => |r| all(r.values, depth),
        .host => if (Instance.fromValue(v)) |i| all(i.values, depth) else true,
        else => true,
    };
}

fn all(xs: []const Value, depth: usize) bool {
    for (xs) |x| {
        if (!unchanging(x, depth + 1)) return false;
    }
    return true;
}

/// The type `provider(fields=...)` takes, as Buck2 writes it.
const fields_type = "list[str] | tuple[str, ...] | dict[str, typing.Any]";

fn providerFn(ev: *Eval, _: ?Value, args: Args) Error!Value {
    var out: [2]?Value = undefined;
    try eval.args.bind(ev, "provider", args, &.{ .{ .name = "doc", .named_only = true }, .{ .name = "fields", .required = true, .named_only = true } }, &out);
    if (out[0]) |d| if (d != .string) return rule.spec.paramType(ev, "doc", "str", d);
    const given = out[1].?;
    const fields = switch (given) {
        .list => |l| try listFields(ev, given, l.items.items),
        .tuple => |t| try listFields(ev, given, t),
        .dict => |d| try dictFields(ev, given, d),
        else => return rule.spec.paramType(ev, "fields", fields_type, given),
    };
    const p = try ev.arena.create(Provider);
    p.* = .{ .file = try std.fmt.allocPrint(ev.arena, "{f}", .{ev.module.at}), .fields = fields };
    return p.toValue();
}

/// The fields of the list form: each name a field of any type, default None.
fn listFields(ev: *Eval, given: Value, names: []const Value) Error![]const Field {
    const fields = try ev.arena.alloc(Field, names.len);
    for (names, fields) |n, *f| {
        if (n != .string) return rule.spec.paramType(ev, "fields", fields_type, given);
        f.* = .{ .name = n.string, .ty = &eval.types.any, .default = .none };
    }
    for (fields, 0..) |f, i| {
        for (fields[0..i]) |g| {
            if (std.mem.eql(u8, f.name, g.name)) return nonUnique(ev, fields);
        }
    }
    return fields;
}

/// Buck2's `NonUniqueFields`: every name given, in order.
fn nonUnique(ev: *Eval, fields: []const Field) Error {
    var out: Writer.Allocating = .init(ev.arena);
    for (fields, 0..) |f, i| {
        out.writer.print("{s}`{s}`", .{ if (i == 0) "" else ", ", f.name }) catch return ev.oom();
    }
    return ev.fail("non-unique field names: [{}]", &.{.{ .s = out.written() }});
}

/// The fields of the dict form: a `provider_field`'s type and default, or a type alone, required.
fn dictFields(ev: *Eval, given: Value, d: *const eval.value.Dict) Error![]const Field {
    const fields = try ev.arena.alloc(Field, d.map.count());
    for (d.map.keys(), d.map.values(), fields) |k, v, *f| {
        if (k.value != .string) return rule.spec.paramType(ev, "fields", fields_type, given);
        const name = k.value.string;
        if (FieldSpec.fromValue(v)) |spec| {
            f.* = .{ .name = name, .ty = spec.ty, .default = spec.default };
            continue;
        }
        const ty = eval.types.fromValue(ev, v) catch |e| {
            if (e != error.Starlark) return e;
            return ev.fail("Field `{}` type `{}` is not created with `provider_field`, and cannot be evaluated as a type\n\nCaused by:\n    {}", &.{ .{ .s = name }, .{ .v = v }, .{ .s = ev.failure.message } });
        };
        f.* = .{ .name = name, .ty = ty, .default = null };
    }
    return fields;
}

// ---------------------------------------------------------------------------------------------------------------------------------
// The globals.

/// The builtin providers of engine/config (every one but `CommandExecutorConfig`, which is no provider) as provider types: each
/// field of any type, with its default (`None`, or a frozen empty dict for `ConfigurationInfo.root_values`) or required. Made in `a`.
pub fn builtins(a: Allocator) Allocator.Error![]const Provider {
    var out: std.ArrayList(Provider) = try .initCapacity(a, config.providers.all.len);
    for (&config.providers.all) |*p| {
        if (config.providers.provider(p.toValue()) == null) continue;
        const fields = try a.alloc(Field, p.params.len);
        for (p.params, fields) |q, *f| {
            var default = q.default;
            if (q.empty_dict) {
                const e = try a.create(eval.value.Dict);
                e.* = .{ .frozen = true };
                default = .{ .dict = e };
            }
            f.* = .{ .name = q.name, .ty = &eval.types.any, .default = default };
        }
        out.appendAssumeCapacity(.{ .name = p.name, .file = "", .fields = fields, .builtin = true });
    }
    return out.items;
}

/// The provider `v` is: a provider type of this file once named, or one of engine/config's; null for any other value.
pub fn providerId(v: Value) ?attrs.types.ProviderId {
    if (Provider.fromValue(v)) |p| return p.id();
    return config.providers.provider(v);
}

/// What a host gives a package evaluation whose rules are analysed: engine/config's natives, with its builtin providers as provider
/// types of this file (`builtins`) and its `cmd_args`, which refuses to be called, replaced by cmd_args.zig's; and `provider`,
/// `provider_field` and `RunInfo` (cmd_args.zig). Made in `a`.
pub fn natives(a: Allocator) Allocator.Error!rule.package.Natives {
    const base = try config.providers.natives(a);
    const made = try builtins(a);
    var named: std.ArrayList(eval.value.Named) = try .initCapacity(a, base.globals.len + 3);
    for (base.globals) |n| {
        const v = for (made) |*p| {
            if (std.mem.eql(u8, p.name.?, n.name)) break p.toValue();
        } else if (std.mem.eql(u8, n.name, "cmd_args")) Value{ .builtin = &cmd_args.b_cmd_args } else n.value;
        named.appendAssumeCapacity(.{ .name = n.name, .value = v });
    }
    named.appendAssumeCapacity(.{ .name = "provider", .value = .{ .builtin = &b_provider } });
    named.appendAssumeCapacity(.{ .name = "provider_field", .value = .{ .builtin = &b_provider_field } });
    named.appendAssumeCapacity(.{ .name = "RunInfo", .value = cmd_args.run_info.toValue() });
    std.mem.sort(eval.value.Named, named.items, {}, byName);
    return .{ .globals = named.items, .provider = providerId, .selector = base.selector };
}

fn byName(_: void, x: eval.value.Named, y: eval.value.Named) bool {
    return std.mem.lessThan(u8, x.name, y.name);
}
