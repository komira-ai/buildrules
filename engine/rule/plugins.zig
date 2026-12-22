//! `plugins`, the namespace every file sees (Buck2's `register_plugins`, app/buck2_interpreter_for_build/src/plugins.rs at the commit
//! attrs.zig names): `plugins.kind()`, which makes a plugin kind, `plugins.All`, which `attrs.dep(pulls_and_pushes_plugins = ...)`
//! takes to pull and push the plugins of every kind, and `plugins.PluginKind`, the type of the kinds in an annotation (calling it is
//! refused).
//!
//! A plugin kind (type `PluginKind`) takes its name from the first global it is assigned to (`export_as`), as a provider does, and is
//! the pair of that name and the file `plugins.kind()` was called in: `K = plugins.kind()` in `root//defs.bzl` is the kind
//! `(K, root//defs.bzl)` (attrs' `PluginKind`). A kind is equal only to itself and is not hashable. It is written as Buck2 writes it:
//!
//! | the kind | `repr` |
//! |---|---|
//! | not assigned to a global yet | `<plugin_kind <unbound>>` |
//! | assigned, in the module that made it while it runs | `<plugin_kind _0>` (Buck2's text, the `_0` of its format string written as it is) |
//! | assigned, once its module is frozen (a module that loads it sees it so) | its name |
//!
//! A kind not assigned to a global yet is refused where a kind is read (`kindOf`): ``Plugin kind has not yet been assigned to a global``.
//! Buck2 also refuses such a kind when its module is frozen; here it is refused only where it is used.
//!
//! `plugins.All` (type `AllPlugins`) is written `<all_plugins>`.

const std = @import("std");
const Writer = std.Io.Writer;
const eval = @import("starlark_eval");
const attrs = @import("attrs");
const Value = eval.value.Value;
const Args = eval.value.Args;
const Eval = eval.interp.Eval;
const Error = eval.interp.Error;

/// A value of `plugins.kind()`: the file it was made in, its name once a global names it, and whether its module is frozen.
pub const Kind = struct {
    file: []const u8,
    name: ?[]const u8 = null,
    frozen: bool = false,

    pub fn toValue(k: *const Kind) Value {
        return .{ .host = .{ .kind = &kind_kind, .ptr = k } };
    }
};

const kind_kind: eval.value.HostKind = .{ .name = "PluginKind", .repr = writeKind, .export_as = exportKind, .freeze = freezeKind };

fn kindOfPtr(ptr: *const anyopaque) *Kind {
    return @ptrCast(@alignCast(@constCast(ptr)));
}

fn writeKind(ptr: *const anyopaque, w: *Writer, _: usize) Writer.Error!void {
    const k = kindOfPtr(ptr);
    const name = k.name orelse return w.writeAll("<plugin_kind <unbound>>");
    if (!k.frozen) return w.writeAll("<plugin_kind _0>");
    return w.writeAll(name);
}

fn exportKind(ptr: *const anyopaque, name: []const u8) void {
    const k = kindOfPtr(ptr);
    if (k.name == null) k.name = name;
}

fn freezeKind(ptr: *const anyopaque) void {
    kindOfPtr(ptr).frozen = true;
}

/// The plugin kind `v` is, or null when `v` is not a plugin kind; a kind no global names yet is refused (see the file comment).
pub fn kindOf(ev: *Eval, v: Value) Error!?attrs.types.PluginKind {
    if (v != .host or v.host.kind != &kind_kind) return null;
    const k = kindOfPtr(v.host.ptr);
    const name = k.name orelse return ev.fail("Plugin kind has not yet been assigned to a global", &.{});
    return .{ .name = name, .file = k.file };
}

const all_kind: eval.value.HostKind = .{ .name = "AllPlugins", .repr = writeAll };

fn writeAll(_: *const anyopaque, w: *Writer, _: usize) Writer.Error!void {
    return w.writeAll("<all_plugins>");
}

const all_text: u8 = 0;

/// `plugins.All`.
pub const all: Value = .{ .host = .{ .kind = &all_kind, .ptr = &all_text } };

/// Whether `v` is `plugins.All`.
pub fn isAll(v: Value) bool {
    return v == .host and v.host.kind == &all_kind;
}

const namespace_kind: eval.value.HostKind = .{ .name = "plugins", .repr = writeNamespace, .attr = namespaceAttr, .attr_names = namespaceNames };

fn writeNamespace(_: *const anyopaque, w: *Writer, _: usize) Writer.Error!void {
    return w.writeAll("plugins");
}

const b_kind: eval.value.Builtin = .{ .name = "kind", .call = kindFn };

/// `plugins.PluginKind`, the type of the kinds (Buck2's `#[starlark_types(StarlarkPluginKind as PluginKind)]`), for annotations.
const b_plugin_kind: eval.value.Builtin = .{ .name = "PluginKind", .call = callType, .as_type = &kind_type };

const kind_type: eval.types.Type = .{ .custom = &.{ .name = "PluginKind", .id = 0, .matches = isKind } };

fn isKind(_: u64, v: Value) bool {
    return v == .host and v.host.kind == &kind_kind;
}

/// Calling a type is refused, as Buck2 refuses it.
fn callType(ev: *Eval, _: ?Value, _: Args) Error!Value {
    return ev.fail("Operation `call` not supported on type `type`", &.{});
}

fn namespaceAttr(ev: *Eval, ptr: *const anyopaque, name: []const u8) Error!?Value {
    if (std.mem.eql(u8, name, "All")) return all;
    if (std.mem.eql(u8, name, "PluginKind")) return .{ .builtin = &b_plugin_kind };
    if (!std.mem.eql(u8, name, "kind")) return null;
    const b = try ev.arena.create(eval.value.Bound);
    b.* = .{ .receiver = .{ .host = .{ .kind = &namespace_kind, .ptr = ptr } }, .method = &b_kind };
    return .{ .bound = b };
}

fn namespaceNames(_: *Eval, _: *const anyopaque) Error![]const []const u8 {
    return &.{ "All", "PluginKind", "kind" };
}

/// `plugins`, the value of the global.
pub const namespace: Value = .{ .host = .{ .kind = &namespace_kind, .ptr = &all_text } };

/// `plugins.kind()`: a new plugin kind of the file being evaluated, with no name yet.
fn kindFn(ev: *Eval, _: ?Value, args: Args) Error!Value {
    var none: [0]?Value = .{};
    try eval.args.bind(ev, "kind", args, &.{}, &none);
    const k = try ev.arena.create(Kind);
    k.* = .{ .file = try std.fmt.allocPrint(ev.arena, "{f}", .{ev.module.at}) };
    return k.toValue();
}
