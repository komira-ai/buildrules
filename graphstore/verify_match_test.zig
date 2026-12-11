//! deps_rdeps_owner_match_uquery: the verifier, on the pinned input. For every target of it, `deps` read from `edges` and `rdeps` read from
//! `edges_rev` equal Buck2's answers, and for every path, the owners read from `files` equal Buck2's `owner`, at trunk 1 (a base) and at trunk
//! 2 (a delta read through its base). Red if a reverse edge is missing, if an edge's direction is swapped, or if a path maps to the wrong
//! target: each of those is written into a table on purpose here and found, named in an exact line. A dependent of another cell in Buck2's
//! `rdeps` answer is not compared (the tables hold the cell's targets alone); one of the cell is.
const std = @import("std");
const Allocator = std.mem.Allocator;
const T = @import("table.zig");
const keys = @import("keys.zig");
const mf = @import("manifest.zig");
const R = @import("reader.zig");
const gt = @import("graph_tables.zig");
const fb = @import("from_buck2.zig");
const vf = @import("verify.zig");
const G = @import("graph_testkit.zig");
const B = @import("buck2_testkit.zig");
const t = std.testing;

const Answers3 = struct {
    deps: vf.Answers,
    rdeps: vf.Answers,
    owner: vf.Answers,

    fn init(deps: []const u8, rdeps: []const u8, owner: []const u8) !Answers3 {
        var d = try vf.parseAnswers(t.allocator, deps);
        errdefer d.deinit();
        var r = try vf.parseAnswers(t.allocator, rdeps);
        errdefer r.deinit();
        return .{ .deps = d, .rdeps = r, .owner = try vf.parseAnswers(t.allocator, owner) };
    }

    fn deinit(x: *Answers3) void {
        x.deps.deinit();
        x.rdeps.deinit();
        x.owner.deinit();
    }
};

/// Verifies the graph the manifest `d` names against the answers, for the sample of `g`; the differences go to `log`.
fn check(store: anytype, d: mf.Digest, g: *const fb.Graph, ans: *const Answers3, log: *std.Io.Writer) !vf.Report {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const s = try vf.sample(arena.allocator(), g, 200);
    var r = try R.GraphReader.open(t.allocator, store, B.space, .{ .manifest = d });
    defer r.deinit();
    return vf.verify(t.allocator, &r, .{ .labels = s.labels, .paths = s.paths, .deps = &ans.deps, .rdeps = &ans.rdeps, .owner = &ans.owner }, log);
}

test "deps_rdeps_owner_match_uquery: every target and path of the pinned input reads as Buck2 answers, at a base and at a delta" {
    var x = try B.Tmp.init(1);
    defer x.deinit();
    var ms: G.MemStore = .{};
    defer ms.deinit();
    var log: std.Io.Writer.Allocating = .init(t.allocator);
    defer log.deinit();

    var g1 = try B.build(t.allocator, B.subset, x.repo);
    defer g1.deinit();
    const base = try fb.writeBase(t.allocator, ms.store(), B.space, 1, &g1);
    var a1 = try Answers3.init(B.subset_deps, B.subset_rdeps, B.subset_owner);
    defer a1.deinit();
    const r1 = try check(ms.store(), base.digest, &g1, &a1, &log.writer);
    try t.expectEqual(vf.Report{ .targets = 13, .deps_equal = 13, .rdeps_equal = 13, .paths = 18, .owners_equal = 18 }, r1);
    try t.expectEqual(@as(usize, 0), r1.mismatches());

    try x.at(2);
    var g2 = try B.build(t.allocator, B.next, x.repo);
    defer g2.deinit();
    const delta = try fb.writeDelta(t.allocator, ms.store(), B.space, 2, &g2, base.digest);
    var a2 = try Answers3.init(B.next_deps, B.next_rdeps, B.next_owner);
    defer a2.deinit();
    const r2 = try check(ms.store(), delta.digest, &g2, &a2, &log.writer);
    try t.expectEqual(vf.Report{ .targets = 13, .deps_equal = 13, .rdeps_equal = 13, .paths = 20, .owners_equal = 20 }, r2);
    try t.expectEqualStrings("", log.written());
}

