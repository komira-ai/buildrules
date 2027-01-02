//! graph_diff_report: `graph_diff.run` over two spaces of one store, the graph as `graph from-buck2` writes it (`buck2`) and as `graph build` writes it
//! (`engine`). The report names each kind of difference (a row one space lacks, and each field that differs, in each of the three tables), in the order
//! of the tables and of their keys, with the counts of the rows of `engine`; a page lists them (`listed`), leaves the rest (`unlisted`) and names each
//! row no difference matches (`stale`), and the exit code is 1 unless every difference is listed and no row is stale. Each refusal is named on the
//! error stream: a space with no head, a manifest without a table, a row that does not decode, an edge whose key is not an edge's, a page that does not
//! read, and a store whose every call fails in turn. A store that refuses each allocation in turn gives `OutOfMemory` and leaks nothing.
const std = @import("std");
const Allocator = std.mem.Allocator;
const gd = @import("graph_diff.zig");
const os = @import("object_store.zig");
const gt = @import("graph_tables.zig");
const hd = @import("head.zig");
const mf = @import("manifest.zig");
const table = @import("table.zig");
const Bulk = @import("bulk.zig").Bulk;
const G = @import("graph_testkit.zig");
const B = @import("buck2_testkit.zig");
const K = @import("graph_diff_testkit.zig");
const t = std.testing;

const against_targets = [_]gt.Target{
    .{ .label = "r//a:lib", .kind = "zig_library", .deps = &.{ "r//a:util", "r//b:x" }, .srcs = &.{ "a/gone.zig", "a/lib.zig" } },
    .{ .label = "r//a:util", .kind = "zig_library", .deps = &.{}, .srcs = &.{"a/util.zig"} },
    .{ .label = "r//b:x", .kind = "genrule", .deps = &.{}, .srcs = &.{ "b/orphan.txt", "b/x.txt" } },
    .{ .label = "r//c:buck2_only", .kind = "alias", .deps = &.{"r//a:util"}, .srcs = &.{} },
};

const space_targets = [_]gt.Target{
    .{ .label = "r//a:lib", .kind = "zig_library", .deps = &.{"r//a:util"}, .srcs = &.{ "a/extra.zig", "a/lib.zig" } },
    .{ .label = "r//a:util", .kind = "zig_test", .deps = &.{}, .srcs = &.{"a/util.zig"} },
    .{ .label = "r//b:x", .kind = "genrule", .deps = &.{}, .srcs = &.{ "b/orphan.txt", "b/x.txt" } },
    .{ .label = "r//d:engine_only", .kind = "alias", .deps = &.{"r//a:util"}, .srcs = &.{} },
};

const against_files = [_]gt.File{
    .{ .path = "a/lib.zig", .owners = &.{"r//a:lib"}, .language = "zig", .state = .file, .sha256 = @splat(0x11), .symbols = 0 },
    .{ .path = "a/util.zig", .owners = &.{"r//a:util"}, .language = "zig", .state = .file, .sha256 = @splat(0x22), .symbols = 0 },
    .{ .path = "a/gone.zig", .owners = &.{"r//a:lib"}, .language = "zig", .state = .file, .sha256 = @splat(0x44), .symbols = 0 },
    .{ .path = "b/x.txt", .owners = &.{"r//b:x"}, .language = "text", .state = .file, .sha256 = @splat(0x33), .symbols = 0 },
    .{ .path = "b/orphan.txt", .owners = &.{}, .language = "text", .state = .file, .sha256 = @splat(0x55), .symbols = 0 },
};

const space_files = [_]gt.File{
    .{ .path = "a/lib.zig", .owners = &.{ "r//a:lib", "r//a:util" }, .language = "zig", .state = .file, .sha256 = @splat(0x11), .symbols = 0 },
    .{ .path = "a/util.zig", .owners = &.{"r//a:util"}, .language = "", .state = .file, .sha256 = @splat(0x22), .symbols = 0 },
    .{ .path = "a/extra.zig", .owners = &.{"r//a:lib"}, .language = "zig", .state = .file, .sha256 = @splat(0x66), .symbols = 0 },
    .{ .path = "b/x.txt", .owners = &.{"r//b:x"}, .language = "text", .state = .absent, .sha256 = @splat(0), .symbols = 0 },
    .{ .path = "b/orphan.txt", .owners = &.{"r//b:x"}, .language = "text", .state = .file, .sha256 = @splat(0x55), .symbols = 0 },
};

