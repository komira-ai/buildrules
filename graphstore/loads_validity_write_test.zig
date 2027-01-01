//! loads_and_validity_listed_in_base_and_delta: a graph that carries the rows of table `loads` or `validity` (from_buck2.zig's `Graph.loads` and
//! `Graph.validity`) is written with the table at version 1 in its schema, in its sorted place among the others, as a base and as a delta; one
//! that carries none is written as before. A delta on a base that does not list a table holds each row as new; one with no rows of it on a
//! base that does tombstones each of the base's; a base that lists one at another version is refused (`BaseSchema`). `rows` makes each edge of
//! `loads` once, refuses a package given two `validity` rows (`DuplicateRow`) and two names with one h64, a loaded file, a loader or a package
//! (`HashCollision`), naming both. Each allocation of the writes, refused in turn, is `OutOfMemory`.
const std = @import("std");
const Allocator = std.mem.Allocator;
const mf = @import("manifest.zig");
const fb = @import("from_buck2.zig");
const gt = @import("graph_tables.zig");
const at = @import("attrs_table.zig");
const ct = @import("configured_table.zig");
const vt = @import("validity_table.zig");
const table = @import("table.zig");
const keys = @import("keys.zig");
const R = @import("reader.zig");
const os = @import("object_store.zig");
const G = @import("graph_testkit.zig");
const B = @import("buck2_testkit.zig");
const t = std.testing;

fn lessEntry(_: void, x: table.Entry, y: table.Entry) bool {
    return std.mem.lessThan(u8, x.key, y.key);
}

/// The rows of `loads` for `pairs` (the file loaded, the file that loads it), sorted by key, in `a`.
fn loadRows(a: Allocator, pairs: []const [2][]const u8) ![]const table.Entry {
    var out: std.ArrayList(table.Entry) = .empty;
    for (pairs) |p| {
        const key = gt.edgeKey(gt.edge_load, keys.h64(p[0]), keys.h64(p[1]));
        try out.append(a, .{ .key = try a.dupe(u8, &key), .value = try gt.encodeEdge(a, p[1]) });
    }
    std.mem.sort(table.Entry, out.items, {}, lessEntry);
    return out.items;
}

/// The rows of `validity` for the packages `names`, sorted by key, in `a`: an evaluated package whose one call saw a digest of 1, and of 2 for
/// the package `changed`.
fn validityRows(a: Allocator, names: []const []const u8, changed: ?[]const u8) ![]const table.Entry {
    var out: std.ArrayList(table.Entry) = .empty;
    for (names) |n| {
        const seen: u8 = if (changed != null and std.mem.eql(u8, changed.?, n)) 2 else 1;
        const call = vt.Call{ .op = .read, .path = n, .seen = .{ .digest = @splat(seen) } };
        const value = try vt.encodePackage(a, .{ .package = n, .build_file = n, .outcome = .{ .evaluated = .{ .configuration = false, .calls = &.{call}, .loads = &.{} } } });
        try out.append(a, .{ .key = try a.dupe(u8, &vt.key(keys.h64(n))), .value = value });
    }
    std.mem.sort(table.Entry, out.items, {}, lessEntry);
    return out.items;
}

/// The schema of the manifest `d`, as `name:version` joined by spaces.
fn schemaText(a: Allocator, store: os.ObjectStore, d: mf.Digest) ![]const u8 {
    var m = try mf.read(t.allocator, store, B.space, d);
    defer m.deinit();
    var out: std.ArrayList(u8) = .empty;
    for (m.manifest.schema, 0..) |s, i| try out.print(a, "{s}{s}:{d}", .{ if (i == 0) "" else " ", s.table, s.version });
    return out.items;
}

/// The names of the tables a manifest lists a table of, joined by spaces.
fn tableNames(a: Allocator, store: os.ObjectStore, d: mf.Digest) ![]const u8 {
    var m = try mf.read(t.allocator, store, B.space, d);
    defer m.deinit();
    var out: std.ArrayList(u8) = .empty;
    for (m.manifest.tables) |tr| try out.print(a, "{s} ", .{tr.name});
    return out.items;
}

