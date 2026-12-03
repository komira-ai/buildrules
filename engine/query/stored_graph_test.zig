//! The stored graph (stored_graph.zig): the graph of fixture_test.zig written as the build graph tables to a store in memory
//! (stored_kit_test.zig) and read back through `Stored`.
//!
//! - stored_equals_memory: each query of `queries` answers, in every output format, what it answers over `Memory` on the same packages.
//! - stored_reads_the_trunk_asked: after a delta, the head's trunk answers the new graph, `--trunk 1` and the base's digest the old one.
//! - stored_reads_only_the_store: a query reads the head, manifests and tables of its space and nothing else, and never writes.
//! - stored_owner_needs_the_cell: a file of a cell the resolver does not know has no path in the repository, so no `files` row and no owner.
//! - stored_missing_table_named: a manifest without one of the tables read, or with one at another version, is refused by its name.
//! - stored_open_refusals: no head, no manifest at the trunk asked, a store failure and a missing manifest, each by name.
//! - stored_dep_kinds_unknown: a graph whose nodes do not tell their kinds of dependencies refuses `target_deps()`, `exec_deps()` and
//!   `toolchain_deps()` by name and answers the other dependency functions.
//! - stored_bad_rows_fail_by_table: a row that does not decode, names another target, or holds what is not a label or a file fails the
//!   query with class `graph`, naming the table and the row.
//! - stored_failures_propagate: a store read that fails at each point is a `graph` failure naming the table, and an allocation that fails
//!   at each point, of the query's allocator or of the reader's, is `OutOfMemory`, with nothing leaked.

const std = @import("std");
const labels = @import("labels");
const bg = @import("buck2_graph");
const fx = @import("fixture_test.zig");
const K = @import("stored_kit_test.zig");
const query = @import("query.zig");
const graph = query.graph;
const Allocator = std.mem.Allocator;
const Node = graph.Node;
const gs = bg.graph;
const gt = bg.tables;
const at = bg.attrs;
const fb = bg.from_buck2;
const h64 = gs.table.keys.h64;
const t = std.testing;

/// The queries the stored graph and the graph in memory answer alike: every function and operator, each kind of pattern, files of
/// both cells and of no package, and the failures of missing packages and targets.
const queries = [_][]const u8{
    "//...",
    "//app:",
    "//app:bin",
    "other//...",
    "//empty:",
    "//chain/...",
    "//nopkg:x",
    "//app:nothere",
    "deps(//app:bin)",
    "deps(//app:bin, 1)",
    "deps(//cyc:x)",
    "deps(//odd:up)",
    "rdeps(//..., //lib:c)",
    "rdeps(//..., //lib:c, 1)",
    "rdeps(//lib/... + //app:, //lib:c)",
    "rdeps(//chain/..., //chain:n3, 2)",
    "rdeps(//chain/..., //chain:n3) intersect deps(//chain:n0, 2)",
    "allpaths(//app:test, //lib:c)",
    "somepath(//app:test, //lib:c)",
    "owner(lib/b.c)",
    "owner(app/main.c)",
    "owner(other//pkg/in.txt)",
    "owner(nowhere/x.c)",
    "owner(app)",
    "owner(other//x.txt)",
    "owner(other//)",
    "kind(cxx_library, //...)",
    "filter(lib, //...)",
    "attrfilter(labels, prod, //...)",
    "attrregexfilter(srcs, main, //...)",
    "nattrfilter(linkable, True, //app:)",
    "attrfilter(buck.type, genrule, //...)",
    "attrfilter(buck.oncall, team, //...)",
    "buildfile(//odd:)",
    "inputs(//lib:)",
    "testsof(//app:)",
    "targets_in_buildfile(odd/TARGETS)",
    "deps(//app:bin, 1, target_deps())",
    "deps(//lib:a, 1, exec_deps())",
    "deps(//lib:a, 1, toolchain_deps())",
    "deps(//app:bin, 1, configuration_deps())",
    "//chain/... + //cyc/... - //chain:n0",
};

/// The output formats each query is written in: lines, JSON with every attribute, and dot.
const formats = [_]query.output.Options{
    .{},
    .{ .format = .json, .attributes = &.{query.output.all_attributes} },
    .{ .format = .dot },
};