/// A copy of `g` whose table `id` holds `rows` (sorted here); the rest is `g`'s. Not deinited: it borrows `g`'s arena.
fn withRows(g: *const fb.Graph, id: gt.Id, rows: []T.Entry) fb.Graph {
    std.mem.sort(T.Entry, rows, {}, struct {
        fn less(_: void, p: T.Entry, q: T.Entry) bool {
            return std.mem.lessThan(u8, p.key, q.key);
        }
    }.less);
    var out = g.*;
    out.rows[@intFromEnum(id)] = rows;
    return out;
}

/// The rows of table `id` of `g` without the one whose key is `key`, allocated with `a`.
fn without(a: Allocator, g: *const fb.Graph, id: gt.Id, key: []const u8) ![]T.Entry {
    var out: std.ArrayList(T.Entry) = .empty;
    for (g.of(id)) |e| {
        if (!std.mem.eql(u8, e.key, key)) try out.append(a, e);
    }
    try t.expectEqual(g.of(id).len - 1, out.items.len);
    return out.items;
}

const main_zig = "buildrules//cli:main.zig";
const site_test = "buildrules//site:test";

/// Writes the graph `bad` as a base and returns the verification against the answers of trunk 1, its differences in `log`.
fn verifyBad(bad: *const fb.Graph, g: *const fb.Graph, log: *std.Io.Writer.Allocating) !vf.Report {
    var ms: G.MemStore = .{};
    defer ms.deinit();
    const w = try fb.writeBase(t.allocator, ms.store(), B.space, 1, bad);
    var ans = try Answers3.init(B.subset_deps, B.subset_rdeps, B.subset_owner);
    defer ans.deinit();
    return check(ms.store(), w.digest, g, &ans, &log.writer);
}

test "deps_rdeps_owner_match_uquery: a missing reverse edge is a difference" {
    var x = try B.Tmp.init(1);
    defer x.deinit();
    var g = try B.build(t.allocator, B.subset, x.repo);
    defer g.deinit();
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const key = gt.edgeKey(gt.edge_dep, keys.h64(main_zig), keys.h64(site_test));
    const bad = withRows(&g, .edges_rev, try without(arena.allocator(), &g, .edges_rev, &key));
    var log: std.Io.Writer.Allocating = .init(t.allocator);
    defer log.deinit();
    const rep = try verifyBad(&bad, &g, &log);
    try t.expectEqual(vf.Report{ .targets = 13, .deps_equal = 13, .rdeps_equal = 12, .paths = 18, .owners_equal = 18 }, rep);
    try t.expectEqual(@as(usize, 1), rep.mismatches());
    try t.expectEqualStrings("rdeps buildrules//cli:main.zig: missing buildrules//site:test; extra (none)\n", log.written());
}

test "deps_rdeps_owner_match_uquery: an edge with its direction swapped is a difference" {
    var x = try B.Tmp.init(1);
    defer x.deinit();
    var g = try B.build(t.allocator, B.subset, x.repo);
    defer g.deinit();
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // site:test -> cli:main.zig written as cli:main.zig -> site:test.
    const fwd = gt.edgeKey(gt.edge_dep, keys.h64(site_test), keys.h64(main_zig));
    var rows: std.ArrayList(T.Entry) = .fromOwnedSlice(try without(a, &g, .edges, &fwd));
    try rows.append(a, .{ .key = try a.dupe(u8, &gt.edgeKey(gt.edge_dep, keys.h64(main_zig), keys.h64(site_test))), .value = try gt.encodeEdge(a, site_test) });
    const bad = withRows(&g, .edges, rows.items);
    var log: std.Io.Writer.Allocating = .init(t.allocator);
    defer log.deinit();
    const rep = try verifyBad(&bad, &g, &log);
    try t.expectEqual(@as(usize, 11), rep.deps_equal);
    try t.expectEqual(@as(usize, 2), rep.mismatches());
    try t.expectEqualStrings(
        "deps buildrules//cli:main.zig: missing (none); extra buildrules//site:test\n" ++
            "deps buildrules//site:test: missing buildrules//cli:main.zig; extra (none)\n",
        try sortedLines(a, log.written()),
    );
}