/// The files that load `loaded`, as a reader of the manifest `d` reads them: one scan over the prefix of the file loaded, the loaders sorted,
/// each followed by a space.
fn loadersOf(a: Allocator, store: os.ObjectStore, d: mf.Digest, loaded: []const u8) ![]const u8 {
    var r = try R.GraphReader.open(t.allocator, store, B.space, .{ .manifest = d });
    defer r.deinit();
    const prefix = gt.edgePrefix(gt.edge_load, keys.h64(loaded));
    var end: [gt.edge_prefix_len]u8 = undefined;
    var s = try r.scan(gt.loads_name, &prefix, gt.prefixEnd(&end, &prefix));
    defer s.deinit();
    var found: std.ArrayList([]const u8) = .empty;
    while (try s.next()) |e| try found.append(a, try a.dupe(u8, try gt.decodeEdge(e.value)));
    std.mem.sort([]const u8, found.items, {}, struct {
        fn less(_: void, x: []const u8, y: []const u8) bool {
            return std.mem.lessThan(u8, x, y);
        }
    }.less);
    var out: std.ArrayList(u8) = .empty;
    for (found.items) |l| try out.print(a, "{s} ", .{l});
    return out.items;
}

/// The digest byte the one call of `package`'s validity row saw at the manifest `d`, or null when the manifest holds no row of it.
fn seenOf(a: Allocator, store: os.ObjectStore, d: mf.Digest, package: []const u8) !?u8 {
    var r = try R.GraphReader.open(t.allocator, store, B.space, .{ .manifest = d });
    defer r.deinit();
    const v = (try r.get(vt.name, &vt.key(keys.h64(package)))) orelse return null;
    const p = try vt.decodePackage(a, v);
    return p.outcome.evaluated.calls[0].seen.digest[0];
}

const five = "attrs:1 edges:1 edges_rev:1 files:1 targets:1";
const loads_only = "attrs:1 edges:1 edges_rev:1 files:1 loads:1 targets:1";
const validity_only = "attrs:1 edges:1 edges_rev:1 files:1 targets:1 validity:1";
const both = "attrs:1 edges:1 edges_rev:1 files:1 loads:1 targets:1 validity:1";
const all_three = "attrs:1 configured:1 edges:1 edges_rev:1 files:1 loads:1 targets:1 validity:1";

const l1 = [_][2][]const u8{
    .{ "c//d.bzl", "c//p/BUCK" },
    .{ "c//d.bzl", "c//q/BUCK" },
    .{ "c//e.bzl", "c//d.bzl" },
};

