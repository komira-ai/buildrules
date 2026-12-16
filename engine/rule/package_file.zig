//! Package files: `RULES.defaults` (and `PACKAGE`, Buck2's name, also read) and `package()`, as Buck2 has them at the commit attrs.zig
//! names (app/buck2_interpreter_for_build/src/super_package and interpreter/package_file_calculation.rs), with Buck2's texts.
//!
//! Before its build file runs, a package is given its super package (`Super`): the `visibility` and `within_view` a target of it takes
//! when it gives none, and the package values its build file reads. The super package of `cell//a/b` is made by the package files of
//! `cell//`, `cell//a` and `cell//a/b`, in that order (`chain`): each directory's file, when it has one, is evaluated with the super
//! package of the directory above (its parent) and makes the next one; a directory with none passes its parent's on. Every read of a
//! package file goes through the package's recording of the tree, the files that are not there included, so that the whole chain is in
//! the package's validity set: a package file added, changed or removed above a package changes the package.
//!
//! A directory may have `RULES.defaults` or `PACKAGE`; one with both is refused, ``the directory `cell//a` has both `RULES.defaults`
//! and `PACKAGE`: keep one``. A package file is evaluated in the package's session as a file of the `package` type: it sees the natives
//! every file sees and not RULES.toml's `globals`, and a `.bzl` file it loads is a `.bzl` file (Buck2's context `Bzl`).
//!
//! The natives of this file, with Buck2's parameters and texts:
//!
//! | native | what it does |
//! |---|---|
//! | `package(*, inherit=False, visibility=None, within_view=[])` | sets the `visibility` and `within_view` of the directory and the directories below it; with `inherit = True`, after its parent's (visibility.zig, `extend`). At most once per file (``` `package()` function can be used at most once per `PACKAGE` file ```). Patterns are absolute (`//a/...`, `cell//a:b`), as Buck2's `parse_precise` reads them |
//! | `write_package_value(key, value, /, *, overwrite=False)` | sets a package value of the directory and the directories below it; package file only. `key` holds exactly one dot; set twice in one file, or set by a parent without `overwrite = True`, is refused; `value` must encode as JSON, when written and once its file is frozen |
//! | `read_parent_package_value(key, /)` | the parent's value of `key`, or `None`; package file only |
//! | `read_package_value(key, /)` | the super package's value of `key`, or `None`; build file only (in a package file Buck2 adds ``In a Package context, consider using `read_parent_package_value` ``) |
//! | `set_modifiers(value, /)` | sets the configuration modifiers of the directory and the directories below it, the package value `buck.cfg_modifiers`, a parent's replaced; package file only, refused as `write_package_value` refuses (with its own name) |
//! | `get_parent_modifiers()` | the parent's configuration modifiers, or `None`; package file only |
//! | `set_cfg_constructor(*, stage0, stage1, key, aliases=None, extra_data=None)` | sets the configuration constructor of the repository: only in the root package file of the root cell (``` `set_cfg_constructor()` can only be called from the repository root `PACKAGE` file ```), once (``` `set_cfg_constructor()` can only be called at most once ```). Its functions and values are frozen with the file, and engine/config calls them to configure each target (modifier.zig) |
//!
//! A value read is the frozen value its package file wrote: changing it is refused (`cannot append to frozen list`), as a change of
//! Buck2's frozen copy is.
//!
//! A build file may call `package()` too, before it declares any target (``` `package()` must be called before the build file declares a
//! target ```): what it gives applies to the targets of that package only, after the super package as a package file's does. Buck2 has
//! no such call; it is the form a `PACKAGE` file of one directory takes in a `RULES` file. Buck2's `target_name_glob` values and
//! `enforce_visibility_intersection()` are not read.

const std = @import("std");
const Allocator = std.mem.Allocator;
const eval = @import("starlark_eval");
const labels = @import("labels");
const tree = @import("tree");
const package = @import("package.zig");
const spec = @import("spec.zig");
const vis = @import("visibility.zig");
const Value = eval.value.Value;
const Args = eval.value.Args;
const Eval = eval.interp.Eval;
const Error = eval.interp.Error;
const Host = package.Host;
const Spec = vis.Spec;