/// The lines of `s` in sorted order (the verifier writes them in the sample's h64 order).
fn sortedLines(a: Allocator, s: []const u8) ![]const u8 {
    var lines: std.ArrayList([]const u8) = .empty;
    var it = std.mem.splitScalar(u8, std.mem.trimRight(u8, s, "\n"), '\n');
    while (it.next()) |l| try lines.append(a, l);
    std.mem.sort([]const u8, lines.items, {}, struct {
        fn less(_: void, p: []const u8, q: []const u8) bool {
            return std.mem.lessThan(u8, p, q);
        }
    }.less);
    var out: std.ArrayList(u8) = .empty;
    for (lines.items) |l| {
        try out.appendSlice(a, l);
        try out.append(a, '\n');
    }
    return out.items;
}

/// The `files` rows of `g` with the row of `path` replaced by `f`, allocated with `a`.
fn withFile(a: Allocator, g: *const fb.Graph, path: []const u8, key_of: []const u8, f: gt.File) !fb.Graph {
    var rows: std.ArrayList(T.Entry) = .fromOwnedSlice(try without(a, g, .files, &keys.h64(path)));
    try rows.append(a, .{ .key = try a.dupe(u8, key_of), .value = try gt.encodeFile(a, f) });
    return withRows(g, .files, rows.items);
}

test "deps_rdeps_owner_match_uquery: a path mapped to the wrong target is a difference" {
    var x = try B.Tmp.init(1);
    defer x.deinit();
    var g = try B.build(t.allocator, B.subset, x.repo);
    defer g.deinit();
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const f = gt.File{ .path = "VERSION", .owners = &.{"buildrules//cli:version_zig"}, .language = "", .state = .file, .sha256 = @splat(1), .symbols = 0 };
    const bad = try withFile(a, &g, "VERSION", &keys.h64("VERSION"), f);
    var log: std.Io.Writer.Allocating = .init(t.allocator);
    defer log.deinit();
    const rep = try verifyBad(&bad, &g, &log);
    try t.expectEqual(vf.Report{ .targets = 13, .deps_equal = 13, .rdeps_equal = 13, .paths = 18, .owners_equal = 17 }, rep);
    try t.expectEqualStrings("owner VERSION: missing buildrules//:VERSION; extra buildrules//cli:version_zig\n", log.written());
}

test "deps_rdeps_owner_match_uquery: a files row of another path under the path's key reads as no owner" {
    var x = try B.Tmp.init(1);
    defer x.deinit();
    var g = try B.build(t.allocator, B.subset, x.repo);
    defer g.deinit();
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const f = gt.File{ .path = "VERSION2", .owners = &.{"buildrules//:VERSION"}, .language = "", .state = .file, .sha256 = @splat(1), .symbols = 0 };
    const bad = try withFile(a, &g, "VERSION", &keys.h64("VERSION"), f);
    var log: std.Io.Writer.Allocating = .init(t.allocator);
    defer log.deinit();
    const rep = try verifyBad(&bad, &g, &log);
    try t.expectEqual(@as(usize, 17), rep.owners_equal);
    try t.expectEqualStrings("owner VERSION: missing buildrules//:VERSION; extra (none)\n", log.written());
}

test "deps_rdeps_owner_match_uquery: a target or path Buck2 did not answer for is a difference" {
    var x = try B.Tmp.init(1);
    defer x.deinit();
    var g = try B.build(t.allocator, B.subset, x.repo);
    defer g.deinit();
    var ms: G.MemStore = .{};
    defer ms.deinit();
    const w = try fb.writeBase(t.allocator, ms.store(), B.space, 1, &g);
    var ans = try Answers3.init("{}", "{}", "{\"VERSION\":[]}");
    defer ans.deinit();
    var r = try R.GraphReader.open(t.allocator, ms.store(), B.space, .{ .manifest = w.digest });
    defer r.deinit();
    var log: std.Io.Writer.Allocating = .init(t.allocator);
    defer log.deinit();
    const rep = try vf.verify(t.allocator, &r, .{
        .labels = &.{ "buildrules//:VERSION", "buildrules//graphstore:table" },
        .paths = &.{ "VERSION", "no/such/path" },
        .deps = &ans.deps,
        .rdeps = &ans.rdeps,
        .owner = &ans.owner,
    }, &log.writer);
    // VERSION's one reverse edge and table's one edge have no answer to match; VERSION has no edge and table no reverse edge, which an
    // absent answer matches; so does a path no table names.
    try t.expectEqual(vf.Report{ .targets = 2, .deps_equal = 1, .rdeps_equal = 1, .paths = 2, .owners_equal = 1 }, rep);
    try t.expectEqualStrings(
        "rdeps buildrules//:VERSION: missing (none); extra buildrules//cli:version_zig\n" ++
            "deps buildrules//graphstore:table: missing (none); extra buildrules//graphstore:key_order_refused\n" ++
            "owner VERSION: missing (none); extra buildrules//:VERSION\n",
        log.written(),
    );
}