test "loads_and_validity_listed_in_base_and_delta: a base lists each table it carries in its sorted place and writes its rows; a graph without them is written as before" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var x = try B.Tmp.init(1);
    defer x.deinit();
    var g = try B.build(t.allocator, B.subset, x.repo);
    defer g.deinit();

    var plain: G.MemStore = .{};
    defer plain.deinit();
    const p = try fb.writeBase(t.allocator, plain.store(), B.space, 1, &g);
    try t.expectEqual(fb.Count{}, p.loads);
    try t.expectEqual(fb.Count{}, p.validity);
    try t.expectEqualStrings(five, try schemaText(a, plain.store(), p.digest));
    const dump_plain = try B.dumpAt(t.allocator, plain.store(), p.digest);
    defer t.allocator.free(dump_plain);

    const cases = [_]struct { loads: bool, validity: bool, schema: []const u8 }{
        .{ .loads = true, .validity = false, .schema = loads_only },
        .{ .loads = false, .validity = true, .schema = validity_only },
        .{ .loads = true, .validity = true, .schema = both },
    };
    for (cases) |c| {
        var s: G.MemStore = .{};
        defer s.deinit();
        g.loads = if (c.loads) try loadRows(a, &l1) else null;
        g.validity = if (c.validity) try validityRows(a, &.{ "c//p", "c//q" }, null) else null;
        const w = try fb.writeBase(t.allocator, s.store(), B.space, 1, &g);
        try t.expectEqual(fb.Count{ .rows = if (c.loads) 3 else 0 }, w.loads);
        try t.expectEqual(fb.Count{ .rows = if (c.validity) 2 else 0 }, w.validity);
        try t.expectEqualStrings(c.schema, try schemaText(a, s.store(), w.digest));
        // The five tables are those of the graph written without them: the same dump and counts.
        const d = try B.dumpAt(t.allocator, s.store(), w.digest);
        defer t.allocator.free(d);
        try t.expectEqualStrings(dump_plain, d);
        try t.expectEqual(p.counts, w.counts);
        if (c.loads) {
            try t.expectEqualStrings("c//p/BUCK c//q/BUCK ", try loadersOf(a, s.store(), w.digest, "c//d.bzl"));
            try t.expectEqualStrings("c//d.bzl ", try loadersOf(a, s.store(), w.digest, "c//e.bzl"));
            try t.expectEqualStrings("", try loadersOf(a, s.store(), w.digest, "c//p/BUCK"));
        }
        if (c.validity) {
            try t.expectEqual(@as(?u8, 1), try seenOf(a, s.store(), w.digest, "c//p"));
            try t.expectEqual(@as(?u8, null), try seenOf(a, s.store(), w.digest, "c//z"));
        }
    }

    // With `configured` too: the three optional tables around the five, by name.
    var s3: G.MemStore = .{};
    defer s3.deinit();
    g.loads = try loadRows(a, &l1);
    g.validity = try validityRows(a, &.{ "c//p", "c//q" }, null);
    const node: ct.Node = .{ .configured = "c//p:a (c//cfg:l#00ff)", .label = "c//p:a", .rule = "c//d.bzl:r", .config_keys = @splat(0), .configuration = .{ .name = "c//cfg:l", .hash = "00ff" }, .engine = "e" };
    g.configured = try a.dupe(table.Entry, &.{.{ .key = try a.dupe(u8, &ct.key(ct.node_row, keys.h64(node.configured))), .value = try ct.encodeNode(a, node) }});
    const w3 = try fb.writeBase(t.allocator, s3.store(), B.space, 1, &g);
    try t.expectEqual(fb.Count{ .rows = 1 }, w3.configured);
    try t.expectEqualStrings(all_three, try schemaText(a, s3.store(), w3.digest));
    g.configured = null;

    // Listed with no row: the schema names the tables, the manifest names no table of them.
    var empty: G.MemStore = .{};
    defer empty.deinit();
    g.loads = &.{};
    g.validity = &.{};
    const e = try fb.writeBase(t.allocator, empty.store(), B.space, 1, &g);
    try t.expectEqualStrings(both, try schemaText(a, empty.store(), e.digest));
    try t.expectEqualStrings("attrs edges edges_rev files targets ", try tableNames(a, empty.store(), e.digest));
    try t.expectEqualStrings("", try loadersOf(a, empty.store(), e.digest, "c//d.bzl"));
    try t.expectEqual(@as(?u8, null), try seenOf(a, empty.store(), e.digest, "c//p"));
}