/// The differences of the two graphs, as the report prints them (without the word before), in the order of the tables and of their keys.
const rows = [_][]const u8{
    "| targets | `r//c:buck2_only` | row | present | absent |",
    "| targets | `r//a:lib` | deps | `r//a:util r//b:x` | `r//a:util` |",
    "| targets | `r//a:lib` | srcs | `a/gone.zig a/lib.zig` | `a/extra.zig a/lib.zig` |",
    "| targets | `r//a:util` | kind | `zig_library` | `zig_test` |",
    "| targets | `r//d:engine_only` | row | absent | present |",
    "| edges | `926e8c68fa47f112 -> r//a:util` | row | present | absent |",
    "| edges | `r//c:buck2_only -> r//a:util` | row | present | absent |",
    "| edges | `r//a:lib -> r//b:x` | row | present | absent |",
    "| edges | `r//d:engine_only -> r//a:util` | row | absent | present |",
    "| files | `b/orphan.txt` | owners | `(none)` | `r//b:x` |",
    "| files | `b/x.txt` | state | `file` | `absent` |",
    "| files | `b/x.txt` | sha256 | `3333333333333333333333333333333333333333333333333333333333333333` | `0000000000000000000000000000000000000000000000000000000000000000` |",
    "| files | `a/extra.zig` | row | absent | present |",
    "| files | `a/util.zig` | language | `zig` | `(none)` |",
    "| files | `a/gone.zig` | row | present | absent |",
    "| files | `a/lib.zig` | owners | `r//a:lib` | `r//a:lib r//a:util` |",
};

const counts = "targets 4, edges 2, files 5, differences 16";

/// The two spaces: `buck2` and `engine`.
fn fixtures(ms: *G.MemStore) !void {
    const ghost = [_]K.Edge{.{ .src = "r//z:ghost", .dst = "r//a:util" }};
    try K.write(t.allocator, ms.store(), "buck2", .{ .targets = &against_targets, .extra_edges = &ghost, .files = &against_files });
    try K.write(t.allocator, ms.store(), "engine", .{ .targets = &space_targets, .files = &space_files });
}

const Ran = struct { code: u8, out: []u8, err: []u8 };

fn runOn(store: os.ObjectStore, space: []const u8, against: []const u8, page: ?gd.Page) !Ran {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var out: std.Io.Writer.Allocating = .init(t.allocator);
    defer out.deinit();
    var err: std.Io.Writer.Allocating = .init(t.allocator);
    defer err.deinit();
    const code = try gd.run(arena.allocator(), .{ .store = store, .space = space, .against = against, .page = page }, &out.writer, &err.writer);
    return .{ .code = code, .out = try t.allocator.dupe(u8, out.written()), .err = try t.allocator.dupe(u8, err.written()) };
}

fn free(r: Ran) void {
    t.allocator.free(r.out);
    t.allocator.free(r.err);
}

/// The report of `rows` with a word before each (`listed` for those at the indexes of `listed`), then `stale`, then the summary `tail`.
fn report(word_listed: []const usize, stale: []const []const u8, tail: []const u8) ![]u8 {
    var aw: std.Io.Writer.Allocating = .init(t.allocator);
    errdefer aw.deinit();
    for (rows, 0..) |r, i| {
        const word = if (std.mem.indexOfScalar(usize, word_listed, i) != null) "listed" else "unlisted";
        try aw.writer.print("{s}: {s}\n", .{ word, r });
    }
    for (stale) |s| try aw.writer.print("stale: {s}\n", .{s});
    try aw.writer.print("{s}\n", .{tail});
    return aw.toOwnedSlice();
}

