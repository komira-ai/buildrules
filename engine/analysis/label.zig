//! The labels an analysis gives a rule's implementation (Buck2's app/buck2_interpreter/src/types/configured_providers_label.rs and
//! target_label.rs, at the commit analysis.zig names), each written as Buck2 displays it, equal to and hashable as another of its type
//! with the same text, and written to JSON as that text:
//!
//! | type | text | attributes | methods |
//! |---|---|---|---|
//! | `Label` (`ctx.label`, `dep.label`, an `attrs.label` value) | `cell//pkg:name[sub] (cfg)` | `name`, `package`, `cell`, `sub_target` (None, or the list of sub-target names), `path` | `raw_target()`, `configured_target()` |
//! | `ConfiguredTargetLabel` | `cell//pkg:name (cfg)`, and ` (exec)` for a toolchain | `name`, `package`, `cell`, `path` | `raw_target()`, `config()`, `with_sub_target()` |
//! | `TargetLabel` | `cell//pkg:name` | `name`, `package`, `cell`, `path` | `with_sub_target()` |
//! | `ProvidersLabel` (`ConstraintValueInfo.label`) | `cell//pkg:name[sub]` | `name`, `package`, `cell`, `sub_target`, `path` | `raw_target()` |
//! | `CellPath` (`path`) | `cell//pkg` | | |
//! | `CellRoot` (`cell_root`) | `cell//` | | |
//! | `ProjectRoot` (`project_root`) | `StarlarkProjectRoot` | | |
//! | `Configuration` (`config()`) | `cfg`, the target's configuration: `<platform>#<hash>`, or a built-in one's label | `name` (the platform's label, without the hash), `hash` | |
//!
//! A `Label`'s `cell_root` is the root of the cell of its target (Buck2's `CellRoot::new`, written as the `CellPath` of an empty path)
//! and its `project_root` the root of the project (`StarlarkProjectRoot`, whose derived `Display` is its name). Neither has an
//! attribute or a method, neither is hashable or written to JSON as a value, and each equals only itself: Buck2 gives a `CellRoot` a
//! new value at each read of `cell_root`, and one `ProjectRoot` value to every read of `project_root`. Each is an argument of a
//! command line (it writes the path of the root, `.` for the project's root: render.zig) and an origin of `relative_to`.
//!
//! A `Label` does not print the execution configuration of a toolchain (Buck2's `ConfiguredProvidersLabel`); its
//! `configured_target()` does.
//!
//! `with_sub_target(subtarget_name = [])` makes the label of a sub-target of the target: a `TargetLabel`'s a `ProvidersLabel`, a
//! `ConfiguredTargetLabel`'s a `Label` (the prelude's `constraint` rule names its default value so). `subtarget_name` is one name or a list
//! of names, one for each level of sub-target; none names the target's default providers. A name is refused as Buck2's `ProviderName`
//! refuses it: empty, or holding a byte other than a letter, a digit or one of `_\/.=,+-`.
//!
//! A `Configuration` (Buck2's app/buck2_interpreter/src/types/configuration.rs) is the configuration of the target, never the execution
//! configuration of a toolchain. Its `hash` is the 16 hexadecimal digits of the configuration (the prelude's Rust rules write it in
//! `-Cmetadata`); Buck2's built-in configurations (`<unspecified>`, `<unbound>`, ...) have a hash in Buck2 that no label shows and the
//! engine does not compute, so the `hash` of one fails, naming the configuration, where Buck2 would give a value.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const eval = @import("starlark_eval");
const labels = @import("labels");
const Value = eval.value.Value;
const Args = eval.value.Args;
const Eval = eval.interp.Eval;
const Error = eval.interp.Error;

/// Which of the label types a value is.
pub const Form = enum { providers, configured_target, target, unconfigured };

