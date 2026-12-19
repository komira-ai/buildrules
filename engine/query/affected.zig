//! `affected`: the targets an edit of a set of paths affects, read from the build graph tables of one trunk (stored_graph.zig), in the order a
//! build takes them. `buildrules affected` (command.zig) prints the answer. The steps:
//!
//! 1. Each edited path, from the root of the repository, marks targets:
//!    - the build file of a package of the trunk marks every target of the package;
//!    - a rule file (a `.bzl` file) marks every target of each package whose build file loads it, directly or through other rule files,
//!      read from table `loads` (graphstore/docs/build-graph-tables.md). A graph whose manifest does not list `loads` records no loads: the
//!      answer says so (`RuleFiles.unrecorded`) and a note names the rule file, which then marks only what the two rules below mark. A
//!      `loads` table at a version other than 1 is refused when a rule file is edited, and not read otherwise;
//!    - a path the tree does not hold (a deleted file) marks every target of the nearest package with targets above it, whose globs may
//!      have matched it;
//!    - any other path marks its owners: the targets of its package whose sources hold it, as `owner()` answers.
//!    An edit that marks no target adds a note saying why.
//! 2. Every target that depends on a marked one, directly or not: one scan of `edges_rev` for each target reached.
//! 3. With a target to build (`needed_for`), only the affected targets it needs: itself when it is affected, and the affected targets it
//!    depends on. A target that depends on an affected target is affected, so these are reached through affected targets alone.
//! 4. Waves: the wave of a target is the number of edges of the longest chain of affected targets below it, so the targets of wave 0 depend
//!    on no affected target and those of wave k only on targets of the waves before k. A dependency cycle among the affected targets leaves
//!    them no order, and is refused naming the targets it holds up.
//! 5. Each target's rule type, and the targets its `tests` attribute names (what `testsof` answers).
//!
//! The answer holds no target keys: this module does not compute the target key, and `writeJson` writes each target's `key` as null.

const std = @import("std");
const labels = @import("labels");
const graph = @import("graph.zig");
const stored = @import("stored_graph.zig");
const output = @import("output.zig");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const Label = labels.Label;
const Id = graph.Id;
const CellPath = labels.CellPath;
const Failure = graph.Failure;
const Error = graph.Error;
const Stored = stored.Stored;

/// An edited path.
pub const Edit = struct {
    /// The path from the root of the repository.
    path: []const u8,
    /// Whether the tree holds the path: false for a deleted file.
    present: bool = true,
};

/// How a rule file marks targets: through table `loads`, or not at all when the graph records no loads.
pub const RuleFiles = enum { loads, unrecorded };

/// An affected target.
pub const Target = struct {
    label: Id,
    /// The rule type.
    kind: []const u8,
    /// The targets its `tests` attribute names, in its order.
    tests: []const Id,
};

pub const Answer = struct {
    /// The trunk of the graph read.
    trunk: u64,
    rule_files: RuleFiles,
    /// Wave k: the affected targets whose longest chain of affected dependencies has k edges, sorted by label.
    waves: []const []const Target,
    /// What an edit marked when it was not in the tree, why an edit marked no target, and what a rule file could not be followed by, in
    /// the order of the edits sorted by path; then why `needed_for` keeps nothing.
    notes: []const []const u8,
};

/// Targets by their label's text, in the order added.
const Set = std.StringArrayHashMapUnmanaged(Id);

/// The answer for `edits` on the graph `s`. Every allocation is from `a`, meant to be an arena. A read that fails, a `loads` table at a
/// version other than 1 when a rule file is edited, a `needed_for` the graph does not hold and a dependency cycle among the affected
/// targets fill `failure` and answer `error.QueryFailed`.
pub fn affected(a: Allocator, s: *Stored, edits: []const Edit, needed_for: ?Label, failure: *Failure) Error!Answer {
    var m: Marker = .{
        .a = a,
        .s = s,
        .view = s.view(),
        .failure = failure,
        .trunk = try std.fmt.allocPrint(a, "{d}", .{s.trunk()}),
        .rule_files = if (s.loadsVersion() == null) .unrecorded else .loads,
    };
    for (try sorted(a, edits)) |e| try m.mark(e);
    var kept = try closure(a, m.view, &m.marked, failure);
    if (needed_for) |x| kept = try needed(&m, &kept, .{ .label = x });
    return .{ .trunk = s.trunk(), .rule_files = m.rule_files, .waves = try waves(a, m.view, &kept, failure), .notes = m.notes.items };
}