test "graph_diff_report: every kind of difference is a line, in the order of the tables and their keys, with the rows of the space" {
    var ms: G.MemStore = .{};
    defer ms.deinit();
    try fixtures(&ms);
    const r = try runOn(ms.store(), "engine", "buck2", null);
    defer free(r);
    const want = try report(&.{}, &.{}, counts ++ " (listed 0, unlisted 16, stale 0)");
    defer t.allocator.free(want);
    try t.expectEqual(gd.exit_fail, r.code);
    try t.expectEqualStrings(want, r.out);
    try t.expectEqualStrings("", r.err);
}

test "graph_diff_report: the page lists some differences, leaves the rest, and a row that matches none is stale" {
    var ms: G.MemStore = .{};
    defer ms.deinit();
    try fixtures(&ms);
    const page =
        \\# Differences
        \\
        \\| table | node | field | against | space | cause |
        \\|---|---|---|---|---|---|
        \\| targets | `r//a:util` | kind | `zig_library` | `zig_test` | a test rule |
        \\| edges | `r//a:lib -> r//b:x` | row | present | absent | a dropped dependency |
        \\| files | `a/lib.zig` | owners | `r//a:lib` | `r//a:lib r//a:util` | two owners |
        \\| targets | `r//x:nowhere` | row | present | absent | no such target |
        \\
        \\| targets | `r//y:after_the_table` | row | present | absent | not a row of the table |
    ;
    const r = try runOn(ms.store(), "engine", "buck2", .{ .name = "page.md", .text = page });
    defer free(r);
    const want = try report(&.{ 3, 7, 15 }, &.{"| targets | `r//x:nowhere` | row | present | absent | no such target |"}, counts ++ " (listed 3, unlisted 13, stale 1)");
    defer t.allocator.free(want);
    try t.expectEqual(gd.exit_fail, r.code);
    try t.expectEqualStrings(want, r.out);
    try t.expectEqualStrings("", r.err);
}

test "graph_diff_report: a page that lists every difference, and no other, is exit 0" {
    var ms: G.MemStore = .{};
    defer ms.deinit();
    try fixtures(&ms);
    var page: std.Io.Writer.Allocating = .init(t.allocator);
    defer page.deinit();
    try page.writer.writeAll("| table | node | field | against | space | cause |\n|---|---|---|---|---|---|\n");
    for (rows) |line| try page.writer.print("{s} a cause |\n", .{line});
    const r = try runOn(ms.store(), "engine", "buck2", .{ .name = "page.md", .text = page.written() });
    defer free(r);
    var all: [rows.len]usize = undefined;
    for (&all, 0..) |*x, i| x.* = i;
    const want = try report(&all, &.{}, counts ++ " (listed 16, unlisted 0, stale 0)");
    defer t.allocator.free(want);
    try t.expectEqual(gd.exit_ok, r.code);
    try t.expectEqualStrings(want, r.out);
}

test "graph_diff_report: equal graphs have no difference, and a row of the page is then stale" {
    var ms: G.MemStore = .{};
    defer ms.deinit();
    try K.write(t.allocator, ms.store(), "one", .{ .targets = &space_targets, .files = &space_files });
    try K.write(t.allocator, ms.store(), "two", .{ .targets = &space_targets, .files = &space_files });
    const same = try runOn(ms.store(), "one", "two", null);
    defer free(same);
    try t.expectEqual(gd.exit_ok, same.code);
    try t.expectEqualStrings("targets 4, edges 2, files 5, differences 0 (listed 0, unlisted 0, stale 0)\n", same.out);
    const with_row = try runOn(ms.store(), "one", "two", .{ .name = "page.md", .text = "|---|\n| targets | `r//x:y` | row | present | absent | why |\n" });
    defer free(with_row);
    try t.expectEqual(gd.exit_fail, with_row.code);
    try t.expectEqualStrings("stale: | targets | `r//x:y` | row | present | absent | why |\ntargets 4, edges 2, files 5, differences 0 (listed 0, unlisted 0, stale 1)\n", with_row.out);
}