/// A label as a value: its form, the configured label it was made from (whole: `raw_target()` and `configured_target()` read it) and
/// its text, which shows the sub-target in the `providers` and `unconfigured` forms only, the configuration in the `providers` and
/// `configured_target` forms only and the execution configuration in the `configured_target` form only.
pub const Label = struct {
    form: Form,
    of: labels.ConfiguredLabel,
    text: []const u8,

    pub fn toValue(l: *const Label) Value {
        return .{ .host = .{ .kind = kindOf(l.form), .ptr = l } };
    }

    /// The label `v` is, of any form, or null.
    pub fn fromValue(v: Value) ?*const Label {
        if (v != .host) return null;
        for ([_]Form{ .providers, .configured_target, .target, .unconfigured }) |f| {
            if (v.host.kind == kindOf(f)) return @ptrCast(@alignCast(v.host.ptr));
        }
        return null;
    }
};

/// The root of a cell (Buck2's `CellRoot`): `ctx.label.cell_root`.
pub const CellRoot = struct {
    cell: []const u8,
    /// `cell//`.
    text: []const u8,

    /// The cell root `v` is, or null.
    pub fn fromValue(v: Value) ?*const CellRoot {
        if (v != .host or v.host.kind != &cell_root_kind) return null;
        return @ptrCast(@alignCast(v.host.ptr));
    }
};

pub const cell_root_kind: eval.value.HostKind = .{ .name = "CellRoot", .repr = writeCellRoot };

fn writeCellRoot(ptr: *const anyopaque, w: *Writer, _: usize) Writer.Error!void {
    const c: *const CellRoot = @ptrCast(@alignCast(ptr));
    return w.writeAll(c.text);
}

/// The root of the project (Buck2's `StarlarkProjectRoot`): `ctx.label.project_root`, the one value every read gives.
pub const project_root_kind: eval.value.HostKind = .{ .name = "ProjectRoot", .repr = writeProjectRoot };

var project_root_marker: u8 = 0;

/// The project root as a value.
pub fn projectRoot() Value {
    return .{ .host = .{ .kind = &project_root_kind, .ptr = &project_root_marker } };
}

/// Whether `v` is the project root.
pub fn isProjectRoot(v: Value) bool {
    return v == .host and v.host.kind == &project_root_kind;
}

fn writeProjectRoot(_: *const anyopaque, w: *Writer, _: usize) Writer.Error!void {
    return w.writeAll("StarlarkProjectRoot");
}

/// The label `of` as a value of the form `form`, made in `a`.
pub fn make(a: Allocator, form: Form, of: labels.ConfiguredLabel) Allocator.Error!Value {
    var shown = of;
    if (form != .providers and form != .unconfigured) shown.label.sub = &.{};
    if (form != .configured_target) shown.exec = null;
    const text = if (form == .target or form == .unconfigured) try shown.label.text(a) else try shown.text(a);
    const l = try a.create(Label);
    l.* = .{ .form = form, .of = of, .text = text };
    return l.toValue();
}

fn kindOf(form: Form) *const eval.value.HostKind {
    return switch (form) {
        .providers => &providers_kind,
        .configured_target => &configured_target_kind,
        .target => &target_kind,
        .unconfigured => &unconfigured_kind,
    };
}

const providers_kind: eval.value.HostKind = common("Label");
const configured_target_kind: eval.value.HostKind = common("ConfiguredTargetLabel");
const target_kind: eval.value.HostKind = common("TargetLabel");
const unconfigured_kind: eval.value.HostKind = common("ProvidersLabel");

fn common(comptime name: []const u8) eval.value.HostKind {
    return .{ .name = name, .repr = writeLabel, .attr = labelAttr, .attr_names = labelAttrNames, .key = labelKey, .json = labelJson };
}

fn labelOf(ptr: *const anyopaque) *const Label {
    return @ptrCast(@alignCast(ptr));
}

fn writeLabel(ptr: *const anyopaque, w: *Writer, _: usize) Writer.Error!void {
    return w.writeAll(labelOf(ptr).text);
}

fn labelKey(ptr: *const anyopaque) []const u8 {
    return labelOf(ptr).text;
}

fn labelJson(_: *Eval, ptr: *const anyopaque) Error!Value {
    return .{ .string = labelOf(ptr).text };
}

const b_raw_target: eval.value.Builtin = .{ .name = "raw_target", .call = rawTarget };
const b_configured_target: eval.value.Builtin = .{ .name = "configured_target", .call = configuredTarget };
const b_config: eval.value.Builtin = .{ .name = "config", .call = config };
const b_with_sub_target: eval.value.Builtin = .{ .name = "with_sub_target", .call = withSubTarget };