/// The names of a directory's package file, in the order they are read.
pub const names = [_][]const u8{ "RULES.defaults", "PACKAGE" };

/// A package value: its key (`a.b`) and its value, frozen in the package's session.
pub const Entry = struct {
    key: []const u8,
    value: Value,
};

/// What the package files of a directory and the directories above it give (Buck2's `SuperPackage`): with none, no `visibility`, a
/// `PUBLIC` `within_view` and no package value.
pub const Super = struct {
    visibility: Spec = Spec.nothing,
    within_view: Spec = .public,
    /// In the order they were first written, from the top directory down.
    values: []const Entry = &.{},
    /// The configuration constructor the repository's root package file set (`set_cfg_constructor`), or null.
    cfg_constructor: ?*const CfgConstructor = null,

    /// The value of `key`, or null.
    pub fn get(s: *const Super, key: []const u8) ?Value {
        for (s.values) |e| if (std.mem.eql(u8, e.key, key)) return e.value;
        return null;
    }
};

/// The key of the package value that holds a package's configuration modifiers (Buck2's `MODIFIER_METADATA_KEY`): `set_modifiers`
/// writes it and `get_parent_modifiers` reads it.
pub const modifiers_key = "buck.cfg_modifiers";

/// What `set_cfg_constructor` gave (Buck2's `StarlarkCfgConstructor`): the two functions of the constructor, the key of its modifiers,
/// and its `aliases` and `extra_data`, frozen with the package file; and the module and session they are called in (engine/config's
/// modifier.zig calls them).
pub const CfgConstructor = struct {
    stage0: Value,
    stage1: Value,
    key: []const u8,
    aliases: ?Value,
    extra_data: ?Value,
    module: *eval.module.Module,
    session: *eval.module.Session,
};

/// What one `package()` call gave.
pub const Fields = struct {
    visibility: Spec,
    within_view: Spec,
    inherit: bool,
};

/// The package file being evaluated: its directory (its path in its cell), its parent's super package, and what it set so far.
pub const File = struct {
    dir: []const u8,
    parent: Super,
    fields: ?Fields = null,
    values: std.ArrayList(Entry) = .empty,
    cfg_constructor: ?*CfgConstructor = null,
};

/// The super package `parent` makes with what a file gave, `fields` and `values` (Buck2's `build_super_package`): with no `package()`
/// call, the parent's `visibility` and `within_view`; with `inherit = True`, the file's after the parent's; else the file's. A value of
/// a key the parent has replaces it in its place.
pub fn derive(a: Allocator, parent: Super, fields: ?Fields, values: []const Entry) Allocator.Error!Super {
    var out = parent;
    if (fields) |f| {
        out.visibility = if (f.inherit) try parent.visibility.extend(a, f.visibility) else f.visibility;
        out.within_view = if (f.inherit) try parent.within_view.extend(a, f.within_view) else f.within_view;
    }
    if (values.len == 0) return out;
    var merged: std.ArrayList(Entry) = .empty;
    try merged.appendSlice(a, parent.values);
    next: for (values) |v| {
        for (merged.items) |*m| if (std.mem.eql(u8, m.key, v.key)) {
            m.value = v.value;
            continue :next;
        };
        try merged.append(a, v);
    }
    out.values = merged.items;
    return out;
}

/// The super package of the package `h.package` (the module comment): the package file of each directory from its cell's root down to
/// it evaluated, each read recorded.
pub fn chain(h: *Host, failure: *package.Failure) package.EvalError!Super {
    const path = h.package.path;
    // The directory of the cell's root in the repository: the package's directory without the package's path.
    const root = std.mem.trimRight(u8, h.repo_dir[0 .. h.repo_dir.len - path.len], "/");
    var super: Super = .{};
    var end: usize = 0;
    while (true) {
        super = try evalDir(h, root, path[0..end], super, failure);
        if (end == path.len) return super;
        end = std.mem.indexOfScalarPos(u8, path, end + 1, '/') orelse path.len;
    }
}

