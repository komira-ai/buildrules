//! An overlay is the graph of the tree it was made for: read through its manifest, every table holds, row for row, what the graph of the same
//! checkout made in full holds (overlay_kit_test.zig's `expectFull`); only the owners of the edited paths and the packages whose `validity`
//! row the edits reach are evaluated; and the readers of a stored graph (engine/query's `Stored`, `affected`) read it as they read any other.

const std = @import("std");
const Allocator = std.mem.Allocator;
const query = @import("query");
const bg = @import("buck2_graph");
const kit = @import("kit_test.zig");
const ok = @import("overlay_kit_test.zig");
const overlay = @import("overlay.zig");
const h64 = bg.graph.table.keys.h64;
const t = std.testing;

/// `p/BUCK` with `q`'s target `solo` depending on `//p:base`.
fn withDep(a: Allocator, files: []const kit.File) ![]const kit.File {
    const q = try std.mem.replaceOwned(u8, a, kit.q_build, "lib(name = \"solo\")", "lib(name = \"solo\", deps = [\"//p:base\"])");
    return kit.replacing(a, files, "q/BUCK", q);
}

test "overlay: a build file edit adding a dependency changes the target's edges and its dependency's rdeps, and evaluates that package alone (defect: an edge of the new evaluation left out)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const before = try kit.world(a);
    var run: ok.Run = undefined;
    try run.init(a, before, try withDep(a, before));
    var why: []const u8 = "";
    const made = try run.overlayOf(a, &.{"q/BUCK"}, null, &why);
    try t.expectEqual(@as(usize, 1), made.counts.owners);
    try t.expectEqual(@as(usize, 1), made.counts.evaluated());
    try t.expectEqual(@as(u64, 1), made.trunk);

    var f: query.graph.Failure = .{};
    var old = try run.stored(a, run.base);
    defer old.deinit();
    var new = try run.stored(a, made.digest);
    defer new.deinit();
    try t.expectEqual(@as(usize, 0), (try old.view().deps(a, ok.id("q", "solo"), &f)).len);
    try ok.expectTexts(&.{"root//p:base"}, try ok.texts(a, try new.view().deps(a, ok.id("q", "solo"), &f)));
    const was = try ok.texts(a, try old.view().rdeps(a, ok.id("p", "base"), &f));
    const now = try ok.texts(a, try new.view().rdeps(a, ok.id("p", "base"), &f));
    var want: std.ArrayList([]const u8) = .empty;
    try want.appendSlice(a, was);
    try want.append(a, "root//q:solo");
    std.mem.sort([]const u8, want.items, {}, struct {
        fn less(_: void, x: []const u8, y: []const u8) bool {
            return std.mem.lessThan(u8, x, y);
        }
    }.less);
    try ok.expectTexts(want.items, now);
    try run.expectFull(a, made);
}

test "overlay: a source-only edit changes no node, and the package whose validity row stat-ed the source is evaluated again and its targets are affected (defect: a source edit that reaches no package by validity)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const before = try kit.world(a);
    var run: ok.Run = undefined;
    // The size changes, so the stat `p` made of it does not see what it saw.
    try run.init(a, before, try kit.replacing(a, before, "p/base.c", "int base; int more;\n"));
    var why: []const u8 = "";
    const made = try run.overlayOf(a, &.{"p/base.c"}, null, &why);
    try t.expectEqual(@as(usize, 0), made.counts.owners);
    try t.expectEqual(@as(usize, 1), made.counts.by_validity);
    try t.expectEqual(@as(usize, 1), made.counts.evaluated());
    // No target, node or edge row changed: the file's row (its digest) and the package's `validity` row (what its stat saw) did.
    try ok.expectTexts(&.{ "files", "validity" }, try ok.tableNames(a, made));
    try run.expectFull(a, made);

    var s = try run.stored(a, made.digest);
    defer s.deinit();
    var f: query.graph.Failure = .{};
    const answer = try query.affected.affected(a, &s, &.{.{ .path = "p/base.c" }}, null, &f);
    try ok.expectTexts(&.{ "root//p:base", "root//p:globbed" }, try waveTexts(a, answer.waves[0]));
}

