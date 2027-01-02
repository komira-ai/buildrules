//! produce.zig's `sourcesOf`: the `srcs` of a target's `targets` row are the source files its attributes name as Buck2 prints them, a
//! directory as itself, the same paths graphstore's `from-buck2` reads of Buck2's output for that target; and a checkout whose target names a
//! directory of sources has that directory, not its files, in the target's row and in table `files`.

const std = @import("std");
const bg = @import("buck2_graph");
const query = @import("query");
const kit = @import("kit_test.zig");
const produce = @import("produce.zig");
const gt = bg.tables;
const h64 = bg.graph.table.keys.h64;
const t = std.testing;
const Value = query.graph.Value;

test "sources: every string of every attribute that is a source of the target's package, in every shape of a value, and nothing else" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const d = Value{ .text = "root//p/d.c" };
    const attrs = [_]query.graph.Attr{
        .{ .name = "name", .value = .{ .string = "x" } },
        .{ .name = "flag", .value = .{ .bool = true } },
        .{ .name = "n", .value = .{ .int = 1 } },
        .{ .name = "nothing", .value = .none },
        // A directory is one source, as Buck2 prints it.
        .{ .name = "srcs", .value = .{ .list = &.{ .{ .text = "root//p/data" }, .{ .text = "root//p/a.c" }, .{ .text = "root//p:lib" }, .{ .text = "root//q/b.c" } } } },
        .{ .name = "pair", .value = .{ .tuple = &.{.{ .string = "root//p/t.c" }} } },
        .{ .name = "joined", .value = .{ .concat = &.{.{ .text = "root//p/c.c" }} } },
        .{ .name = "map", .value = .{ .dict = &.{.{ .key = .{ .text = "root//p/k.c" }, .value = .{ .text = "root//p/v.c" } }} } },
        .{ .name = "picked", .value = .{ .select = .{ .entries = &.{
            .{ .key = "root//cfg:linux", .value = .{ .text = "root//p/s.c" } },
            .{ .key = "root//p/cond.c", .value = .none },
        }, .default = &d } } },
        .{ .name = "failed", .value = .{ .select_fail = "root//p/f.c" } },
        .{ .name = "incompatible", .value = .{ .select_incompatible = "no" } },
        // The visibility patterns are not sources, whatever they look like.
        .{ .name = "visibility", .value = .{ .list = &.{.{ .string = "root//p/vis" }} } },
        .{ .name = "within_view", .value = .{ .list = &.{.{ .string = "root//p/view" }} } },
    };
    const node: query.graph.Node = .{
        .label = .{ .cell = "root", .package = "p", .name = "x" },
        .rule_type = "lib",
        .buildfile = "BUCK",
        .inputs = &.{.{ .cell = "root", .path = "p/data/file.txt" }},
        .attrs = &attrs,
    };
    const got = try produce.sourcesOf(a, node);
    const want = [_][]const u8{ "p/data", "p/a.c", "p/t.c", "p/c.c", "p/k.c", "p/v.c", "p/s.c", "p/cond.c", "p/d.c", "p/f.c" };
    try t.expectEqual(want.len, got.len);
    for (want, got) |w, g| try t.expectEqualStrings(w, g);

    // In the root package a source is its path alone.
    const root_node: query.graph.Node = .{
        .label = .{ .cell = "root", .package = "", .name = "y" },
        .rule_type = "lib",
        .buildfile = "BUCK",
        .attrs = &.{.{ .name = "srcs", .value = .{ .list = &.{.{ .text = "root///top.c" }} } }},
    };
    const top = try produce.sourcesOf(a, root_node);
    try t.expectEqual(@as(usize, 1), top.len);
    try t.expectEqualStrings("top.c", top[0]);
}

test "sources: a target that names a directory of sources has the directory in its row and in table files, not the files in it" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // A rule whose sources may be directories (`attrs.source()` refuses one unless `allow_directory`), in a package of its own.
    const defs = try std.mem.concat(a, u8, &.{ kit.defs_bzl, "tree = rule(impl = _none, attrs = {\"srcs\": attrs.list(attrs.source(allow_directory = True))})\n" });
    const build = "load(\"//:defs.bzl\", \"tree\")\ntree(name = \"withdir\", srcs = [\"data\"])\n";
    var files = try kit.replacing(a, try kit.world(a), "defs.bzl", defs);
    files = try kit.adding(a, try kit.adding(a, files, "d/BUCK", build), "d/data/x.txt", "x\n");
    var store: query.write_graph.MemoryStore = .{ .a = a };
    var f: kit.Fixture = undefined;
    try f.init(a, files);
    const s = try kit.writeFull(a, &f, store.store(), "main", 1, null);
    try t.expectEqual(@as(usize, 0), s.failed.len);

    const targets = try kit.tableRows(a, store.store(), "main", s.digest, "targets");
    var row: ?gt.Target = null;
    for (targets) |e| {
        if (std.mem.eql(u8, e.key, &h64("root//d:withdir"))) row = try gt.decodeTarget(a, e.value);
    }
    try t.expectEqual(@as(usize, 1), row.?.srcs.len);
    try t.expectEqualStrings("d/data", row.?.srcs[0]);

    // The directory is one row of table `files`, a directory; the file in it is named by no target, so it has no row.
    const rows = try kit.tableRows(a, store.store(), "main", s.digest, "files");
    var dir: ?gt.File = null;
    for (rows) |e| {
        const file = try gt.decodeFile(a, e.value);
        try t.expect(!std.mem.eql(u8, file.path, "d/data/x.txt"));
        if (std.mem.eql(u8, file.path, "d/data")) dir = file;
    }
    try t.expectEqual(gt.FileState.directory, dir.?.state);
    // A directory has no owners, even the target that names it, as Buck2's `owner()` answers (graphstore's `pathOwners`).
    try t.expectEqual(@as(usize, 0), dir.?.owners.len);
}
