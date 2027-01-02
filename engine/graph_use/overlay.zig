//! `overlay`: the graph of a tree T as a delta on the stored graph of a trunk, for the request that builds T (docs/graph-delta.md). Only the
//! packages the edits since the trunk touch are evaluated at T; their rows are written as one delta table per table they change, and an
//! overlay manifest lists those tables before the base's own, so that a reader of the manifest (engine/query's `Stored`: `buildrules
//! affected`, the query commands' `--at DIGEST`, the engine's C library) reads the delta's row of a key where there is one and the base's
//! where there is not, and no row where the delta holds a tombstone. No process holds the whole graph: the base is read by point reads and
//! prefix scans, and by one scan of table `validity`, a row at a time.
//!
//! The packages evaluated at T:
//!
//! - the owners: each package whose build file an edit names and T holds, a package of the base graph or a new one (a directory of the root
//!   cell, not ignored, that holds a build file at T and has no `validity` row in the base);
//! - the packages of the base graph whose `validity` row names a path an edit affects (edits.zig: the path, a directory above it, or a path
//!   below it), and whose calls of those paths, made again at T, no longer see what they saw (calls.zig); a package whose calls still see
//!   what they saw is not evaluated (`Counts.held`);
//! - the packages that failed in the base graph: their row records no call to make again, and the files they failed on may be what was edited.
//!
//! A package of the base graph whose build file an edit removed is no package at T: its rows get tombstones. Every other package keeps the
//! base's rows. Each package is evaluated by the analysis of analysis.zig, in this process or, through `Options.analyzer`, elsewhere (a job
//! of `buildrules job-analyze`): the bytes are the same either way. The rows of the delta are overlay_rows.zig's.
//!
//! The overlay manifest has the base's trunk and no parent (a parent is a trunk below), lists the delta tables (level 0, kind `delta`) and
//! then every table of the base, and the base's schema; it is written under its digest and no head names it. The same base, tree and edits
//! give the same manifest. It lists no table `configured`, whose rows the delta does not make again: a reader of the overlay answers that the
//! graph records no configured target. When no row differs from the base's (no edit, or edits that change no row), the overlay is the base
//! graph's own manifest, its table `configured` kept, and nothing is written.
//!
//! Refused, `why` saying which: a base graph whose manifest does not list `attrs`, `edges`, `edges_rev`, `files`, `loads`, `targets` and
//! `validity` at version 1 (a graph `graph build` did not write); an edited path that is not a path of a tree; an edit of RULES.toml, which
//! changes what every package is evaluated with (make the graph of T in full, `graph build`); a read of the base graph or of T that fails,
//! and a row of the base that does not decode; an analysis that cannot be made or read; and a write to the store that fails.

const std = @import("std");
const Allocator = std.mem.Allocator;
const labels = @import("labels");
const tree = @import("tree");
const rule = @import("rule");
const check_corpus = @import("check_corpus");
const bg = @import("buck2_graph");
const analysis = @import("analysis.zig");
const calls = @import("calls.zig");
const edit = @import("edits.zig");
const overlay_rows = @import("overlay_rows.zig");
const paths = @import("paths.zig");
const produce = @import("produce.zig");
const fb = bg.from_buck2;
const vt = bg.validity;
const gs = bg.graph;
const mf = gs.manifest;
const table = gs.table;
const h64 = table.keys.h64;

pub const Error = error{ OutOfMemory, Refused };

/// Where a package is analysed: `analyze` answers the bytes of the analysis of the package at T (analysis.zig), allocated from `a`, or
/// `error.Refused` with `why` when it cannot make them.
pub const Analyzer = struct {
    ctx: *anyopaque,
    analyze: *const fn (ctx: *anyopaque, a: Allocator, package: labels.CellPath, why: *[]const u8) Error![]const u8,
};

pub const Options = struct {
    /// What a package is evaluated with: `repository` is the tree T. `configure` is not read.
    produce: produce.Options,
    /// Where each package is analysed; null: in this process (analysis.zig's `run`).
    analyzer: ?Analyzer = null,
};

/// The packages of the overlay, by what made each one evaluated again, or not.
pub const Counts = struct {
    /// The packages of the base graph.
    base: usize = 0,
    /// The owners, the new packages among them.
    owners: usize = 0,
    /// The new packages.
    added: usize = 0,
    /// Packages of the base graph whose `validity` row names a path an edit affects and whose calls of it no longer see what they saw.
    by_validity: usize = 0,
    /// Packages of the base graph whose `validity` row names a path an edit affects and whose calls of it still see what they saw.
    held: usize = 0,
    /// Packages that failed in the base graph.
    failed_before: usize = 0,
    /// Packages of the base graph whose build file is gone.
    removed: usize = 0,

    /// How many packages were evaluated at T.
    pub fn evaluated(c: Counts) usize {
        return c.owners + c.by_validity + c.failed_before;
    }
};

