//! The targets an edit affects, in waves, read from a stored build graph, as the C ABI (capi.zig) answers them: a `Graph` is a reader of the
//! build graph tables of one space of a directory store at one trunk (engine/query's stored_graph.zig), and a `Plan` is one answer of
//! engine/query's `affected` (affected.zig), copied into memory of its own so that it outlives the graph it was read from.
//!
//! What a plan holds is the Zig answer as it is: the trunk read, how rule files mark targets (`RuleFiles`, a property of the graph: whether
//! its manifest lists table `loads`), the waves in the order a build takes them (each target with its label, its rule type and its tests),
//! and the notes. An edited rule file (a `.bzl` file) marks the targets of the packages table `loads` names; it is not evaluated, and
//! nothing here reads the repository: a plan does not say whether an edit was a rule file.
//!
//! A graph also gives the predicted key of each of its targets (`predictedKey`), made again from its table `configured` (keys.zig): a plan
//! holds no key, and the key of a target of a plan is asked of the graph the plan was read from, by the label the plan gives.

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const gs = @import("buck2_graph").graph;
const labels = @import("labels");
const query = @import("query");
const graph_use = @import("graph_use");
const tree = @import("tree");
const predicted = @import("keys.zig");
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
    /// The space the graph is of: where an overlay of it is written.
    space: []const u8,
    /// The predicted keys made so far.
    keys: predicted.Keys,
    /// Why the last `plan` or `predictedKey` failed; empty after one that answered. In `message_arena`.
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
            .space = undefined,
            .keys = .init(gpa),
            .message_arena = .init(gpa),
        };
        errdefer g.arena.deinit();
        // The cell's name and the space's, in one allocation.
        const names = try g.arena.allocator().alloc(u8, cell.len + space.len);
        @memcpy(names[0..cell.len], cell);
        @memcpy(names[cell.len..], space);
        const name = names[0..cell.len];
        g.space = names[cell.len..];
        g.cells = .{.{ .name = name, .path = "" }};
        g.aliases = .{.{ .name = name, .cell = name }};
        g.resolver = .{ .root = name, .cells = &g.cells, .aliases = &g.aliases, .ignore = .{} };
        // The refusal's text is not kept: no handle is made to hold it, and its error names it.
        var scratch = std.heap.ArenaAllocator.init(gpa);
        defer scratch.deinit();
        var why: []const u8 = "";
        g.stored = try query.Stored.open(gpa, scratch.allocator(), g.objects.store(), names[cell.len..], at, &g.resolver, &why);
        return g;
    }

    pub fn close(g: *Graph) void {
        g.keys.deinit();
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
        return Plan.of(g.gpa, answer);
    }

    /// The predicted key of the target `target` (`cell//package:name` or `//package:name`; a sub-target names its target), made from the
    /// graph's table `configured` (keys.zig). Failures: `BadPattern`, a `target` that is no target; `UnknownTarget`, one the graph does not
    /// hold; `NoConfiguredNode`, one the graph holds no configured node of, or of a dependency of it, or a graph with no table `configured`;
    /// `GraphRefused`, that table at a version this reader does not read, a read of it that failed, a row that does not decode, or a
    /// dependency cycle. Each sets `message` to why.
    pub fn predictedKey(g: *Graph, target: []const u8) anyerror!predicted.Digest {
        _ = g.message_arena.reset(.retain_capacity);
        g.message = "";
        var scratch = std.heap.ArenaAllocator.init(g.gpa);
        defer scratch.deinit();
        const s = scratch.allocator();
        var lf: labels.Failure = .{};
        const l = g.resolver.label(s, query.command.withoutSub(target), .relative, .{ .cell = g.resolver.root }, &lf) catch |e| switch (e) {
            error.OutOfMemory => return e,
            error.InvalidLabel => return g.refuse(error.BadPattern, "", &.{ "`", target, "` is not a target: ", lf.message }),
        };
        var why: []const u8 = "";
        return g.keys.of(s, &g.stored, l, &why) catch |e| switch (e) {
            error.OutOfMemory => return e,
            else => return g.refuse(e, "", &.{why}),
        };
    }

    /// The graph of the checkout in the directory `repo` (RULES.toml at its root) as a delta on this graph, for the paths `edited` since
    /// this graph's tree (engine/graph_use/overlay.zig, docs/graph-delta.md): only the packages the edits touch are evaluated, in this
    /// process, and the delta's tables and the overlay manifest are written to this graph's store and space, no head moved. Answers the
    /// manifest's digest. Failures: `BadTree`, a directory that cannot be opened or RULES.toml that cannot be read or is refused;
    /// `GraphRefused`, an overlay refused (a graph `graph build` did not write, an edit of RULES.toml, an edited path that is no path, a
    /// read of the graph or of the checkout that failed, a row that does not decode, a write that failed). Each sets `message` to why.
    pub fn overlay(g: *Graph, repo: []const u8, edited: []const []const u8) anyerror!gs.Digest {
        _ = g.message_arena.reset(.retain_capacity);
        g.message = "";
        var scratch = std.heap.ArenaAllocator.init(g.gpa);
        defer scratch.deinit();
        const s = scratch.allocator();
        var dir = std.fs.cwd().openDir(repo, .{ .iterate = true }) catch |e| return g.refuse(error.BadTree, "", &.{ "cannot open the directory ", repo, ": ", @errorName(e) });
        defer dir.close();
        var files = tree.DirTree.init(dir);
        var why: []const u8 = "";
        const o = graph_use.checkout.open(s, .{ .gpa = g.gpa, .repo = files.tree(), .machine = native }, &why) catch |e| switch (e) {
            error.OutOfMemory => return e,
            error.Refused => return g.refuse(error.BadTree, "", &.{why}),
        };
        const made = graph_use.overlay.overlay(s, .{ .produce = o }, &g.stored.reader, g.objects.store(), g.space, edited, &why) catch |e| switch (e) {
            error.OutOfMemory => return e,
            error.Refused => return g.refuse(error.GraphRefused, "", &.{why}),
        };
        return made.digest;
    }

    /// Fails with `e`, `message` the `parts` joined by `sep`.
    fn refuse(g: *Graph, e: anyerror, sep: []const u8, parts: []const []const u8) anyerror {
        g.message = try std.mem.join(g.message_arena.allocator(), sep, parts);
        return e;
    }
};

