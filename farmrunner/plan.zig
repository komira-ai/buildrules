//! The targets an edit affects, in waves, read from a stored build graph, as the C ABI (capi.zig) answers them: a `Graph` is a reader of the
//! build graph tables of one space of a directory store at one trunk (engine/query's stored_graph.zig), and a `Plan` is one answer of
//! engine/query's `affected` (affected.zig), copied into memory of its own so that it outlives the graph it was read from.
//!
//! What a plan holds is the Zig answer as it is: the trunk read, how rule files mark targets (`RuleFiles`, a property of the graph: whether
//! its manifest lists table `loads`), the waves in the order a build takes them (each target with its label, its rule type and its tests),
//! and the notes. An edited rule file (a `.bzl` file) marks the targets of the packages table `loads` names; it is not evaluated, and
//! nothing here reads the repository: a plan does not say whether an edit was a rule file.

const std = @import("std");
const Allocator = std.mem.Allocator;
const gs = @import("buck2_graph").graph;
const labels = @import("labels");
const query = @import("query");
const affected = query.affected;

pub const At = query.stored_graph.At;
pub const RuleFiles = affected.RuleFiles;
pub const Edit = affected.Edit;

/// A reader of the graph of one space of a directory store, at one trunk.
pub const Graph = struct {
    gpa: Allocator,
    /// The cell's name, and the copies of the other texts the graph keeps.
    arena: std.heap.ArenaAllocator,
    dir: std.fs.Dir,
    objects: gs.DirStore,
    cells: [1]labels.cells.Cell,
    aliases: [1]labels.cells.Alias,
    resolver: labels.Resolver,
    stored: query.Stored,
    /// Why the last `plan` failed; empty after one that answered. In `message_arena`.
    message: []const u8 = "",
    message_arena: std.heap.ArenaAllocator,

    /// The graph of `space` in the directory store at `path`, at `at`, its labels of the cell `cell` at the root of the repository. A
    /// refusal of the stored graph is its error (`NoHead`, `NoTrunk`, `MissingTable`, `TableVersion`); any other error is the store's.
    pub fn open(gpa: Allocator, path: []const u8, space: []const u8, cell: []const u8, at: At) anyerror!*Graph {
        if (cell.len == 0) return error.BadArgument;
        var dir = try std.fs.cwd().openDir(path, .{});
        errdefer dir.close();
        const g = try gpa.create(Graph);
        errdefer gpa.destroy(g);
        g.* = .{
            .gpa = gpa,
            .arena = .init(gpa),
            .dir = dir,
            .objects = .init(gpa, dir),
            .cells = undefined,
            .aliases = undefined,
            .resolver = undefined,
            .stored = undefined,
            .message_arena = .init(gpa),
        };
        errdefer g.arena.deinit();
        const a = g.arena.allocator();
        const name = try a.dupe(u8, cell);
        g.cells = .{.{ .name = name, .path = "" }};
        g.aliases = .{.{ .name = name, .cell = name }};
        g.resolver = .{ .root = name, .cells = &g.cells, .aliases = &g.aliases, .ignore = .{} };
        // The refusal's text is not kept: no handle is made to hold it, and its error names it.
        var scratch = std.heap.ArenaAllocator.init(gpa);
        defer scratch.deinit();
        var why: []const u8 = "";
        g.stored = try query.Stored.open(gpa, scratch.allocator(), g.objects.store(), try a.dupe(u8, space), at, &g.resolver, &why);
        return g;
    }

    pub fn close(g: *Graph) void {
        g.stored.deinit();
        g.message_arena.deinit();
        g.arena.deinit();
        g.dir.close();
        g.gpa.destroy(g);
    }

    /// The answer for `edits` and `needed_for` (a target of the graph's cell, `cell//package:name` or `//package:name`; a sub-target names
    /// its target), as a plan of its own. Failures: `BadPattern`, a `needed_for` that is no target; `UnknownTarget`, one the graph does not
    /// hold; `GraphRefused`, a read of the graph that failed, a row that does not decode, table `loads` at a version this reader does not
    /// read, or a dependency cycle among the affected targets. Each sets `message` to why.
    pub fn plan(g: *Graph, edits: []const Edit, needed_for: ?[]const u8) anyerror!*Plan {
        _ = g.message_arena.reset(.retain_capacity);
        g.message = "";
        var scratch = std.heap.ArenaAllocator.init(g.gpa);
        defer scratch.deinit();
        const s = scratch.allocator();
        var target: ?labels.Label = null;
        if (needed_for) |x| {
            var lf: labels.Failure = .{};
            target = g.resolver.label(s, query.command.withoutSub(x), .relative, .{ .cell = g.resolver.root }, &lf) catch |e| switch (e) {
                error.OutOfMemory => return e,
                error.InvalidLabel => return g.refuse(error.BadPattern, "", &.{ "`", x, "` is not a target: ", lf.message }),
            };
        }
        var failure: query.Failure = .{};
        const answer = affected.affected(s, &g.stored, edits, target, &failure) catch |e| switch (e) {
            error.OutOfMemory => return e,
            error.QueryFailed => return g.refuse(if (failure.class == .missing) error.UnknownTarget else error.GraphRefused, "\n", failure.chain),
        };
        return Plan.of(g.gpa, s, answer);
    }

    /// Fails with `e`, `message` the `parts` joined by `sep`.
    fn refuse(g: *Graph, e: anyerror, sep: []const u8, parts: []const []const u8) anyerror {
        g.message = try std.mem.join(g.message_arena.allocator(), sep, parts);
        return e;
    }
};

