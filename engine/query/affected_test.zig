//! affected.zig and `buildrules affected` (command.zig): what each edit marks (its owners, a build file's package, the packages whose build
//! files load a rule file, the package above a deleted file), every target that depends on a marked one, the waves and the tests, `--needed-for`,
//! the notes, the JSON form, the usage errors and the failures of the graph, the store, the writers and the allocator.
//!
//! The graph, of cell `root` (which has no root package):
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
const tree_mod = @import("tree");
const kit = @import("stored_kit_test.zig");
const query = @import("query.zig");
const command = query.command;
const affected = query.affected;
const graph = query.graph;
const gs = bg.graph;
const gt = bg.tables;
const Allocator = std.mem.Allocator;
const Label = labels.Label;
const Node = graph.Node;
const h64 = gs.table.keys.h64;
const t = std.testing;

fn l(comptime pkg: []const u8, comptime name: []const u8) Label {
    return .{ .cell = "root", .package = pkg, .name = name };
}

fn lid(comptime pkg: []const u8, comptime name: []const u8) graph.Id {
    return .{ .label = l(pkg, name) };
}

fn src(comptime path: []const u8) labels.CellPath {
    return .{ .cell = "root", .path = path };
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

/// A second graph, wider than the sets of the first: eight targets that own wide/in.c, and `top`, which depends on all eight. An edit of
/// wide/in.c marks eight, and the walks, `--needed-for //wide:top` and the waves each hold a ninth, past the room their first allocation gives.
fn wideNode(comptime name: []const u8) Node {
    return .{ .label = l("wide", name), .rule_type = "cxx_library", .buildfile = "BUCK", .inputs = &.{src("wide/in.c")} };
}
const wide_nodes = [_]Node{
    wideNode("w0"), wideNode("w1"), wideNode("w2"), wideNode("w3"), wideNode("w4"), wideNode("w5"), wideNode("w6"), wideNode("w7"),
    .{
        .label = l("wide", "top"),
        .rule_type = "cxx_library",
        .buildfile = "BUCK",
        .deps = &.{ lid("wide", "w0"), lid("wide", "w1"), lid("wide", "w2"), lid("wide", "w3"), lid("wide", "w4"), lid("wide", "w5"), lid("wide", "w6"), lid("wide", "w7") },
    },
};

const packages = [_]query.memory.Package{
    .{ .dir = src("lib"), .nodes = &lib },
    .{ .dir = src("app"), .nodes = &app },
    .{ .dir = src("tool"), .nodes = &tool },
    .{ .dir = src("rules"), .nodes = &rules },
    .{ .dir = src("deep"), .nodes = &deep },
    .{ .dir = src("cyc"), .nodes = &cyc },
    .{ .dir = src("empty") },
};

/// A row of table `loads`: `loader` loads the rule file `loaded`, each `cell//path`. `value` replaces the row's value when it is given.
const Load = struct { loaded: []const u8, loader: []const u8, value: ?[]const u8 = null };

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

/// The resolver `buildrules affected --cell root` reads with: one cell, at the root of the repository.
const resolver: labels.Resolver = .{
    .root = "root",
    .cells = &.{.{ .name = "root", .path = "" }},
    .aliases = &.{.{ .name = "root", .cell = "root" }},
    .ignore = .{},
};

fn lessEntry(_: void, x: gs.table.Entry, y: gs.table.Entry) bool {
    return std.mem.lessThan(u8, x.key, y.key);
}

/// Writes `rows` (sorted, at least one) as a base table of `name`, as graphstore's producer writes one, and answers its reference. Table
/// `loads` holds one row in each data block, so a scan of it reads the store again for each row after the first, and a read failing there is
/// a failure the sweep of `affected_store` reaches.
fn putTable(a: Allocator, store: gs.ObjectStore, name: []const u8, rows: []const gs.table.Entry) !gs.manifest.TableRef {
    var aw: std.Io.Writer.Allocating = .init(a);
    var w = gs.table.TableWriter.init(a, &aw.writer, .{ .block_size = if (std.mem.eql(u8, name, "loads")) 1 else gs.table.default_block_size });
    for (rows) |e| try w.add(e.key, e.value);
    try w.finish();
    const bytes = aw.written();
    const d = gs.object_store.tagOf(bytes);
    const key = try std.fmt.allocPrint(a, "cas/l/{x}", .{d[0..]});
    try store.put_create_only(key, bytes);
    return .{ .name = name, .level = 1, .key = key, .sha256 = d, .size = bytes.len, .first_key = rows[0].key, .last_key = rows[rows.len - 1].key, .kind = .base };
}

/// Stores `nodes` as trunk 1 of main, as Buck2's uquery producer writes them, and with table `loads` listed at `version` and holding the rows
/// `with` (a listed table may hold none), or not listed when `version` is null; then freezes the store.
fn populate(ms: *kit.MemStore, nodes: []const query.memory.Package, version: ?u32, with: []const Load) !void {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const g = try kit.rows(a, nodes, &resolver, .unknown);
    var refs: std.ArrayList(gs.manifest.TableRef) = .empty;
    for (gt.names, g.rows) |name, rows| {
        if (rows.len > 0) try refs.append(a, try putTable(a, ms.store(), name, rows));
    }
    var schema: std.ArrayList(gs.manifest.SchemaEntry) = .empty;
    try schema.appendSlice(a, &gt.schema);
    if (version) |v| {
        // `loads` sorts between `files` and `targets`, the last.
        try schema.insert(a, schema.items.len - 1, .{ .table = "loads", .version = v });
        var rows: std.ArrayList(gs.table.Entry) = .empty;
        for (with) |x| {
            const key = gt.edgeKey(gt.edge_load, h64(x.loaded), h64(x.loader));
            try rows.append(a, .{ .key = try a.dupe(u8, &key), .value = x.value orelse try gt.encodeEdge(a, x.loader) });
        }
        std.mem.sort(gs.table.Entry, rows.items, {}, lessEntry);
        if (rows.items.len > 0) try refs.append(a, try putTable(a, ms.store(), "loads", rows.items));
    }
    const m: gs.Manifest = .{ .trunk = 1, .tables = refs.items, .schema = schema.items };
    const d = try gs.manifest.put(t.allocator, ms.store(), kit.space, &m);
    _ = try gs.head.advance(t.allocator, ms.store(), kit.space, .{ .trunk = 1, .manifest = d });
    ms.clearLog();
    ms.reads = 0;
    ms.frozen = true;
}

/// The graph of this file, with its loads.
fn standard(ms: *kit.MemStore) !void {
    try populate(ms, &packages, 1, &loads);
}

const Run = struct {
    code: u8,
    out: std.Io.Writer.Allocating,
    err: std.Io.Writer.Allocating,

    fn deinit(r: *Run) void {
        r.out.deinit();
        r.err.deinit();
    }
};

/// Runs `buildrules affected --cell root` and `argv` on `ms`, asking `tree` whether a path is there; the answer goes to `out` when it is
/// given, else to `Run.out`.
fn execTo(ms: *kit.MemStore, tree: ?tree_mod.Tree, out: ?*std.Io.Writer, argv: []const []const u8) !Run {
    var r: Run = .{ .code = 0, .out = .init(t.allocator), .err = .init(t.allocator) };
    const all = try std.mem.concat(t.allocator, []const u8, &.{ &.{ "--cell", "root" }, argv });
    defer t.allocator.free(all);
    r.code = command.run(.{ .gpa = t.allocator, .out = out orelse &r.out.writer, .err = &r.err.writer, .store = ms.store(), .tree = tree }, "affected", all);
    return r;
}

/// `buildrules affected` answers `out` on stdout and `err` on stderr, and exits `code`.
fn expectRun(ms: *kit.MemStore, tree: ?tree_mod.Tree, argv: []const []const u8, code: u8, out: []const u8, err: []const u8) !void {
    var r = try execTo(ms, tree, null, argv);
    defer r.deinit();
    try t.expectEqualStrings(out, r.out.written());
    try t.expectEqualStrings(err, r.err.written());
    try t.expectEqual(code, r.code);
}

const loads_line = "buildrules: affected: rule files: loads\n";
const unrecorded_line = "buildrules: affected: rule files: unrecorded\n";

/// `buildrules affected` answers `out`, says how rule files were followed (by `loads`), then `notes`, each its own line, and exits 0.
fn expectAnswer(ms: *kit.MemStore, tree: ?tree_mod.Tree, argv: []const []const u8, out: []const u8, notes: []const []const u8) !void {
    var err: std.ArrayList(u8) = .empty;
    defer err.deinit(t.allocator);
    try err.appendSlice(t.allocator, loads_line);
    for (notes) |n| try err.print(t.allocator, "buildrules: affected: note: {s}\n", .{n});
    try expectRun(ms, tree, argv, command.exit_ok, out, err.items);
}

/// The edit of lib/base.c: `base`, then `util`, then `bin` (which depends on `base` too, but on `util` of wave 1) and `util_test`, then
/// `bin_test`.
const base_waves =
    \\0 root//lib:base cxx_library
    \\1 root//lib:util cxx_library root//lib:util_test
    \\2 root//app:bin cxx_binary root//app:bin_test
    \\2 root//lib:util_test cxx_test
    \\3 root//app:bin_test cxx_test
    \\
;

/// The answer of the library for `edits` on the graph in `ms`.
fn answerOf(a: Allocator, ms: *kit.MemStore, edits: []const affected.Edit, needed_for: ?Label) !affected.Answer {
    var why: []const u8 = "";
    var s = try query.Stored.open(t.allocator, a, ms.store(), kit.space, .head, &resolver, &why);
    defer s.deinit();
    var f: graph.Failure = .{};
    const answer = try affected.affected(a, &s, edits, needed_for, &f);
    try expectWaveOrder(a, &s, answer);
    return answer;
}

/// Each wave holds a target, and each target of wave k depends on no affected target of wave k or later, and (for k above 0) on one of wave
/// k - 1: the waves are the longest chains, and a build may take them in order.
fn expectWaveOrder(a: Allocator, s: *query.Stored, answer: affected.Answer) !void {
    var wave_of: std.StringHashMapUnmanaged(usize) = .empty;
    for (answer.waves, 0..) |wave, k| {
        for (wave) |target| try wave_of.put(a, try target.label.text(a), k);
    }
    var f: graph.Failure = .{};
    for (answer.waves, 0..) |wave, k| {
        try t.expect(wave.len > 0);
        for (wave) |target| {
            const node = try s.view().node(a, target.label, &f);
            var highest: ?usize = null;
            for (node.deps) |d| {
                const dk = wave_of.get(try d.text(a)) orelse continue;
                try t.expect(dk < k);
                highest = @max(highest orelse dk, dk);
            }
            try t.expectEqual(if (k == 0) null else @as(?usize, k - 1), highest);
        }
    }
}

test "affected_waves: wave k depends only on the waves before it, and on wave k - 1: a dependency that skips a wave does not pull its target down" {
    var ms: kit.MemStore = .{};
    defer ms.deinit();
    try standard(&ms);
    // `bin` is one edge from `base`, which it depends on, but two from it through `util`: wave 2, after `util`.
    try expectAnswer(&ms, null, &.{ "--paths", "lib/base.c" }, base_waves, &.{});

    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const cases = [_][]const affected.Edit{
        &.{.{ .path = "lib/base.c" }},
        &.{.{ .path = "lib/util.c" }},
        &.{.{ .path = "rules/inner.bzl" }},
        &.{ .{ .path = "app/main.c" }, .{ .path = "tool/gen.sh" }, .{ .path = "deep/sub/data.txt" } },
        &.{.{ .path = "lib/old.c", .present = false }},
    };
    for (cases) |edits| _ = try answerOf(a, &ms, edits, null);
    const answer = try answerOf(a, &ms, &.{.{ .path = "lib/base.c" }}, l("app", "bin_test"));
    try t.expectEqual(@as(usize, 4), answer.waves.len);
    try t.expectEqual(@as(u64, 1), answer.trunk);
    try t.expectEqual(affected.RuleFiles.loads, answer.rule_files);
}

test "affected_rule_file: a rule file marks every target of each package whose build file loads it, directly or through other rule files" {
    var ms: kit.MemStore = .{};
    defer ms.deinit();
    try standard(&ms);
    // inner.bzl is loaded by tool/BUCK, and by defs.bzl and extra.bzl, which app/BUCK and lib/BUCK load: every target of tool, app and lib.
    try expectAnswer(&ms, null, &.{ "--paths", "rules/inner.bzl" },
        \\0 root//lib:base cxx_library
        \\0 root//tool:gen genrule
        \\1 root//lib:util cxx_library root//lib:util_test
        \\2 root//app:bin cxx_binary root//app:bin_test
        \\2 root//lib:util_test cxx_test
        \\3 root//app:bin_test cxx_test
        \\
    , &.{});
    // defs.bzl: the packages app and lib (gone/BUCK is no package's build file), and `defs_export`, whose sources hold it; not tool.
    try expectAnswer(&ms, null, &.{ "--paths", "rules/defs.bzl" },
        \\0 root//lib:base cxx_library
        \\0 root//rules:defs_export export_file
        \\1 root//lib:util cxx_library root//lib:util_test
        \\2 root//app:bin cxx_binary root//app:bin_test
        \\2 root//lib:util_test cxx_test
        \\3 root//app:bin_test cxx_test
        \\
    , &.{});
    try expectAnswer(&ms, null, &.{ "--paths", "rules/orphan.bzl" }, "", &.{"rule file `rules/orphan.bzl` is loaded by no build file at trunk 1"});
}

test "affected_rule_file: a graph that records no loads says so, and a rule file then marks only the targets whose sources hold it" {
    var ms: kit.MemStore = .{};
    defer ms.deinit();
    try populate(&ms, &packages, null, &.{});
    try expectRun(&ms, null, &.{ "--paths", "rules/defs.bzl", "rules/inner.bzl" }, command.exit_ok, "0 root//rules:defs_export export_file\n", unrecorded_line ++
        "buildrules: affected: note: rule file `rules/defs.bzl`: the graph at trunk 1 records no loads (its manifest lists no table `loads`), so the packages that load it are not marked\n" ++
        "buildrules: affected: note: rule file `rules/inner.bzl`: the graph at trunk 1 records no loads (its manifest lists no table `loads`), so the packages that load it are not marked\n");
    try expectRun(&ms, null, &.{ "--paths", "lib/base.c", "--json" }, command.exit_ok,
        \\{
        \\  "trunk": 1,
        \\  "rule_files": "unrecorded",
        \\  "notes": [],
        \\  "waves": [
        \\    [
        \\      {
        \\        "target": "root//lib:base",
        \\        "key": null,
        \\        "kind": "cxx_library",
        \\        "tests": []
        \\      }
        \\    ],
        \\    [
        \\      {
        \\        "target": "root//lib:util",
        \\        "key": null,
        \\        "kind": "cxx_library",
        \\        "tests": [
        \\          "root//lib:util_test"
        \\        ]
        \\      }
        \\    ],
        \\    [
        \\      {
        \\        "target": "root//app:bin",
        \\        "key": null,
        \\        "kind": "cxx_binary",
        \\        "tests": [
        \\          "root//app:bin_test"
        \\        ]
        \\      },
        \\      {
        \\        "target": "root//lib:util_test",
        \\        "key": null,
        \\        "kind": "cxx_test",
        \\        "tests": []
        \\      }
        \\    ],
        \\    [
        \\      {
        \\        "target": "root//app:bin_test",
        \\        "key": null,
        \\        "kind": "cxx_test",
        \\        "tests": []
        \\      }
        \\    ]
        \\  ]
        \\}
        \\
    , "");

    // Listed with no rows, the table records that nothing loads defs.bzl.
    var none: kit.MemStore = .{};
    defer none.deinit();
    try populate(&none, &packages, 1, &.{});
    try expectAnswer(&none, null, &.{ "--paths", "rules/defs.bzl" }, "0 root//rules:defs_export export_file\n", &.{"rule file `rules/defs.bzl` is loaded by no build file at trunk 1"});
}

test "affected_unowned: an edit to a file no target owns marks nothing and says so in a note, as lines and in the JSON" {
    var ms: kit.MemStore = .{};
    defer ms.deinit();
    try standard(&ms);
    try expectAnswer(&ms, null, &.{ "--paths", "lib/README.md" }, "", &.{"no target owns `lib/README.md` at trunk 1"});
    // A file in no package, and the build file of a package with no targets.
    try expectAnswer(&ms, null, &.{ "--paths", "top.txt", "empty/BUCK" }, "", &.{ "no target owns `empty/BUCK` at trunk 1", "no target owns `top.txt` at trunk 1" });
    try expectRun(&ms, null, &.{ "--json", "--paths", "lib/README.md" }, command.exit_ok,
        \\{
        \\  "trunk": 1,
        \\  "rule_files": "loads",
        \\  "notes": [
        \\    "no target owns `lib/README.md` at trunk 1"
        \\  ],
        \\  "waves": []
        \\}
        \\
    , "");
}

test "affected_deleted: a path the tree does not hold marks every target of the nearest package above it, with a note" {
    var ms: kit.MemStore = .{};
    defer ms.deinit();
    try standard(&ms);
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    var files = try tree_mod.MemTree.init(arena.allocator());
    try files.addFile("lib/base.c", "int base;\n");
    try files.addDir("empty");
    // In the tree: its owner, `base`, and what depends on it; no note.
    try expectAnswer(&ms, files.tree(), &.{ "--paths", "lib/base.c" }, base_waves, &.{});
    // Not in it: every target of lib, whose globs may have held it, though no target of the trunk owns it.
    try expectAnswer(&ms, files.tree(), &.{ "--paths", "lib/old.c" }, base_waves, &.{"`lib/old.c` is not in the tree: every target of package `root//lib` is marked"});
    // deep/sub is no package: deep is the nearest above.
    try expectAnswer(&ms, files.tree(), &.{ "--paths", "deep/sub/gone.txt" }, "0 root//deep:d filegroup\n", &.{"`deep/sub/gone.txt` is not in the tree: every target of package `root//deep` is marked"});
    try expectAnswer(&ms, files.tree(), &.{ "--paths", "nowhere/x.c" }, "", &.{"`nowhere/x.c` is not in the tree and no package of trunk 1 with targets holds it"});
    // `empty` has no targets: nothing above it has any either.
    try expectAnswer(&ms, files.tree(), &.{ "--paths", "empty/gone.c" }, "", &.{"`empty/gone.c` is not in the tree and no package of trunk 1 with targets holds it"});
    // A deleted build file: every target its package had.
    try expectAnswer(&ms, files.tree(), &.{ "--paths", "tool/BUCK" }, "0 root//tool:gen genrule\n", &.{"build file `tool/BUCK` is not in the tree: every target its package has at trunk 1 is marked"});
}

test "affected_deleted: a symlink, and a path through one the tree will not follow, are taken as there, and mark their owners" {
    var ms: kit.MemStore = .{};
    defer ms.deinit();
    try standard(&ms);
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    var files = try tree_mod.MemTree.init(arena.allocator());
    // A link to itself is in the tree as a symlink: its owner, not its package.
    try files.addSymlink("tool/gen.sh", "gen.sh");
    try expectAnswer(&ms, files.tree(), &.{ "--paths", "tool/gen.sh" }, "0 root//tool:gen genrule\n", &.{});
    // The tree fails a path through a symlink (class `symlink`, not `not_found`): no target owns it, and package tool is not marked.
    try files.addSymlink("tool/link", ".");
    try expectAnswer(&ms, files.tree(), &.{ "--paths", "tool/link/gen.sh" }, "", &.{"no target owns `tool/link/gen.sh` at trunk 1"});
}

test "affected_build_file: a build file marks every target of its package; a file with that name in a package whose build file has another is not one" {
    var ms: kit.MemStore = .{};
    defer ms.deinit();
    try standard(&ms);
    try expectAnswer(&ms, null, &.{ "--paths", "lib/BUCK" }, base_waves, &.{});
    try expectAnswer(&ms, null, &.{ "--paths", "cyc/BUCK" }, "", &.{"no target owns `cyc/BUCK` at trunk 1"});
}

test "affected_needed_for: only the affected targets the target needs; one that needs none of them is a note; one the graph lacks is refused" {
    var ms: kit.MemStore = .{};
    defer ms.deinit();
    try standard(&ms);
    // util.c affects util, util_test, bin and bin_test; bin needs util (base is not affected), and itself.
    try expectAnswer(&ms, null, &.{ "--paths", "lib/util.c", "--needed-for", "//app:bin" },
        \\0 root//lib:util cxx_library root//lib:util_test
        \\1 root//app:bin cxx_binary root//app:bin_test
        \\
    , &.{});
    // A sub-target names its target.
    try expectAnswer(&ms, null, &.{ "--needed-for", "//app:bin[sub]", "--paths", "lib/base.c" },
        \\0 root//lib:base cxx_library
        \\1 root//lib:util cxx_library root//lib:util_test
        \\2 root//app:bin cxx_binary root//app:bin_test
        \\
    , &.{});
    try expectAnswer(&ms, null, &.{ "--paths", "lib/base.c", "--needed-for", "//tool:gen" }, "", &.{"`root//tool:gen` needs none of the affected targets"});
    try expectRun(&ms, null, &.{ "--paths", "lib/base.c", "--needed-for", "//app:nope" }, command.exit_fail, "", "buildrules: affected: missing error\nUnknown target `nope` from package `root//app`.\n");
    try expectRun(&ms, null, &.{ "--paths", "lib/base.c", "--needed-for", "//nowhere:x" }, command.exit_fail, "", "buildrules: affected: missing error\nNo package `root//nowhere`: no build file in its directory.\n");
}

test "affected_cycle: a dependency cycle among the affected targets is refused, naming the targets it holds up" {
    var ms: kit.MemStore = .{};
    defer ms.deinit();
    try standard(&ms);
    try expectRun(&ms, null, &.{ "--paths", "cyc/x.txt" }, command.exit_fail, "", "buildrules: affected: graph error\na dependency cycle among the affected targets leaves no order for `root//cyc:x`, `root//cyc:y`\n");
    // Its build file, TARGETS, marks both.
    try expectRun(&ms, null, &.{ "--paths", "cyc/TARGETS" }, command.exit_fail, "", "buildrules: affected: graph error\na dependency cycle among the affected targets leaves no order for `root//cyc:x`, `root//cyc:y`\n");
}

test "affected_paths: each path counts once, whatever its order or repeats; the notes follow the paths sorted bytewise" {
    var ms: kit.MemStore = .{};
    defer ms.deinit();
    try standard(&ms);
    try expectAnswer(&ms, null, &.{ "--paths", "tool/none.txt", "lib/base.c", "lib/README.md", "lib/base.c", "tool/none.txt" }, base_waves, &.{
        "no target owns `lib/README.md` at trunk 1",
        "no target owns `tool/none.txt` at trunk 1",
    });
    // Two edits marking one target: it is one target of one wave.
    try expectAnswer(&ms, null, &.{ "--paths", "lib/base.c", "lib/BUCK" }, base_waves, &.{});
}

/// `buildrules affected` with `argv` is refused as a usage error: the message, then the usage text, exit 2, nothing on stdout.
fn expectUsage(ms: *kit.MemStore, verb: []const u8, argv: []const []const u8, message: []const u8) !void {
    var out: std.Io.Writer.Allocating = .init(t.allocator);
    defer out.deinit();
    var err: std.Io.Writer.Allocating = .init(t.allocator);
    defer err.deinit();
    const code = command.run(.{ .gpa = t.allocator, .out = &out.writer, .err = &err.writer, .store = ms.store() }, verb, argv);
    const want = try std.fmt.allocPrint(t.allocator, "buildrules: {s}: {s}\n{s}", .{ verb, message, command.usage_text });
    defer t.allocator.free(want);
    try t.expectEqualStrings("", out.written());
    try t.expectEqualStrings(want, err.written());
    try t.expectEqual(command.exit_usage, code);
}

test "affected_usage: the paths come after --paths, each from the root of the repository; the flags of the queries are not its own" {
    var ms: kit.MemStore = .{};
    defer ms.deinit();
    try standard(&ms);
    try expectUsage(&ms, "affected", &.{ "--cell", "root" }, "no path given: --paths PATH...");
    try expectUsage(&ms, "affected", &.{ "--paths", "--cell", "root" }, "no path given: --paths PATH...");
    try expectUsage(&ms, "affected", &.{ "--paths", "a", "--cell", "root", "--paths", "b" }, "--paths given twice");
    try expectUsage(&ms, "affected", &.{ "lib/base.c", "--cell", "root", "--paths", "a" }, "takes its paths after --paths, given lib/base.c");
    for ([_][]const u8{ "", "/abs/x.c", "a//b", "a/", "./a", "a/./b", "a/../b", ".." }) |p| {
        const message = try std.fmt.allocPrint(t.allocator, "{s} is not a path from the root of the repository", .{p});
        defer t.allocator.free(message);
        try expectUsage(&ms, "affected", &.{ "--cell", "root", "--paths", "lib/base.c", p }, message);
    }
    try expectUsage(&ms, "affected", &.{ "--cell", "root", "--paths", "a", "--depth", "1" }, "--depth is a flag of deps and rdeps");
    try expectUsage(&ms, "affected", &.{ "--cell", "root", "--paths", "a", "--universe", "//..." }, "--universe is a flag of rdeps");
    try expectUsage(&ms, "affected", &.{ "--cell", "root", "--paths", "a", "--output-attribute", "name" }, "--output-attribute is not a flag of affected");
    try expectUsage(&ms, "affected", &.{ "--cell", "root", "--paths", "a", "--needed-for" }, "--needed-for needs a value");
    try expectUsage(&ms, "affected", &.{ "--cell", "root", "--paths", "a", "--needed-for", "//a:a", "--needed-for", "//b:b" }, "--needed-for given twice");
    try expectUsage(&ms, "affected", &.{ "--paths", "a" }, "--cell is required");
    try expectUsage(&ms, "deps", &.{ "//lib:base", "--cell", "root", "--paths", "a" }, "--paths is a flag of affected");
    try expectUsage(&ms, "rdeps", &.{ "//lib:base", "--cell", "root", "--needed-for", "//app:bin" }, "--needed-for is a flag of affected");

    // A pattern is no target: the message is the label grammar's.
    var r = try execTo(&ms, null, null, &.{ "--paths", "lib/base.c", "--needed-for", "//app/..." });
    defer r.deinit();
    try t.expectEqual(command.exit_usage, r.code);
    try t.expectEqualStrings("", r.out.written());
    try t.expect(std.mem.startsWith(u8, r.err.written(), "buildrules: affected: --needed-for //app/... is not a target: "));
    try t.expect(std.mem.endsWith(u8, r.err.written(), command.usage_text));
}

test "affected_loads_table: a table `loads` at another version is refused by name for a rule file, and not read for other paths; a row that does not decode, or names no file of a cell, fails" {
    var v2: kit.MemStore = .{};
    defer v2.deinit();
    try populate(&v2, &packages, 2, &loads);
    try expectRun(&v2, null, &.{ "--paths", "rules/inner.bzl" }, command.exit_fail, "", "buildrules: affected: graph error\nthe graph at trunk 1 has table `loads` at version 2, which this reader does not read\n");
    try expectAnswer(&v2, null, &.{ "--paths", "lib/base.c" }, base_waves, &.{});

    var bad: kit.MemStore = .{};
    defer bad.deinit();
    try populate(&bad, &packages, 1, &.{.{ .loaded = "root//rules/inner.bzl", .loader = "root//x/BUCK", .value = "\x01" }});
    try expectRun(&bad, null, &.{ "--paths", "rules/inner.bzl" }, command.exit_fail, "", "buildrules: affected: graph error\nthe row of `root//rules/inner.bzl` in table `loads` does not decode: UnknownRowVersion\n");

    var cellless: kit.MemStore = .{};
    defer cellless.deinit();
    try populate(&cellless, &packages, 1, &.{.{ .loaded = "root//rules/inner.bzl", .loader = "nowhere" }});
    try expectRun(&cellless, null, &.{ "--paths", "rules/inner.bzl" }, command.exit_fail, "", "buildrules: affected: graph error\n`nowhere` in the graph is not a file of a cell\n");
}

test "affected_store: a read of the store that fails at any point fails the command, naming what it read" {
    var ms: kit.MemStore = .{};
    defer ms.deinit();
    try standard(&ms);
    const argv = [_][]const u8{ "--paths", "rules/inner.bzl", "lib/old.c", "--needed-for", "//app:bin_test" };
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    var files = try tree_mod.MemTree.init(arena.allocator());
    var loads_failed = false;
    var k: usize = 1;
    while (true) : (k += 1) {
        ms.reads = 0;
        ms.fail_at = k;
        var r = try execTo(&ms, files.tree(), null, &argv);
        defer r.deinit();
        if (r.code == command.exit_ok) break;
        try t.expectEqual(command.exit_fail, r.code);
        try t.expect(std.mem.startsWith(u8, r.err.written(), "buildrules: affected: "));
        if (std.mem.indexOf(u8, r.err.written(), "cannot read table `loads` of the graph: InjectedStoreFailure") != null) loads_failed = true;
    }
    // Every read failed once, the reads of table `loads` among them, before the run that read them all.
    try t.expect(k > 1);
    try t.expect(loads_failed);
}

test "affected_output: a writer that fails, when it is written to or when it is flushed, ends in 'cannot write the answer'; a dead stderr changes no exit code" {
    var ms: kit.MemStore = .{};
    defer ms.deinit();
    try standard(&ms);
    const want = "buildrules: affected: cannot write the answer\n";
    for ([_][]const []const u8{ &.{ "--paths", "lib/base.c" }, &.{ "--paths", "lib/base.c", "--json" } }) |argv| {
        var failing: std.Io.Writer = .failing;
        var r = try execTo(&ms, null, &failing, argv);
        defer r.deinit();
        try t.expectEqualStrings(want, r.err.written());
        try t.expectEqual(command.exit_fail, r.code);

        // The answer fits the buffer, so only the flush meets the failure.
        var buf: [4096]u8 = undefined;
        var flush_fails: std.Io.Writer = .{ .vtable = &.{ .drain = std.Io.Writer.failingDrain }, .buffer = &buf };
        var f = try execTo(&ms, null, &flush_fails, argv);
        defer f.deinit();
        try t.expectEqualStrings(want, f.err.written());
        try t.expectEqual(command.exit_fail, f.code);
    }

    var out: std.Io.Writer.Allocating = .init(t.allocator);
    defer out.deinit();
    var dead: std.Io.Writer = .failing;
    const code = command.run(.{ .gpa = t.allocator, .out = &out.writer, .err = &dead, .store = ms.store() }, "affected", &.{ "--cell", "root", "--paths", "lib/README.md" });
    try t.expectEqual(command.exit_ok, code);
    try t.expectEqualStrings("", out.written());
}

/// `write` of `answer` to a writer with room for fewer bytes than all of it fails at every length, and to one with room for all of it
/// writes what an unbounded writer gets.
fn expectEveryLengthFails(a: Allocator, answer: affected.Answer, comptime write: anytype) !void {
    var full: std.Io.Writer.Allocating = .init(a);
    try write(a, &full.writer, answer);
    const want = full.written();
    const buf = try a.alloc(u8, want.len);
    for (0..want.len) |n| {
        var short: std.Io.Writer = .fixed(buf[0..n]);
        try t.expectError(error.WriteFailed, write(a, &short, answer));
    }
    var room: std.Io.Writer = .fixed(buf);
    try write(a, &room, answer);
    try t.expectEqualStrings(want, room.buffered());
}

test "affected_output: a writer with room for fewer bytes than the answer fails at every length, as lines and as JSON" {
    var ms: kit.MemStore = .{};
    defer ms.deinit();
    try standard(&ms);
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var why: []const u8 = "";
    var s = try query.Stored.open(t.allocator, a, ms.store(), kit.space, .head, &resolver, &why);
    defer s.deinit();
    var f: graph.Failure = .{};
    // A note, four waves, and targets with tests and without.
    const answer = try affected.affected(a, &s, &.{ .{ .path = "lib/README.md" }, .{ .path = "lib/base.c" } }, null, &f);
    try t.expectEqual(@as(usize, 1), answer.notes.len);
    try t.expectEqual(@as(usize, 4), answer.waves.len);
    try expectEveryLengthFails(a, answer, affected.writeJson);
    try expectEveryLengthFails(a, answer, affected.writeLines);
}

/// Runs `buildrules affected --cell root` and `argv` through `runIn` with each allocation from the command's allocator failing in turn: each
/// failed run is `error.OutOfMemory` and says nothing on the error stream, and the first run that needs no more allocations than it is
/// given exits `code` and answers `want` and the error stream `err`.
fn expectEveryAllocationFails(ms: *kit.MemStore, tree: ?tree_mod.Tree, argv: []const []const u8, code: u8, want: []const u8, err_want: []const u8) !void {
    const all = try std.mem.concat(t.allocator, []const u8, &.{ &.{ "--cell", "root" }, argv });
    defer t.allocator.free(all);
    var i: usize = 0;
    while (true) : (i += 1) {
        var arena: std.heap.ArenaAllocator = .init(t.allocator);
        defer arena.deinit();
        var failing = t.FailingAllocator.init(arena.allocator(), .{ .fail_index = i, .resize_fail_index = 0 });
        var out: std.Io.Writer.Allocating = .init(t.allocator);
        defer out.deinit();
        var err: std.Io.Writer.Allocating = .init(t.allocator);
        defer err.deinit();
        const io: command.Io = .{ .gpa = t.allocator, .out = &out.writer, .err = &err.writer, .store = ms.store(), .tree = tree };
        const got = command.runIn(io, failing.allocator(), "affected", all) catch {
            try t.expectEqualStrings("", err.written());
            continue;
        };
        try t.expectEqual(code, got);
        try t.expectEqualStrings(want, out.written());
        try t.expectEqualStrings(err_want, err.written());
        try t.expect(i > 0);
        return;
    }
}

test "affected_oom: an allocation failing at each point, parsing, marking, walking, ordering and writing, is OutOfMemory" {
    var ms: kit.MemStore = .{};
    defer ms.deinit();
    try standard(&ms);
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    var files = try tree_mod.MemTree.init(arena.allocator());
    try files.addFile("rules/inner.bzl", "");
    try files.addFile("rules/orphan.bzl", "");
    try files.addFile("lib/BUCK", "");
    // tool/BUCK is not in the tree; //app:bin needs none of tool's targets, so only its note shows.
    const paths = [_][]const u8{ "--paths", "rules/inner.bzl", "rules/orphan.bzl", "lib/old.c", "nowhere/x.c", "lib/BUCK", "tool/BUCK" };
    try expectEveryAllocationFails(&ms, files.tree(), &(paths ++ [_][]const u8{ "--needed-for", "//app:bin" }), command.exit_ok,
        \\0 root//lib:base cxx_library
        \\1 root//lib:util cxx_library root//lib:util_test
        \\2 root//app:bin cxx_binary root//app:bin_test
        \\
    , loads_line ++
        "buildrules: affected: note: `lib/old.c` is not in the tree: every target of package `root//lib` is marked\n" ++
        "buildrules: affected: note: `nowhere/x.c` is not in the tree and no package of trunk 1 with targets holds it\n" ++
        "buildrules: affected: note: rule file `rules/orphan.bzl` is loaded by no build file at trunk 1\n" ++
        "buildrules: affected: note: build file `tool/BUCK` is not in the tree: every target its package has at trunk 1 is marked\n");
    try expectEveryAllocationFails(&ms, null, &.{ "--paths", "lib/base.c", "--needed-for", "//tool:gen" }, command.exit_ok, "", loads_line ++
        "buildrules: affected: note: `root//tool:gen` needs none of the affected targets\n");
    // A refusal that allocates: a cycle, and a table `loads` at a version this reader does not read.
    try expectEveryAllocationFails(&ms, null, &.{ "--paths", "cyc/x.txt" }, command.exit_fail, "",
        "buildrules: affected: graph error\na dependency cycle among the affected targets leaves no order for `root//cyc:x`, `root//cyc:y`\n");
    var v2: kit.MemStore = .{};
    defer v2.deinit();
    try populate(&v2, &packages, 2, &loads);
    try expectEveryAllocationFails(&v2, null, &.{ "--paths", "rules/inner.bzl" }, command.exit_fail, "",
        "buildrules: affected: graph error\nthe graph at trunk 1 has table `loads` at version 2, which this reader does not read\n");
    try expectEveryAllocationFails(&ms, null, &.{ "--paths", "lib/README.md", "app/main.c", "--json" }, command.exit_ok,
        \\{
        \\  "trunk": 1,
        \\  "rule_files": "loads",
        \\  "notes": [
        \\    "no target owns `lib/README.md` at trunk 1"
        \\  ],
        \\  "waves": [
        \\    [
        \\      {
        \\        "target": "root//app:bin",
        \\        "key": null,
        \\        "kind": "cxx_binary",
        \\        "tests": [
        \\          "root//app:bin_test"
        \\        ]
        \\      }
        \\    ],
        \\    [
        \\      {
        \\        "target": "root//app:bin_test",
        \\        "key": null,
        \\        "kind": "cxx_test",
        \\        "tests": []
        \\      }
        \\    ]
        \\  ]
        \\}
        \\
    , "");
    var unrecorded: kit.MemStore = .{};
    defer unrecorded.deinit();
    try populate(&unrecorded, &packages, null, &.{});
    var wide: kit.MemStore = .{};
    defer wide.deinit();
    try populate(&wide, &.{.{ .dir = src("wide"), .nodes = &wide_nodes }}, 1, &.{});
    try expectEveryAllocationFails(&wide, null, &.{ "--paths", "wide/in.c", "--needed-for", "//wide:top" }, command.exit_ok,
        \\0 root//wide:w0 cxx_library
        \\0 root//wide:w1 cxx_library
        \\0 root//wide:w2 cxx_library
        \\0 root//wide:w3 cxx_library
        \\0 root//wide:w4 cxx_library
        \\0 root//wide:w5 cxx_library
        \\0 root//wide:w6 cxx_library
        \\0 root//wide:w7 cxx_library
        \\1 root//wide:top cxx_library
        \\
    , loads_line);
    try expectEveryAllocationFails(&unrecorded, null, &.{ "--paths", "rules/defs.bzl", "cyc/BUCK" }, command.exit_ok, "0 root//rules:defs_export export_file\n", unrecorded_line ++
        "buildrules: affected: note: no target owns `cyc/BUCK` at trunk 1\n" ++
        "buildrules: affected: note: rule file `rules/defs.bzl`: the graph at trunk 1 records no loads (its manifest lists no table `loads`), so the packages that load it are not marked\n");
}
