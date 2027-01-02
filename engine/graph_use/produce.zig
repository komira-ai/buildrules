//! The graph of a checkout, produced by the engine: every package evaluated with the interpreter, and the rows of the build graph tables
//! (graphstore/docs/build-graph-tables.md) made of what the evaluations gave, by graphstore's one builder of rows (`from_buck2.rows`).
//!
//! The packages are those `buck2 uquery //...` reads (engine/check_corpus's `packages`: the directories of the root cell that hold a build
//! file named `BUCK` and that RULES.toml does not ignore), each evaluated in a graph of engine/config of its own, with the globals of a package
//! whose targets are analysed (engine/check_corpus's `natives`) and Buck2's configuration (`Options.buck2_config`), in an arena freed
//! before the next package is evaluated: every package loads Buck2's prelude afresh, and a checkout's packages held at once do not fit in memory.
//!
//! A package that evaluates gives:
//! - its targets: each one's `targets` row and `attrs` node row (engine/query's `write_graph.nodeOf` over engine/cquery's unconfigured node,
//!   the kinds of its dependencies kept; the row's `srcs` the source files its attributes name, a directory as itself, as graphstore's
//!   producer reads them of Buck2's output: `sourcesOf`) and the package's `attrs` row;
//! - its `validity` row: whether it holds a target of a rule of kind configuration, every call its evaluation made of the tree (its operation,
//!   its path and what it saw) and every edge of its loads, in the order they were made;
//! - its load edges, which make table `loads`.
//! A package that fails to evaluate gives a `validity` row that says so, holding engine/config's message, and nothing else: it has no target, no
//! package row and no load. The run goes on with the others (`Produced.failed` lists them).
//!
//! `files` rows come from the tree (paths.zig). With `Options.configure`, table `configured` is made (configured.zig).
//!
//! Each package's rows are copied out of its arena into the run's, so what a package held (its session, the converted nodes) is freed at once.

const std = @import("std");
const Allocator = std.mem.Allocator;
const labels = @import("labels");
const tree = @import("tree");
const rules_toml = @import("rules_toml");
const rule = @import("rule");
const config = @import("config");
const cquery = @import("cquery");
const query = @import("query");
const check_corpus = @import("check_corpus");
const bg = @import("buck2_graph");
const calls = @import("calls.zig");
const configured = @import("configured.zig");
const paths = @import("paths.zig");
const fb = bg.from_buck2;
const vt = bg.validity;
const table = bg.graph.table;
const write_graph = query.write_graph;

/// The file of the checkout that holds RULES.toml: every package's evaluation depends on it.
pub const rules_file = "RULES.toml";

pub const Configure = configured.Configure;

pub const Options = struct {
    /// The sessions of the packages.
    gpa: Allocator,
    /// RULES.toml, its `build_file_name` the name the build files are read by (`BUCK`, what `buck2 uquery` reads: the caller sets it).
    rules: *const rules_toml.Rules,
    resolver: *const labels.Resolver,
    /// The checkout: RULES.toml at its root.
    repository: tree.Tree,
    /// The tree of each external cell a load may read.
    external: []const tree.loader.Mount = &.{},
    /// The machine `host_info()` describes.
    machine: rule.load_natives.Machine = .{},
    /// Buck2's configuration: the `-c` flags its query was run with.
    buck2_config: []const rule.buck2_config.Setting = &.{},
    /// Whether to make table `configured`, and for which platform and engine; null: the graph has no such table.
    configure: ?Configure = null,
};

/// A package that failed to evaluate: `cell//dir` and engine/config's message.
pub const Failed = struct { package: []const u8, message: []const u8 };

/// A graph, and what it took: `packages` is how many the graph holds (each with a `validity` row), `evaluated` how many of them were evaluated
/// by this run, `reused` how many took their rows from the base graph of a delta, and `failed` the packages that failed to evaluate, in the
/// order of their paths. The graph's rows are in its own arena: the caller frees it (`deinit`); the rest is allocated from the run's arena.
pub const Produced = struct {
    graph: fb.Graph,
    packages: usize,
    evaluated: usize,
    failed: []const Failed,
    reused: usize,
};

/// `Refused`: the checkout cannot be walked, a platform is no platform, two names have one h64, or a path cannot be read; `why` says which.
pub const Error = error{ OutOfMemory, Refused };

/// One package evaluated: the rows it gives, allocated from the run's arena.
pub const Evaluation = struct {
    /// `cell//dir`.
    package: []const u8,
    /// The package's `attrs` row; null for a package that failed.
    row: ?fb.Package,
    nodes: []const fb.Node,
    validity: fb.Validity,
    loads: []const fb.Load,
    /// Whether the package holds a target of a rule of kind configuration.
    configuration: bool,
    /// The message the evaluation failed with; null when it did not.
    failed: ?[]const u8,
};