test "loads_and_validity_listed_in_base_and_delta: a delta adds, changes and tombstones rows, and lists a table when either graph does" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var x = try B.Tmp.init(1);
    defer x.deinit();
    var s: G.MemStore = .{};
    defer s.deinit();
    var g = try B.build(t.allocator, B.subset, x.repo);
    defer g.deinit();

    // Trunk 1 records neither table; trunk 2 records both: every row is new.
    const t1 = try fb.writeBase(t.allocator, s.store(), B.space, 1, &g);
    g.loads = try loadRows(a, &l1);
    g.validity = try validityRows(a, &.{ "c//p", "c//q" }, null);
    const t2 = try fb.writeDelta(t.allocator, s.store(), B.space, 2, &g, t1.digest);
    try t.expectEqual(fb.Count{ .rows = 3 }, t2.loads);
    try t.expectEqual(fb.Count{ .rows = 2 }, t2.validity);
    try t.expectEqualStrings(both, try schemaText(a, s.store(), t2.digest));
    try t.expectEqualStrings("c//p/BUCK c//q/BUCK ", try loadersOf(a, s.store(), t2.digest, "c//d.bzl"));
    try t.expectEqual(@as(?u8, 1), try seenOf(a, s.store(), t2.digest, "c//q"));

    // Trunk 3: the load of `c//d.bzl` by `c//q/BUCK` gone and one of `c//f.bzl` by `c//p/BUCK` new; package `c//p` changed, `c//q` gone and
    // `c//r` new.
    g.loads = try loadRows(a, &.{ .{ "c//d.bzl", "c//p/BUCK" }, .{ "c//e.bzl", "c//d.bzl" }, .{ "c//f.bzl", "c//p/BUCK" } });
    g.validity = try validityRows(a, &.{ "c//p", "c//r" }, "c//p");
    const t3 = try fb.writeDelta(t.allocator, s.store(), B.space, 3, &g, t2.digest);
    try t.expectEqual(fb.Count{ .rows = 1, .tombstones = 1 }, t3.loads);
    try t.expectEqual(fb.Count{ .rows = 2, .tombstones = 1 }, t3.validity);
    try t.expectEqualStrings("c//p/BUCK ", try loadersOf(a, s.store(), t3.digest, "c//d.bzl"));
    try t.expectEqualStrings("c//p/BUCK ", try loadersOf(a, s.store(), t3.digest, "c//f.bzl"));
    try t.expectEqual(@as(?u8, 2), try seenOf(a, s.store(), t3.digest, "c//p"));
    try t.expectEqual(@as(?u8, null), try seenOf(a, s.store(), t3.digest, "c//q"));
    try t.expectEqual(@as(?u8, 1), try seenOf(a, s.store(), t3.digest, "c//r"));
    // Trunk 2 still reads as it was written.
    try t.expectEqualStrings("c//p/BUCK c//q/BUCK ", try loadersOf(a, s.store(), t2.digest, "c//d.bzl"));
    try t.expectEqual(@as(?u8, 1), try seenOf(a, s.store(), t2.digest, "c//p"));

    // Trunk 4, the same rows: no table of either is written, and both are still listed.
    const t4 = try fb.writeDelta(t.allocator, s.store(), B.space, 4, &g, t3.digest);
    try t.expectEqual(fb.Count{}, t4.loads);
    try t.expectEqual(fb.Count{}, t4.validity);
    try t.expectEqualStrings(both, try schemaText(a, s.store(), t4.digest));
    var m4 = try mf.read(t.allocator, s.store(), B.space, t4.digest);
    defer m4.deinit();
    var m3 = try mf.read(t.allocator, s.store(), B.space, t3.digest);
    defer m3.deinit();
    try t.expectEqual(m3.manifest.tables.len, m4.manifest.tables.len);

    // Trunk 5 from a producer that records neither: each row of trunk 4 has a tombstone, and a reader at trunk 5 reads no load and no package.
    g.loads = null;
    g.validity = null;
    const t5 = try fb.writeDelta(t.allocator, s.store(), B.space, 5, &g, t4.digest);
    try t.expectEqual(fb.Count{ .tombstones = 3 }, t5.loads);
    try t.expectEqual(fb.Count{ .tombstones = 2 }, t5.validity);
    try t.expectEqualStrings(both, try schemaText(a, s.store(), t5.digest));
    try t.expectEqualStrings("", try loadersOf(a, s.store(), t5.digest, "c//d.bzl"));
    try t.expectEqual(@as(?u8, null), try seenOf(a, s.store(), t5.digest, "c//p"));
    // Trunk 4 still reads as it was written.
    try t.expectEqualStrings("c//p/BUCK ", try loadersOf(a, s.store(), t4.digest, "c//d.bzl"));
    try t.expectEqual(@as(?u8, 2), try seenOf(a, s.store(), t4.digest, "c//p"));
}

