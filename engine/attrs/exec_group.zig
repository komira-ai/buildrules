//! `exec_group()`, `DefaultExecGroup` and the values of type `ExecGroup`, as Buck2 has them at facebook/buck2 commit
//! 5b3b13d3eacefe325bf971369197e33c5f4b3968 (app/buck2_interpreter_for_build/src/execution_group.rs, app/buck2_interpreter/src/
//! execution_group.rs and app/buck2_core/src/execution_types/execution_group.rs), with Buck2's texts.
//!
//! `exec_group()` takes no argument and makes a group of the file being evaluated, which the first global it is assigned to names
//! (`export_as`), as a provider or a plugin kind is named: `Link = exec_group()` in `root//defs.bzl` is the group `(Link, root//defs.bzl)`
//! (types.zig's `ExecGroupId`). A group is equal only to itself, is not hashable, and is written as Buck2 writes it:
//!
//! | the group | `repr` |
//! |---|---|
//! | not assigned to a global yet | `<execution_group <unbound>>` |
//! | assigned | `<execution_group Link>` |
//! | `DefaultExecGroup` | `<execution_group DefaultExecGroup>` |
//!
//! `DefaultExecGroup` is the group every rule has, whose platform is the target's execution platform. A group assigned to a global named
//! `DefaultExecGroup` is refused where it is read (`ref`), ``` `DefaultExecGroup` names the built-in default execution group and cannot be
//! assigned an `exec_group()` ```, and one no global names yet with ``Execution group has not yet been assigned to a global``. Buck2
//! refuses both when the assignment is made (the first) and when the module is frozen (the second); the engine refuses them only where
//! a group is read, as plugins.zig does for a plugin kind.
//!
//! The type of a group in an annotation, `ExecGroup`, is a global of the analysis (engine/analysis's typing.zig names it).

const std = @import("std");
const Writer = std.Io.Writer;
const eval = @import("starlark_eval");
const types = @import("types.zig");
const NodeValue = @import("node_value.zig").NodeValue;
const Value = eval.value.Value;
const Args = eval.value.Args;
const Eval = eval.interp.Eval;
const Error = eval.interp.Error;

/// The name of the group every rule has, which no `exec_group()` may be assigned to.
pub const default_name = "DefaultExecGroup";

/// A value of type `ExecGroup`: the file that made it, the name a global gave it, and what it is when it has none.
pub const Group = struct {
    cell: []const u8,
    path: []const u8,
    name: ?[]const u8 = null,
    /// Assigned to a global named `default_name`, which Buck2 refuses.
    reserved: bool = false,
    /// `DefaultExecGroup`.
    is_default: bool = false,

    pub fn toValue(g: *const Group) Value {
        return .{ .host = .{ .kind = &kind, .ptr = g } };
    }
};

/// The type of a group as a value of the interpreter: `type(Link)` is `ExecGroup`, Buck2's name for it, which the analysis's typing.zig
/// tests a value of that name against.
pub const kind: eval.value.HostKind = .{ .name = "ExecGroup", .repr = writeGroup, .export_as = exportGroup };

fn groupOf(ptr: *const anyopaque) *Group {
    return @ptrCast(@alignCast(@constCast(ptr)));
}

fn writeGroup(ptr: *const anyopaque, w: *Writer, _: usize) Writer.Error!void {
    const g = groupOf(ptr);
    if (g.is_default) return w.writeAll("<execution_group DefaultExecGroup>");
    const name = g.name orelse return w.writeAll("<execution_group <unbound>>");
    try w.print("<execution_group {s}>", .{name});
}

/// A group already named, `DefaultExecGroup`, or marked reserved keeps what it is; any other takes the name, unless it is `default_name`.
fn exportGroup(ptr: *const anyopaque, name: []const u8) void {
    const g = groupOf(ptr);
    if (g.is_default or g.reserved or g.name != null) return;
    if (std.mem.eql(u8, name, default_name)) {
        g.reserved = true;
        return;
    }
    g.name = name;
}

const default_group: Group = .{ .cell = "", .path = "", .name = default_name, .is_default = true };

