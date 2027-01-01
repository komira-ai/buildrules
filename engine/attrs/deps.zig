//! The coercion of a value of the dependency kinds (Buck2's `coerce_item` of `DepAttrType`, `TransitionDepAttrType`,
//! `ExplicitConfiguredDepAttrType`, `SourceAttrType`,
//! `LabelAttrType`, `ArgAttrType`, `QueryAttrType` and `PluginDepAttrType`, and the `BuildAttrCoercionContext` they read, in
//! app/buck2_interpreter_for_build/src/attrs/coerce at the commit attrs.zig names), with Buck2's texts.
//!
//! Where a value is read is the coercion's `labels` (`Labels`): the cell resolver, the cell of the file, and for a build file its
//! package (`Package`). A label is parsed by engine/labels relative to it: in a build file `:name` is a target of the package
//! (Buck2's `AllowLimitedRelative`), in a `.bzl` file (an attribute's default) only `cell//...` and `//...` are read (`RequireAbsolute`).
//! A label that does not parse is refused with labels' message under ``Error parsing target pattern `<text>` ``; a pattern that names more
//! than one target with ``Expected a label, got the pattern `<text>`.``.
//!
//! - `dep`, `exec_dep`, `toolchain_dep`: a label; the value keeps the attribute's kind and the providers it requires.
//! - `transition_dep`: a label; with no `cfg` on the attribute, a pair `(dep, transition)` of two labels.
//! - `configured_dep`: a tuple of two strings (a list is not one: ``Expected `(str, str)`, but got ...``), the label of the dependency and
//!   the label of the target of its platform, which names no sub-target (``Expected target label without name. Got `<text>` ``).
//! - `label`: a label. `plugin_dep`: a label with no sub-target (``Expected target label without name. Got `<text>` ``).
//! - `arg`: the string read into its literals and macros, each label or path of a macro read as here (macros.zig).
//! - `query` (and the query of a macro): the string is parsed as Buck2's `QueryAttrType::coerce` parses it, and each target literal of it
//!   (the arguments of the functions that take targets, the words of `set(...)`, the operands of `+`, `-` and `^`) is read as a label,
//!   as `coerce_providers_label` reads one. The value is the reprint of the parsed query (reprint.zig), which every reader of it reads,
//!   and each occurrence of a literal in the reprint with its byte range there. A string that does not parse, a function no table names,
//!   and a literal that is not a label (a pattern such as `//foo:` or `//foo/...`, or `$declared_deps`) are refused, each with the chain Buck2's error has: the message of the query
//!   and the two lines that point at it, or `Error evaluating expression:` and the two lines that point at the literal, then
//!   ``Error parsing target pattern `<text>` `` and the cause. A literal that names a sub-target is kept (Buck2 warns of it).
//! - `source`: a string with a `:` or a `//` is first read as a label, and is the label when it parses. Else, or when it does not, it is a
//!   path of the package, after a leading `./` and a trailing `/` are dropped (`.` is the package's own directory). The path must be a
//!   forward relative path (labels' text), be read in a build file (``Expected a package: `<path>` can only be specified in a build
//!   file.``), and name a member of the package: a file or a directory of the package's tree, not ignored by RULES.toml, not in another
//!   cell, and not in a directory below the package that holds a build file of its own (a subpackage):
//!   ``Source file `<path>` does not exist as a member of package `<cell//package>`.`` A directory is refused unless the attribute has
//!   `allow_directory` (``Expected file, but got a directory for path `<path>` in package `<cell//package>`.``); an allowed one holds the
//!   files below it, and is refused when a subpackage is below it (``Directory `<path>` of package `<cell//package>` may not cover any
//!   subpackages, but includes subpackage `<subpackage>`.``). A path refused when the label was refused too gives both reasons, as
//!   Buck2's `CoercionFailed` does; a path refused alone has the context ``Coercing `<text>` as a source``.
//!
//! Every path a source check reads (the stat of the path, of each build file that would make a directory above it a subpackage, and the
//! listing of each directory below an allowed directory) goes through the package's tree, a `Recording` in the engine, so the validity set
//! of the package lists it; the package keeps what each call answered, so a path read once is never read again, however many values
//! name it. A symlink is a file of the package; a path that runs through one does not exist.
//!
//! With `Package.missing_sources`, a path the tree holds nothing at is a file all the same, the value it is in the tree it was left out of:
//! a job's tree holds the inputs of its target alone, and the build file it evaluates declares other targets too.