test "graph_diff_report: two graphs with no rows have none to compare" {
    var ms: G.MemStore = .{};
    defer ms.deinit();
    try K.write(t.allocator, ms.store(), "one", .{});
    try K.write(t.allocator, ms.store(), "two", .{});
    const r = try runOn(ms.store(), "one", "two", null);
    defer free(r);
    try t.expectEqual(gd.exit_ok, r.code);
    try t.expectEqualStrings("targets 0, edges 0, files 0, differences 0 (listed 0, unlisted 0, stale 0)\n", r.out);
}

/// Writes a manifest with no table whose schema lists `names` as the space `space`'s only trunk, and moves its head there.
fn schemaOnly(store: os.ObjectStore, space: []const u8, names: []const []const u8) !void {
    var schema: [3]mf.SchemaEntry = undefined;
    for (names, schema[0..names.len]) |n, *s| s.* = .{ .table = n, .version = 1 };
    const d = try mf.put(t.allocator, store, space, &.{ .trunk = 1, .tables = &.{}, .schema = schema[0..names.len] });
    _ = try hd.advance(t.allocator, store, space, .{ .trunk = 1, .manifest = d });
}

fn expectRefused(store: os.ObjectStore, space: []const u8, against: []const u8, says: []const u8) !void {
    const r = try runOn(store, space, against, null);
    defer free(r);
    try t.expectEqual(gd.exit_fail, r.code);
    try t.expectEqualStrings("", r.out);
    try t.expectEqualStrings(says, r.err);
}

test "graph_diff_report: a space with no head, and a manifest with no table, are refused by name" {
    var ms: G.MemStore = .{};
    defer ms.deinit();
    try fixtures(&ms);
    try schemaOnly(ms.store(), "no_edges", &.{ "files", "targets" });
    try expectRefused(ms.store(), "engine", "nope", "buildrules: graph: cannot read the graph of space nope: NotFound\n");
    try expectRefused(ms.store(), "nope", "buck2", "buildrules: graph: cannot read the graph of space nope: NotFound\n");
    try expectRefused(ms.store(), "no_edges", "buck2", "buildrules: graph: the manifest of space no_edges lists no table edges\n");
    try expectRefused(ms.store(), "engine", "no_edges", "buildrules: graph: the manifest of space no_edges lists no table edges\n");
}

const live_only = [_]u8{0x00};
const unknown_version = [_]u8{0x07};
const low_key = [_]u8{ 0, 0, 0, 0, 0, 0, 0, 1 };
/// A key of an edge: its kind, then the h64s of its two ends.
const edge_key = [_]u8{ 1, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 2 };
/// A `targets` value (label `r//a:b`, kind `k`, no deps, no sources) and a `files` value (path `p`, no owners, no language, a file, a zero digest, no
/// symbols): rows that decode.
const good_target = "\x00\x06r//a:b\x01k\x00\x00";
const good_file = "\x00\x01p\x00\x00\x00" ++ "\x00" ** 32 ++ "\x00";

/// One row, kept as it is.
fn raw(comptime key: []const u8, comptime value: []const u8) []const table.Entry {
    return &[_]table.Entry{.{ .key = key, .value = value }};
}

fn expectRowRefused(against: K.Graph, space: K.Graph, says: []const u8) !void {
    var ms: G.MemStore = .{};
    defer ms.deinit();
    try K.write(t.allocator, ms.store(), "buck2", against);
    try K.write(t.allocator, ms.store(), "engine", space);
    try expectRefused(ms.store(), "engine", "buck2", says);
}