/// The machine this library was built for, as `host_info()` describes it to the packages an overlay evaluates (the command line's is
/// cli/src/check_load_cmd.zig's `this_machine`).
const native: @FieldType(graph_use.checkout.Inputs, "machine") = .{
    .system = switch (builtin.os.tag) {
        .linux => .linux,
        .macos => .macos,
        .windows => .windows,
        .freebsd => .freebsd,
        else => .unknown,
    },
    .arch = switch (builtin.cpu.arch) {
        .x86_64 => .x86_64,
        .aarch64 => .aarch64,
        .arm => .arm,
        .riscv64 => .riscv64,
        .x86 => .i386,
        .mips => .mips,
        .mips64 => .mips64,
        .powerpc => .powerpc,
        .powerpc64 => .ppc64,
        else => .unknown,
    },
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

/// One answer of `affected`, held in memory of its own: the waves, their targets, the targets' tests and the texts, one allocation each.
pub const Plan = struct {
    gpa: Allocator,
    trunk: u64,
    rule_files: RuleFiles,
    waves: []const []const Target,
    notes: []const []const u8,
    targets: []Target,
    tests: [][]const u8,
    texts: []u8,

    /// A copy of `answer`. A stored graph holds no configurations, so the text of each of its targets is its label's.
    pub fn of(gpa: Allocator, answer: affected.Answer) Allocator.Error!*Plan {
        var targets: usize = 0;
        var tests: usize = 0;
        var bytes: usize = 0;
        for (answer.waves) |wave| {
            for (wave) |x| {
                targets += 1;
                tests += x.tests.len;
                bytes += labelLen(x.label) + x.kind.len;
                for (x.tests) |l| bytes += labelLen(l);
            }
        }
        for (answer.notes) |n| bytes += n.len;
        const p = try gpa.create(Plan);
        errdefer gpa.destroy(p);
        const waves = try gpa.alloc([]const Target, answer.waves.len);
        errdefer gpa.free(waves);
        const notes = try gpa.alloc([]const u8, answer.notes.len);
        errdefer gpa.free(notes);
        p.* = .{
            .gpa = gpa,
            .trunk = answer.trunk,
            .rule_files = answer.rule_files,
            .waves = waves,
            .notes = notes,
            .targets = try gpa.alloc(Target, targets),
            .tests = &.{},
            .texts = &.{},
        };
        errdefer gpa.free(p.targets);
        p.tests = try gpa.alloc([]const u8, tests);
        errdefer gpa.free(p.tests);
        p.texts = try gpa.alloc(u8, bytes);
        var w: Writer = .{ .buf = p.texts };
        var ti: usize = 0;
        var li: usize = 0;
        for (answer.waves, waves) |wave, *out| {
            out.* = p.targets[ti..][0..wave.len];
            for (wave) |x| {
                const first = li;
                for (x.tests) |l| {
                    p.tests[li] = w.label(l);
                    li += 1;
                }
                p.targets[ti] = .{ .label = w.label(x.label), .kind = w.put(x.kind), .tests = p.tests[first..li] };
                ti += 1;
            }
        }
        for (answer.notes, notes) |n, *o| o.* = w.put(n);
        return p;
    }

    pub fn close(p: *Plan) void {
        p.gpa.free(p.texts);
        p.gpa.free(p.tests);
        p.gpa.free(p.targets);
        p.gpa.free(p.notes);
        p.gpa.free(p.waves);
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

/// The length of the text of `id`, a target of a stored graph: `cell//package:name` and one `[s]` per sub-target name.
fn labelLen(id: query.Id) usize {
    std.debug.assert(id.cfg == null);
    const l = id.label;
    var n = l.cell.len + "//".len + l.package.len + ":".len + l.name.len;
    for (l.sub) |x| n += x.len + "[]".len;
    return n;
}

/// Texts written one after another into a buffer of the length they need (`labelLen`, and the length of each other text).
const Writer = struct {
    buf: []u8,
    at: usize = 0,

    fn put(w: *Writer, text: []const u8) []const u8 {
        const out = w.buf[w.at..][0..text.len];
        @memcpy(out, text);
        w.at += text.len;
        return out;
    }

    /// The text of `id`, as `labels.Label.text` writes it.
    fn label(w: *Writer, id: query.Id) []const u8 {
        const start = w.at;
        const l = id.label;
        for ([_][]const u8{ l.cell, "//", l.package, ":", l.name }) |part| _ = w.put(part);
        for (l.sub) |x| {
            for ([_][]const u8{ "[", x, "]" }) |part| _ = w.put(part);
        }
        return w.buf[start..w.at];
    }
};