const std = @import("std");
const Allocator = std.mem.Allocator;
const eval = @import("starlark_eval");
const Value = eval.value.Value;
const labels = @import("labels");
const tree = @import("tree");
const coerce = @import("coerce.zig");
const Ctx = coerce.Ctx;
const Error = coerce.Error;
const types = @import("types.zig");
const AttrType = types.AttrType;
const node_value = @import("node_value.zig");
const NodeValue = node_value.NodeValue;
const LabelValue = node_value.LabelValue;
const query_syntax = @import("query_syntax");
const reprint = @import("reprint.zig");

/// Where the values of a coercion are read.
pub const Labels = struct {
    resolver: *const labels.Resolver,
    /// The cell of the file: what `//` means.
    cell: []const u8,
    /// The package of a build file; null for a `.bzl` file.
    package: ?*Package = null,
};

/// The package a build file declares its targets in, and the tree its files are read from. It keeps what each call of the tree answered
/// (in the coercion's arena), so give one `Package` to every coercion of the package's targets.
pub const Package = struct {
    /// The package's path in its cell.
    path: []const u8,
    /// The tree that holds the package: a `Recording`, so the package's validity set lists each path a source check reads.
    tree: tree.Tree,
    /// The package's directory in `tree`.
    tree_dir: []const u8,
    /// The package's directory relative to the root of the repository, where RULES.toml's `ignore` and cells apply.
    repo_dir: []const u8,
    /// The name of a build file (RULES.toml's `build_file_name`): a directory below the package that holds one is a subpackage.
    build_file: []const u8,
    /// Whether a source the tree holds nothing at is taken as a file (the module comment).
    missing_sources: bool = false,
    /// The kind of each path of `tree` stat-ed, null when it does not exist.
    stats: std.StringHashMapUnmanaged(?tree.Kind) = .empty,
    /// The entries of each directory of `tree` listed.
    listings: std.StringHashMapUnmanaged([]const tree.Entry) = .empty,
};

/// The string `v` is, or Buck2's refusal of a value that is not a `str`.
pub fn str(ctx: *Ctx, v: Value) Error![]const u8 {
    if (v != .string) return coerce.expected(ctx, "str", v);
    return v.string;
}

/// A value of `attrs.dep`, `attrs.exec_dep` or `attrs.toolchain_dep`.
pub fn dep(ctx: *Ctx, d: AttrType.Dep, v: Value) Error!NodeValue {
    const s = try str(ctx, v);
    const out = try ctx.arena.create(node_value.Dep);
    out.* = .{ .target = try parse(ctx, s), .kind = d.kind, .providers = d.providers };
    return .{ .dep = out };
}

/// A value of `attrs.transition_dep` or `attrs.split_transition_dep`: a label when the attribute names its transition, else a pair
/// `(dep, transition)` of labels.
pub fn transitionDep(ctx: *Ctx, d: AttrType.TransitionDep, v: Value) Error!NodeValue {
    const out = try ctx.arena.create(node_value.TransitionDep);
    if (d.named()) {
        out.* = .{ .target = try parse(ctx, try str(ctx, v)), .providers = d.providers, .object = d.transition, .split = d.split, .cfg = d.cfg };
        return .{ .transition_dep = out };
    }
    const pair = if (v == .tuple and v.tuple.len == 2 and v.tuple[0] == .string and v.tuple[1] == .string) v.tuple else return coerce.expected(ctx, "(str, str)", v);
    out.* = .{ .target = try parse(ctx, pair[0].string), .transition = try parse(ctx, pair[1].string), .providers = d.providers };
    return .{ .transition_dep = out };
}

/// A value of `attrs.configured_dep`: a tuple of the dependency's label (Buck2's `coerce_providers_label`) and the label of its platform's
/// target (`coerce_target_label`).
pub fn configuredDep(ctx: *Ctx, d: AttrType.ConfiguredDep, v: Value) Error!NodeValue {
    const pair = if (v == .tuple and v.tuple.len == 2 and v.tuple[0] == .string and v.tuple[1] == .string) v.tuple else return coerce.expected(ctx, "(str, str)", v);
    const target = try parse(ctx, pair[0].string);
    const platform = try targetLabel(ctx, pair[1].string);
    const out = try ctx.arena.create(node_value.ConfiguredDep);
    out.* = .{ .target = target, .platform = platform.*, .providers = d.providers };
    return .{ .configured_dep = out };
}

