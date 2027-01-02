//! What the tests of the affected-targets calls share: the graph of engine/query's affected_test.zig, written as the build graph tables of
//! space `main` into a directory store in a scratch directory, with or without table `loads`; and each answer written as text, one way from
//! the C ABI's calls and one way from engine/query's `affected`, so that a test compares the two.
//!
//! The graph, of cell `root`:
//!
//! - `lib` (BUCK): `base` (input lib/base.c); `util` (deps `base`, input lib/util.c, tests `//lib:util_test`); `util_test` (deps `util`).
//! - `app` (BUCK): `bin` (deps `//lib:util` twice and `//lib:base`, which skips a wave; input app/main.c; tests `//app:bin_test`) and
//!   `bin_test` (deps `bin`).
//! - `tool` (BUCK): `gen` (input tool/gen.sh). `rules` (BUCK): `defs_export` (export_file, input rules/defs.bzl).
//! - `deep` (BUCK): `d` (input deep/sub/data.txt). `cyc` (TARGETS): `x` -> `y` -> `x`, a cycle; `x` has input cyc/x.txt.
//! - `empty` (no targets).
//!
//! Its table `loads` (loaded <- loaders): rules/inner.bzl <- rules/defs.bzl, rules/extra.bzl, tool/BUCK; rules/extra.bzl <- rules/defs.bzl,
//! app/BUCK; rules/defs.bzl <- app/BUCK, lib/BUCK, gone/BUCK (a build file of no package of the graph). rules/orphan.bzl is loaded by nothing.

const std = @import("std");
const labels = @import("labels");
const bg = @import("buck2_graph");
const query = @import("query");
const capi = @import("capi.zig");
const affected = query.affected;
const Allocator = std.mem.Allocator;
const Label = labels.Label;
const Node = query.graph.Node;
const gs = bg.graph;
const gt = bg.tables;
const h64 = gs.table.keys.h64;
const t = std.testing;

pub const space = "main";
pub const cell = "root";

fn l(comptime pkg: []const u8, comptime name: []const u8) Label {
    return .{ .cell = cell, .package = pkg, .name = name };
}

fn lid(comptime pkg: []const u8, comptime name: []const u8) query.Id {
    return .{ .label = l(pkg, name) };
}

fn src(comptime path: []const u8) labels.CellPath {
    return .{ .cell = cell, .path = path };
}

const lib = [_]Node{
    .{ .label = l("lib", "base"), .rule_type = "cxx_library", .buildfile = "BUCK", .inputs = &.{src("lib/base.c")} },
    .{ .label = l("lib", "util"), .rule_type = "cxx_library", .buildfile = "BUCK", .deps = &.{lid("lib", "base")}, .tests = &.{lid("lib", "util_test")}, .inputs = &.{src("lib/util.c")} },
    .{ .label = l("lib", "util_test"), .rule_type = "cxx_test", .buildfile = "BUCK", .deps = &.{lid("lib", "util")} },
};

const app = [_]Node{
    .{
        .label = l("app", "bin"),
        .rule_type = "cxx_binary",
        .buildfile = "BUCK",
        .deps = &.{ lid("lib", "util"), lid("lib", "base"), lid("lib", "util") },
        .tests = &.{lid("app", "bin_test")},
        .inputs = &.{src("app/main.c")},
    },
    .{ .label = l("app", "bin_test"), .rule_type = "cxx_test", .buildfile = "BUCK", .deps = &.{lid("app", "bin")} },
};

const tool = [_]Node{.{ .label = l("tool", "gen"), .rule_type = "genrule", .buildfile = "BUCK", .inputs = &.{src("tool/gen.sh")} }};
const rules = [_]Node{.{ .label = l("rules", "defs_export"), .rule_type = "export_file", .buildfile = "BUCK", .inputs = &.{src("rules/defs.bzl")} }};
const deep = [_]Node{.{ .label = l("deep", "d"), .rule_type = "filegroup", .buildfile = "BUCK", .inputs = &.{src("deep/sub/data.txt")} }};
const cyc = [_]Node{
    .{ .label = l("cyc", "x"), .rule_type = "genrule", .buildfile = "TARGETS", .deps = &.{lid("cyc", "y")}, .inputs = &.{src("cyc/x.txt")} },
    .{ .label = l("cyc", "y"), .rule_type = "genrule", .buildfile = "TARGETS", .deps = &.{lid("cyc", "x")} },
};

