//! produce.zig: the graph of a checkout made in full: each package's targets, its `validity` row (what its evaluation read, the edges of its
//! loads, whether it holds a configuration target), the `files` rows, a package that fails to evaluate, and what the run refuses.

const std = @import("std");
const Allocator = std.mem.Allocator;
const bg = @import("buck2_graph");
const check_corpus = @import("check_corpus");
const labels = @import("labels");
const query = @import("query");
const rule = @import("rule");
const tree = @import("tree");
const kit = @import("kit_test.zig");
const produce = @import("produce.zig");
const gs = bg.graph;
const gt = bg.tables;
const vt = bg.validity;
const table = gs.table;
const h64 = table.keys.h64;
const t = std.testing;

/// The decoded `validity` row of `package` (`cell//dir`) among `rows`; null when there is none.
fn validityOf(a: Allocator, rows: []const table.Entry, package: []const u8) !?vt.Package {
    for (rows) |e| {
        if (!std.mem.eql(u8, e.key, &vt.key(h64(package)))) continue;
        return try vt.decodePackage(a, e.value);
    }
    return null;
}

fn hasRow(rows: []const table.Entry, key: []const u8) bool {
    for (rows) |e| {
        if (std.mem.eql(u8, e.key, key)) return true;
    }
    return false;
}

test "produce: every package of the checkout has a validity row that holds what its evaluation read, and the tables are those of its targets" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var store: query.write_graph.MemoryStore = .{ .a = a };
    var f: kit.Fixture = undefined;
    try f.init(a, try kit.world(a));
    const s = try kit.writeFull(a, &f, store.store(), "main", 1, null);
    try t.expectEqual(@as(usize, 4), s.packages);
    try t.expectEqual(@as(usize, 4), s.evaluated);
    try t.expectEqual(@as(usize, 0), s.reused);
    try t.expectEqual(@as(usize, 0), s.failed.len);

    const validity = try kit.tableRows(a, store.store(), "main", s.digest, "validity");
    try t.expectEqual(@as(usize, 4), validity.len);
    // The packages of the root cell that hold a BUCK file, not the ignored directory's nor another cell's.
    for ([_][]const u8{ "root//", "root//cfg", "root//p", "root//q" }) |name| {
        const v = (try validityOf(a, validity, name)).?;
        try t.expectEqualStrings(name, v.package);
        const e = v.outcome.evaluated;
        // Only `cfg` holds configuration rules' targets.
        try t.expectEqual(std.mem.eql(u8, name, "root//cfg"), e.configuration);
    }
    try t.expect((try validityOf(a, validity, "root//skip")) == null);
    try t.expect((try validityOf(a, validity, "other//")) == null);

    const p = (try validityOf(a, validity, "root//p")).?;
    try t.expectEqualStrings("root//p/BUCK", p.build_file);
    const calls = p.outcome.evaluated.calls;
    // The build file read with the digest of its bytes, and the files it names looked at.
    var read_build = false;
    var saw_source = false;
    for (calls) |c| {
        if (c.op == .read and std.mem.eql(u8, c.path, "p/BUCK")) {
            read_build = true;
            try t.expectEqualSlices(u8, &tree.sha256(kit.p_build), &c.seen.digest);
        }
        if (std.mem.eql(u8, c.path, "p/base.c")) saw_source = true;
    }
    try t.expect(read_build);
    try t.expect(saw_source);
    // The edge of its load of the rule file.
    var loads_defs = false;
    for (p.outcome.evaluated.loads) |l| {
        if (std.mem.eql(u8, l.loader, "root//p/BUCK") and std.mem.eql(u8, l.loaded, "root//defs.bzl")) loads_defs = true;
    }
    try t.expect(loads_defs);

    // The table of the edges of the loads has the edge, from the file loaded to the file that loads it.
    const loads = try kit.tableRows(a, store.store(), "main", s.digest, "loads");
    try t.expect(hasRow(loads, &gt.edgeKey(gt.edge_load, h64("root//defs.bzl"), h64("root//p/BUCK"))));

    // The targets of every package but those of `cfg`'s configuration rules' are not left out: the `targets` table names each target.
    const targets = try kit.tableRows(a, store.store(), "main", s.digest, "targets");
    for ([_][]const u8{ "root//:all", "root//cfg:linux", "root//p:base", "root//p:lib", "root//p:viaext", "root//p:globbed", "root//q:top", "root//q:solo" }) |label| {
        try t.expect(hasRow(targets, &h64(label)));
    }
    try t.expect(!hasRow(targets, &h64("root//skip:s")));
    // The one source file the targets name, and the targets that name it.
    const files = try kit.tableRows(a, store.store(), "main", s.digest, "files");
    try t.expectEqual(@as(usize, 1), files.len);
    const file = try gt.decodeFile(a, files[0].value);
    try t.expectEqualStrings("p/base.c", file.path);
    try t.expectEqual(gt.FileState.file, file.state);
    try t.expectEqualSlices(u8, &tree.sha256("int base;\n"), &file.sha256);
    try t.expectEqual(@as(usize, 2), file.owners.len);
}

