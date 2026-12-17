//! The providers of one target (Buck2's app/buck2_build_api/src/interpreter/rule_defs/provider/collection.rs and dependency.rs, at the
//! commit analysis.zig names): the collection a rule's implementation returns, and a dependency as the implementation sees it.
//!
//! A rule's implementation returns a list of provider instances. The collection keeps them in that order, each provider once, and
//! must have `DefaultInfo`; the refusals are Buck2's:
//!
//! | case | message |
//! |---|---|
//! | not a list | `expected a list of Provider objects, got <repr>` |
//! | an element that is no instance | `expected a Provider object, got <repr>` |
//! | one provider twice | ``provider of type `FooInfo` specified twice (<first> and <second>)`` |
//! | no `DefaultInfo` | ``collection <repr of the list> did not receive a `DefaultInfo` provider`` |
//!
//! A value of `DefaultInfo(sub_targets = {...})` is a list of providers made a collection the same way, but for `DefaultInfo`: one missing
//! is added last, empty (Buck2's `try_from_value_subtarget`). A label's sub-targets (`//p:t[a][b]`) select a collection of a target's:
//! `a` in its `DefaultInfo.sub_targets`, then `b` in that collection's (`subTarget`); a name missing at one depth is refused listing the
//! names there, in their order: ``requested sub target named `b` of target `root//p:t[a][b] (cfg)` is not available. Available
//! subtargets are: `["c"]` ``.
//!
//! A collection as a value (`ProviderCollection`, written `Providers([...])`) is indexed by a provider type: `c[FooInfo]` is the
//! instance, or ``provider collection does not have a key `FooInfo`, available keys are: [`DefaultInfo`]``; `FooInfo in c` and
//! `c.get(FooInfo)` (None when absent) ask without failing. An index that is no provider type is refused: ``provider collection
//! operation [] parameter type must be a provider type but not and instance of provider (for example, `RunInfo` or user defined
//! provider type), got `int` `` (`in` and `.get` for the operation of the other two).
//!
//! A dependency (`Dependency`, written `<dependency cell//pkg:name (cfg)>`) is a dependency's label and its collection: `dep[FooInfo]`,
//! `FooInfo in dep` and `dep.get(FooInfo)` as the collection's; `dep.label`, a `Label`; `dep.providers`, the list of its providers. A
//! refusal of `dep[...]` or `dep.get(...)` names the dependency, as Buck2's context does:
//! ``Error accessing dependencies of `root//pkg:dep (cfg)` ``, then the collection's refusal under `Caused by:`. Two dependencies on
//! one label are equal and one key.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const eval = @import("starlark_eval");
const provider = @import("provider.zig");
const label = @import("label.zig");
const Value = eval.value.Value;
const Args = eval.value.Args;
const Eval = eval.interp.Eval;
const Error = eval.interp.Error;
const Instance = provider.Instance;

/// The providers of a target, in the order its implementation returned them.
pub const Collection = struct {
    providers: []const *Instance,
    /// Whether each provider is storable: set by `storable.mark` once the analysis made the collection (context.zig).
    storable: bool = false,

    /// The instance of the provider type `p` (named), or null.
    pub fn get(c: *const Collection, p: *const provider.Provider) ?*Instance {
        for (c.providers) |i| {
            if (i.provider.same(p)) return i;
        }
        return null;
    }

    pub fn toValue(c: *const Collection) Value {
        return .{ .host = .{ .kind = &collection_kind, .ptr = c } };
    }

    /// The collection `v` is, or null.
    pub fn fromValue(v: Value) ?*const Collection {
        if (v != .host or v.host.kind != &collection_kind) return null;
        return @ptrCast(@alignCast(v.host.ptr));
    }
};

/// The collection of `returned`, what a rule's implementation returned (`ProviderCollection::try_from_value`), or Buck2's refusal.
pub fn fromImpl(ev: *Eval, returned: Value) Error!*Collection {
    const out = try providers(ev, returned, 0);
    if (defaultInfo(out) == null) return ev.fail("collection {} did not receive a `DefaultInfo` provider", &.{.{ .v = returned }});
    const c = try ev.arena.create(Collection);
    c.* = .{ .providers = out };
    return c;
}

/// The collection of what the callback of a dynamic step returned (engine/dynamic; Buck2's
/// `ProviderCollection::try_from_value_dynamic_output`): `fromImpl`'s, with no `DefaultInfo` required.
pub fn fromDynamic(ev: *Eval, returned: Value) Error!*Collection {
    const c = try ev.arena.create(Collection);
    c.* = .{ .providers = try providers(ev, returned, 0) };
    return c;
}