test "loads_and_validity_listed_in_base_and_delta: a delta lists only the table its base or its graph lists" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var x = try B.Tmp.init(1);
    defer x.deinit();
    var s: G.MemStore = .{};
    defer s.deinit();
    var g = try B.build(t.allocator, B.subset, x.repo);
    defer g.deinit();
    // The base lists `loads` alone; the delta's graph carries `validity` alone: the later manifest lists both, and `loads` is tombstoned.
    g.loads = try loadRows(a, &l1);
    const t1 = try fb.writeBase(t.allocator, s.store(), B.space, 1, &g);
    try t.expectEqualStrings(loads_only, try schemaText(a, s.store(), t1.digest));
    g.loads = null;
    g.validity = try validityRows(a, &.{"c//p"}, null);
    const t2 = try fb.writeDelta(t.allocator, s.store(), B.space, 2, &g, t1.digest);
    try t.expectEqual(fb.Count{ .tombstones = 3 }, t2.loads);
    try t.expectEqual(fb.Count{ .rows = 1 }, t2.validity);
    try t.expectEqualStrings(both, try schemaText(a, s.store(), t2.digest));
    try t.expectEqualStrings("", try loadersOf(a, s.store(), t2.digest, "c//d.bzl"));
    try t.expectEqual(@as(?u8, 1), try seenOf(a, s.store(), t2.digest, "c//p"));
}

test "loads_and_validity_listed_in_base_and_delta: a base that lists table loads or validity at another version is refused" {
    var x = try B.Tmp.init(1);
    defer x.deinit();
    var s: G.MemStore = .{};
    defer s.deinit();
    var g = try B.build(t.allocator, B.subset, x.repo);
    defer g.deinit();
    const t1 = try fb.writeBase(t.allocator, s.store(), B.space, 1, &g);
    var m1 = try mf.read(t.allocator, s.store(), B.space, t1.digest);
    defer m1.deinit();
    const loads2 = [_]mf.SchemaEntry{ gt.schema[0], gt.schema[1], gt.schema[2], gt.schema[3], .{ .table = gt.loads_name, .version = 2 }, gt.schema[4] };
    const validity2 = [_]mf.SchemaEntry{ gt.schema[0], gt.schema[1], gt.schema[2], gt.schema[3], gt.schema[4], .{ .table = vt.name, .version = 2 } };
    for ([_][]const mf.SchemaEntry{ &loads2, &validity2 }) |schema| {
        const m: mf.Manifest = .{ .trunk = 1, .tables = m1.manifest.tables, .schema = schema };
        const d = try mf.put(t.allocator, s.store(), B.space, &m);
        try t.expectError(error.BaseSchema, fb.writeDelta(t.allocator, s.store(), B.space, 2, &g, d));
    }
}

test "loads_and_validity_listed_in_base_and_delta: an edge given twice is one row, and a package given twice is refused by name" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var g = try fb.rows(t.allocator, .{ .loads = &.{
        .{ .loader = "c//p/BUCK", .loaded = "c//d.bzl" },
        .{ .loader = "c//q/BUCK", .loaded = "c//d.bzl" },
        .{ .loader = "c//p/BUCK", .loaded = "c//d.bzl" },
    } }, null);
    defer g.deinit();
    try t.expectEqual(@as(usize, 2), g.loads.?.len);

    const one = (try validityRows(a, &.{"c//p"}, null))[0].value;
    const other = (try validityRows(a, &.{"c//p"}, "c//p"))[0].value;
    var p = fb.Problem{};
    // The same value twice, and two different values.
    try t.expectError(error.DuplicateRow, fb.rows(t.allocator, .{ .validity = &.{ .{ .package = "c//p", .value = one }, .{ .package = "c//p", .value = one } } }, &p));
    try t.expectEqualStrings("the package c//p has two validity rows", p.text());
    try t.expectError(error.DuplicateRow, fb.rows(t.allocator, .{ .validity = &.{ .{ .package = "c//p", .value = one }, .{ .package = "c//p", .value = other } } }, null));
    // Each of two packages once.
    var ok = try fb.rows(t.allocator, .{ .validity = &.{ .{ .package = "c//p", .value = one }, .{ .package = "c//q", .value = one } } }, null);
    defer ok.deinit();
    try t.expectEqual(@as(usize, 2), ok.validity.?.len);
}