test "overlay: a source edit that keeps the file's size changes its files row alone, and evaluates no package: the package whose calls still see what they saw is held (defect: a package evaluated when its validity holds)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const before = try kit.world(a);
    var run: ok.Run = undefined;
    try run.init(a, before, try kit.replacing(a, before, "p/base.c", "int bass;\n"));
    var counting: ok.Counting = .{ .o = run.after.options(t.allocator, null), .a = a };
    var why: []const u8 = "";
    const made = try run.overlayOf(a, &.{"p/base.c"}, counting.analyzer(), &why);
    try t.expectEqual(@as(usize, 1), made.counts.held);
    try t.expectEqual(@as(usize, 0), made.counts.evaluated());
    try t.expectEqual(@as(usize, 0), counting.asked.items.len);
    try ok.expectTexts(&.{"files"}, try ok.tableNames(a, made));
    try run.expectFull(a, made);
}

fn waveTexts(a: Allocator, wave: []const query.affected.Target) ![]const []const u8 {
    const ids = try a.alloc(query.graph.Id, wave.len);
    for (wave, ids) |x, *y| y.* = x.label;
    return ok.texts(a, ids);
}

test "overlay: an edit deleting a target removes its rows: a reader finds no node of it and no edge to it (defect: tombstone missing)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const before = try kit.world(a);
    const p = try std.mem.replaceOwned(u8, a, kit.p_build, "gen(name = \"gen\")\n", "");
    var run: ok.Run = undefined;
    try run.init(a, before, try kit.replacing(a, before, "p/BUCK", p));
    var why: []const u8 = "";
    const made = try run.overlayOf(a, &.{"p/BUCK"}, null, &why);
    for (made.tables) |x| {
        if (std.mem.eql(u8, x.name, "targets")) try t.expectEqual(@as(usize, 1), x.count.tombstones);
    }
    const rows = try kit.tableRows(a, run.store.store(), ok.space, made.digest, "targets");
    for (rows) |e| try t.expect(!std.mem.eql(u8, e.key, &h64("root//p:gen")));

    var s = try run.stored(a, made.digest);
    defer s.deinit();
    var f: query.graph.Failure = .{};
    try t.expectError(error.QueryFailed, s.view().node(a, ok.id("p", "gen"), &f));
    try t.expectEqual(query.graph.Class.missing, f.class);
    for (try ok.texts(a, try s.view().rdeps(a, ok.id("p", "base"), &f))) |x| try t.expect(!std.mem.eql(u8, x, "root//p:gen"));
    try run.expectFull(a, made);
}

test "overlay: a removed build file removes its package, its targets, its loads and its validity row (defect: the rows of a removed package kept)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const before = try kit.world(a);
    var run: ok.Run = undefined;
    try run.init(a, before, try kit.removing(a, before, "q/BUCK"));
    var counting: ok.Counting = .{ .o = run.after.options(t.allocator, null), .a = a };
    var why: []const u8 = "";
    const made = try run.overlayOf(a, &.{"q/BUCK"}, counting.analyzer(), &why);
    try t.expectEqual(@as(usize, 1), made.counts.removed);
    try t.expectEqual(@as(usize, 0), counting.asked.items.len);
    var s = try run.stored(a, made.digest);
    defer s.deinit();
    var f: query.graph.Failure = .{};
    try t.expectError(error.QueryFailed, s.view().byPattern(a, .{ .package = .{ .cell = "root", .path = "q" } }, &f));
    try run.expectFull(a, made);
}