pub const packages = [_]query.memory.Package{
    .{ .dir = src("lib"), .nodes = &lib },
    .{ .dir = src("app"), .nodes = &app },
    .{ .dir = src("tool"), .nodes = &tool },
    .{ .dir = src("rules"), .nodes = &rules },
    .{ .dir = src("deep"), .nodes = &deep },
    .{ .dir = src("cyc"), .nodes = &cyc },
    .{ .dir = src("empty") },
};

/// A row of table `loads`: `loader` loads the rule file `loaded`, each `cell//path`.
const Load = struct { loaded: []const u8, loader: []const u8 };

const loads = [_]Load{
    .{ .loaded = "root//rules/inner.bzl", .loader = "root//rules/defs.bzl" },
    .{ .loaded = "root//rules/inner.bzl", .loader = "root//rules/extra.bzl" },
    .{ .loaded = "root//rules/inner.bzl", .loader = "root//tool/BUCK" },
    .{ .loaded = "root//rules/extra.bzl", .loader = "root//rules/defs.bzl" },
    .{ .loaded = "root//rules/extra.bzl", .loader = "root//app/BUCK" },
    .{ .loaded = "root//rules/defs.bzl", .loader = "root//app/BUCK" },
    .{ .loaded = "root//rules/defs.bzl", .loader = "root//lib/BUCK" },
    .{ .loaded = "root//rules/defs.bzl", .loader = "root//gone/BUCK" },
};

/// The resolver the library reads the graph with: one cell, at the root of the repository.
pub const resolver: labels.Resolver = .{
    .root = cell,
    .cells = &.{.{ .name = cell, .path = "" }},
    .aliases = &.{.{ .name = cell, .cell = cell }},
    .ignore = .{},
};

/// What a graph is written with.
pub const Shape = struct {
    /// The version table `loads` is listed at, or null for a graph that records no loads.
    loads: ?u32 = 1,
    /// Whether table `targets` is listed: a graph without it is refused.
    targets: bool = true,
    /// The version table `attrs` is listed at: a graph with it at another than 1 is refused.
    attrs: u32 = 1,
    /// Table `configured`, listed at `version` with `rows` (sorted by key), or null for a graph that records no configured target.
    configured: ?Configured = null,

    pub const Configured = struct { version: u32 = 1, rows: []const gs.table.Entry = &.{} };
};

/// A directory store in a scratch directory, holding the graph of this file as trunk 1 of `main`, and trunk 2 (a manifest of the same
/// tables, whose parent is trunk 1's) when it is asked for.
pub const Store = struct {
    tmp: t.TmpDir,
    /// The absolute path of the store.
    path: []u8,
    /// The digest of each trunk's manifest, from 1.
    manifests: [2]gs.Digest = undefined,

    pub fn init(s: *Store, shape: Shape) !void {
        s.tmp = t.tmpDir(.{});
        errdefer s.tmp.cleanup();
        s.path = try s.tmp.dir.realpathAlloc(t.allocator, ".");
        errdefer t.allocator.free(s.path);
        var objects = gs.DirStore.init(t.allocator, s.tmp.dir);
        s.manifests[0] = try populate(objects.store(), shape);
    }

    /// Writes trunk 2, after trunk 1: its tables and schema, table `loads` included when trunk 1 lists it.
    pub fn second(s: *Store) !void {
        var objects = gs.DirStore.init(t.allocator, s.tmp.dir);
        const store = objects.store();
        var first = try gs.manifest.read(t.allocator, store, space, s.manifests[0]);
        defer first.deinit();
        const m: gs.Manifest = .{ .trunk = 2, .parent_trunk = 1, .parent_manifest = s.manifests[0], .tables = first.manifest.tables, .schema = first.manifest.schema };
        s.manifests[1] = try gs.manifest.put(t.allocator, store, space, &m);
        _ = try gs.head.advance(t.allocator, store, space, .{ .trunk = 2, .manifest = s.manifests[1] });
    }

    /// Removes every layer of the store: a graph opened before reads none of its tables.
    pub fn dropLayers(s: *Store) !void {
        try s.tmp.dir.deleteTree("cas/l");
    }

    pub fn deinit(s: *Store) void {
        t.allocator.free(s.path);
        s.tmp.cleanup();
    }
};

fn lessEntry(_: void, x: gs.table.Entry, y: gs.table.Entry) bool {
    return std.mem.lessThan(u8, x.key, y.key);
}