test "graph_diff_report: a row that does not decode is refused, with its table and the space, in every place a row is read" {
    // A target only one space holds.
    try expectRowRefused(.{ .raw_targets = raw(&low_key, &unknown_version) }, .{}, "buildrules: graph: a row of table targets of space buck2 cannot be read: UnknownRowVersion\n");
    try expectRowRefused(.{}, .{ .raw_targets = raw(&low_key, &live_only) }, "buildrules: graph: a row of table targets of space engine cannot be read: BadRow\n");
    // A target both hold, whose row one of them cannot read: the first is `buck2`'s.
    try expectRowRefused(.{ .raw_targets = raw(&low_key, &live_only) }, .{ .raw_targets = raw(&low_key, &live_only) }, "buildrules: graph: a row of table targets of space buck2 cannot be read: BadRow\n");
    try expectRowRefused(.{ .raw_targets = raw(&low_key, good_target) }, .{ .raw_targets = raw(&low_key, &live_only) }, "buildrules: graph: a row of table targets of space engine cannot be read: BadRow\n");
    // A file only one space holds, and a file both hold.
    try expectRowRefused(.{ .raw_files = raw(&low_key, &live_only) }, .{}, "buildrules: graph: a row of table files of space buck2 cannot be read: BadRow\n");
    try expectRowRefused(.{ .raw_files = raw(&low_key, &live_only) }, .{ .raw_files = raw(&low_key, good_file) }, "buildrules: graph: a row of table files of space buck2 cannot be read: BadRow\n");
    try expectRowRefused(.{ .raw_files = raw(&low_key, good_file) }, .{ .raw_files = raw(&low_key, &live_only) }, "buildrules: graph: a row of table files of space engine cannot be read: BadRow\n");
    // An edge whose value is not an edge's.
    try expectRowRefused(.{}, .{ .raw_edges = raw(&edge_key, &live_only) }, "buildrules: graph: a row of table edges of space engine cannot be read: BadRow\n");
}

test "graph_diff_report: an edge whose key is not an edge's is refused with its length" {
    try expectRowRefused(.{ .raw_edges = raw("abc", &live_only) }, .{}, "buildrules: graph: a key of table edges of space buck2 is 3 bytes, not 17\n");
}

test "graph_diff_report: a page that does not read is refused before the store is read" {
    var ms: G.MemStore = .{};
    defer ms.deinit();
    const r = try runOn(ms.store(), "engine", "buck2", .{ .name = "page.md", .text = "| a |\n|---|\n| targets | `x` |\n" });
    defer free(r);
    try t.expectEqual(gd.exit_fail, r.code);
    try t.expectEqualStrings("", r.out);
    try t.expectEqualStrings("buildrules: graph: page.md:3: a row has 6 cells, and this one has 2\n", r.err);
    try t.expectEqual(@as(usize, 0), ms.calls);
}

test "graph_diff_report: a store whose k-th call fails is a refusal naming the failure, for every k" {
    var ms: G.MemStore = .{};
    defer ms.deinit();
    try fixtures(&ms);
    var k: usize = 1;
    while (true) : (k += 1) {
        ms.calls = 0;
        ms.fail_at = k;
        const r = try runOn(ms.store(), "engine", "buck2", null);
        defer free(r);
        if (ms.calls < k) {
            try t.expectEqual(gd.exit_fail, r.code);
            try t.expectEqual(@as(usize, 16), std.mem.count(u8, r.out, "unlisted: "));
            break;
        }
        try t.expectEqual(gd.exit_fail, r.code);
        try t.expectEqualStrings("", r.out);
        try t.expect(std.mem.startsWith(u8, r.err, "buildrules: graph: cannot read "));
        try t.expect(std.mem.endsWith(u8, r.err, ": InjectedStoreFailure\n"));
    }
    try t.expect(k > 10);
}

const page_of_some =
    \\| table | node | field | against | space | cause |
    \\|---|---|---|---|---|---|
    \\| targets | `r//a:util` | kind | `zig_library` | `zig_test` | a test rule |
    \\| edges | `r//a:lib -> r//b:x` | row | present | absent | a dropped dependency |
    \\| files | `a/x \| y` | row | present | absent | stale, with a pipe in the node |
;