/// The collection of a value of `DefaultInfo.sub_targets` (`ProviderCollection::try_from_value_subtarget`): `fromImpl`'s, with an
/// empty `DefaultInfo` (`empty`, a value of `DefaultInfo()`) added last when the list has none.
pub fn fromSubTarget(ev: *Eval, v: Value, empty: *Instance) Error!*Collection {
    const out = try providers(ev, v, 1);
    var all = out[0 .. out.len - 1];
    if (defaultInfo(all) == null) {
        out[out.len - 1] = empty;
        all = out;
    }
    const c = try ev.arena.create(Collection);
    c.* = .{ .providers = all };
    return c;
}

/// `s` as Rust's `Debug` writes a string, written at `out[from..]` when `out` is given: in double quotes, with `"` and `\` escaped by a
/// backslash, a line feed, a carriage return and a tab as `\n`, `\r` and `\t`, a zero byte as `\0`, and every other control character
/// as `\u{<hex>}`. Gives the length of the text.
fn debug(out: ?[]u8, from: usize, s: []const u8) usize {
    var n: usize = 0;
    put(out, from, &n, "\"");
    for (s) |c| {
        var buf: [6]u8 = undefined;
        const text: []const u8 = switch (c) {
            '"' => "\\\"",
            '\\' => "\\\\",
            '\n' => "\\n",
            '\r' => "\\r",
            '\t' => "\\t",
            0 => "\\0",
            1...8, 11, 12, 14...31, 127 => hexEscape(&buf, c),
            else => blk: {
                buf[0] = c;
                break :blk buf[0..1];
            },
        };
        put(out, from, &n, text);
    }
    put(out, from, &n, "\"");
    return n;
}

/// `\u{<hex>}` of `c` in `buf`, in lower-case hexadecimal with no leading zero.
fn hexEscape(buf: *[6]u8, c: u8) []const u8 {
    const digits = "0123456789abcdef";
    buf[0..3].* = "\\u{".*;
    var k: usize = 3;
    if (c >= 16) {
        buf[k] = digits[c >> 4];
        k += 1;
    }
    buf[k] = digits[c & 15];
    buf[k + 1] = '}';
    return buf[0 .. k + 2];
}

/// Writes `text` at `out[from + n.*..]` when `out` is given, and adds its length to `n`.
fn put(out: ?[]u8, from: usize, n: *usize, text: []const u8) void {
    if (out) |o| @memcpy(o[from + n.* ..][0..text.len], text);
    n.* += text.len;
}

/// The instances of the list `v`, each provider once, with `room` more slots after them; or Buck2's refusal.
fn providers(ev: *Eval, v: Value, room: usize) Error![]*Instance {
    if (v != .list) return ev.fail("expected a list of Provider objects, got {}", &.{.{ .v = v }});
    const items = v.list.items.items;
    const out = try ev.arena.alloc(*Instance, items.len + room);
    for (items, out[0..items.len], 0..) |x, *o, k| {
        const i = Instance.fromValue(x) orelse return ev.fail("expected a Provider object, got {}", &.{.{ .v = x }});
        for (out[0..k]) |earlier| {
            if (earlier.provider.same(i.provider)) {
                return ev.fail("provider of type `{}` specified twice ({} and {})", &.{ .{ .s = i.provider.name.? }, .{ .v = earlier.toValue() }, .{ .v = x } });
            }
        }
        o.* = i;
    }
    return out;
}

/// The `DefaultInfo` of `is`, or null.
fn defaultInfo(is: []const *Instance) ?*Instance {
    for (is) |i| {
        if (i.isBuiltin("DefaultInfo")) return i;
    }
    return null;
}

/// The value of the key `name` in `d`, a dict of strings (`DefaultInfo.sub_targets`, which its check keeps so), or null.
fn find(d: *const eval.value.Dict, name: []const u8) ?Value {
    for (d.map.keys(), d.map.values()) |k, v| {
        if (std.mem.eql(u8, k.value.string, name)) return v;
    }
    return null;
}