/// The options of engine/check_corpus's `packages` and `natives` for a run with `o`.
fn corpusOptions(o: Options) check_corpus.evaluate.Options {
    return .{
        .gpa = o.gpa,
        .rules = o.rules,
        .resolver = o.resolver,
        .repository = o.repository,
        .external = o.external,
        .machine = o.machine,
        .buck2_config = o.buck2_config,
    };
}

/// What `configured.rows` reads of a run with `o`.
pub fn repositoryOf(o: Options) configured.Repository {
    return .{ .files = o.repository, .external = o.external, .rules = o.rules, .resolver = o.resolver, .machine = o.machine };
}

/// The rows of the packages a run collects, and what it counts.
pub const Parts = struct {
    nodes: std.ArrayList(fb.Node) = .empty,
    packages: std.ArrayList(fb.Package) = .empty,
    validity: std.ArrayList(fb.Validity) = .empty,
    loads: std.ArrayList(fb.Load) = .empty,
    failed: std.ArrayList(Failed) = .empty,
    evaluated: usize = 0,
    reused: usize = 0,

    /// Adds the rows of `e`, a package this run evaluated.
    pub fn add(p: *Parts, a: Allocator, e: Evaluation) Allocator.Error!void {
        p.evaluated += 1;
        try p.validity.append(a, e.validity);
        if (e.row) |row| {
            try p.packages.append(a, row);
            try p.nodes.appendSlice(a, e.nodes);
            try p.loads.appendSlice(a, e.loads);
        }
        if (e.failed) |message| try p.failed.append(a, .{ .package = e.package, .message = message });
    }

    /// The graph of the rows added, with the `files` rows `reader` gives and the rows of `configured_rows` (null: the graph has none). A refusal
    /// of graphstore's builder (two names with one h64) or of `reader` is `error.Refused`, `why` saying what `problem` says.
    pub fn finish(p: *const Parts, a: Allocator, gpa: Allocator, reader: fb.Paths, problem: *fb.Problem, configured_rows: ?[]const table.Entry, why: *[]const u8) Error!Produced {
        const g = fb.rows(gpa, .{
            .nodes = p.nodes.items,
            .packages = p.packages.items,
            .paths = reader,
            .loads = p.loads.items,
            .validity = p.validity.items,
            .configured = configured_rows,
        }, problem) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            else => {
                why.* = try a.dupe(u8, problem.text());
                return error.Refused;
            },
        };
        return .{ .graph = g, .packages = p.validity.items.len, .evaluated = p.evaluated, .failed = p.failed.items, .reused = p.reused };
    }
};

/// Every package of `o.repository`'s root cell evaluated, and the graph of them. The graph is in memory: `Produced.graph` is the caller's to
/// free. A checkout that cannot be walked, a platform that is no platform and a path that cannot be read are refused, `why` saying which.
pub fn full(a: Allocator, o: Options, why: *[]const u8) Error!Produced {
    const dirs = try check_corpus.evaluate.packages(a, corpusOptions(o), why);
    const globals = try check_corpus.evaluate.natives(a);
    var parts: Parts = .{};
    // The packages that evaluated: the ones `configured` makes rows of.
    var ok: std.ArrayList(labels.CellPath) = .empty;
    for (dirs) |cp| {
        const e = try evaluate(a, o, globals, cp);
        try parts.add(a, e);
        if (e.failed == null) try ok.append(a, cp);
    }
    const rows: ?[]const table.Entry = if (o.configure) |c| try configured.rows(a, o.gpa, repositoryOf(o), ok.items, c, null, why) else null;
    var problem: fb.Problem = .{};
    var reader: paths.Reader = .{ .t = try paths.mounted(a, o.repository, o.external), .problem = &problem };
    return parts.finish(a, o.gpa, reader.paths(), &problem, rows, why);
}

/// The package `cp` evaluated in an arena over `o.gpa`, freed before it returns, and its rows allocated from `a`. A package that fails to
/// evaluate is an evaluation too (`Evaluation.failed`): only memory can run out.
pub fn evaluate(a: Allocator, o: Options, globals: rule.package.Natives, cp: labels.CellPath) Allocator.Error!Evaluation {
    var arena = std.heap.ArenaAllocator.init(o.gpa);
    defer arena.deinit();
    return evaluateIn(arena.allocator(), a, o, globals, cp);
}

