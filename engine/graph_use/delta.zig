//! The graph of a checkout from the graph of an earlier trunk and the paths edited since: only the packages the edits touch are evaluated
//! again, every other package's rows are the base graph's. The graph is the one `produce.full` makes of the same checkout, row for row.
//!
//! The packages of the new graph are the base's, less those whose build file an edit removed, and those a build file an edit made adds (a
//! directory of the root cell, not ignored, that holds a build file now and is not in the base). A package is evaluated again when
//!
//! - it failed in the base: its row holds no call to make again, and the files it failed on may be what was edited; or
//! - a call its evaluation made, that an edit affects (edits.zig), no longer sees what it saw at the new tree (calls.zig): a call of the
//!   build file, a package file, a `.bzl` file a `load()` read, a `glob()` listing or a source it stat-ed; or
//! - it is new.
//!
//! A package neither evaluated again nor failed keeps its rows: its targets (each one's `targets` row and `attrs` node row), its `attrs`
//! package row, its `validity` row and, from that row, its load edges. Its `files` rows are read again only for the paths an edit affects:
//! the other paths have the state the base's `files` row holds. An edit of RULES.toml changes what every package's evaluation is given, so
//! it evaluates them all again (`produce.full`).
//!
//! The graph is right when every path that changed is listed, and when the settings the base was built with (Buck2's `-c` settings, and the
//! platform of table `configured`) are the ones given now: the graph records neither, and a package's evaluation reads no file for them.
//!
//! Table `configured`, when `Options.configure` is set, is the base graph's rows where they still hold (reconfigure.zig).

const std = @import("std");
const Allocator = std.mem.Allocator;
const labels = @import("labels");
const tree = @import("tree");
const rule = @import("rule");
const check_corpus = @import("check_corpus");
const bg = @import("buck2_graph");
const base = @import("base.zig");
const calls = @import("calls.zig");
const edit = @import("edits.zig");
const paths = @import("paths.zig");
const produce = @import("produce.zig");
const reconfigure = @import("reconfigure.zig");
const fb = bg.from_buck2;
const vt = bg.validity;
const at = bg.attrs;
const gt = bg.tables;
const table = bg.graph.table;

pub const Error = produce.Error;

/// A package of the base graph: its `validity` row, decoded.
const Held = struct {
    /// `cell//dir`.
    text: []const u8,
    cp: labels.CellPath,
    /// The path of its build file from the root of the repository.
    build_file: []const u8,
    row: table.Entry,
    decoded: vt.Package,
};

/// What the edits make of a package of the base graph.
const State = union(enum) {
    /// Its rows hold: the evaluation its `validity` row records.
    clean: vt.Evaluated,
    /// It is evaluated again.
    dirty,
    /// Its build file is gone: it is no package.
    removed,
};

/// A package of the new graph, and the base's rows when they hold for it; null when it is evaluated.
const Item = struct { cp: labels.CellPath, kept: ?Kept };

const Kept = struct { held: *const Held, evaluated: vt.Evaluated };

/// The graph of `o.repository` at the trunk after `b`'s, where `edited` lists the paths changed since `b` (each from the root of the repository).
/// What is returned is allocated from `a`, but for the graph: see `produce.Produced`. A base graph that cannot be read as a graph of
/// `graph build` (a row that does not decode, a package without its rows, a package of a cell RULES.toml does not declare) is refused,
/// `why` saying which row; so is whatever `produce.full` refuses.
pub fn delta(a: Allocator, o: produce.Options, b: base.Base, edited: []const []const u8, why: *[]const u8) Error!produce.Produced {
    const set = try edit.Edits.init(a, edited);
    if (set.paths.contains(produce.rules_file)) return produce.full(a, o, why);
    const replay = try paths.mounted(a, o.repository, o.external);
    const held = try heldPackages(a, o, b, why);

    var scratch = std.heap.ArenaAllocator.init(o.gpa);
    defer scratch.deinit();
    // Every package of the base graph, the removed among them (a package whose build file is back is not new), and each one added: no more
    // than the packages of the base and the paths edited, for which the room is reserved.
    var known: std.StringHashMapUnmanaged(void) = .empty;
    try known.ensureTotalCapacity(a, @intCast(held.len + edited.len));
    for (held) |h| known.putAssumeCapacity(h.text, {});
    var items: std.ArrayList(Item) = .empty;
    try items.ensureTotalCapacity(a, held.len + edited.len);
    var touched: reconfigure.Touched = .{};
    for (held) |*h| {
        _ = scratch.reset(.retain_capacity);
        switch (try classify(scratch.allocator(), o, &set, replay, h)) {
            .clean => |e| items.appendAssumeCapacity(.{ .cp = h.cp, .kept = .{ .held = h, .evaluated = e } }),
            .dirty => {
                items.appendAssumeCapacity(.{ .cp = h.cp, .kept = null });
                try touched.leaves(a, b, h.decoded, why);
            },
            .removed => try touched.leaves(a, b, h.decoded, why),
        }
    }
    for (try added(a, scratch.allocator(), o, edited, &known)) |cp| items.appendAssumeCapacity(.{ .cp = cp, .kept = null });
    std.mem.sort(Item, items.items, {}, itemLess);

    const globals = try check_corpus.evaluate.natives(a);
    var parts: produce.Parts = .{};
    // The packages that evaluated, as they are now: the ones table `configured` makes rows of.
    var ok: std.ArrayList(labels.CellPath) = .empty;
    try ok.ensureTotalCapacity(a, items.items.len);
    for (items.items) |it| {
        if (it.kept) |k| {
            try reuse(a, b, &parts, k.held, k.evaluated, why);
            ok.appendAssumeCapacity(it.cp);
            continue;
        }
        const e = try produce.evaluate(a, o, globals, it.cp);
        try parts.add(a, e);
        try touched.enters(a, e);
        if (e.failed == null) ok.appendAssumeCapacity(it.cp);
    }

    const rows = if (o.configure) |c| try reconfigure.rows(a, o, c, b, .{
        .edits = &set,
        .edited = edited,
        .packages = ok.items,
        .nodes = parts.nodes.items,
        .known = &known,
        .touched = touched,
    }, why) else null;
    var problem: fb.Problem = .{};
    var reader: paths.Delta = .{ .reader = .{ .t = replay, .problem = &problem }, .edits = &set, .files = b.files };
    return parts.finish(a, o.gpa, reader.paths(), &problem, rows, why);
}