/// `edits` sorted by path, each path once (the first given of the same path is kept).
fn sorted(a: Allocator, edits: []const Edit) Allocator.Error![]const Edit {
    const out = try a.dupe(Edit, edits);
    std.mem.sort(Edit, out, {}, lessEdit);
    var n: usize = 0;
    for (out) |e| {
        if (n > 0 and std.mem.eql(u8, out[n - 1].path, e.path)) continue;
        out[n] = e;
        n += 1;
    }
    return out[0..n];
}

fn lessEdit(_: void, x: Edit, y: Edit) bool {
    return std.mem.lessThan(u8, x.path, y.path);
}

/// Step 1: the targets the edits mark, and the notes.
const Marker = struct {
    a: Allocator,
    s: *Stored,
    view: graph.GraphView,
    failure: *Failure,
    /// The trunk, as the notes write it.
    trunk: []const u8,
    rule_files: RuleFiles,
    marked: Set = .empty,
    notes: std.ArrayList([]const u8) = .empty,

    fn note(m: *Marker, parts: []const []const u8) Allocator.Error!void {
        try m.notes.append(m.a, try std.mem.concat(m.a, u8, parts));
    }

    /// Marks `targets`, and answers how many they are.
    fn add(m: *Marker, targets: []const Id) Allocator.Error!usize {
        for (targets) |l| {
            const slot = try m.marked.getOrPut(m.a, try l.text(m.a));
            if (!slot.found_existing) slot.value_ptr.* = l;
        }
        return targets.len;
    }

    fn mark(m: *Marker, e: Edit) Error!void {
        const cp = m.s.resolver.locate(e.path);
        const notes = m.notes.items.len;
        var found: usize = 0;
        const package = try m.buildFileOf(cp);
        if (package) |targets| {
            found += try m.add(targets);
            if (!e.present) try m.note(&.{ "build file `", e.path, "` is not in the tree: every target its package has at trunk ", m.trunk, " is marked" });
        }
        if (std.mem.endsWith(u8, cp.path, ".bzl")) found += try m.loadedBy(e.path, cp);
        if (package == null) {
            if (e.present) {
                found += try m.add(try m.view.owner(m.a, cp, m.failure));
            } else {
                found += try m.deleted(e.path, cp);
            }
        }
        if (found == 0 and m.notes.items.len == notes) try m.note(&.{ "no target owns `", e.path, "` at trunk ", m.trunk });
    }

    /// The targets of the package whose build file `cp` is, or null when it is no package's: the package of its directory, when the build
    /// file of its targets has the name of `cp`. A package with no targets has no build file name to compare, and would mark nothing.
    fn buildFileOf(m: *Marker, cp: CellPath) Error!?[]const Id {
        const targets = try m.s.packageTargets(m.a, dirOf(cp), m.failure) orelse return null;
        if (targets.len == 0) return null;
        const first = try m.view.node(m.a, targets[0], m.failure);
        return if (std.mem.eql(u8, first.buildfile, baseOf(cp.path))) targets else null;
    }

    /// Marks every target of each package whose build file loads the rule file `cp`, directly or through other rule files, and answers how
    /// many.
    fn loadedBy(m: *Marker, path: []const u8, cp: CellPath) Error!usize {
        if (m.rule_files == .unrecorded) {
            try m.note(&.{ "rule file `", path, "`: the graph at trunk ", m.trunk, " records no loads (its manifest lists no table `loads`), so the packages that load it are not marked" });
            return 0;
        }
        const v = m.s.loadsVersion().?;
        if (v != 1) {
            const message = try std.fmt.allocPrint(m.a, "the graph at trunk {s} has table `loads` at version {d}, which this reader does not read", .{ m.trunk, v });
            return graph.fail(m.a, m.failure, .graph, &.{message});
        }
        var rules: std.StringArrayHashMapUnmanaged(CellPath) = .empty;
        try rules.put(m.a, try cp.text(m.a), cp);
        var builds: std.StringArrayHashMapUnmanaged(void) = .empty;
        var found: usize = 0;
        var i: usize = 0;
        while (i < rules.count()) : (i += 1) {
            for (try m.s.loaders(m.a, rules.values()[i], m.failure)) |l| {
                const text = try l.text(m.a);
                if (std.mem.endsWith(u8, l.path, ".bzl")) {
                    const slot = try rules.getOrPut(m.a, text);
                    if (!slot.found_existing) slot.value_ptr.* = l;
                    continue;
                }
                if ((try builds.getOrPut(m.a, text)).found_existing) continue;
                if (try m.s.packageTargets(m.a, dirOf(l), m.failure)) |targets| found += try m.add(targets);
            }
        }
        if (builds.count() == 0) try m.note(&.{ "rule file `", path, "` is loaded by no build file at trunk ", m.trunk });
        return found;
    }

    /// Marks every target of the nearest package with targets above the path `cp`, which the tree does not hold, and answers how many.
    fn deleted(m: *Marker, path: []const u8, cp: CellPath) Error!usize {
        var dir = cp;
        while (true) {
            dir = dirOf(dir);
            // A package with no targets holds no glob that could have matched the path: the one above it may.
            if (try m.s.packageTargets(m.a, dir, m.failure)) |targets| {
                if (targets.len > 0) {
                    try m.note(&.{ "`", path, "` is not in the tree: every target of package `", try dir.text(m.a), "` is marked" });
                    return m.add(targets);
                }
            }
            if (dir.path.len == 0) break;
        }
        try m.note(&.{ "`", path, "` is not in the tree and no package of trunk ", m.trunk, " with targets holds it" });
        return 0;
    }
};