/// The five edits of "equals a full re-evaluation", each a checkout and the paths edited.
const Edit = struct { what: []const u8, path: []const u8 };
const five = [_]Edit{
    .{ .what = "a rule file's default of an attribute", .path = "defs.bzl" },
    .{ .what = "a build file that adds a target and a dependency", .path = "p/BUCK" },
    .{ .what = "a source whose size changes", .path = "p/base.c" },
    .{ .what = "a new build file", .path = "n/BUCK" },
    .{ .what = "a removed build file", .path = "q/BUCK" },
};

/// `files` with the edit `e` made.
fn edited(a: Allocator, files: []const kit.File, e: Edit) ![]const kit.File {
    if (std.mem.eql(u8, e.path, "defs.bzl")) return kit.replacing(a, files, "defs.bzl", try std.mem.replaceOwned(u8, a, kit.defs_bzl, "default = \"a\"", "default = \"b\""));
    if (std.mem.eql(u8, e.path, "p/BUCK")) return kit.replacing(a, files, "p/BUCK", try std.mem.replaceOwned(u8, a, kit.textOf(files, "p/BUCK").?, "lib(name = \"lib\", deps = [\":base\"], visibility = [\"PUBLIC\"])\n", "lib(name = \"extra\", deps = [\":base\"])\nlib(name = \"lib\", deps = [\":base\", \":extra\"], visibility = [\"PUBLIC\"])\n"));
    if (std.mem.eql(u8, e.path, "p/base.c")) return kit.replacing(a, files, "p/base.c", "int base; int more;\n");
    if (std.mem.eql(u8, e.path, "n/BUCK")) return kit.adding(a, files, "n/BUCK", "load(\"//:defs.bzl\", \"lib\")\nlib(name = \"fresh\", srcs = [\"f.c\"], deps = [\"//p:base\"])\n");
    return kit.removing(a, files, e.path);
}

test "overlay: the overlay read equals a full re-evaluation for each of five edits, and for the five made at once (defect: any row of the overlay that is not the full graph's)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const before = try kit.world(a);
    var all = before;
    var paths: [five.len][]const u8 = undefined;
    for (five, &paths) |e, *p| {
        var run: ok.Run = undefined;
        try run.init(a, before, try edited(a, before, e));
        var why: []const u8 = "";
        const made = try run.overlayOf(a, &.{e.path}, null, &why);
        run.expectFull(a, made) catch |err| {
            std.debug.print("the overlay of {s} is not the full graph\n", .{e.what});
            return err;
        };
        all = try edited(a, all, e);
        p.* = e.path;
    }
    var run: ok.Run = undefined;
    try run.init(a, before, all);
    var why: []const u8 = "";
    try run.expectFull(a, try run.overlayOf(a, &paths, null, &why));
}

test "overlay: the packages evaluated are the owner packages plus the dependents by validity, each asked of the analyzer once (defect: a package evaluated that no edit reaches)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const before = try kit.world(a);
    // Owners: `q` (its build file) and `n` (new). By validity: `p` (a stat of its source). `docs/notes.txt` is in no package, and no
    // package read it.
    var after = try withDep(a, before);
    after = try kit.replacing(a, after, "p/base.c", "int base; int more;\n");
    after = try kit.adding(a, after, "n/BUCK", "load(\"//:defs.bzl\", \"lib\")\nlib(name = \"fresh\")\n");
    after = try kit.replacing(a, after, "docs/notes.txt", "more notes\n");
    var run: ok.Run = undefined;
    try run.init(a, before, after);
    var counting: ok.Counting = .{ .o = run.after.options(t.allocator, null), .a = a };
    var why: []const u8 = "";
    const made = try run.overlayOf(a, &.{ "q/BUCK", "p/base.c", "n/BUCK", "docs/notes.txt" }, counting.analyzer(), &why);
    try t.expectEqual(@as(usize, 4), made.counts.base);
    try t.expectEqual(@as(usize, 2), made.counts.owners);
    try t.expectEqual(@as(usize, 1), made.counts.added);
    try t.expectEqual(@as(usize, 1), made.counts.by_validity);
    try t.expectEqual(@as(usize, 0), made.counts.failed_before);
    try t.expectEqual(made.counts.owners + made.counts.by_validity, made.counts.evaluated());
    try ok.expectTexts(&.{ "root//n", "root//p", "root//q" }, counting.asked.items);
    try run.expectFull(a, made);
}