/// Writes `rows` (sorted, at least one) as a base table of `name` and answers its reference.
fn putTable(a: Allocator, store: gs.ObjectStore, name: []const u8, rows: []const gs.table.Entry) !gs.manifest.TableRef {
    var aw: std.Io.Writer.Allocating = .init(a);
    var w = gs.table.TableWriter.init(a, &aw.writer, .{});
    for (rows) |e| try w.add(e.key, e.value);
    try w.finish();
    const bytes = aw.written();
    const d = gs.object_store.tagOf(bytes);
    const key = try std.fmt.allocPrint(a, "cas/l/{x}", .{d[0..]});
    try store.put_create_only(key, bytes);
    return .{ .name = name, .level = 1, .key = key, .sha256 = d, .size = bytes.len, .first_key = rows[0].key, .last_key = rows[rows.len - 1].key, .kind = .base };
}

/// Stores the graph of this file as trunk 1 of `main`, as Buck2's uquery producer writes it, in the shape asked for, and answers the digest
/// of its manifest.
fn populate(store: gs.ObjectStore, shape: Shape) !gs.Digest {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var g = try query.write_graph.rows(t.allocator, a, &packages, &resolver, .unknown);
    defer g.deinit();
    var refs: std.ArrayList(gs.manifest.TableRef) = .empty;
    var schema: std.ArrayList(gs.manifest.SchemaEntry) = .empty;
    for (gt.names, g.rows, gt.schema) |name, rows, entry| {
        if (!shape.targets and std.mem.eql(u8, name, "targets")) continue;
        try schema.append(a, if (std.mem.eql(u8, name, "attrs")) .{ .table = name, .version = shape.attrs } else entry);
        if (rows.len > 0) try refs.append(a, try putTable(a, store, name, rows));
    }
    if (shape.configured) |c| {
        // `configured` sorts after `attrs`, the first.
        try schema.insert(a, 1, .{ .table = "configured", .version = c.version });
        if (c.rows.len > 0) try refs.append(a, try putTable(a, store, "configured", c.rows));
    }
    if (shape.loads) |v| {
        // `loads` sorts between `files` and `targets`, the last.
        try schema.insert(a, schema.items.len - @intFromBool(shape.targets), .{ .table = "loads", .version = v });
        var rows: std.ArrayList(gs.table.Entry) = .empty;
        for (loads) |x| {
            const key = gt.edgeKey(gt.edge_load, h64(x.loaded), h64(x.loader));
            try rows.append(a, .{ .key = try a.dupe(u8, &key), .value = try gt.encodeEdge(a, x.loader) });
        }
        std.mem.sort(gs.table.Entry, rows.items, {}, lessEntry);
        try refs.append(a, try putTable(a, store, "loads", rows.items));
    }
    const m: gs.Manifest = .{ .trunk = 1, .tables = refs.items, .schema = schema.items };
    const d = try gs.manifest.put(t.allocator, store, space, &m);
    _ = try gs.head.advance(t.allocator, store, space, .{ .trunk = 1, .manifest = d });
    return d;
}

/// An edit and the target to build, as a test passes them.
pub const Ask = struct {
    edits: []const affected.Edit,
    needed_for: ?[]const u8 = null,
};

/// The text of an answer, as both ways below write it: `trunk N`, `rule files: loads|unrecorded`, one line for each target, wave by
/// wave (the wave, the target, its rule type and its tests, as engine/query's `writeLines`), then `note: ` and each note.
fn writeHead(w: *std.Io.Writer, trunk: u64, rule_files: affected.RuleFiles) !void {
    try w.print("trunk {d}\nrule files: {s}\n", .{ trunk, @tagName(rule_files) });
}

/// The answer of engine/query's `affected` for `ask` on the graph of `main` in the store at `path`, at its head, as text.
pub fn zigAnswer(a: Allocator, path: []const u8, ask: Ask) ![]const u8 {
    var dir = try std.fs.cwd().openDir(path, .{});
    defer dir.close();
    var objects = gs.DirStore.init(t.allocator, dir);
    var why: []const u8 = "";
    var s = try query.Stored.open(t.allocator, a, objects.store(), space, .head, &resolver, &why);
    defer s.deinit();
    var target: ?Label = null;
    if (ask.needed_for) |x| {
        var lf: labels.Failure = .{};
        target = try resolver.label(a, x, .relative, .{ .cell = cell }, &lf);
    }
    var failure: query.Failure = .{};
    const answer = try affected.affected(a, &s, ask.edits, target, &failure);
    var out: std.Io.Writer.Allocating = .init(a);
    try writeHead(&out.writer, answer.trunk, answer.rule_files);
    try affected.writeLines(a, &out.writer, answer);
    for (answer.notes) |n| try out.writer.print("note: {s}\n", .{n});
    return out.written();
}