/// The answer of `q` over `view` written in `out`, or the failure's text (fixture_test.zig `failureText`).
fn answerOver(a: Allocator, view: query.GraphView, q: []const u8, out: query.output.Options) Allocator.Error![]const u8 {
    var f: query.Failure = .{};
    const options: query.Options = .{ .view = view, .resolver = &fx.resolver, .project_root = "/repo" };
    const result = query.evaluate(a, q, options, &f) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.QueryFailed => return fx.failureText(a, f),
    };
    var w: std.Io.Writer.Allocating = .init(a);
    query.output.write(a, &w.writer, result, out, &fx.resolver, &f) catch |err| switch (err) {
        error.OutOfMemory, error.WriteFailed => return error.OutOfMemory,
        error.QueryFailed => return fx.failureText(a, f),
    };
    return w.written();
}

/// A store holding the fixture's graph at trunk 1, frozen.
const Fixture = struct {
    ms: K.MemStore = .{},
    digest: gs.Digest = undefined,

    fn init(f: *Fixture) !void {
        f.digest = try K.write(f.ms.store(), &fx.packages, &fx.resolver, 1, null);
        f.ms.frozen = true;
    }

    fn open(f: *Fixture, a: Allocator, at_: query.stored_graph.At) !query.Stored {
        var why: []const u8 = "";
        return query.Stored.open(t.allocator, a, f.ms.store(), K.space, at_, &fx.resolver, &why);
    }

    fn deinit(f: *Fixture) void {
        f.ms.deinit();
    }
};

test "stored_equals_memory: every query answers alike from the stored tables and from memory, in every format" {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: Fixture = .{};
    defer f.deinit();
    try f.init();
    var s = try f.open(a, .head);
    defer s.deinit();
    try t.expectEqual(@as(u64, 1), s.trunk());
    var answered: usize = 0;
    for (queries) |q| {
        for (formats) |out| {
            const want = try answerOver(a, fx.memory.view(), q, out);
            const got = try answerOver(a, s.view(), q, out);
            t.expectEqualStrings(want, got) catch |err| {
                std.debug.print("query {s}, format {s}\n", .{ q, @tagName(out.format) });
                return err;
            };
            if (!std.mem.startsWith(u8, got, "error ")) answered += 1;
        }
    }
    try t.expect(queries.len >= 30);
    // Most answer: the comparison is not of two failures.
    try t.expect(answered >= queries.len);
}

/// The fixture's packages at trunk 2: `//chain:n2` no longer depends on `//chain:n3`, which is gone, and `//lib:d` is new.
const chain2 = [_]Node{
    fx.chain[0],
    fx.chain[1],
    .{ .label = fx.label("chain", "n2"), .rule_type = "genrule", .buildfile = "BUCK" },
};
const lib2 = fx.lib ++ [_]Node{.{ .label = fx.label("lib", "d"), .rule_type = "cxx_library", .buildfile = "BUCK", .deps = &.{fx.label("lib", "c")} }};
const packages2 = [_]query.memory.Package{
    .{ .dir = .{ .cell = "root", .path = "lib" }, .nodes = &lib2 },
    fx.packages[1],
    .{ .dir = .{ .cell = "root", .path = "chain" }, .nodes = &chain2 },
    fx.packages[3],
    fx.packages[4],
    fx.packages[5],
    fx.packages[6],
    fx.packages[7],
};
const memory2: query.Memory = .{ .packages = &packages2 };

test "stored_reads_the_trunk_asked: after a delta the head answers the new graph, and trunk 1 and the base's digest the old" {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var ms: K.MemStore = .{};
    defer ms.deinit();
    const d1 = try K.write(ms.store(), &fx.packages, &fx.resolver, 1, null);
    const d2 = try K.write(ms.store(), &packages2, &fx.resolver, 2, d1);
    ms.frozen = true;
    var why: []const u8 = "";
    const ats = [_]query.stored_graph.At{ .head, .{ .trunk = 2 }, .{ .manifest = d2 }, .{ .trunk = 1 }, .{ .manifest = d1 } };
    const wants = [_]query.GraphView{ memory2.view(), memory2.view(), memory2.view(), fx.memory.view(), fx.memory.view() };
    for (ats, wants, 0..) |x, want, i| {
        var s = try query.Stored.open(t.allocator, a, ms.store(), K.space, x, &fx.resolver, &why);
        defer s.deinit();
        try t.expectEqual(@as(u64, if (i < 3) 2 else 1), s.trunk());
        for ([_][]const u8{ "deps(//chain:n0)", "//lib:", "rdeps(//lib/..., //lib:c)", "//chain:n3" }) |q| {
            try t.expectEqualStrings(try answerOver(a, want, q, .{}), try answerOver(a, s.view(), q, .{}));
        }
    }
    // The two trunks answer differently: the comparison above is of two graphs.
    var s1 = try query.Stored.open(t.allocator, a, ms.store(), K.space, .{ .trunk = 1 }, &fx.resolver, &why);
    defer s1.deinit();
    var s2 = try query.Stored.open(t.allocator, a, ms.store(), K.space, .head, &fx.resolver, &why);
    defer s2.deinit();
    try t.expectEqualStrings("root//chain:n3\nroot//chain:n2\nroot//chain:n1\nroot//chain:n0\n", try answerOver(a, s1.view(), "deps(//chain:n0)", .{}));
    try t.expectEqualStrings("root//chain:n2\nroot//chain:n1\nroot//chain:n0\n", try answerOver(a, s2.view(), "deps(//chain:n0)", .{}));
}