/// `evaluate` with the session and whatever the evaluation makes allocated from `pa`: `evaluate` gives it an arena, and a test gives it an
/// allocator that refuses.
pub fn evaluateIn(pa: Allocator, a: Allocator, o: Options, globals: rule.package.Natives, cp: labels.CellPath) Allocator.Error!Evaluation {
    var g = config.Graph.init(pa, .{
        .gpa = o.gpa,
        .rules = o.rules,
        .resolver = o.resolver,
        .repository = o.repository,
        .natives = globals,
        .external = o.external,
        .machine = o.machine,
        .buck2_config = o.buck2_config,
    });
    defer g.deinit();
    const text = try cp.text(a);
    const p = g.package(cp) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Refused => return failure(a, o, cp, text, g.message),
    };
    const converted = try pa.alloc(query.graph.Node, p.nodes.len);
    const nodes = try a.alloc(fb.Node, p.nodes.len);
    var configuration = false;
    for (p.nodes, converted, nodes) |*n, *c, *out| {
        configuration = configuration or n.rule.kind == .configuration;
        c.* = try cquery.unconfigured.convert(pa, p, n);
        var node = try write_graph.nodeOf(pa, c.*, o.resolver, .kept);
        node.target.srcs = try sourcesOf(pa, c.*);
        out.* = try keep(a, node);
    }
    const made = try pa.alloc(vt.Call, p.validity.len);
    for (p.validity, made) |r, *c| c.* = calls.callOf(r);
    const loads = try a.alloc(fb.Load, p.loads.len);
    for (p.loads, loads) |l, *out| out.* = .{ .loader = try a.dupe(u8, l.loader), .loaded = try a.dupe(u8, l.loaded) };
    return .{
        .package = text,
        .row = try write_graph.packageOf(a, .{ .dir = cp, .nodes = converted }),
        .nodes = nodes,
        .validity = try validityRow(a, text, p.build_file, .{ .evaluated = .{ .configuration = configuration, .calls = made, .loads = loads } }),
        .loads = loads,
        .configuration = configuration,
        .failed = null,
    };
}

/// The evaluation of a package that failed with `message`: its `validity` row and nothing else.
fn failure(a: Allocator, o: Options, cp: labels.CellPath, text: []const u8, message: []const u8) Allocator.Error!Evaluation {
    const build_file = try (labels.CellPath{ .cell = cp.cell, .path = try rule.package.join(a, cp.path, @tagName(o.rules.build_file_name)) }).text(a);
    const kept = try a.dupe(u8, message);
    return .{
        .package = text,
        .row = null,
        .nodes = &.{},
        .validity = try validityRow(a, text, build_file, .{ .failed = kept }),
        .loads = &.{},
        .configuration = false,
        .failed = kept,
    };
}

/// The `validity` row of the package `package` (`cell//dir`), its build file `build_file` (`cell//dir/BUCK`) and `outcome`.
fn validityRow(a: Allocator, package: []const u8, build_file: []const u8, outcome: vt.Outcome) Allocator.Error!fb.Validity {
    return .{ .package = package, .value = try vt.encodePackage(a, .{ .package = package, .build_file = build_file, .outcome = outcome }) };
}

/// `n` with every string copied into `a`.
/// The `srcs` of the `targets` row of `n`, in `a`: each string of its attributes (keys of a dict and conditions of a select included) that
/// is a source file of its package as Buck2 prints one (graphstore's `from_buck2.sourcePath`), as graphstore's producer reads them of
/// Buck2's output, so a directory is its own path and not its files (which `inputs`, Buck2's `buck.inputs`, lists); the visibility patterns
/// are not sources. `from_buck2.rows` sorts them and drops repeats.
pub fn sourcesOf(a: Allocator, n: query.graph.Node) Allocator.Error![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    for (n.attrs) |x| {
        if (std.mem.eql(u8, x.name, "visibility") or std.mem.eql(u8, x.name, "within_view")) continue;
        try sourcesIn(a, &out, n.label, x.value);
    }
    return out.items;
}

fn sourcesIn(a: Allocator, out: *std.ArrayList([]const u8), l: labels.Label, v: query.graph.Value) Allocator.Error!void {
    switch (v) {
        .none, .bool, .int => {},
        .string, .text, .select_fail, .select_incompatible => |s| if (fb.sourcePath(l.cell, l.package, s)) |p| try out.append(a, p),
        .list, .tuple, .concat => |xs| for (xs) |x| try sourcesIn(a, out, l, x),
        .dict => |es| for (es) |e| {
            try sourcesIn(a, out, l, e.key);
            try sourcesIn(a, out, l, e.value);
        },
        .select => |sel| {
            for (sel.entries) |e| {
                if (fb.sourcePath(l.cell, l.package, e.key)) |p| try out.append(a, p);
                try sourcesIn(a, out, l, e.value);
            }
            if (sel.default) |d| try sourcesIn(a, out, l, d.*);
        },
    }
}

fn keep(a: Allocator, n: fb.Node) Allocator.Error!fb.Node {
    return .{
        .target = .{
            .label = try a.dupe(u8, n.target.label),
            .kind = try a.dupe(u8, n.target.kind),
            .deps = try copyAll(a, n.target.deps),
            .srcs = try copyAll(a, n.target.srcs),
        },
        .attrs = try a.dupe(u8, n.attrs),
    };
}

fn copyAll(a: Allocator, items: []const []const u8) Allocator.Error![]const []const u8 {
    const out = try a.alloc([]const u8, items.len);
    for (items, out) |s, *o| o.* = try a.dupe(u8, s);
    return out;
}