/// One delta table of the overlay: its name and the rows and tombstones it holds.
pub const Table = struct { name: []const u8, count: fb.Count };

/// What `overlay` made: the overlay manifest's digest, the base's trunk, the counts, the packages that failed to evaluate at T in the order
/// of their paths, and the delta tables it wrote, by name (a table with no change has none).
pub const Made = struct {
    digest: gs.Digest,
    trunk: u64,
    counts: Counts,
    failed: []const produce.Failed,
    tables: []const Table,
};

/// The tables the base graph's manifest must list at version 1.
const needed = [_][]const u8{ "attrs", "edges", "edges_rev", "files", "loads", "targets", vt.name };

/// Why a package of the base graph is evaluated again, or removed.
const Reason = enum { owner, by_validity, failed_before, removed };

/// A package evaluated at T or removed: `old` its base `validity` row, null for a new package.
const Picked = struct { cp: labels.CellPath, old: ?[]const u8, removed: bool };

/// The overlay of the base graph `r` reads (its manifest, opened on `store`'s `space`) for the tree `o.produce.repository`, where `edited`
/// lists the paths changed since the base's tree (each from the root of the repository; a directory made or removed lists the paths in it
/// too), written to `store` in `space`. Everything returned is allocated from `a`, and so are graphstore's builder of rows and the bytes of
/// each delta table, which are of the packages evaluated alone; each package's evaluation runs in an arena over `o.produce.gpa`.
/// Refusals: see the file comment.
pub fn overlay(a: Allocator, o: Options, r: *gs.GraphReader, store: gs.ObjectStore, space: []const u8, edited: []const []const u8, why: *[]const u8) Error!Made {
    const p = o.produce;
    const m = r.manifest();
    for (needed) |name| {
        if (mf.schemaVersion(m, name) == @as(?u32, 1)) continue;
        return refuse(a, why, &.{ "the base graph does not list table `", name, "` at version 1: an overlay is made on a graph `graph build` wrote" });
    }
    for (edited) |path| {
        var tf: tree.Failure = .{};
        tree.checkPath(a, path, &tf) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            error.TreeFailed => return refuse(a, why, &.{ "the edited path `", path, "`: ", tf.message }),
        };
    }
    const set = try edit.Edits.init(a, edited);
    if (set.paths.contains(produce.rules_file)) return refuse(a, why, &.{ "an edit of RULES.toml changes what every package is evaluated with: make the graph of the tree in full (`graph build`)" });
    const replay = try paths.mounted(a, p.repository, p.external);

    var counts: Counts = .{};
    var picked: std.StringArrayHashMapUnmanaged(Picked) = .empty;
    try pickBase(a, p, r, &set, replay, &picked, &counts, why);
    try pickAdded(a, p, r, edited, &picked, &counts, why);
    const order = try a.dupe([]const u8, picked.keys());
    std.mem.sort([]const u8, order, {}, lessString);

    var old: std.ArrayList(overlay_rows.Old) = .empty;
    var new: std.ArrayList(produce.Evaluation) = .empty;
    var failed: std.ArrayList(produce.Failed) = .empty;
    var in_process: InProcess = .{ .o = p };
    const analyzer = o.analyzer orelse in_process.analyzer();
    for (order) |package| {
        const pick = picked.get(package).?;
        if (pick.old) |v| try old.append(a, .{ .package = package, .validity = v });
        if (pick.removed) continue;
        const bytes = try analyzer.analyze(analyzer.ctx, a, pick.cp, why);
        const e = analysis.decode(a, bytes, why) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.BadAnalysis => return refuse(a, why, &.{ "the analysis of ", package, ": ", why.* }),
        };
        if (!std.mem.eql(u8, e.package, package)) return refuse(a, why, &.{ "the analysis of ", package, " is the analysis of ", e.package });
        try new.append(a, e);
        if (e.failed) |message| try failed.append(a, .{ .package = package, .message = message });
    }

    const rows = try overlay_rows.make(a, .{
        .reader = r,
        .edits = &set,
        .edited = edited,
        .tree = replay,
        .old = old.items,
        .new = new.items,
        .build_file = @tagName(p.rules.build_file_name),
        .resolver = p.resolver,
    }, why);
    return write(a, store, space, r, rows, counts, failed.items, why);
}

fn lessString(_: void, x: []const u8, y: []const u8) bool {
    return std.mem.lessThan(u8, x, y);
}