fn labelAttr(ev: *Eval, ptr: *const anyopaque, name: []const u8) Error!?Value {
    const l = labelOf(ptr);
    const t = l.of.label;
    if (std.mem.eql(u8, name, "name")) return .{ .string = t.name };
    if (std.mem.eql(u8, name, "package")) return .{ .string = t.package };
    if (std.mem.eql(u8, name, "cell")) return .{ .string = t.cell };
    if (std.mem.eql(u8, name, "path")) {
        const c = try ev.arena.create(CellPath);
        c.* = .{ .of = t.packagePath(), .text = try t.packagePath().text(ev.arena) };
        return .{ .host = .{ .kind = &cell_path_kind, .ptr = c } };
    }
    if (l.form == .providers and std.mem.eql(u8, name, "cell_root")) {
        const c = try ev.arena.create(CellRoot);
        c.* = .{ .cell = t.cell, .text = try std.mem.concat(ev.arena, u8, &.{ t.cell, "//" }) };
        return .{ .host = .{ .kind = &cell_root_kind, .ptr = c } };
    }
    if (l.form == .providers and std.mem.eql(u8, name, "project_root")) return projectRoot();
    if (l.form != .target and std.mem.eql(u8, name, "raw_target")) return try bound(ev, ptr, l, &b_raw_target);
    if (l.form == .providers and std.mem.eql(u8, name, "configured_target")) return try bound(ev, ptr, l, &b_configured_target);
    if (l.form == .configured_target and std.mem.eql(u8, name, "config")) return try bound(ev, ptr, l, &b_config);
    if ((l.form == .target or l.form == .configured_target) and std.mem.eql(u8, name, "with_sub_target")) return try bound(ev, ptr, l, &b_with_sub_target);
    if (!std.mem.eql(u8, name, "sub_target")) return null;
    // A sub-target is read from a `Label` or a `ProvidersLabel` only.
    if (l.form != .providers and l.form != .unconfigured) return null;
    if (t.sub.len == 0) return .none;
    const list = try eval.ops.newList(ev, t.sub.len);
    for (t.sub) |s| list.items.appendAssumeCapacity(.{ .string = s });
    return .{ .list = list };
}

fn bound(ev: *Eval, ptr: *const anyopaque, l: *const Label, method: *const eval.value.Builtin) Error!Value {
    const b = try ev.arena.create(eval.value.Bound);
    b.* = .{ .receiver = .{ .host = .{ .kind = kindOf(l.form), .ptr = ptr } }, .method = method };
    return .{ .bound = b };
}

fn labelAttrNames(_: *Eval, ptr: *const anyopaque) Error![]const []const u8 {
    return switch (labelOf(ptr).form) {
        .providers => &.{ "cell", "cell_root", "configured_target", "name", "package", "path", "project_root", "raw_target", "sub_target" },
        .configured_target => &.{ "cell", "config", "name", "package", "path", "raw_target", "with_sub_target" },
        .target => &.{ "cell", "name", "package", "path", "with_sub_target" },
        .unconfigured => &.{ "cell", "name", "package", "path", "raw_target", "sub_target" },
    };
}

fn rawTarget(ev: *Eval, self: ?Value, args: Args) Error!Value {
    try args.count(ev, "raw_target", 0, 0);
    return make(ev.arena, .target, Label.fromValue(self.?).?.of);
}

fn configuredTarget(ev: *Eval, self: ?Value, args: Args) Error!Value {
    try args.count(ev, "configured_target", 0, 0);
    return make(ev.arena, .configured_target, Label.fromValue(self.?).?.of);
}