/// The super package the directory `dir` of the package's cell makes from `parent`: its package file's, or `parent` when it has none.
fn evalDir(h: *Host, root: []const u8, dir: []const u8, parent: Super, failure: *package.Failure) package.EvalError!Super {
    const a = h.a;
    const cell = h.package.cell;
    var found: ?struct { name: []const u8, text: []const u8 } = null;
    for (names) |name| {
        const in_cell = try package.join(a, dir, name);
        var tf: tree.Failure = .{};
        const text = h.recording.tree().read(a, try package.join(a, root, in_cell), &tf) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            error.TreeFailed => {
                if (tf.class == .not_found) continue;
                return package.refuse(a, failure, try std.fmt.allocPrint(a, "cannot read the package file `{s}//{s}`: {s}", .{ cell, in_cell, tf.message }));
            },
        };
        if (found) |f| return package.refuse(a, failure, try std.fmt.allocPrint(a, "the directory `{s}//{s}` has both `{s}` and `{s}`: keep one", .{ cell, dir, f.name, name }));
        found = .{ .name = name, .text = text };
    }
    const f = found orelse return parent;
    const in_cell = try package.join(a, dir, f.name);
    const text = try std.fmt.allocPrint(a, "{s}//{s}", .{ cell, in_cell });
    var file: File = .{ .dir = dir, .parent = parent };
    h.file = .package;
    h.package_file = &file;
    defer {
        h.file = .none;
        h.package_file = null;
    }
    const m = h.session.run(.{ .path = text, .text = f.text, .file_type = .package, .at = .{ .cell = cell, .path = in_cell } }) catch |e| return h.failed(failure, e);
    try h.package_files.append(a, text);
    // The values are frozen with the file (Buck2 freezes them with the module, as its extra): a value no global of the file holds is
    // not frozen by the module's freeze.
    for (file.values.items) |e| {
        eval.value.freeze(e.value);
        frozenJson(h, m, e.value) catch |err| return h.failed(failure, err);
    }
    var out = try derive(a, parent, file.fields, file.values.items);
    if (file.cfg_constructor) |c| {
        c.module = m;
        for ([_]?Value{ c.stage0, c.stage1, c.aliases, c.extra_data }) |v| if (v) |x| eval.value.freeze(x);
        out.cfg_constructor = c;
    }
    return out;
}

/// Fails unless the value `v` of the frozen module `m` encodes as JSON (a value written and then changed in its file is checked again
/// once the file is frozen, as Buck2 checks it then).
fn frozenJson(h: *Host, m: *eval.module.Module, v: Value) Error!void {
    const ev = &h.session.ev;
    const saved = .{ ev.arena, ev.module };
    defer ev.arena, ev.module = saved;
    ev.arena = h.a;
    ev.module = m;
    json(ev, v) catch |e| {
        if (e != error.Starlark) return e;
        return ev.fail("Frozen value is not valid JSON: Value must be serializable to JSON to be stored as package value: {}", &.{.{ .s = ev.failure.message }});
    };
}

/// Fails unless `v` encodes as JSON (`json.encode`'s refusal).
fn json(ev: *Eval, v: Value) Error!void {
    const ns = &eval.json.namespace;
    for (ns.names, ns.values) |n, f| {
        if (std.mem.eql(u8, n, "encode")) _ = try f.builtin.call(ev, null, .{ .positional = &.{v} });
    }
}

// ---------------------------------------------------------------------------------------------------------------------------------
// The natives.

/// A `bool` argument: false when not given.
fn boolArg(ev: *Eval, param: []const u8, v: ?Value) Error!bool {
    const x = v orelse return false;
    if (x != .bool) return spec.paramType(ev, param, "bool", x);
    return x.bool;
}

/// The key of a package value: a string holding exactly one dot (Buck2's `MetadataKey`).
fn keyArg(ev: *Eval, v: Value) Error![]const u8 {
    if (v != .string) return spec.paramType(ev, "key", "str", v);
    if (std.mem.count(u8, v.string, ".") != 1) return ev.fail("key must contain exactly one dot: `{}`", &.{.{ .s = v.string }});
    return v.string;
}

/// The package file being evaluated, or the refusal of `func` anywhere else.
fn requirePackageFile(ev: *Eval, h: *const Host, func: []const u8) Error!*File {
    const c = h.context(ev);
    if (c != .package) return ev.fail("`{}()` can only be called from a package file context; current file context is {}", &.{ .{ .s = func }, .{ .s = c.text() } });
    return h.package_file.?;
}