fn collideLoaded(bytes: []const u8) gt.H64 {
    if (std.mem.eql(u8, bytes, "c//d.bzl") or std.mem.eql(u8, bytes, "c//e.bzl")) return @splat(0x42);
    return keys.h64(bytes);
}

fn collideLoaders(bytes: []const u8) gt.H64 {
    if (std.mem.eql(u8, bytes, "c//p/BUCK") or std.mem.eql(u8, bytes, "c//q/BUCK")) return @splat(0x42);
    return keys.h64(bytes);
}

fn collidePackages(bytes: []const u8) gt.H64 {
    if (std.mem.eql(u8, bytes, "c//p") or std.mem.eql(u8, bytes, "c//q")) return @splat(0x42);
    return keys.h64(bytes);
}

test "loads_and_validity_listed_in_base_and_delta: two loaded files, two loaders or two packages with one h64 are refused, naming both" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var p = fb.Problem{};
    try t.expectError(error.HashCollision, fb.rows(t.allocator, .{ .hash = collideLoaded, .loads = &.{
        .{ .loader = "c//p/BUCK", .loaded = "c//d.bzl" },
        .{ .loader = "c//p/BUCK", .loaded = "c//e.bzl" },
    } }, &p));
    try t.expectEqualStrings("the files c//d.bzl and c//e.bzl have one h64, 4242424242424242", p.text());
    try t.expectError(error.HashCollision, fb.rows(t.allocator, .{ .hash = collideLoaders, .loads = &.{
        .{ .loader = "c//p/BUCK", .loaded = "c//d.bzl" },
        .{ .loader = "c//q/BUCK", .loaded = "c//d.bzl" },
    } }, &p));
    try t.expectEqualStrings("the files c//p/BUCK and c//q/BUCK have one h64, 4242424242424242", p.text());

    const one = (try validityRows(a, &.{"c//p"}, null))[0].value;
    try t.expectError(error.HashCollision, fb.rows(t.allocator, .{ .hash = collidePackages, .validity = &.{ .{ .package = "c//p", .value = one }, .{ .package = "c//q", .value = one } } }, &p));
    try t.expectEqualStrings("the packages c//p and c//q have one h64, 4242424242424242", p.text());
    // A package of `attrs` and a package of `validity` are packages of one namespace.
    const package = try at.encodePackage(a, .{ .cell = "c", .path = "p" });
    try t.expectError(error.HashCollision, fb.rows(t.allocator, .{ .hash = collidePackages, .packages = &.{.{ .package = "c//p", .value = package }}, .validity = &.{.{ .package = "c//q", .value = one }} }, &p));
    try t.expectEqualStrings("the packages c//p and c//q have one h64, 4242424242424242", p.text());
    // The same package in both is one name.
    var same = try fb.rows(t.allocator, .{ .hash = collidePackages, .packages = &.{.{ .package = "c//p", .value = package }}, .validity = &.{.{ .package = "c//p", .value = one }} }, null);
    same.deinit();
}

fn writeBoth(gpa: Allocator, g: *fb.Graph) anyerror!void {
    var s: G.MemStore = .{};
    defer s.deinit();
    const keep_loads = g.loads;
    const keep_validity = g.validity;
    defer {
        g.loads = keep_loads;
        g.validity = keep_validity;
    }
    const base = try fb.writeBase(gpa, s.store(), B.space, 1, g);
    const delta = try fb.writeDelta(gpa, s.store(), B.space, 2, g, base.digest);
    g.loads = null;
    g.validity = null;
    _ = try fb.writeDelta(gpa, s.store(), B.space, 3, g, delta.digest);
}

test "loads_and_validity_listed_in_base_and_delta: each allocation of a base, a delta and a delta that drops the tables, refused in turn, is OutOfMemory" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var x = try B.Tmp.init(1);
    defer x.deinit();
    var g = try B.build(t.allocator, B.subset, x.repo);
    defer g.deinit();
    g.loads = try loadRows(arena.allocator(), &l1);
    g.validity = try validityRows(arena.allocator(), &.{ "c//p", "c//q" }, null);
    try B.sweepOom(&g, writeBoth);
}