/// `with_sub_target(subtarget_name = [])` of a `TargetLabel` (a `ProvidersLabel`) or a `ConfiguredTargetLabel` (a `Label`): see the file
/// comment.
fn withSubTarget(ev: *Eval, self: ?Value, args: Args) Error!Value {
    var given: [1]?Value = undefined;
    try eval.args.bind(ev, "with_sub_target", args, &.{.{ .name = "subtarget_name" }}, &given);
    const l = Label.fromValue(self.?).?;
    var one: [1]Value = undefined;
    const names: []const Value = if (given[0]) |v| switch (v) {
        .string => one: {
            one[0] = v;
            break :one &one;
        },
        .list => |x| x.items.items,
        else => return eval.args.wrongType(ev, "with_sub_target", "subtarget_name", v, "list[str] | str"),
    } else &.{};
    const sub = try ev.arena.alloc([]const u8, names.len);
    for (names, sub) |n, *s| {
        if (n != .string) return eval.args.wrongType(ev, "with_sub_target", "subtarget_name", given[0].?, "list[str] | str");
        if (!providerName(n.string)) return ev.fail("Invalid provider name `{}`. Inner providers names can only contain non-empty alpha numeric characters, and symbols `,`, `=`, `-`, `/`, `+` and `_`. No other characters are allowed.", &.{.{ .s = n.string }});
        s.* = n.string;
    }
    var of = l.of;
    of.label.sub = sub;
    return make(ev.arena, if (l.form == .target) .unconfigured else .providers, of);
}

/// Whether `name` is a name of a sub-target Buck2's `ProviderName` takes: not empty, each byte a letter, a digit or one of `_\/.=,+-`.
fn providerName(name: []const u8) bool {
    if (name.len == 0) return false;
    for (name) |c| {
        if (!std.ascii.isAlphanumeric(c) and std.mem.indexOfScalar(u8, "_\\/.=,+-", c) == null) return false;
    }
    return true;
}

fn config(ev: *Eval, self: ?Value, args: Args) Error!Value {
    try args.count(ev, "config", 0, 0);
    const cfg = Label.fromValue(self.?).?.of.cfg;
    const c = try ev.arena.create(Configuration);
    c.* = .{ .of = cfg, .text = try cfg.text(ev.arena) };
    return .{ .host = .{ .kind = &configuration_kind, .ptr = c } };
}

/// A target's configuration as a value (`ConfiguredTargetLabel.config()`): the configuration and its text.
pub const Configuration = struct {
    of: labels.Configuration,
    text: []const u8,
};

pub const configuration_kind: eval.value.HostKind = .{
    .name = "Configuration",
    .repr = writeConfiguration,
    .attr = configurationAttr,
    .attr_names = configurationAttrNames,
};

fn configurationOf(ptr: *const anyopaque) *const Configuration {
    return @ptrCast(@alignCast(ptr));
}

fn writeConfiguration(ptr: *const anyopaque, w: *Writer, _: usize) Writer.Error!void {
    return w.writeAll(configurationOf(ptr).text);
}

fn configurationAttr(ev: *Eval, ptr: *const anyopaque, name: []const u8) Error!?Value {
    const c = configurationOf(ptr).of;
    if (std.mem.eql(u8, name, "name")) return .{ .string = c.name };
    if (!std.mem.eql(u8, name, "hash")) return null;
    return .{ .string = c.hash orelse return ev.fail("the configuration `{}` is one of Buck2's built-in configurations, whose hash the build engine does not compute", &.{.{ .s = c.name }}) };
}

fn configurationAttrNames(_: *Eval, _: *const anyopaque) Error![]const []const u8 {
    return &.{ "hash", "name" };
}

/// A label's package as a value: `cell//pkg`, its cell and path below it (`of`) and its text.
pub const CellPath = struct {
    of: labels.CellPath,
    text: []const u8,

    /// The cell path `v` is, or null.
    pub fn fromValue(v: Value) ?*const CellPath {
        if (v != .host or v.host.kind != &cell_path_kind) return null;
        return @ptrCast(@alignCast(v.host.ptr));
    }
};

pub const cell_path_kind: eval.value.HostKind = .{ .name = "CellPath", .repr = writeCellPath, .key = cellPathKey, .json = cellPathJson };

fn cellPathOf(ptr: *const anyopaque) *const CellPath {
    return @ptrCast(@alignCast(ptr));
}

fn writeCellPath(ptr: *const anyopaque, w: *Writer, _: usize) Writer.Error!void {
    return w.writeAll(cellPathOf(ptr).text);
}

fn cellPathKey(ptr: *const anyopaque) []const u8 {
    return cellPathOf(ptr).text;
}

fn cellPathJson(_: *Eval, ptr: *const anyopaque) Error!Value {
    return .{ .string = cellPathOf(ptr).text };
}