/// `DefaultExecGroup`, the value of the global.
pub const default: Value = .{ .host = .{ .kind = &kind, .ptr = &default_group } };

/// Whether `v` is a value of type `ExecGroup`.
pub fn isGroup(v: Value) bool {
    return v == .host and v.host.kind == &kind;
}

/// The group `v` names, or null when `v` is not a value of type `ExecGroup`; a group no global names, or one assigned to
/// `DefaultExecGroup`, is refused (the file comment). Buck2's `expect_bound`.
pub fn ref(ev: *Eval, v: Value) Error!?types.GroupRef {
    if (!isGroup(v)) return null;
    const g = groupOf(v.host.ptr);
    if (g.is_default) return .default;
    if (g.reserved) return ev.fail("`DefaultExecGroup` names the built-in default execution group and cannot be assigned an `exec_group()`", &.{});
    const name = g.name orelse return ev.fail("Execution group has not yet been assigned to a global", &.{});
    return .{ .named = .{ .name = name, .cell = g.cell, .path = g.path } };
}

/// `exec_group()`: a new group of the file being evaluated, with no name yet.
pub fn execGroupFn(ev: *Eval, _: ?Value, args: Args) Error!Value {
    var none: [0]?Value = .{};
    try eval.args.bind(ev, "exec_group", args, &.{}, &none);
    const g = try ev.arena.create(Group);
    g.* = .{ .cell = try ev.arena.dupe(u8, ev.module.at.cell), .path = try ev.arena.dupe(u8, ev.module.at.path) };
    return g.toValue();
}

/// The text of the first macro within the value `v` of the type `ty` that names a tool (`$(exe t)`, `$(location_exec t)`,
/// `$(location_toolchain t)`, written as the macro's `Display` writes it, `exe root//a:t`) in an `attrs.arg` that names no execution
/// group, every branch of a `select()` read; null when there is none (Buck2's `first_ungrouped_tool_macro`). A rule that declares named
/// groups holds such an arg to flags (spec.zig).
pub fn firstUngroupedTool(a: std.mem.Allocator, ty: *const types.AttrType, v: NodeValue) std.mem.Allocator.Error!?[]const u8 {
    var t = ty;
    while (t.* == .option) t = t.option;
    switch (v) {
        .select => |s| {
            for (s.branches) |b| if (try firstUngroupedTool(a, t, b.value)) |m| return m;
            const d = s.default orelse return null;
            return firstUngroupedTool(a, t, d.*);
        },
        .concat => |xs| {
            for (xs) |x| if (try firstUngroupedTool(a, t, x)) |m| return m;
            return null;
        },
        .list => |xs| {
            if (t.* != .list) return null;
            for (xs) |x| if (try firstUngroupedTool(a, t.list, x)) |m| return m;
            return null;
        },
        .tuple => |xs| {
            if (t.* != .tuple) return null;
            for (xs, t.tuple) |x, inner| if (try firstUngroupedTool(a, inner, x)) |m| return m;
            return null;
        },
        .dict => |es| {
            if (t.* != .dict) return null;
            for (es) |e| {
                if (try firstUngroupedTool(a, t.dict.key, e.key)) |m| return m;
                if (try firstUngroupedTool(a, t.dict.value, e.value)) |m| return m;
            }
            return null;
        },
        .one_of => |o| {
            if (t.* != .one_of) return null;
            return firstUngroupedTool(a, t.one_of[o.index], o.value.*);
        },
        .arg => |x| {
            if (t.* != .arg or !t.arg.ungrouped) return null;
            for (x.parts) |p| {
                if (p != .macro) continue;
                const tool = switch (p.macro.what) {
                    .location => |l| l.kind != .dep,
                    .exe => |e| e.kind == .exec_dep,
                    else => false,
                };
                if (!tool) continue;
                var out: Writer.Allocating = .init(a);
                p.macro.what.writeDisplay(&out.writer) catch return error.OutOfMemory;
                return out.written();
            }
            return null;
        },
        else => return null,
    }
}