/// The collection `names` selects in `c` (`//p:t[a][b]`: `a` in `c`'s `DefaultInfo.sub_targets`, then `b` in that one's), or
/// Buck2's refusal naming the missing name, the label (`label`, its text with the sub-targets) and the names at that depth.
pub fn subTarget(ev: *Eval, c: *const Collection, names: []const []const u8, label_text: []const u8) Error!*const Collection {
    var at_c = c;
    for (names) |name| {
        const targets = defaultInfo(at_c.providers).?.get("sub_targets").?.dict;
        if (find(targets, name)) |f| {
            at_c = Collection.fromValue(f).?;
            continue;
        }
        // The names, as Rust's `Debug` writes a list of strings: measured, then written.
        const keys = targets.map.keys();
        var len: usize = 0;
        for (keys) |k| len += debug(null, 0, k.value.string) + 2;
        const list = try ev.arena.alloc(u8, len -| 2);
        var written: usize = 0;
        for (keys) |k| {
            if (written != 0) put(list, 0, &written, ", ");
            written += debug(list, written, k.value.string);
        }
        return ev.fail("requested sub target named `{}` of target `{}` is not available. Available subtargets are: `[{}]`", &.{ .{ .s = name }, .{ .s = label_text }, .{ .s = list } });
    }
    return at_c;
}

/// A collection as a value: `type(c)` is `ProviderCollection`.
pub const collection_kind: eval.value.HostKind = .{
    .name = "ProviderCollection",
    .repr = writeCollection,
    .freeze = freezeCollection,
    .attr = collectionAttr,
    .attr_names = getOnly,
    .index = collectionIndex,
    .contains = collectionContains,
    .json = collectionJson,
};

fn collectionOf(ptr: *const anyopaque) *const Collection {
    return @ptrCast(@alignCast(ptr));
}

fn freezeCollection(ptr: *const anyopaque) void {
    for (collectionOf(ptr).providers) |i| eval.value.freeze(i.toValue());
}

/// `Providers([DefaultInfo(...), FooInfo(...)])`.
fn writeCollection(ptr: *const anyopaque, w: *Writer, depth: usize) Writer.Error!void {
    try w.writeAll("Providers([");
    for (collectionOf(ptr).providers, 0..) |i, k| {
        if (k != 0) try w.writeAll(", ");
        try eval.value.writeRepr(w, i.toValue(), depth + 1);
    }
    try w.writeAll("])");
}

/// The instance of the provider type `index` in `c`, or null; refused when `index` is no provider type (`op` names the operation).
fn lookup(ev: *Eval, c: *const Collection, index: Value, op: []const u8) Error!?*Instance {
    const p = provider.Provider.fromValue(index) orelse {
        return ev.fail("provider collection operation {} parameter type must be a provider type but not and instance of provider (for example, `RunInfo` or user defined provider type), got `{}`", &.{ .{ .s = op }, .{ .t = index } });
    };
    if (p.name == null) return ev.fail(provider.not_bound, &.{});
    return c.get(p);
}

fn at(ev: *Eval, c: *const Collection, index: Value) Error!Value {
    if (try lookup(ev, c, index, "[]")) |i| return i.toValue();
    var keys: Writer.Allocating = .init(ev.arena);
    for (c.providers, 0..) |i, k| {
        keys.writer.print("{s}`{s}`", .{ if (k == 0) "" else ", ", i.provider.name.? }) catch return ev.oom();
    }
    return ev.fail("provider collection does not have a key `{}`, available keys are: [{}]", &.{ .{ .s = provider.Provider.fromValue(index).?.name.? }, .{ .s = keys.written() } });
}

fn collectionIndex(ev: *Eval, ptr: *const anyopaque, index: Value) Error!Value {
    return at(ev, collectionOf(ptr), index);
}

fn collectionContains(ev: *Eval, ptr: *const anyopaque, x: Value) Error!bool {
    return try lookup(ev, collectionOf(ptr), x, "in") != null;
}

const b_collection_get: eval.value.Builtin = .{ .name = "get", .call = collectionGet };

fn collectionAttr(ev: *Eval, ptr: *const anyopaque, name: []const u8) Error!?Value {
    if (!std.mem.eql(u8, name, "get")) return null;
    return try bound(ev, .{ .host = .{ .kind = &collection_kind, .ptr = ptr } }, &b_collection_get);
}

fn getOnly(_: *Eval, _: *const anyopaque) Error![]const []const u8 {
    return &.{"get"};
}

fn collectionGet(ev: *Eval, self: ?Value, args: Args) Error!Value {
    try args.count(ev, "get", 1, 1);
    const i = try lookup(ev, Collection.fromValue(self.?).?, args.positional[0], ".get") orelse return .none;
    return i.toValue();
}

/// An object of the providers, each under its name (Buck2 serializes a collection as a map).
fn collectionJson(ev: *Eval, ptr: *const anyopaque) Error!Value {
    const c = collectionOf(ptr);
    const names = try ev.arena.alloc([]const u8, c.providers.len);
    const values = try ev.arena.alloc(Value, c.providers.len);
    for (c.providers, names, values) |i, *n, *v| {
        n.* = i.provider.name.?;
        v.* = i.toValue();
    }
    const s = try ev.arena.create(eval.value.Struct);
    s.* = .{ .names = names, .values = values };
    return .{ .structure = s };
}