test "stored_reads_only_the_store: queries read the head, manifests and tables of their space, and never write" {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: Fixture = .{};
    defer f.deinit();
    try f.init();
    f.ms.clearLog();
    var s = try f.open(a, .{ .trunk = 1 });
    defer s.deinit();
    for (queries) |q| _ = try answerOver(a, s.view(), q, .{});
    try t.expect(f.ms.log.items.len > 0);
    for (f.ms.log.items) |k| {
        if (std.mem.startsWith(u8, k, "graph/main/") or std.mem.startsWith(u8, k, "cas/l/")) continue;
        std.debug.print("read {s}\n", .{k});
        return error.ReadOutsideTheGraph;
    }
}

test "stored_owner_needs_the_cell: a file of a cell the resolver does not know has no `files` row, so no owner" {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const far = [_]Node{.{ .label = .{ .cell = "far", .package = "p", .name = "x" }, .rule_type = "genrule", .buildfile = "BUCK", .inputs = &.{.{ .cell = "far", .path = "p/x.txt" }} }};
    const packages = [_]query.memory.Package{.{ .dir = .{ .cell = "far", .path = "p" }, .nodes = &far }};
    const memory: query.Memory = .{ .packages = &packages };
    var ms: K.MemStore = .{};
    defer ms.deinit();
    _ = try K.write(ms.store(), &packages, &fx.resolver, 1, null);
    ms.frozen = true;
    var why: []const u8 = "";
    var s = try query.Stored.open(t.allocator, a, ms.store(), K.space, .head, &fx.resolver, &why);
    defer s.deinit();
    var f: query.Failure = .{};
    const path: labels.CellPath = .{ .cell = "far", .path = "p/x.txt" };
    // In memory the package's target owns the file; the stored graph has no path for it in the repository, so no `files` row.
    try t.expectEqual(@as(usize, 1), (try memory.view().owner(a, path, &f)).len);
    try t.expectEqual(@as(usize, 0), (try s.view().owner(a, path, &f)).len);
    try t.expectEqual(@as(usize, 1), (try s.view().byPattern(a, .{ .package = .{ .cell = "far", .path = "p" } }, &f)).len);
}

/// A manifest of trunk 1 holding the fixture's tables, with `schema`, put in the store (the head does not move); its digest.
fn withSchema(f: *Fixture, schema: []const gs.manifest.SchemaEntry) !gs.Digest {
    var d = try gs.manifest.read(t.allocator, f.ms.store(), K.space, f.digest);
    defer d.deinit();
    var tables: std.ArrayList(gs.manifest.TableRef) = .empty;
    defer tables.deinit(t.allocator);
    for (d.manifest.tables) |tr| {
        if (gs.manifest.schemaVersion(&.{ .trunk = 1, .tables = &.{}, .schema = schema }, tr.name) != null) try tables.append(t.allocator, tr);
    }
    f.ms.frozen = false;
    defer f.ms.frozen = true;
    return gs.manifest.put(t.allocator, f.ms.store(), K.space, &.{ .trunk = 1, .tables = tables.items, .schema = schema });
}