/// One target of a plan.
pub const Target = struct {
    /// `cell//package:name`.
    label: []const u8,
    /// The rule type.
    kind: []const u8,
    /// The labels its `tests` attribute names, in its order.
    tests: []const []const u8,
};

/// One answer of `affected`, held in memory of its own.
pub const Plan = struct {
    gpa: Allocator,
    arena: std.heap.ArenaAllocator,
    trunk: u64,
    rule_files: RuleFiles,
    waves: []const []const Target,
    notes: []const []const u8,

    /// A copy of `answer`, whose texts `s` holds.
    fn of(gpa: Allocator, s: Allocator, answer: affected.Answer) Allocator.Error!*Plan {
        const p = try gpa.create(Plan);
        errdefer gpa.destroy(p);
        p.* = .{ .gpa = gpa, .arena = .init(gpa), .trunk = answer.trunk, .rule_files = answer.rule_files, .waves = &.{}, .notes = &.{} };
        errdefer p.arena.deinit();
        const a = p.arena.allocator();
        const waves = try a.alloc([]const Target, answer.waves.len);
        for (answer.waves, waves) |wave, *out| {
            const targets = try a.alloc(Target, wave.len);
            for (wave, targets) |x, *o| {
                const tests = try a.alloc([]const u8, x.tests.len);
                for (x.tests, tests) |l, *to| to.* = try a.dupe(u8, try l.text(s));
                o.* = .{ .label = try a.dupe(u8, try x.label.text(s)), .kind = try a.dupe(u8, x.kind), .tests = tests };
            }
            out.* = targets;
        }
        const notes = try a.alloc([]const u8, answer.notes.len);
        for (answer.notes, notes) |n, *o| o.* = try a.dupe(u8, n);
        p.waves = waves;
        p.notes = notes;
        return p;
    }

    pub fn close(p: *Plan) void {
        p.arena.deinit();
        p.gpa.destroy(p);
    }

    /// Wave `wave`, or `IndexOutOfRange`.
    pub fn waveAt(p: *const Plan, wave: usize) error{IndexOutOfRange}![]const Target {
        if (wave >= p.waves.len) return error.IndexOutOfRange;
        return p.waves[wave];
    }

    /// Target `index` of wave `wave`, or `IndexOutOfRange`.
    pub fn targetAt(p: *const Plan, wave: usize, index: usize) error{IndexOutOfRange}!*const Target {
        const w = try p.waveAt(wave);
        if (index >= w.len) return error.IndexOutOfRange;
        return &w[index];
    }

    /// Note `index`, or `IndexOutOfRange`.
    pub fn noteAt(p: *const Plan, index: usize) error{IndexOutOfRange}![]const u8 {
        if (index >= p.notes.len) return error.IndexOutOfRange;
        return p.notes[index];
    }
};