test "produce: evaluating one package gives its nodes and its package row, or the message it failed with" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: kit.Fixture = undefined;
    try f.init(a, try kit.adding(a, try kit.world(a), "bad/BUCK", "fail(\"boom\")\n"));
    const o = f.options(t.allocator, null);
    const globals = try check_corpus.evaluate.natives(a);

    const cfg = try produce.evaluate(a, o, globals, .{ .cell = "root", .path = "cfg" });
    try t.expectEqualStrings("root//cfg", cfg.package);
    try t.expect(cfg.row != null);
    try t.expectEqual(@as(usize, 6), cfg.nodes.len);
    try t.expect(cfg.configuration);
    try t.expect(cfg.failed == null);

    const p = try produce.evaluate(a, o, globals, .{ .cell = "root", .path = "p" });
    try t.expectEqual(@as(usize, 8), p.nodes.len);
    try t.expect(!p.configuration);
    try t.expect(p.loads.len > 0);

    const bad = try produce.evaluate(a, o, globals, .{ .cell = "root", .path = "bad" });
    try t.expectEqualStrings("root//bad", bad.package);
    try t.expect(bad.row == null);
    try t.expectEqual(@as(usize, 0), bad.nodes.len);
    try t.expectEqual(@as(usize, 0), bad.loads.len);
    try t.expect(!bad.configuration);
    try t.expect(std.mem.startsWith(u8, bad.failed.?, "Error evaluating build file: `root//bad/BUCK`\n"));
    const v = try vt.decodePackage(a, bad.validity.value);
    try t.expectEqualStrings(bad.failed.?, v.outcome.failed);
    try t.expectEqualStrings("root//bad", bad.validity.package);
}

test "produce: a checkout whose directories cannot be listed, a platform that is no platform and a source that cannot be read are refused, each with its reason" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: kit.Fixture = undefined;
    try f.init(a, try kit.world(a));
    var why: []const u8 = "";

    var unlisted: kit.Fault = .{ .inner = f.repo.tree(), .list = true };
    var o = f.options(t.allocator, null);
    o.repository = unlisted.asTree();
    try t.expectError(error.Refused, produce.full(a, o, &why));
    try t.expectEqualStrings("cannot list ``: the directory cannot be listed", why);

    const nowhere: labels.Label = .{ .cell = "root", .package = "cfg", .name = "nowhere" };
    const o_cfg = f.options(t.allocator, .{ .platform = nowhere, .engine = "engine 1" });
    try t.expectError(error.Refused, produce.full(a, o_cfg, &why));
    try t.expect(std.mem.indexOf(u8, why, "nowhere") != null);

    // The digest of the source `p/base.c` fails, as an unreadable file's does: the graph records no state for it, so the run is refused.
    var unreadable: kit.Fault = .{ .inner = f.repo.tree(), .digest = "p/base.c" };
    var o_src = f.options(t.allocator, null);
    o_src.repository = unreadable.asTree();
    try t.expectError(error.Refused, produce.full(a, o_src, &why));
    try t.expectEqualStrings("cannot read `p/base.c`: refused by the test", why);
}

test "produce: a run over a checkout with no package gives a graph with no target" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var store: query.write_graph.MemoryStore = .{ .a = a };
    var f: kit.Fixture = undefined;
    const rules = try kit.rulesText(a);
    try f.init(a, &.{.{ "RULES.toml", rules }});
    const s = try kit.writeFull(a, &f, store.store(), "main", 1, null);
    try t.expectEqual(@as(usize, 0), s.packages);
    try t.expectEqual(@as(usize, 0), (try kit.tableRows(a, store.store(), "main", s.digest, "validity")).len);
}

/// `evaluateIn` of the packages of kit_test.zig's `mini` (two that evaluate, one that fails), the session and the evaluation's own allocations
/// made from the allocator that refuses: `evaluate` gives them an arena, which asks for memory only when a chunk is full.
const SweptEvaluation = struct {
    f: *kit.Fixture,
    globals: rule.package.Natives,

    fn run(s: SweptEvaluation, a: Allocator, refused: bool) !void {
        const o = s.f.options(a, null);
        for ([_][]const u8{ "cfg", "m", "x" }) |dir| {
            const e = try produce.evaluateIn(a, a, o, s.globals, .{ .cell = "root", .path = dir });
            if (refused) continue;
            try t.expectEqual(std.mem.eql(u8, dir, "x"), e.failed != null);
            try t.expectEqual(!std.mem.eql(u8, dir, "x"), e.row != null);
        }
    }
};

test "produce: with each allocation of a package's evaluation refused in turn, the package is evaluated, or the run runs out of memory" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: kit.Fixture = undefined;
    try f.init(a, try kit.mini(a));
    try kit.sweep(SweptEvaluation{ .f = &f, .globals = try check_corpus.evaluate.natives(a) }, SweptEvaluation.run);
}

/// A run over `mini` whose source `m/a.c` cannot be read, with each allocation refused in turn: the run is refused with the reason of the
/// path, or it runs out of memory.
const SweptRefusal = struct {
    f: *kit.Fixture,

    fn run(s: SweptRefusal, a: Allocator, refused: bool) !void {
        var unreadable: kit.Fault = .{ .inner = s.f.repo.tree(), .digest = "m/a.c" };
        var o = s.f.options(a, null);
        o.repository = unreadable.asTree();
        var why: []const u8 = "";
        if (produce.full(a, o, &why)) |_| return error.TestUnexpectedResult else |e| if (e != error.Refused) return e;
        if (refused) return;
        try t.expectEqualStrings("cannot read `m/a.c`: refused by the test", why);
    }
};

test "produce: with each allocation refused in turn, a run over a source that cannot be read is refused with its reason, or runs out of memory" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: kit.Fixture = undefined;
    try f.init(a, try kit.mini(a));
    try kit.sweep(SweptRefusal{ .f = &f }, SweptRefusal.run);
}