/// A value of `attrs.label`.
pub fn labelValue(ctx: *Ctx, s: []const u8) Error!*const LabelValue {
    const out = try ctx.arena.create(LabelValue);
    out.* = try parse(ctx, s);
    return out;
}

/// The label of a target, with no sub-target (Buck2's `coerce_target_label`): a value of `attrs.plugin_dep`.
pub fn targetLabel(ctx: *Ctx, s: []const u8) Error!*const LabelValue {
    const out = try labelValue(ctx, s);
    if (out.label.sub.len != 0) return ctx.fail("Expected target label without name. Got `{}`", &.{.{ .s = s }});
    return out;
}

/// The label `s` names, read where the coercion is (Buck2's `coerce_providers_label`). The label and its text are copied into the arena.
pub fn parse(ctx: *Ctx, s: []const u8) Error!LabelValue {
    const lc = try labelsOf(ctx);
    const input = try ctx.arena.dupe(u8, s);
    const mode: labels.label.Mode = if (lc.package == null) .absolute else .limited_relative;
    const where: labels.cells.Context = .{ .cell = lc.cell, .package = if (lc.package) |p| p.path else "" };
    var lf: labels.Failure = .{};
    const pattern = lc.resolver.pattern(ctx.arena, input, mode, where, &lf) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.InvalidLabel => {
            const root = ctx.fail("{}", &.{.{ .s = lf.message }});
            if (root != error.Coerce) return root;
            ctx.flavor = lf.class == .flavor;
            return ctx.context("Error parsing target pattern `{}`", &.{.{ .s = input }});
        },
    };
    const l = switch (pattern) {
        .target => |t| t,
        else => return ctx.fail("Expected a label, got the pattern `{}`.", &.{.{ .s = input }}),
    };
    // The cell is the resolver's: copied, so the value holds only memory of the arena.
    const owned: labels.Label = .{ .cell = try ctx.arena.dupe(u8, l.cell), .package = l.package, .name = l.name, .sub = l.sub };
    return .{ .label = owned, .text = try owned.text(ctx.arena) };
}

/// The query `s` is (Buck2's `QueryAttrType::coerce`, the module comment says how it reads), as the value Buck2 keeps of it: its reprint
/// with the target literals in it (reprint.zig); or the refusal.
pub fn query(ctx: *Ctx, s: []const u8) Error!*const node_value.Query {
    const text = try ctx.arena.dupe(u8, s);
    var qf: query_syntax.Failure = .{};
    const expr = query_syntax.syntax.parse(ctx.arena, text, &qf) catch |e| return queryRefused(ctx, e, qf);
    var reader: LiteralReader = .{ .ctx = ctx };
    const visitor: query_syntax.literals.Visitor = .{ .ptr = &reader, .pattern = LiteralReader.pattern };
    query_syntax.literals.visit(ctx.arena, text, &expr, visitor, &qf) catch |e| return queryRefused(ctx, e, qf);
    return reprint.query(ctx.arena, &expr, &reader.targets);
}

/// Reads each literal a visit hands over as a label, and keeps the label of each text.
const LiteralReader = struct {
    ctx: *Ctx,
    targets: reprint.Targets = .empty,

    fn pattern(ptr: *anyopaque, a: Allocator, literal: query_syntax.literals.Literal, failure: *query_syntax.Failure) query_syntax.Error!void {
        const r: *LiteralReader = @ptrCast(@alignCast(ptr));
        const target = parse(r.ctx, literal.text) catch |e| {
            if (e != error.Coerce) return error.OutOfMemory;
            // The coercion's chain has the root first; the query's has the outermost first.
            const messages = r.ctx.failure.messages.items;
            const chain = try a.alloc([]const u8, messages.len);
            for (chain, 0..) |*m, i| m.* = messages[messages.len - 1 - i];
            failure.* = .{ .class = .literal, .chain = chain };
            return error.QueryFailed;
        };
        _ = try r.targets.getOrPutValue(a, literal.text, target);
    }
};