/// The directory of `cp`: its path up to its last `/`, or the root of its cell.
fn dirOf(cp: CellPath) CellPath {
    return .{ .cell = cp.cell, .path = if (std.mem.lastIndexOfScalar(u8, cp.path, '/')) |i| cp.path[0..i] else "" };
}

/// The last part of `path`.
fn baseOf(path: []const u8) []const u8 {
    return if (std.mem.lastIndexOfScalar(u8, path, '/')) |i| path[i + 1 ..] else path;
}

/// Step 2: `marked` and every target that depends on one of them.
fn closure(a: Allocator, view: graph.GraphView, marked: *const Set, failure: *Failure) Error!Set {
    var out = try marked.clone(a);
    var i: usize = 0;
    while (i < out.count()) : (i += 1) {
        for (try view.rdeps(a, out.values()[i], failure)) |r| {
            const slot = try out.getOrPut(a, try r.text(a));
            if (!slot.found_existing) slot.value_ptr.* = r;
        }
    }
    return out;
}

/// Step 3: the targets of `reached` that `x` needs: `x` when it is one of them, and those of them it depends on through them.
fn needed(m: *Marker, reached: *const Set, x: Id) Error!Set {
    const text = try x.text(m.a);
    // A target the graph does not hold is refused, as `deps` refuses it.
    _ = try m.view.node(m.a, x, m.failure);
    var out: Set = .empty;
    if (!reached.contains(text)) {
        try m.note(&.{ "`", text, "` needs none of the affected targets" });
        return out;
    }
    try out.put(m.a, text, x);
    var i: usize = 0;
    while (i < out.count()) : (i += 1) {
        for (try m.view.deps(m.a, out.values()[i], m.failure)) |d| {
            const dt = try d.text(m.a);
            if (!reached.contains(dt)) continue;
            const slot = try out.getOrPut(m.a, dt);
            if (!slot.found_existing) slot.value_ptr.* = d;
        }
    }
    return out;
}