test "overlay: no edit gives the base graph's own manifest, and no table is written (defect: rows written for an edit of nothing)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const before = try kit.world(a);
    var run: ok.Run = undefined;
    try run.init(a, before, before);
    var why: []const u8 = "";
    const made = try run.overlayOf(a, &.{}, null, &why);
    try t.expectEqualSlices(u8, &run.base, &made.digest);
    try t.expectEqual(@as(usize, 0), made.tables.len);
    try t.expectEqual(@as(usize, 4), made.counts.base);
    try t.expectEqual(@as(usize, 0), made.counts.evaluated());
}

test "overlay: the same base, tree and edits give the same manifest, and the overlay is no head of the space (defect: an overlay that moves the head)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const before = try kit.world(a);
    var run: ok.Run = undefined;
    try run.init(a, before, try withDep(a, before));
    var why: []const u8 = "";
    const first = try run.overlayOf(a, &.{"q/BUCK"}, null, &why);
    const second = try run.overlayOf(a, &.{ "q/BUCK", "q/BUCK" }, null, &why);
    try t.expectEqualSlices(u8, &first.digest, &second.digest);
    const h = try bg.graph.head.read(t.allocator, run.store.store(), ok.space);
    try t.expectEqualSlices(u8, &run.base, &h.head.manifest);
}

test "overlay: a package that failed in the base graph is evaluated again, and one that still fails keeps its message (defect: a failed package left out of the overlay)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const before = try kit.mini(a);
    var run: ok.Run = undefined;
    try run.init(a, before, before);
    var why: []const u8 = "";
    const made = try run.overlayOf(a, &.{}, null, &why);
    try t.expectEqual(@as(usize, 1), made.counts.failed_before);
    try t.expectEqual(@as(usize, 1), made.failed.len);
    try t.expectEqualStrings("root//x", made.failed[0].package);
    try t.expect(std.mem.indexOf(u8, made.failed[0].message, "boom") != null);
    try run.expectFull(a, made);

    // Fixed: its targets are in the overlay.
    var fixed: ok.Run = undefined;
    try fixed.init(a, before, try kit.replacing(a, before, "x/BUCK", "load(\"//:defs.bzl\", \"lib\")\nlib(name = \"x\", deps = [\"//m:b\"])\n"));
    const again = try fixed.overlayOf(a, &.{"x/BUCK"}, null, &why);
    try t.expectEqual(@as(usize, 0), again.failed.len);
    try fixed.expectFull(a, again);
}

/// A rule file `lib.bzl` that loads `defs.bzl` and gives its rule on; `p` and `q` load it.
fn viaLib(a: Allocator, files: []const kit.File, q_too: bool) ![]const kit.File {
    var out = try kit.adding(a, files, "lib.bzl", "load(\"//:defs.bzl\", _lib = \"lib\")\nlib = _lib\n");
    out = try kit.replacing(a, out, "p/BUCK", try std.mem.replaceOwned(u8, a, kit.p_build, "load(\"//:defs.bzl\", \"gen\", \"lib\")", "load(\"//:defs.bzl\", \"gen\")\nload(\"//:lib.bzl\", \"lib\")"));
    if (q_too) out = try kit.replacing(a, out, "q/BUCK", try std.mem.replaceOwned(u8, a, kit.q_build, "load(\"//:defs.bzl\", \"lib\")", "load(\"//:lib.bzl\", \"lib\")"));
    return out;
}