/// The specification of the patterns `items` of `package()` in the directory `dir`, for `use`.
fn parseSpec(ev: *Eval, h: *Host, dir: []const u8, items: []const []const u8, use: vis.Use) Error!Spec {
    const ps = try h.a.alloc(labels.Pattern, items.len);
    var n: usize = 0;
    var public = false;
    for (items) |s| {
        if (std.mem.eql(u8, s, vis.public_text)) {
            public = true;
            continue;
        }
        var lf: labels.Failure = .{};
        ps[n] = h.resolver.pattern(h.a, try h.a.dupe(u8, s), .absolute, .{ .cell = h.package.cell, .package = dir }, &lf) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            error.InvalidLabel => return ev.fail("{}", &.{.{ .s = lf.message }}),
        };
        n += 1;
    }
    return vis.build(ps[0..n], public, use);
}

pub fn packageFn(ev: *Eval, self: ?Value, args: Args) Error!Value {
    const h = Host.of(self);
    var out: [3]?Value = undefined;
    try eval.args.bind(ev, "package", args, &.{ .{ .name = "inherit", .named_only = true }, .{ .name = "visibility", .named_only = true }, .{ .name = "within_view", .named_only = true } }, &out);
    const inherit = try boolArg(ev, "inherit", out[0]);
    const visibility: []const []const u8 = if (out[1]) |v| (if (v == .none) &.{} else try package.stringsOf(ev, "visibility", "None | list[str] | tuple[str, ...]", v)) else &.{};
    const within_view: []const []const u8 = if (out[2]) |v| try package.strings(ev, "within_view", v) else &.{};
    const c = h.context(ev);
    if (c == .bzl) return ev.fail("`package()` can only be called from a package file context; current file context is Bzl", &.{});
    if (c == .build and h.nodes.items.len != 0) return ev.fail("`package()` must be called before the build file declares a target", &.{});
    const dir = if (c == .package) h.package_file.?.dir else h.package.path;
    const fields: Fields = .{
        .visibility = try parseSpec(ev, h, dir, visibility, .visibility),
        .within_view = try parseSpec(ev, h, dir, within_view, .within_view),
        .inherit = inherit,
    };
    const slot = if (c == .package) &h.package_file.?.fields else &h.build_fields;
    if (slot.* != null) return ev.fail("`package()` function can be used at most once per `PACKAGE` file", &.{});
    slot.* = fields;
    if (c == .build) h.super = try derive(h.a, h.super, fields, &.{});
    return .none;
}

pub fn writePackageValueFn(ev: *Eval, self: ?Value, args: Args) Error!Value {
    const h = Host.of(self);
    var out: [3]?Value = undefined;
    try eval.args.bind(ev, "write_package_value", args, &.{
        .{ .name = "key", .required = true, .positional_only = true },
        .{ .name = "value", .required = true, .positional_only = true },
        .{ .name = "overwrite", .named_only = true },
    }, &out);
    const key = try keyArg(ev, out[0].?);
    const overwrite = try boolArg(ev, "overwrite", out[2]);
    return writeValue(ev, h, "write_package_value", key, out[1].?, overwrite);
}

/// Buck2's `write_package_value_impl`: `value` set as the package value `key` of the package file being evaluated, by `func`.
fn writeValue(ev: *Eval, h: *Host, func: []const u8, key: []const u8, value: Value, overwrite: bool) Error!Value {
    const file = try requirePackageFile(ev, h, func);
    for (file.values.items) |e| {
        if (std.mem.eql(u8, e.key, key)) return ev.fail("key already set in this file: `{}`", &.{.{ .s = key }});
    }
    if (!overwrite and file.parent.get(key) != null) return ev.fail("key set in parent `PACKAGE` file, and overwrite flag is not set: `{}`", &.{.{ .s = key }});
    json(ev, value) catch |e| {
        if (e != error.Starlark) return e;
        return ev.fail("Value must be serializable to JSON to be stored as package value: {}", &.{.{ .s = ev.failure.message }});
    };
    try file.values.append(h.a, .{ .key = key, .value = value });
    return .none;
}