/// The packages of the base graph evaluated again or removed, picked from one scan of its table `validity`, a row at a time.
fn pickBase(a: Allocator, p: produce.Options, r: *gs.GraphReader, set: *const edit.Edits, replay: tree.Tree, picked: *std.StringArrayHashMapUnmanaged(Picked), counts: *Counts, why: *[]const u8) Error!void {
    // Each row decoded in an arena over `a`, reset for the next with its capacity kept: of the rows, the scan holds the largest alone (and
    // the path of each package's build file).
    var scratch = std.heap.ArenaAllocator.init(a);
    defer scratch.deinit();
    var s = r.scan(vt.name, "", null) catch |e| return overlay_rows.readFailed(a, why, vt.name, e);
    defer s.deinit();
    while (s.next() catch |e| return overlay_rows.readFailed(a, why, vt.name, e)) |row| {
        _ = scratch.reset(.retain_capacity);
        const sa = scratch.allocator();
        counts.base += 1;
        const v = vt.decodePackage(sa, row.value) catch |e| return overlay_rows.rowFailed(a, why, vt.name, "a package", e);
        const cp = splitPackage(v.package) orelse return refuse(a, why, &.{ "the base graph has a package `", v.package, "` that is no `cell//path`" });
        var lf: labels.Failure = .{};
        const dir = p.resolver.projectPath(sa, cp, &lf) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            error.InvalidLabel => return refuse(a, why, &.{ "the base graph has the package `", v.package, "`, whose cell RULES.toml does not declare" }),
        };
        const build_file = try rule.package.join(a, dir, @tagName(p.rules.build_file_name));
        const reason = try classify(a, p, set, replay, build_file, v.outcome, counts) orelse continue;
        switch (reason) {
            .owner => counts.owners += 1,
            .by_validity => counts.by_validity += 1,
            .failed_before => counts.failed_before += 1,
            .removed => counts.removed += 1,
        }
        const text = try a.dupe(u8, v.package);
        try picked.put(a, text, .{ .cp = splitPackage(text).?, .old = try a.dupe(u8, row.value), .removed = reason == .removed });
    }
}

/// Why the package of the build file `build_file` (a path of the repository), whose evaluation in the base graph had `outcome`, is evaluated
/// again or removed; null when it keeps its rows (`counts.held` counts those whose calls an edit affects). `s` holds what the replay makes.
fn classify(s: Allocator, p: produce.Options, set: *const edit.Edits, replay: tree.Tree, build_file: []const u8, outcome: vt.Outcome, counts: *Counts) Allocator.Error!?Reason {
    if (set.affects(build_file) and !try isFile(p.repository, s, build_file)) return .removed;
    if (set.paths.contains(build_file)) return .owner;
    const e = switch (outcome) {
        .failed => return .failed_before,
        .evaluated => |e| e,
    };
    for (e.calls) |c| {
        if (!set.affects(c.path)) continue;
        if (!try calls.holds(s, e.calls, set, replay)) return .by_validity;
        counts.held += 1;
        return null;
    }
    return null;
}

/// The new packages: each edited path that is a build file T holds, whose directory is a package of the root cell that RULES.toml does not
/// ignore and that has no `validity` row in the base graph.
fn pickAdded(a: Allocator, p: produce.Options, r: *gs.GraphReader, edited: []const []const u8, picked: *std.StringArrayHashMapUnmanaged(Picked), counts: *Counts, why: *[]const u8) Error!void {
    const name = @tagName(p.rules.build_file_name);
    const root: labels.CellPath = .{ .cell = p.resolver.root, .path = "" };
    for (edited) |path| {
        const dir = directoryOf(path, name) orelse continue;
        if (!try isFile(p.repository, a, path)) continue;
        const found = try p.resolver.packagesUnder(a, root, &.{dir});
        if (found.len == 0) continue;
        const text = try found[0].text(a);
        if (picked.contains(text)) continue;
        // A package the base graph holds, whose build file is edited and is a file, was picked as an owner by its `validity` row (above):
        // a row under this key is of another package (the scan above decoded it), a collision.
        if (r.get(vt.name, &vt.key(h64(text))) catch |e| return overlay_rows.readFailed(a, why, vt.name, e)) |_| {
            return refuse(a, why, &.{ "the new package `", text, "` and a package of the base graph have one h64" });
        }
        try picked.put(a, text, .{ .cp = found[0], .old = null, .removed = false });
        counts.owners += 1;
        counts.added += 1;
    }
}

/// `cell//path` as a cell and a path; null when `text` has no `//`.
fn splitPackage(text: []const u8) ?labels.CellPath {
    const i = std.mem.indexOf(u8, text, "//") orelse return null;
    return .{ .cell = text[0..i], .path = text[i + 2 ..] };
}

/// The directory of `path` when it is a build file named `name`; null when it is not.
fn directoryOf(path: []const u8, name: []const u8) ?[]const u8 {
    const slash = std.mem.lastIndexOfScalar(u8, path, '/');
    const file = if (slash) |i| path[i + 1 ..] else path;
    if (!std.mem.eql(u8, file, name)) return null;
    return if (slash) |i| path[0..i] else "";
}