/// `method` bound to `receiver`: an attribute that is a method.
pub fn bound(ev: *Eval, receiver: Value, method: *const eval.value.Builtin) Error!Value {
    const b = try ev.arena.create(eval.value.Bound);
    b.* = .{ .receiver = receiver, .method = method };
    return .{ .bound = b };
}

// ---------------------------------------------------------------------------------------------------------------------------------
// Dependencies.

/// A dependency as a rule's implementation sees it: its label (a `Label` value) and its collection.
pub const Dependency = struct {
    label: *const label.Label,
    collection: *const Collection,

    pub fn toValue(d: *const Dependency) Value {
        return .{ .host = .{ .kind = &dependency_kind, .ptr = d } };
    }

    /// The dependency `v` is, or null.
    pub fn fromValue(v: Value) ?*const Dependency {
        if (v != .host or v.host.kind != &dependency_kind) return null;
        return @ptrCast(@alignCast(v.host.ptr));
    }
};

/// The dependency on `l` (its label as a `Label` value) whose providers are `c`, made in `a`.
pub fn dependency(a: Allocator, l: @import("labels").ConfiguredLabel, c: *const Collection) Allocator.Error!Value {
    const lv = try label.make(a, .providers, l);
    const d = try a.create(Dependency);
    d.* = .{ .label = label.Label.fromValue(lv).?, .collection = c };
    return d.toValue();
}

/// A dependency as a value: `type(dep)` is `Dependency`.
pub const dependency_kind: eval.value.HostKind = .{
    .name = "Dependency",
    .repr = writeDependency,
    .attr = dependencyAttr,
    .attr_names = dependencyAttrNames,
    .index = dependencyIndex,
    .contains = dependencyContains,
    .key = dependencyKey,
};

fn dependencyOf(ptr: *const anyopaque) *const Dependency {
    return @ptrCast(@alignCast(ptr));
}

fn writeDependency(ptr: *const anyopaque, w: *Writer, _: usize) Writer.Error!void {
    return w.print("<dependency {s}>", .{dependencyOf(ptr).label.text});
}

fn dependencyKey(ptr: *const anyopaque) []const u8 {
    return dependencyOf(ptr).label.text;
}

/// The refusal of an access to the dependency `d`'s providers, with Buck2's context naming it.
fn accessFailed(ev: *Eval, d: *const Dependency) Error {
    return ev.fail("Error accessing dependencies of `{}`\n\nCaused by:\n    {}", &.{ .{ .s = d.label.text }, .{ .s = ev.failure.message } });
}

fn dependencyIndex(ev: *Eval, ptr: *const anyopaque, index: Value) Error!Value {
    const d = dependencyOf(ptr);
    return at(ev, d.collection, index) catch |e| {
        if (e != error.Starlark) return e;
        return accessFailed(ev, d);
    };
}

fn dependencyContains(ev: *Eval, ptr: *const anyopaque, x: Value) Error!bool {
    return collectionContains(ev, dependencyOf(ptr).collection, x);
}

const b_dependency_get: eval.value.Builtin = .{ .name = "get", .call = dependencyGet };

fn dependencyAttr(ev: *Eval, ptr: *const anyopaque, name: []const u8) Error!?Value {
    const d = dependencyOf(ptr);
    if (std.mem.eql(u8, name, "label")) return d.label.toValue();
    if (std.mem.eql(u8, name, "get")) return try bound(ev, d.toValue(), &b_dependency_get);
    if (!std.mem.eql(u8, name, "providers")) return null;
    const list = try eval.ops.newList(ev, d.collection.providers.len);
    for (d.collection.providers) |i| list.items.appendAssumeCapacity(i.toValue());
    return .{ .list = list };
}

fn dependencyAttrNames(_: *Eval, _: *const anyopaque) Error![]const []const u8 {
    return &.{ "get", "label", "providers" };
}

fn dependencyGet(ev: *Eval, self: ?Value, args: Args) Error!Value {
    try args.count(ev, "get", 1, 1);
    const d = Dependency.fromValue(self.?).?;
    const found = lookup(ev, d.collection, args.positional[0], ".get") catch |e| {
        if (e != error.Starlark) return e;
        return accessFailed(ev, d);
    };
    const i = found orelse return .none;
    return i.toValue();
}