fn itemLess(_: void, x: Item, y: Item) bool {
    return std.mem.lessThan(u8, x.cp.path, y.cp.path);
}

/// The packages of the base graph, each with its `validity` row decoded.
fn heldPackages(a: Allocator, o: produce.Options, b: base.Base, why: *[]const u8) Error![]Held {
    const out = try a.alloc(Held, b.validity.len);
    for (b.validity, out) |row, *h| {
        const v = vt.decodePackage(a, row.value) catch |e| return base.unreadable(a, why, "a `validity` row of the base graph", e);
        const cp = splitPackage(v.package) orelse return base.refuse(a, why, "the base graph has a package `{s}` that is no `cell//path`", .{v.package});
        var lf: labels.Failure = .{};
        const dir = o.resolver.projectPath(a, cp, &lf) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            error.InvalidLabel => return base.refuse(a, why, "the base graph has the package `{s}`, whose cell RULES.toml does not declare", .{v.package}),
        };
        h.* = .{ .text = v.package, .cp = cp, .build_file = try rule.package.join(a, dir, @tagName(o.rules.build_file_name)), .row = row, .decoded = v };
    }
    return out;
}

/// `cell//path` as a cell and a path; null when `text` has no `//`.
fn splitPackage(text: []const u8) ?labels.CellPath {
    const i = std.mem.indexOf(u8, text, "//") orelse return null;
    return .{ .cell = text[0..i], .path = text[i + 2 ..] };
}

/// What the edits make of the package `h`: its build file is gone, its rows hold, or it is evaluated again. `s` holds what the replay of its
/// calls makes.
fn classify(s: Allocator, o: produce.Options, set: *const edit.Edits, replay: tree.Tree, h: *const Held) Allocator.Error!State {
    if (set.affects(h.build_file) and !try isFile(o.repository, s, h.build_file)) return .removed;
    switch (h.decoded.outcome) {
        .failed => return .dirty,
        .evaluated => |e| return if (try calls.holds(s, e.calls, set, replay)) .{ .clean = e } else .dirty,
    }
}

/// Whether `path` is a file of the tree `t`: what the walk of the checkout takes a build file for (a symlink, a directory or a path that is
/// not there is none).
fn isFile(t: tree.Tree, a: Allocator, path: []const u8) Allocator.Error!bool {
    var tf: tree.Failure = .{};
    const st = t.stat(a, path, &tf) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.TreeFailed => return false,
    };
    return st.kind == .file;
}

/// The packages the edits add: each edited path that is a build file the tree holds, whose directory is a package of the root cell that
/// RULES.toml does not ignore and the base graph (`known`, which this adds to, with room for each of `edited`) does not hold. `s` holds what
/// the stats make.
fn added(a: Allocator, s: Allocator, o: produce.Options, edited: []const []const u8, known: *std.StringHashMapUnmanaged(void)) Allocator.Error![]const labels.CellPath {
    var out: std.ArrayList(labels.CellPath) = .empty;
    const name = @tagName(o.rules.build_file_name);
    const root: labels.CellPath = .{ .cell = o.resolver.root, .path = "" };
    for (edited) |path| {
        const dir = directoryOf(path, name) orelse continue;
        if (!try isFile(o.repository, s, path)) continue;
        const found = try o.resolver.packagesUnder(a, root, &.{dir});
        if (found.len == 0) continue;
        if (known.getOrPutAssumeCapacity(try found[0].text(a)).found_existing) continue;
        try out.append(a, found[0]);
    }
    return out.items;
}

/// The directory of `path` when it is a build file named `name`; null when it is not.
fn directoryOf(path: []const u8, name: []const u8) ?[]const u8 {
    const slash = std.mem.lastIndexOfScalar(u8, path, '/');
    const file = if (slash) |i| path[i + 1 ..] else path;
    if (!std.mem.eql(u8, file, name)) return null;
    return if (slash) |i| path[0..i] else "";
}

/// Adds the rows the base graph holds of the package `h` (evaluated as `e`): its targets, its package row, its `validity` row and its loads.
fn reuse(a: Allocator, b: base.Base, parts: *produce.Parts, h: *const Held, e: vt.Evaluated, why: *[]const u8) Error!void {
    const row = try base.packageRow(a, b, h.text, why);
    for (row.labels) |label| {
        const key = table.keys.h64(label);
        const target = base.find(b.targets, &key) orelse return base.refuse(a, why, "the base graph has no `targets` row of `{s}`", .{label});
        const node = base.find(b.attrs, &at.key(at.node_row, key)) orelse return base.refuse(a, why, "the base graph has no `attrs` row of `{s}`", .{label});
        const t = gt.decodeTarget(a, target.value) catch |x| return base.unreadable(a, why, "a `targets` row of the base graph", x);
        try parts.nodes.append(a, .{ .target = t, .attrs = node.value });
    }
    try parts.packages.append(a, .{ .package = h.text, .value = row.value });
    try parts.validity.append(a, .{ .package = h.text, .value = h.row.value });
    try parts.loads.appendSlice(a, e.loads);
    parts.reused += 1;
}