/// Whether `path` is a file of the tree `t` (a symlink, a directory or a path that is not there is none).
fn isFile(t: tree.Tree, a: Allocator, path: []const u8) Allocator.Error!bool {
    var tf: tree.Failure = .{};
    const st = t.stat(a, path, &tf) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.TreeFailed => return false,
    };
    return st.kind == .file;
}

/// The analysis of a package in this process: analysis.zig's `run`, the globals made once.
const InProcess = struct {
    o: produce.Options,
    globals: ?rule.package.Natives = null,

    fn analyzer(self: *InProcess) Analyzer {
        return .{ .ctx = self, .analyze = analyze };
    }

    fn analyze(ctx: *anyopaque, a: Allocator, package: labels.CellPath, why: *[]const u8) Error![]const u8 {
        const self: *InProcess = @ptrCast(@alignCast(ctx));
        const globals = self.globals orelse try check_corpus.evaluate.natives(a);
        self.globals = globals;
        _ = why;
        return analysis.run(a, self.o, globals, package);
    }
};

/// Writes each table of `rows` that has a row as a delta table, then the overlay manifest (the file comment); answers what was made. With
/// no row, nothing is written and the answer is the base's manifest.
fn write(a: Allocator, store: gs.ObjectStore, space: []const u8, r: *gs.GraphReader, rows: overlay_rows.Rows, counts: Counts, failed: []const produce.Failed, why: *[]const u8) Error!Made {
    const m = r.manifest();
    var refs: std.ArrayList(mf.TableRef) = .empty;
    var tables: std.ArrayList(Table) = .empty;
    for (overlay_rows.names, rows.rows, rows.counts) |name, entries, count| {
        if (entries.len == 0) continue;
        try refs.append(a, putTable(a, store, name, entries) catch |e| return writeFailed(a, why, e));
        try tables.append(a, .{ .name = name, .count = count });
    }
    // No row differs from the base's: the graph at the tree is the base graph, `configured` included, and nothing is written.
    if (refs.items.len == 0) return .{ .digest = r.digest, .trunk = m.trunk, .counts = counts, .failed = failed, .tables = &.{} };
    for (m.tables) |t| {
        if (!std.mem.eql(u8, t.name, bg.configured.name)) try refs.append(a, t);
    }
    var schema: std.ArrayList(mf.SchemaEntry) = .empty;
    for (m.schema) |e| {
        if (!std.mem.eql(u8, e.table, bg.configured.name)) try schema.append(a, e);
    }
    const overlaid: mf.Manifest = .{ .trunk = m.trunk, .tables = refs.items, .schema = schema.items };
    const digest = mf.put(a, store, space, &overlaid) catch |e| return writeFailed(a, why, e);
    return .{ .digest = digest, .trunk = m.trunk, .counts = counts, .failed = failed, .tables = tables.items };
}

/// Writes `entries` (keys ascending) as one delta table under `cas/l/<sha256>` (graphstore's key of a table) and returns its manifest entry,
/// its strings allocated from `a`.
fn putTable(a: Allocator, store: gs.ObjectStore, name: []const u8, entries: []const table.Entry) anyerror!mf.TableRef {
    var aw: std.Io.Writer.Allocating = .init(a);
    defer aw.deinit();
    var w = table.TableWriter.init(a, &aw.writer, .{});
    defer w.deinit();
    for (entries) |e| try w.add(e.key, e.value);
    try w.finish();
    const bytes = aw.written();
    const d = gs.object_store.tagOf(bytes);
    const key = try std.fmt.allocPrint(a, "cas/l/{x}", .{d[0..]});
    store.put_create_only(key, bytes) catch |e| if (e != error.Exists) return e;
    return .{
        .name = name,
        .level = fb.delta_level,
        .key = key,
        .sha256 = d,
        .size = bytes.len,
        .first_key = entries[0].key,
        .last_key = entries[entries.len - 1].key,
        .kind = .delta,
    };
}

/// A write of the overlay failed with `e`; a table written into memory whose writer fails did so for want of memory.
fn writeFailed(a: Allocator, why: *[]const u8, e: anyerror) Error {
    if (e == error.OutOfMemory or e == error.WriteFailed) return error.OutOfMemory;
    return refuse(a, why, &.{ "cannot write the overlay: ", @errorName(e) });
}

/// Refuses, `why` the `parts` joined (one function, not one per message: its failure to allocate is one arm).
fn refuse(a: Allocator, why: *[]const u8, parts: []const []const u8) Error {
    why.* = try std.mem.concat(a, u8, parts);
    return error.Refused;
}