/// `set_modifiers(value, /)`: `value` set as the package's configuration modifiers, a parent's replaced (Buck2's
/// `write_package_value_impl(MODIFIER_METADATA_KEY, value, true, ...)`).
pub fn setModifiersFn(ev: *Eval, self: ?Value, args: Args) Error!Value {
    const h = Host.of(self);
    var out: [1]?Value = undefined;
    try eval.args.bind(ev, "set_modifiers", args, &.{.{ .name = "value", .required = true, .positional_only = true }}, &out);
    return writeValue(ev, h, "set_modifiers", modifiers_key, out[0].?, true);
}

/// `get_parent_modifiers()`: the configuration modifiers of the parent package file, or `None`.
pub fn getParentModifiersFn(ev: *Eval, self: ?Value, args: Args) Error!Value {
    const h = Host.of(self);
    try args.count(ev, "get_parent_modifiers", 0, 0);
    const file = try requirePackageFile(ev, h, "get_parent_modifiers");
    return file.parent.get(modifiers_key) orelse .none;
}

/// `set_cfg_constructor(*, stage0, stage1, key, aliases=None, extra_data=None)`: the repository's configuration constructor, set by the
/// root package file of the root cell, once (Buck2's `register_set_cfg_constructor`).
pub fn setCfgConstructorFn(ev: *Eval, self: ?Value, args: Args) Error!Value {
    const h = Host.of(self);
    var out: [5]?Value = undefined;
    try eval.args.bind(ev, "set_cfg_constructor", args, &.{
        .{ .name = "stage0", .required = true, .named_only = true },
        .{ .name = "stage1", .required = true, .named_only = true },
        .{ .name = "key", .required = true, .named_only = true },
        .{ .name = "aliases", .named_only = true },
        .{ .name = "extra_data", .named_only = true },
    }, &out);
    const key = out[2].?;
    if (key != .string) return spec.paramType(ev, "key", "str", key);
    const not_root = "`set_cfg_constructor()` can only be called from the repository root `PACKAGE` file";
    if (h.context(ev) != .package) return ev.fail(not_root, &.{});
    const file = h.package_file.?;
    if (file.dir.len != 0 or !std.mem.eql(u8, h.package.cell, h.resolver.root)) return ev.fail(not_root, &.{});
    if (file.cfg_constructor != null) return ev.fail("`set_cfg_constructor()` can only be called at most once", &.{});
    _ = try keyArg(ev, key);
    const c = try h.a.create(CfgConstructor);
    c.* = .{
        .stage0 = out[0].?,
        .stage1 = out[1].?,
        .key = key.string,
        .aliases = noneIsNull(out[3]),
        .extra_data = noneIsNull(out[4]),
        .module = undefined,
        .session = h.session,
    };
    file.cfg_constructor = c;
    return .none;
}

/// The argument `v`, or null when it is not given or `None`.
fn noneIsNull(v: ?Value) ?Value {
    const x = v orelse return null;
    return if (x == .none) null else x;
}

/// The key of `read_package_value` and `read_parent_package_value`.
fn readKey(ev: *Eval, func: []const u8, args: Args) Error![]const u8 {
    var out: [1]?Value = undefined;
    try eval.args.bind(ev, func, args, &.{.{ .name = "key", .required = true, .positional_only = true }}, &out);
    return keyArg(ev, out[0].?);
}

pub fn readPackageValueFn(ev: *Eval, self: ?Value, args: Args) Error!Value {
    const h = Host.of(self);
    const key = try readKey(ev, "read_package_value", args);
    switch (h.context(ev)) {
        .build => {},
        .package => return ev.fail("In a Package context, consider using `read_parent_package_value`: `read_package_value()` can only be called from a build file context; current file context is Package", &.{}),
        .bzl => return ev.fail("`read_package_value()` can only be called from a build file context; current file context is Bzl", &.{}),
    }
    return h.super.get(key) orelse .none;
}

pub fn readParentPackageValueFn(ev: *Eval, self: ?Value, args: Args) Error!Value {
    const h = Host.of(self);
    const key = try readKey(ev, "read_parent_package_value", args);
    const file = try requirePackageFile(ev, h, "read_parent_package_value");
    return file.parent.get(key) orelse .none;
}