test "stored_missing_table_named: a manifest without a table read, or with one at another version, is refused by the table's name" {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: Fixture = .{};
    defer f.deinit();
    try f.init();
    for (query.stored_graph.tables_read) |name| {
        var schema: std.ArrayList(gs.manifest.SchemaEntry) = .empty;
        for (gt.schema) |e| {
            if (!std.mem.eql(u8, e.table, name)) try schema.append(a, e);
        }
        const d = try withSchema(&f, schema.items);
        var why: []const u8 = "";
        try t.expectError(error.MissingTable, query.Stored.open(t.allocator, a, f.ms.store(), K.space, .{ .manifest = d }, &fx.resolver, &why));
        try t.expectEqualStrings(try std.fmt.allocPrint(a, "the graph of main at trunk 1 has no table `{s}`", .{name}), why);

        try schema.append(a, .{ .table = name, .version = 2 });
        std.mem.sort(gs.manifest.SchemaEntry, schema.items, {}, struct {
            fn less(_: void, x: gs.manifest.SchemaEntry, y: gs.manifest.SchemaEntry) bool {
                return std.mem.lessThan(u8, x.table, y.table);
            }
        }.less);
        const v2 = try withSchema(&f, schema.items);
        try t.expectError(error.TableVersion, query.Stored.open(t.allocator, a, f.ms.store(), K.space, .{ .manifest = v2 }, &fx.resolver, &why));
        try t.expectEqualStrings(try std.fmt.allocPrint(a, "the graph of main at trunk 1 has table `{s}` at version 2, which this reader does not read", .{name}), why);
    }
    // `edges`, which no answer reads, may be missing.
    var no_edges: std.ArrayList(gs.manifest.SchemaEntry) = .empty;
    for (gt.schema) |e| {
        if (!std.mem.eql(u8, e.table, "edges")) try no_edges.append(a, e);
    }
    const d = try withSchema(&f, no_edges.items);
    var s = try f.open(a, .{ .manifest = d });
    defer s.deinit();
    try t.expectEqualStrings("root//lib:a\nroot//lib:b\nroot//lib:c\n", try answerOver(a, s.view(), "//lib:", .{}));
}

test "stored_open_refusals: no head, no manifest at the trunk, a store failure and a missing manifest" {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var why: []const u8 = "";

    var empty: K.MemStore = .{ .frozen = true };
    defer empty.deinit();
    try t.expectError(error.NoHead, query.Stored.open(t.allocator, a, empty.store(), K.space, .head, &fx.resolver, &why));
    try t.expectEqualStrings("main has no head: no graph was written to it", why);
    why = "";
    try t.expectError(error.NoHead, query.Stored.open(t.allocator, a, empty.store(), K.space, .{ .trunk = 1 }, &fx.resolver, &why));
    try t.expectEqualStrings("main has no head: no graph was written to it", why);

    var ms: K.MemStore = .{};
    defer ms.deinit();
    const d1 = try K.write(ms.store(), &fx.packages, &fx.resolver, 1, null);
    _ = try K.write(ms.store(), &packages2, &fx.resolver, 2, d1);
    ms.frozen = true;
    // Above the head, and below the first manifest.
    for ([_]u64{ 3, 0 }) |n| {
        try t.expectError(error.NoTrunk, query.Stored.open(t.allocator, a, ms.store(), K.space, .{ .trunk = n }, &fx.resolver, &why));
        try t.expectEqualStrings(try std.fmt.allocPrint(a, "no manifest of main is at trunk {d} (the head is at trunk 2, and its parents end above or skip it)", .{n}), why);
    }
    // The first read fails: the store's error, as it is.
    ms.fail_at = ms.reads + 1;
    try t.expectError(error.InjectedStoreFailure, query.Stored.open(t.allocator, a, ms.store(), K.space, .head, &fx.resolver, &why));
    // A digest the store holds no manifest for.
    try t.expectError(error.NotFound, query.Stored.open(t.allocator, a, ms.store(), K.space, .{ .manifest = @splat(7) }, &fx.resolver, &why));
}

test "stored_dep_kinds_unknown: a graph without the kinds of dependencies refuses the functions that need them, and answers the others" {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var ms: K.MemStore = .{};
    defer ms.deinit();
    const g = try K.rows(a, &fx.packages, &fx.resolver, .unknown);
    const d = (try fb.writeBase(t.allocator, ms.store(), K.space, 1, &g)).digest;
    ms.frozen = true;
    var why: []const u8 = "";
    var s = try query.Stored.open(t.allocator, a, ms.store(), K.space, .{ .manifest = d }, &fx.resolver, &why);
    defer s.deinit();
    for ([_][]const u8{ "target_deps", "exec_deps", "toolchain_deps" }) |name| {
        const q = try std.fmt.allocPrint(a, "deps(//lib:a, 1, {s}())", .{name});
        const got = try answerOver(a, s.view(), q, .{});
        const says = try std.fmt.allocPrint(a, "query function {s} needs the kinds of the dependencies of root//lib:a, which this graph does not hold", .{name});
        try t.expect(std.mem.startsWith(u8, got, "error unsupported\n"));
        try t.expect(std.mem.indexOf(u8, got, says) != null);
    }
    for ([_][]const u8{ "deps(//app:bin, 1, first_order_deps())", "deps(//app:bin, 1, configuration_deps())", "deps(//app:bin)" }) |q| {
        try t.expectEqualStrings(try answerOver(a, fx.memory.view(), q, .{}), try answerOver(a, s.view(), q, .{}));
    }
}