test "deps_rdeps_owner_match_uquery: a dependent of another cell in Buck2's rdeps is left out, as the tables leave it; one of the cell is not" {
    var x = try B.Tmp.init(1);
    defer x.deinit();
    var g = try B.build(t.allocator, B.subset, x.repo);
    defer g.deinit();
    var ms: G.MemStore = .{};
    defer ms.deinit();
    const w = try fb.writeBase(t.allocator, ms.store(), B.space, 1, &g);
    // `rdeps(//..., X, 1)` reaches targets of other cells through the universe's dependencies (`crates//...` depends on rules of the cell);
    // the tables hold the cell's targets alone. A cell whose name only starts with the target's (`buildrulesx`) is another cell.
    var ans = try Answers3.init("{}",
        \\{"buildrules//cli:main.zig": ["buildrules//cli:main.zig", "buildrules//site:test", "crates//:units_check", "buildrulesx//a:b"],
        \\ "buildrules//:VERSION": ["buildrules//:VERSION", "buildrules//cli:version_zig", "gitcrates//:units_check", "buildrules//nowhere:extra"]}
    , "{}");
    defer ans.deinit();
    var r = try R.GraphReader.open(t.allocator, ms.store(), B.space, .{ .manifest = w.digest });
    defer r.deinit();
    var log: std.Io.Writer.Allocating = .init(t.allocator);
    defer log.deinit();
    const rep = try vf.verify(t.allocator, &r, .{
        .labels = &.{ "buildrules//cli:main.zig", "buildrules//:VERSION" },
        .paths = &.{},
        .deps = &ans.deps,
        .rdeps = &ans.rdeps,
        .owner = &ans.owner,
    }, &log.writer);
    try t.expectEqual(vf.Report{ .targets = 2, .deps_equal = 2, .rdeps_equal = 1, .paths = 0, .owners_equal = 0 }, rep);
    try t.expectEqualStrings("rdeps buildrules//:VERSION: missing buildrules//nowhere:extra; extra (none)\n", log.written());
}

test "deps_rdeps_owner_match_uquery: Buck2's answers are read as they are printed, and refused by name otherwise" {
    var x = try vf.parseAnswers(t.allocator, "{\n  \"a//b:c\": [\n    \"a//b:c\",\n    \"a//d:e\"\n  ],\n  \"p\": []\n}\n");
    defer x.deinit();
    try t.expectEqual(@as(usize, 2), x.get("a//b:c").?.len);
    try t.expectEqualStrings("a//d:e", x.get("a//b:c").?[1]);
    try t.expectEqual(@as(usize, 0), x.get("p").?.len);
    try t.expectEqual(@as(?[]const []const u8, null), x.get("q"));
    try t.expectError(error.BadAnswers, vf.parseAnswers(t.allocator, "nope"));
    try t.expectError(error.BadAnswers, vf.parseAnswers(t.allocator, "[]"));
    try t.expectError(error.BadAnswers, vf.parseAnswers(t.allocator, "{\"a\":\"b\"}"));
    try t.expectError(error.BadAnswers, vf.parseAnswers(t.allocator, "{\"a\":{\"b\":1}}"));
    try t.expectError(error.BadAnswers, vf.parseAnswers(t.allocator, "{\"a\":[1]}"));
    try t.expectError(error.QueryFailed, vf.parseAnswers(t.allocator, "{\"a\":{\"$error\":\"no such target\"}}"));
}