test "overlay: a load edge a package stops following is kept while a package not evaluated again still follows it, and taken away when none does (defect: a shared load edge tombstoned, or one no package follows kept)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const world = try kit.world(a);
    for ([_]bool{ true, false }) |q_too| {
        const before = try viaLib(a, world, q_too);
        // `p` loads `defs.bzl` itself again: the edge from `lib.bzl` to `defs.bzl` is `q`'s alone, or no package's.
        const after = try kit.replacing(a, before, "p/BUCK", kit.p_build);
        var run: ok.Run = undefined;
        try run.init(a, before, after);
        var why: []const u8 = "";
        const made = try run.overlayOf(a, &.{"p/BUCK"}, null, &why);
        try t.expectEqual(@as(usize, 1), made.counts.evaluated());
        try run.expectFull(a, made);
    }
}

test "overlay: a load edge a package stops following is kept while a build file not evaluated again reaches it up a chain of rule files, the root's build file too (defect: an edge reached only through rule files tombstoned)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for (std.enums.values(ok.Reacher)) |reacher| {
        const c = try ok.chain(a, reacher);
        var run: ok.Run = undefined;
        try run.init(a, c[0], c[1]);
        var why: []const u8 = "";
        const made = try run.overlayOf(a, &.{"p/BUCK"}, null, &why);
        try t.expectEqual(@as(usize, 1), made.counts.evaluated());
        try t.expectEqual(@as(usize, 0), made.failed.len);
        try run.expectFull(a, made);
    }
}

test "overlay: a base graph written with table configured gives an overlay that lists none, whose readers answer that it records no configured target (defect: stale configured rows read at the tree)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const before = try kit.world(a);
    var store: query.write_graph.MemoryStore = .{ .a = a };
    var old: kit.Fixture = undefined;
    try old.init(a, before);
    const base = try kit.writeFull(a, &old, store.store(), ok.space, 1, kit.configure);
    var run: ok.Run = .{ .store = store, .base = base.digest, .after = undefined };
    try run.after.init(a, try withDep(a, before));
    var why: []const u8 = "";
    const made = try run.overlayOn(a, run.base, run.store.store(), &.{"q/BUCK"}, null, &why);
    var r = try bg.graph.GraphReader.open(t.allocator, run.store.store(), ok.space, .{ .manifest = made.digest });
    defer r.deinit();
    try t.expect(bg.graph.manifest.schemaVersion(r.manifest(), "configured") == null);
    for (r.manifest().tables) |x| try t.expect(!std.mem.eql(u8, x.name, "configured"));
    try run.expectFull(a, made);
    // No edit: no row differs, and the overlay is the base itself, whose `configured` still holds at the tree.
    const same = try run.overlayOn(a, run.base, run.store.store(), &.{}, null, &why);
    try t.expectEqualSlices(u8, &run.base, &same.digest);
}

test "overlay: a directory named as a source keeps its row when a file is added in it, and an edit below a package that no call read changes nothing (defect: a directory's row given owners, or an unread edit evaluating a package)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const before = try ok.directoryWorld(a);
    const after = try kit.adding(a, before, "q/data/two.txt", "two\n");
    var run: ok.Run = undefined;
    try run.init(a, before, after);
    var why: []const u8 = "";
    const made = try run.overlayOf(a, &.{"q/data/two.txt"}, null, &why);
    try run.expectFull(a, made);
    // `solo` evaluated: the rows above are of a target that names a directory.
    try t.expectEqual(@as(usize, 0), made.failed.len);
    var s = try run.stored(a, made.digest);
    defer s.deinit();
    var f: query.graph.Failure = .{};
    _ = try s.view().node(a, ok.id("q", "solo"), &f);

    // The named file in the directory changes: its row's digest, its owners still the target that names it and the one that names the directory.
    var edit: ok.Run = undefined;
    try edit.init(a, before, try kit.replacing(a, before, "q/data/one.txt", "ONE\n"));
    try edit.expectFull(a, try edit.overlayOf(a, &.{"q/data/one.txt"}, null, &why));
}
