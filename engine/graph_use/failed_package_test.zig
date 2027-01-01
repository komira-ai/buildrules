//! A package that fails to evaluate is a fact of the graph, not a failure of the run: a `validity` row that says so with the message, none of
//! its targets, the other packages written as they are, and the command's exit code 0. A delta evaluates it again whatever is edited.

const std = @import("std");
const Allocator = std.mem.Allocator;
const bg = @import("buck2_graph");
const query = @import("query");
const tree = @import("tree");
const command = @import("command.zig");
const kit = @import("kit_test.zig");
const gs = bg.graph;
const vt = bg.validity;
const table = gs.table;
const h64 = table.keys.h64;
const t = std.testing;

/// `bad/BUCK` makes a target, then fails: the target is not in the graph.
const failing = "load(\"//:defs.bzl\", \"lib\")\nlib(name = \"t1\")\nfail(\"boom\")\n";

fn hasRow(rows: []const table.Entry, key: []const u8) bool {
    for (rows) |e| {
        if (std.mem.eql(u8, e.key, key)) return true;
    }
    return false;
}

test "failed_package: the package is a failed validity row that holds the message, with no target, package row or load, and the others are written" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var store: query.write_graph.MemoryStore = .{ .a = a };
    var f: kit.Fixture = undefined;
    try f.init(a, try kit.adding(a, try kit.world(a), "bad/BUCK", failing));
    const s = try kit.writeFull(a, &f, store.store(), "main", 1, null);
    try t.expectEqual(@as(usize, 5), s.packages);
    try t.expectEqual(@as(usize, 1), s.failed.len);
    try t.expectEqualStrings("root//bad", s.failed[0].package);
    try t.expect(std.mem.startsWith(u8, s.failed[0].message, "Error evaluating build file: `root//bad/BUCK`\n"));
    try t.expect(std.mem.indexOf(u8, s.failed[0].message, "boom") != null);

    const validity = try kit.tableRows(a, store.store(), "main", s.digest, "validity");
    var found = false;
    for (validity) |e| {
        if (!std.mem.eql(u8, e.key, &vt.key(h64("root//bad")))) continue;
        found = true;
        const v = try vt.decodePackage(a, e.value);
        try t.expectEqualStrings("root//bad", v.package);
        try t.expectEqualStrings("root//bad/BUCK", v.build_file);
        // The whole message, the reason included: the run's error stream names the first line only.
        try t.expectEqualStrings(s.failed[0].message, v.outcome.failed);
    }
    try t.expect(found);

    const targets = try kit.tableRows(a, store.store(), "main", s.digest, "targets");
    const attrs = try kit.tableRows(a, store.store(), "main", s.digest, "attrs");
    try t.expect(!hasRow(targets, &h64("root//bad:t1")));
    try t.expect(!hasRow(attrs, &bg.attrs.key(bg.attrs.node_row, h64("root//bad:t1"))));
    try t.expect(!hasRow(attrs, &bg.attrs.key(bg.attrs.package_row, h64("root//bad"))));
    const loads = try kit.tableRows(a, store.store(), "main", s.digest, "loads");
    try t.expect(!hasRow(loads, &bg.tables.edgeKey(bg.tables.edge_load, h64("root//defs.bzl"), h64("root//bad/BUCK"))));
    // What evaluated is written all the same.
    try t.expect(hasRow(targets, &h64("root//p:lib")));
    try t.expect(hasRow(targets, &h64("root//q:top")));
}

test "failed_package: the command exits 0, names the package on the error stream with the first line of its message, and counts it" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var store: query.write_graph.MemoryStore = .{ .a = a };
    var repo = try tree.MemTree.init(a);
    for (try kit.adding(a, try kit.world(a), "bad/BUCK", failing)) |x| try repo.addFile(x[0], x[1]);
    var ext = try tree.MemTree.init(a);
    for (kit.ext_files) |x| try ext.addFile(x[0], x[1]);
    const cells = [_]command.CellTree{.{ .cell = "ext", .tree = ext.tree() }};
    var out: std.Io.Writer.Allocating = .init(a);
    var err: std.Io.Writer.Allocating = .init(a);
    const code = command.run(.{ .gpa = t.allocator, .out = &out.writer, .err = &err.writer, .repo = repo.tree(), .cells = &cells, .store = store.store(), .trunk = 1 });
    try t.expectEqual(command.exit_ok, code);
    try t.expectEqualStrings("buildrules: graph build: package root//bad failed: Error evaluating build file: `root//bad/BUCK`\n", err.written());
    try t.expect(std.mem.indexOf(u8, out.written(), "\npackages 5 (evaluated 5, reused 0, failed 1)\n") != null);
}

test "failed_package: a delta evaluates a package that failed in the base again, whatever is edited, and a package that is fixed has its targets" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const good = try kit.adding(a, try kit.world(a), "bad/BUCK", "load(\"//:defs.bzl\", \"lib\")\nlib(name = \"t1\")\n");
    const broken = try kit.replacing(a, good, "bad/BUCK", failing);
    // An edit elsewhere: the package is evaluated again, and fails again.
    const notes = try kit.replacing(a, broken, "docs/notes.txt", "other notes, longer\n");
    const still = try kit.scenario(a, broken, notes, &.{"docs/notes.txt"}, kit.configure);
    try t.expectEqual(@as(usize, 1), still.evaluated);
    try t.expectEqual(@as(usize, 1), still.failed.len);
    // The edit that fixes it.
    const fixed = try kit.scenario(a, broken, good, &.{"bad/BUCK"}, kit.configure);
    try t.expectEqual(@as(usize, 1), fixed.evaluated);
    try t.expectEqual(@as(usize, 0), fixed.failed.len);
    // The edit that breaks a package that held targets.
    const broke = try kit.scenario(a, good, broken, &.{"bad/BUCK"}, kit.configure);
    try t.expectEqual(@as(usize, 1), broke.evaluated);
    try t.expectEqual(@as(usize, 1), broke.failed.len);
}