/// The refusal of a query: `qf`'s chain, the root first as the coercion keeps its own.
fn queryRefused(ctx: *Ctx, e: query_syntax.Error, qf: query_syntax.Failure) Error {
    if (e == error.OutOfMemory) return error.OutOfMemory;
    ctx.flavor = false;
    ctx.failure.messages.clearRetainingCapacity();
    var i = qf.chain.len;
    while (i > 0) : (i -= 1) try ctx.failure.messages.append(ctx.arena, qf.chain[i - 1]);
    return error.Coerce;
}

fn labelsOf(ctx: *Ctx) Error!*Labels {
    return ctx.labels orelse ctx.fail("A label is read only where its cell is known, and this coercion has none", &.{});
}

/// A value of `attrs.source` (the module comment says how it reads).
pub fn source(ctx: *Ctx, allow_directory: bool, v: Value) Error!NodeValue {
    const s = try str(ctx, v);
    var label_refusal: ?[]const u8 = null;
    if (std.mem.indexOfScalar(u8, s, ':') != null or std.mem.indexOf(u8, s, "//") != null) {
        if (parse(ctx, s)) |l| {
            const out = try ctx.arena.create(LabelValue);
            out.* = l;
            return .{ .source_label = out };
        } else |e| {
            if (e != error.Coerce) return e;
            label_refusal = try ctx.text();
        }
    }
    return sourcePath(ctx, cleanup(s), allow_directory) catch |e| {
        if (e != error.Coerce) return e;
        const as_label = label_refusal orelse return ctx.context("Coercing `{}` as a source", &.{.{ .s = s }});
        const as_path = try ctx.text();
        return ctx.fail("Couldn't coerce `{}` as a source.\n  Error when treated as a target: {}\n  Error when treated as a path: {}", &.{ .{ .s = s }, .{ .s = as_label }, .{ .s = as_path } });
    };
}

/// `s` without a leading `./` and a trailing `/`, and `.` the empty path (Buck2's `cleanup_path`).
fn cleanup(s: []const u8) []const u8 {
    const a = if (std.mem.startsWith(u8, s, "./")) s[2..] else s;
    const b = if (std.mem.endsWith(u8, a, "/")) a[0 .. a.len - 1] else a;
    return if (std.mem.eql(u8, b, ".")) "" else b;
}

/// The file or directory `path` of the package (Buck2's `coerce_path`).
pub fn sourcePath(ctx: *Ctx, path: []const u8, allow_directory: bool) Error!NodeValue {
    if (labels.label.pathFault(path)) |why| return ctx.fail("{}: `{}`", &.{ .{ .s = why }, .{ .s = path } });
    const lc = try labelsOf(ctx);
    const pkg = lc.package orelse return ctx.fail("Expected a package: `{}` can only be specified in a build file.", &.{.{ .s = path }});
    const package: labels.CellPath = .{ .cell = try ctx.arena.dupe(u8, lc.cell), .path = try ctx.arena.dupe(u8, pkg.path) };
    const shown = try package.text(ctx.arena);
    const kind = try member(ctx, lc, pkg, path, shown) orelse blk: {
        if (pkg.missing_sources and try stat(ctx, pkg, path, shown) == null) break :blk .file;
        return ctx.fail("Source file `{}` does not exist as a member of package `{}`.", &.{ .{ .s = path }, .{ .s = shown } });
    };
    const out = try ctx.arena.create(node_value.SourceFile);
    out.* = .{ .package = package, .path = try ctx.arena.dupe(u8, path) };
    if (kind == .directory) {
        if (!allow_directory) return ctx.fail("Expected file, but got a directory for path `{}` in package `{}`.", &.{ .{ .s = path }, .{ .s = shown } });
        var files: std.ArrayList([]const u8) = .empty;
        try walk(ctx, lc, pkg, path, path, shown, &files);
        out.files = files.items;
    }
    return .{ .source_file = out };
}

