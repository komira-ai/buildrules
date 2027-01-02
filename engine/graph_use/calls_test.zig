//! calls.zig: the calls of an evaluation as the `validity` table keeps them, and whether those an edit affects still see what they saw.

const std = @import("std");
const Allocator = std.mem.Allocator;
const bg = @import("buck2_graph");
const tree = @import("tree");
const calls = @import("calls.zig");
const edits = @import("edits.zig");
const kit = @import("kit_test.zig");
const vt = bg.validity;
const t = std.testing;

const Record = tree.Recording.Record;

test "calls: each operation and each thing a call saw are the table's, and the table's call gives the record back" {
    const digest = tree.sha256("x");
    const records = [_]Record{
        .{ .op = .read, .path = "a", .seen = .{ .digest = digest } },
        .{ .op = .list, .path = "b", .seen = .unknown },
        .{ .op = .stat, .path = "c", .seen = .{ .failed = .not_found } },
        .{ .op = .digest, .path = "d", .seen = .{ .failed = .unreadable } },
    };
    const ops = [_]vt.Op{ .read, .list, .stat, .digest };
    for (records, ops) |r, op| {
        const c = calls.callOf(r);
        try t.expectEqual(op, c.op);
        try t.expectEqualStrings(r.path, c.path);
        const back = calls.recordOf(c).?;
        try t.expectEqual(r.op, back.op);
        try t.expectEqualStrings(r.path, back.path);
        try t.expect(std.meta.eql(r.seen, back.seen));
    }
    const read = calls.callOf(records[0]);
    try t.expectEqualSlices(u8, &digest, &read.seen.digest);
    try t.expect(calls.callOf(records[1]).seen == .unknown);
    const missing = calls.callOf(records[2]);
    try t.expectEqualStrings("not_found", missing.seen.failed);
    const unreadable = calls.callOf(records[3]);
    try t.expectEqualStrings("unreadable", unreadable.seen.failed);
}

test "calls: a call that failed with a class this engine has none of is no record" {
    const c: vt.Call = .{ .op = .read, .path = "a", .seen = .{ .failed = "nonesuch" } };
    try t.expect(calls.recordOf(c) == null);
}

test "calls: the calls an edit affects are made again, and the others are not" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m = try tree.MemTree.init(a);
    try m.addFile("d/a.bzl", "new\n");
    try m.addFile("d/s.c", "source\n");
    const set = try edits.Edits.init(a, &.{ "d/a.bzl", "d/gone.c" });
    const listing = [_]tree.Entry{
        .{ .name = "a.bzl", .kind = .file, .size = 4 },
        .{ .name = "s.c", .kind = .file, .size = 7 },
    };

    // An edited file that still has the digest it had, a file no edit touches whose digest the tree could not have (it is not made
    // again), a listing of the directory above the edit, a stat of what is not there and was not, and one that is not edited.
    const holding = [_]vt.Call{
        .{ .op = .read, .path = "d/a.bzl", .seen = .{ .digest = tree.sha256("new\n") } },
        .{ .op = .read, .path = "d/never", .seen = .{ .digest = tree.sha256("old\n") } },
        .{ .op = .list, .path = "d", .seen = .{ .digest = tree.listingDigest(&listing) } },
        .{ .op = .stat, .path = "d/gone.c", .seen = .{ .failed = "not_found" } },
        .{ .op = .digest, .path = "d/a.bzl", .seen = .{ .digest = tree.sha256("new\n") } },
    };
    try t.expect(try calls.holds(a, &holding, &set, m.tree()));

    // Each call that an edit affects fails to hold when what it sees is not what it saw.
    const changed = [_]vt.Call{
        .{ .op = .read, .path = "d/a.bzl", .seen = .{ .digest = tree.sha256("old\n") } },
        .{ .op = .list, .path = "d", .seen = .{ .digest = tree.sha256("not the listing") } },
        .{ .op = .stat, .path = "d/gone.c", .seen = .{ .digest = tree.statDigest(.{ .kind = .file, .size = 1 }) } },
        .{ .op = .stat, .path = "d/a.bzl", .seen = .{ .failed = "not_found" } },
        .{ .op = .digest, .path = "d/a.bzl", .seen = .unknown },
    };
    for (changed) |c| try t.expect(!try calls.holds(a, &.{c}, &set, m.tree()));

    // A call no edit affects is not made again, so it holds whatever the tree says.
    const untouched = [_]vt.Call{.{ .op = .read, .path = "d/s.c", .seen = .{ .digest = tree.sha256("not the source") } }};
    try t.expect(try calls.holds(a, &untouched, &set, m.tree()));

    // A call that names a class of failure this engine has none of does not hold, when an edit affects it, and is not looked at when none does.
    const unknown: vt.Call = .{ .op = .stat, .path = "d/gone.c", .seen = .{ .failed = "nonesuch" } };
    try t.expect(!try calls.holds(a, &.{unknown}, &set, m.tree()));
    const other: vt.Call = .{ .op = .stat, .path = "e/x", .seen = .{ .failed = "nonesuch" } };
    try t.expect(try calls.holds(a, &.{other}, &set, m.tree()));
}

const Swept = struct {
    fn run(_: void, a: Allocator, refused: bool) !void {
        var m = try tree.MemTree.init(a);
        try m.addFile("d/a.bzl", "new\n");
        const set = try edits.Edits.init(a, &.{"d/a.bzl"});
        const recorded = [_]vt.Call{
            .{ .op = .read, .path = "d/a.bzl", .seen = .{ .digest = tree.sha256("new\n") } },
            .{ .op = .list, .path = "d", .seen = .unknown },
        };
        const held = try calls.holds(a, &recorded, &set, m.tree());
        if (refused) return;
        try t.expect(!held);
    }
};

test "calls: with each allocation refused in turn, the replay runs out of memory or gives its answer" {
    try kit.sweep({}, Swept.run);
}