/// Steps 4 and 5: the targets of `set` in waves, each with its rule type and tests. Kahn's order: a target's wave is set once every affected
/// target it depends on has one, one more than the highest of theirs.
fn waves(a: Allocator, view: graph.GraphView, set: *const Set, failure: *Failure) Error![]const []const Target {
    const n = set.count();
    if (n == 0) return &.{};
    const nodes = try a.alloc(*const graph.Node, n);
    for (set.values(), nodes) |l, *p| p.* = try view.node(a, l, failure);
    // users[j]: the targets of the set that depend on target j; below[i]: the targets of the set target i depends on that have no wave yet.
    const users = try a.alloc(std.ArrayList(usize), n);
    for (users) |*u| u.* = .empty;
    const below = try a.alloc(usize, n);
    @memset(below, 0);
    for (nodes, 0..) |node, i| {
        // `deps` keeps a dependency given twice; it counts once.
        var seen: std.AutoArrayHashMapUnmanaged(usize, void) = .empty;
        for (node.deps) |d| {
            const j = set.getIndex(try d.text(a)) orelse continue;
            if ((try seen.getOrPut(a, j)).found_existing) continue;
            try users[j].append(a, i);
            below[i] += 1;
        }
    }
    const wave = try a.alloc(usize, n);
    @memset(wave, 0);
    var ready: std.ArrayList(usize) = .empty;
    for (below, 0..) |b, i| {
        if (b == 0) try ready.append(a, i);
    }
    var top: usize = 0;
    var done: usize = 0;
    while (done < ready.items.len) : (done += 1) {
        const i = ready.items[done];
        top = @max(top, wave[i]);
        for (users[i].items) |u| {
            wave[u] = @max(wave[u], wave[i] + 1);
            below[u] -= 1;
            if (below[u] == 0) try ready.append(a, u);
        }
    }
    if (ready.items.len < n) {
        // Each target left waits on a cycle: it is on one, or depends on one.
        var left: std.ArrayList([]const u8) = .empty;
        for (set.keys(), below) |k, b| {
            if (b > 0) try left.append(a, k);
        }
        std.mem.sort([]const u8, left.items, {}, lessStr);
        const names = try std.mem.join(a, "`, `", left.items);
        return graph.fail(a, failure, .graph, &.{ "a dependency cycle among the affected targets leaves no order for `", names, "`" });
    }
    const order = try a.alloc(usize, n);
    for (order, 0..) |*o, i| o.* = i;
    const keys: []const []const u8 = set.keys();
    std.mem.sort(usize, order, keys, lessIndex);
    const lists = try a.alloc(std.ArrayList(Target), top + 1);
    for (lists) |*l| l.* = .empty;
    for (order) |i| try lists[wave[i]].append(a, .{ .label = set.values()[i], .kind = nodes[i].rule_type, .tests = nodes[i].tests });
    const out = try a.alloc([]const Target, top + 1);
    for (lists, out) |l, *o| o.* = l.items;
    return out;
}

fn lessStr(_: void, x: []const u8, y: []const u8) bool {
    return std.mem.lessThan(u8, x, y);
}

fn lessIndex(keys: []const []const u8, x: usize, y: usize) bool {
    return std.mem.lessThan(u8, keys[x], keys[y]);
}

/// Writes `answer` as one JSON object, `{"trunk": N, "rule_files": "loads" | "unrecorded", "notes": [...], "waves": [[target, ...], ...]}`,
/// each target `{"target": label, "key": null, "kind": rule type, "tests": [label, ...]}`, in the layout of output.zig's JSON, then a newline.
pub fn writeJson(a: Allocator, w: *Writer, answer: Answer) (Allocator.Error || Writer.Error)!void {
    var j: output.Json = .{ .w = w };
    try j.open('{');
    try j.key("trunk");
    try w.print("{d}", .{answer.trunk});
    try j.key("rule_files");
    try j.string(@tagName(answer.rule_files));
    try j.key("notes");
    try j.open('[');
    for (answer.notes) |n| {
        try j.item();
        try j.string(n);
    }
    try j.close(']');
    try j.key("waves");
    try j.open('[');
    for (answer.waves) |wave| {
        try j.item();
        try j.open('[');
        for (wave) |target| {
            try j.item();
            try j.open('{');
            try j.key("target");
            try j.string(try target.label.text(a));
            try j.key("key");
            try w.writeAll("null");
            try j.key("kind");
            try j.string(target.kind);
            try j.key("tests");
            try j.open('[');
            for (target.tests) |l| {
                try j.item();
                try j.string(try l.text(a));
            }
            try j.close(']');
            try j.close('}');
        }
        try j.close(']');
    }
    try j.close(']');
    try j.close('}');
    try w.writeAll("\n");
}

/// Writes one line for each target, wave by wave: the wave, the target, its rule type and its tests, separated by spaces.
pub fn writeLines(a: Allocator, w: *Writer, answer: Answer) (Allocator.Error || Writer.Error)!void {
    for (answer.waves, 0..) |wave, k| {
        for (wave) |target| {
            try w.print("{d} {s} {s}", .{ k, try target.label.text(a), target.kind });
            for (target.tests) |l| try w.print(" {s}", .{try l.text(a)});
            try w.writeAll("\n");
        }
    }
}