/// `g` with the row of `key` in table `id` given `value` (added in key order when there is none), or taken out when `value` is null.
fn withRow(a: Allocator, g: fb.Graph, id: gt.Id, key: []const u8, value: ?[]const u8) !fb.Graph {
    var out = g;
    var list: std.ArrayList(gs.table.Entry) = .empty;
    var placed = false;
    for (g.rows[@intFromEnum(id)]) |e| {
        switch (std.mem.order(u8, e.key, key)) {
            .lt => try list.append(a, e),
            .eq => {
                if (value) |v| try list.append(a, .{ .key = e.key, .value = v });
                placed = true;
            },
            .gt => {
                if (!placed) if (value) |v| try list.append(a, .{ .key = key, .value = v });
                placed = true;
                try list.append(a, e);
            },
        }
    }
    if (!placed) if (value) |v| try list.append(a, .{ .key = key, .value = v });
    out.rows[@intFromEnum(id)] = list.items;
    return out;
}

fn nodeKey(a: Allocator, label: []const u8) ![]const u8 {
    return a.dupe(u8, &at.key(at.node_row, h64(label)));
}

fn packageKey(a: Allocator, dir: []const u8) ![]const u8 {
    return a.dupe(u8, &at.key(at.package_row, h64(dir)));
}

test "stored_bad_rows_fail_by_table: a row that does not decode, names another target, or holds what is not a label or a file" {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const g = try K.rows(a, &fx.packages, &fx.resolver, .kept);
    const b_row = for (g.rows[@intFromEnum(gt.Id.attrs)]) |e| {
        if (std.mem.eql(u8, e.key, try nodeKey(a, "root//lib:b"))) break e.value;
    } else unreachable;
    const bad_label = try at.encodeNode(a, .{ .label = "root//lib:a", .buildfile = "BUCK", .deps = &.{"nolabel"} });
    const bad_input = try at.encodeNode(a, .{ .label = "root//lib:a", .buildfile = "BUCK", .inputs = &.{"nocell"} });
    const lib_a = h64("root//lib:a");
    const b_c = h64("lib/b.c");
    const c_rev = gt.edgeKey(gt.edge_dep, h64("root//lib:c"), h64("root//lib:a"));
    const Case = struct { id: gt.Id, key: []const u8, value: ?[]const u8, q: []const u8, says: []const u8 };
    const cases = [_]Case{
        .{ .id = .attrs, .key = try nodeKey(a, "root//lib:a"), .value = "\x01", .q = "//lib:a", .says = "the row of `root//lib:a` in table `attrs` does not decode: UnknownRowVersion" },
        .{ .id = .attrs, .key = try nodeKey(a, "root//lib:a"), .value = b_row, .q = "//lib:a", .says = "the row of `root//lib:a` in table `attrs` is the row of `root//lib:b`" },
        .{ .id = .attrs, .key = try nodeKey(a, "root//lib:a"), .value = bad_label, .q = "//lib:a", .says = "`nolabel` in the graph is not a label" },
        .{ .id = .attrs, .key = try nodeKey(a, "root//lib:a"), .value = bad_input, .q = "//lib:a", .says = "`nocell` in the graph is not a file of a cell" },
        .{ .id = .targets, .key = &lib_a, .value = null, .q = "//lib:a", .says = "table `targets` has no row for `root//lib:a`, which table `attrs` holds" },
        .{ .id = .targets, .key = &lib_a, .value = "\x00\x05", .q = "//lib:a", .says = "the row of `root//lib:a` in table `targets` does not decode: BadRow" },
        .{ .id = .edges_rev, .key = &c_rev, .value = "\x00", .q = "rdeps(//lib/..., //lib:c)", .says = "the row of `root//lib:c` in table `edges_rev` does not decode: BadRow" },
        .{ .id = .edges_rev, .key = &c_rev, .value = "\x00\x07nolabel", .q = "rdeps(//lib/..., //lib:c)", .says = "`nolabel` in the graph is not a label" },
        .{ .id = .files, .key = &b_c, .value = "\x00\x01", .q = "owner(lib/b.c)", .says = "the row of `lib/b.c` in table `files` does not decode: BadRow" },
        .{ .id = .attrs, .key = try packageKey(a, "root//lib"), .value = "\x00\x09", .q = "//lib:", .says = "the row of `root//lib` in table `attrs` does not decode: BadRow" },
        .{ .id = .attrs, .key = try packageKey(a, "root//lib"), .value = "\x00\x09", .q = "//...", .says = "the row of `a package row` in table `attrs` does not decode: BadRow" },
    };
    for (cases) |c| {
        var ms: K.MemStore = .{};
        defer ms.deinit();
        const bad = try withRow(a, g, c.id, c.key, c.value);
        const d = (try fb.writeBase(t.allocator, ms.store(), K.space, 1, &bad)).digest;
        ms.frozen = true;
        var why: []const u8 = "";
        var s = try query.Stored.open(t.allocator, a, ms.store(), K.space, .{ .manifest = d }, &fx.resolver, &why);
        defer s.deinit();
        const got = try answerOver(a, s.view(), c.q, .{});
        t.expect(std.mem.startsWith(u8, got, "error graph\n") and std.mem.indexOf(u8, got, c.says) != null) catch |err| {
            std.debug.print("query {s}: {s}\n", .{ c.q, got });
            return err;
        };
    }
}