fn expectOk(got: i32) !void {
    if (got != 0) std.debug.print("the last error is {s}\n", .{capi.lastError()});
    try t.expectEqual(@as(i32, 0), got);
}

/// The plan `ask` makes on the graph `graph` of `api`, through the C ABI's calls: a handle the caller closes.
pub fn planOf(api: *capi.Api, graph: u64, ask: Ask) !u64 {
    const a = std.heap.page_allocator;
    const paths = try a.alloc(?[*]const u8, ask.edits.len);
    defer a.free(paths);
    const lens = try a.alloc(usize, ask.edits.len);
    defer a.free(lens);
    const present = try a.alloc(u8, ask.edits.len);
    defer a.free(present);
    for (ask.edits, paths, lens, present) |e, *p, *n, *x| {
        p.* = e.path.ptr;
        n.* = e.path.len;
        x.* = @intFromBool(e.present);
    }
    const target = ask.needed_for orelse "";
    var plan: u64 = 0;
    try expectOk(api.affected(graph, .{ .count = ask.edits.len, .paths = paths.ptr, .path_lens = lens.ptr, .present = present.ptr }, target.ptr, target.len, &plan));
    return plan;
}

/// The text of the plan `plan`, read through the C ABI's accessors alone.
pub fn planText(a: Allocator, api: *capi.Api, plan: u64) ![]const u8 {
    var out: std.Io.Writer.Allocating = .init(a);
    const w = &out.writer;
    var trunk: u64 = 0;
    try expectOk(api.planTrunk(plan, &trunk));
    var rule_files: u32 = 0;
    try expectOk(api.planRuleFiles(plan, &rule_files));
    try writeHead(w, trunk, switch (std.enums.fromInt(capi.RuleFiles, rule_files).?) {
        .loads => .loads,
        .unrecorded => .unrecorded,
    });
    var waves: usize = 0;
    try expectOk(api.planWaveCount(plan, &waves));
    for (0..waves) |k| {
        var size: usize = 0;
        try expectOk(api.planWaveSize(plan, k, &size));
        try t.expect(size > 0);
        for (0..size) |i| {
            var label: ?[*]const u8 = null;
            var label_len: usize = 0;
            var kind: ?[*]const u8 = null;
            var kind_len: usize = 0;
            var tests: usize = 0;
            try expectOk(api.planTarget(plan, k, i, .{ .label = &label, .label_len = &label_len, .kind = &kind, .kind_len = &kind_len, .tests = &tests }));
            try w.print("{d} {s} {s}", .{ k, label.?[0..label_len], kind.?[0..kind_len] });
            for (0..tests) |j| {
                var test_label: ?[*]const u8 = null;
                var test_len: usize = 0;
                try expectOk(api.planTest(plan, k, i, j, &test_label, &test_len));
                try w.print(" {s}", .{test_label.?[0..test_len]});
            }
            try w.writeAll("\n");
        }
    }
    var notes: usize = 0;
    try expectOk(api.planNoteCount(plan, &notes));
    for (0..notes) |i| {
        var text: ?[*]const u8 = null;
        var len: usize = 0;
        try expectOk(api.planNote(plan, i, &text, &len));
        try w.print("note: {s}\n", .{text.?[0..len]});
    }
    return out.written();
}

/// The text of the answer for `ask` on `graph`, through the C ABI's calls: a plan made, read and closed.
pub fn cAnswer(a: Allocator, api: *capi.Api, graph: u64, ask: Ask) ![]const u8 {
    const plan = try planOf(api, graph, ask);
    defer _ = api.close(plan);
    return planText(a, api, plan);
}

/// A graph handle of `api` over the store at `path`, at its head.
pub fn openHead(api: *capi.Api, path: []const u8) !u64 {
    var g: u64 = 0;
    try expectOk(api.graphOpen(capi.abi_version, where(path), .head, &g));
    return g;
}

/// The store at `path`, space `main`, cell `root`.
pub fn where(path: []const u8) capi.Api.Where {
    return .{ .store = path.ptr, .store_len = path.len, .space = space, .space_len = space.len, .cell = cell, .cell_len = cell.len };
}