fn sweep(gpa: Allocator, ms: *G.MemStore) anyerror!void {
    var bulk = Bulk.init(gpa);
    defer bulk.deinit();
    var out: std.Io.Writer.Allocating = .init(t.allocator);
    defer out.deinit();
    var err: std.Io.Writer.Allocating = .init(t.allocator);
    defer err.deinit();
    _ = try gd.run(bulk.allocator(), .{ .store = ms.store(), .space = "engine", .against = "buck2", .page = .{ .name = "page.md", .text = page_of_some } }, &out.writer, &err.writer);
}

test "graph_diff_report: every allocation of the comparison and the report, refused in turn, is OutOfMemory" {
    var ms: G.MemStore = .{};
    defer ms.deinit();
    try fixtures(&ms);
    try B.sweepOom(&ms, sweep);
}

/// Targets with many long source paths, so that the rows of `targets` fill more than one block of the table (64 KiB): `kind` is the kind of
/// the first.
fn bigTargets(a: Allocator, first_kind: []const u8) ![]gt.Target {
    const out = try a.alloc(gt.Target, 100);
    for (out, 0..) |*x, i| {
        const srcs = try a.alloc([]const u8, 25);
        for (srcs, 0..) |*s, j| s.* = try std.fmt.allocPrint(a, "some/long/directory/of/sources/file_{d:0>3}_{d:0>3}.zig", .{ i, j });
        x.* = .{ .label = try std.fmt.allocPrint(a, "r//pkg{d:0>3}:target", .{i}), .kind = if (i == 0) first_kind else "zig_library", .deps = &.{}, .srcs = srcs };
    }
    return out;
}

test "graph_diff_report: a store whose k-th call fails, over tables of several blocks, is a refusal for every k" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var ms: G.MemStore = .{};
    defer ms.deinit();
    try K.write(t.allocator, ms.store(), "buck2", .{ .targets = try bigTargets(arena.allocator(), "zig_test") });
    try K.write(t.allocator, ms.store(), "engine", .{ .targets = try bigTargets(arena.allocator(), "zig_library") });
    var k: usize = 1;
    var read_a_row_table_failed = false;
    while (true) : (k += 1) {
        ms.calls = 0;
        ms.fail_at = k;
        const r = try runOn(ms.store(), "engine", "buck2", null);
        defer free(r);
        try t.expectEqual(gd.exit_fail, r.code);
        if (ms.calls < k) {
            try t.expectEqualStrings("unlisted: | targets | `r//pkg000:target` | kind | `zig_test` | `zig_library` |\ntargets 100, edges 0, files 0, differences 1 (listed 0, unlisted 1, stale 0)\n", r.out);
            break;
        }
        try t.expectEqualStrings("", r.out);
        try t.expect(std.mem.endsWith(u8, r.err, ": InjectedStoreFailure\n"));
        if (std.mem.startsWith(u8, r.err, "buildrules: graph: cannot read table targets of space ")) read_a_row_table_failed = true;
    }
    try t.expect(read_a_row_table_failed);
}

fn failDrain(_: *std.Io.Writer, _: []const []const u8, _: usize) std.Io.Writer.Error!usize {
    return error.WriteFailed;
}

test "graph_diff_report: a report that cannot be written does not change the exit code" {
    var ms: G.MemStore = .{};
    defer ms.deinit();
    try fixtures(&ms);
    try K.write(t.allocator, ms.store(), "same", .{ .targets = &space_targets, .files = &space_files });
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var buf: [64]u8 = undefined;
    var out: std.Io.Writer = .{ .vtable = &.{ .drain = failDrain }, .buffer = &buf };
    var err: std.Io.Writer = .failing;
    try t.expectEqual(gd.exit_fail, try gd.run(arena.allocator(), .{ .store = ms.store(), .space = "engine", .against = "buck2" }, &out, &err));
    try t.expectEqual(gd.exit_ok, try gd.run(arena.allocator(), .{ .store = ms.store(), .space = "engine", .against = "same" }, &out, &err));
    // A refusal that cannot be written is still exit 1.
    try t.expectEqual(gd.exit_fail, try gd.run(arena.allocator(), .{ .store = ms.store(), .space = "engine", .against = "nope" }, &out, &err));
}