/// The queries the failure sweeps run: every read the view makes (a node, its package, a scan of `edges_rev`, a `files` row, a scan of
/// the package rows).
const sweep = [_][]const u8{ "//app:nothere", "rdeps(//lib/..., //lib:c)", "rdeps(//chain/..., //chain:n3)", "owner(lib/b.c)", "//...", "//nopkg:" };

test "stored_failures_propagate: a store read failing at each point is a graph failure naming the table" {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: Fixture = .{};
    defer f.deinit();
    try f.init();
    var k: usize = 1;
    while (true) : (k += 1) {
        f.ms.reads = 0;
        f.ms.fail_at = k;
        var s = f.open(a, .head) catch |err| {
            try t.expectEqual(error.InjectedStoreFailure, err);
            continue;
        };
        defer s.deinit();
        var failed = false;
        for (sweep) |q| {
            const got = try answerOver(a, s.view(), q, .{});
            if (std.mem.indexOf(u8, got, "InjectedStoreFailure") == null) continue;
            try t.expect(std.mem.startsWith(u8, got, "error graph\n"));
            try t.expect(std.mem.indexOf(u8, got, "cannot read table `") != null);
            failed = true;
        }
        // Every read was made before the k-th: nothing more to fail.
        if (f.ms.reads < k) break;
        try t.expect(failed);
    }
    try t.expect(k > 3);
}

test "stored_failures_propagate: an allocation failing at each point, of the query's allocator or of the reader's, is OutOfMemory" {
    var f: Fixture = .{};
    defer f.deinit();
    try f.init();
    for ([_]bool{ false, true }) |reader| {
        var i: usize = 0;
        while (true) : (i += 1) {
            var inner: std.heap.ArenaAllocator = .init(t.allocator);
            defer inner.deinit();
            var failing = std.testing.FailingAllocator.init(if (reader) t.allocator else inner.allocator(), .{ .fail_index = i, .resize_fail_index = 0 });
            const gpa = if (reader) failing.allocator() else t.allocator;
            const a = if (reader) inner.allocator() else failing.allocator();
            if (runSweep(gpa, a, &f)) |_| break else |err| try t.expectEqual(error.OutOfMemory, err);
        }
        try t.expect(i > 3);
    }
}

fn runSweep(gpa: Allocator, a: Allocator, f: *Fixture) !void {
    var why: []const u8 = "";
    var s = try query.Stored.open(gpa, a, f.ms.store(), K.space, .{ .trunk = 1 }, &fx.resolver, &why);
    defer s.deinit();
    for (sweep) |q| {
        for (formats[0..2]) |out| _ = try answerOver(a, s.view(), q, out);
    }
    // A node with every shape of value.
    _ = try answerOver(a, s.view(), "//app:bin + //odd:odd", formats[1]);
}