/// The kind of `path` when it is a member of the package (the module comment says which are), else null.
fn member(ctx: *Ctx, lc: *Labels, pkg: *Package, path: []const u8, shown: []const u8) Error!?tree.Kind {
    if (path.len != 0 and !try inPackage(ctx, lc, pkg, path)) return null;
    var end: usize = 0;
    while (std.mem.indexOfScalarPos(u8, path, end, '/')) |slash| : (end = slash + 1) {
        if (try holdsBuildFile(ctx, pkg, path[0..slash], shown)) return null;
    }
    const kind = try stat(ctx, pkg, path, shown) orelse return null;
    if (kind == .directory and path.len != 0 and try holdsBuildFile(ctx, pkg, path, shown)) return null;
    return kind;
}

/// Whether `path`, below the package, is neither ignored by RULES.toml nor in a cell nested in the package's.
fn inPackage(ctx: *Ctx, lc: *Labels, pkg: *Package, path: []const u8) Error!bool {
    const repo = try join(ctx.arena, pkg.repo_dir, path);
    if (lc.resolver.ignored(repo) != null) return false;
    return std.mem.eql(u8, lc.resolver.locate(repo).cell, lc.cell);
}

/// Whether the directory `dir` below the package holds a build file, which makes it a subpackage.
fn holdsBuildFile(ctx: *Ctx, pkg: *Package, dir: []const u8, shown: []const u8) Error!bool {
    const kind = try stat(ctx, pkg, try join(ctx.arena, dir, pkg.build_file), shown) orelse return false;
    return kind != .directory;
}

/// Appends to `files` each file below the directory `dir` of the package, in the order of a walk by name, refusing a subpackage below
/// `value`, the directory the value names.
fn walk(ctx: *Ctx, lc: *Labels, pkg: *Package, dir: []const u8, value: []const u8, shown: []const u8, files: *std.ArrayList([]const u8)) Error!void {
    for (try list(ctx, pkg, dir, shown)) |e| {
        const rel = try join(ctx.arena, dir, e.name);
        if (!try inPackage(ctx, lc, pkg, rel)) continue;
        if (e.kind != .directory) {
            try files.append(ctx.arena, rel);
            continue;
        }
        if (try holdsBuildFile(ctx, pkg, rel, shown)) {
            return ctx.fail("Directory `{}` of package `{}` may not cover any subpackages, but includes subpackage `{}`.", &.{ .{ .s = value }, .{ .s = shown }, .{ .s = rel } });
        }
        try walk(ctx, lc, pkg, rel, value, shown, files);
    }
}

/// The kind of `path` below the package, null when it does not exist; the tree is asked once per path.
fn stat(ctx: *Ctx, pkg: *Package, path: []const u8, shown: []const u8) Error!?tree.Kind {
    const at = try join(ctx.arena, pkg.tree_dir, path);
    if (pkg.stats.get(at)) |known| return known;
    var tf: tree.Failure = .{};
    const kind: ?tree.Kind = if (pkg.tree.stat(ctx.arena, at, &tf)) |s| s.kind else |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.TreeFailed => switch (tf.class) {
            .not_found, .not_directory, .symlink => null,
            else => return unreadable(ctx, path, shown, tf.message),
        },
    };
    try pkg.stats.put(ctx.arena, try ctx.arena.dupe(u8, at), kind);
    return kind;
}

/// The entries of the directory `dir` below the package; the tree is asked once per directory.
fn list(ctx: *Ctx, pkg: *Package, dir: []const u8, shown: []const u8) Error![]const tree.Entry {
    const at = try join(ctx.arena, pkg.tree_dir, dir);
    if (pkg.listings.get(at)) |known| return known;
    var tf: tree.Failure = .{};
    const entries = pkg.tree.list(ctx.arena, at, &tf) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.TreeFailed => return unreadable(ctx, dir, shown, tf.message),
    };
    try pkg.listings.put(ctx.arena, try ctx.arena.dupe(u8, at), entries);
    return entries;
}

fn unreadable(ctx: *Ctx, path: []const u8, shown: []const u8, why: []const u8) Error {
    return ctx.fail("Source file `{}` of package `{}` cannot be read: {}", &.{ .{ .s = path }, .{ .s = shown }, .{ .s = why } });
}

/// `dir/path`, or the one that is not empty.
fn join(a: Allocator, dir: []const u8, path: []const u8) Allocator.Error![]const u8 {
    if (dir.len == 0) return path;
    if (path.len == 0) return dir;
    return std.mem.concat(a, u8, &.{ dir, "/", path });
}