/// A run to refuse: the store, the two spaces and the call of the store that fails (0: none).
const Case = struct { ms: *G.MemStore, space: []const u8, against: []const u8, fail_at: usize = 0 };

/// Every way a comparison is refused, each over a store of its own (or the store of the fixtures).
const Rig = struct {
    stores: std.ArrayList(*G.MemStore) = .empty,
    cases: std.ArrayList(Case) = .empty,

    fn deinit(r: *Rig) void {
        for (r.stores.items) |ms| {
            ms.deinit();
            t.allocator.destroy(ms);
        }
        r.stores.deinit(t.allocator);
        r.cases.deinit(t.allocator);
    }

    fn fresh(r: *Rig) !*G.MemStore {
        const ms = try t.allocator.create(G.MemStore);
        ms.* = .{};
        try r.stores.append(t.allocator, ms);
        return ms;
    }

    /// A store whose spaces `buck2` and `engine` are `against` and `space`, compared.
    fn pair(r: *Rig, against: K.Graph, space: K.Graph) !void {
        const ms = try r.fresh();
        try K.write(t.allocator, ms.store(), "buck2", against);
        try K.write(t.allocator, ms.store(), "engine", space);
        try r.cases.append(t.allocator, .{ .ms = ms, .space = "engine", .against = "buck2" });
    }
};

fn sweepRefusals(gpa: Allocator, rig: *Rig) anyerror!void {
    for (rig.cases.items) |c| {
        var bulk = Bulk.init(gpa);
        defer bulk.deinit();
        var out: std.Io.Writer.Allocating = .init(t.allocator);
        defer out.deinit();
        var err: std.Io.Writer.Allocating = .init(t.allocator);
        defer err.deinit();
        c.ms.calls = 0;
        c.ms.fail_at = c.fail_at;
        const code = try gd.run(bulk.allocator(), .{ .store = c.ms.store(), .space = c.space, .against = c.against }, &out.writer, &err.writer);
        if (code != gd.exit_fail) return error.ExpectedRefusal;
    }
}

test "graph_diff_report: every allocation of every refusal, refused in turn, is OutOfMemory" {
    var rig: Rig = .{};
    defer rig.deinit();
    const ms = try rig.fresh();
    try fixtures(ms);
    try schemaOnly(ms.store(), "no_edges", &.{ "files", "targets" });
    try rig.cases.appendSlice(t.allocator, &.{
        .{ .ms = ms, .space = "engine", .against = "nope" },
        .{ .ms = ms, .space = "nope", .against = "buck2" },
        .{ .ms = ms, .space = "no_edges", .against = "buck2" },
        .{ .ms = ms, .space = "engine", .against = "no_edges" },
        // The sixth call is a read of a table of the first space, after the four that open the two.
        .{ .ms = ms, .space = "engine", .against = "buck2", .fail_at = 6 },
    });
    try rig.pair(.{ .raw_targets = raw(&low_key, &unknown_version) }, .{});
    try rig.pair(.{}, .{ .raw_targets = raw(&low_key, &live_only) });
    try rig.pair(.{ .raw_targets = raw(&low_key, &live_only) }, .{ .raw_targets = raw(&low_key, &live_only) });
    try rig.pair(.{ .raw_targets = raw(&low_key, good_target) }, .{ .raw_targets = raw(&low_key, &live_only) });
    try rig.pair(.{ .raw_files = raw(&low_key, &live_only) }, .{});
    try rig.pair(.{ .raw_files = raw(&low_key, &live_only) }, .{ .raw_files = raw(&low_key, good_file) });
    try rig.pair(.{ .raw_files = raw(&low_key, good_file) }, .{ .raw_files = raw(&low_key, &live_only) });
    try rig.pair(.{}, .{ .raw_edges = raw(&edge_key, &live_only) });
    try rig.pair(.{ .raw_edges = raw("abc", &live_only) }, .{});
    try B.sweepOom(&rig, sweepRefusals);
}
