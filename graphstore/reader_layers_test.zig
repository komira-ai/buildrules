//! resolve_manifest_layers_newest_first: table A (base) and deltas B and C overlap on their keys. The manifest of trunk N lists C, B, A; that
//! of trunk N-1 lists B, A. A reader at N's digest gets C's value of a key C holds; at N-1's it gets B's: a reader at a trunk never sees a
//! later delta. Point reads and scans agree. Red if the layers are read oldest first.
const std = @import("std");
const T = @import("table.zig");
const mf = @import("manifest.zig");
const R = @import("reader.zig");
const G = @import("graph_testkit.zig");
const t = std.testing;

const schema = [_]mf.SchemaEntry{.{ .table = "deps", .version = 1 }};

const Fixture = struct {
    arena: std.heap.ArenaAllocator,
    ms: G.MemStore = .{},
    n_minus_1: mf.Digest = undefined,
    n: mf.Digest = undefined,

    fn init(f: *Fixture) !void {
        f.* = .{ .arena = std.heap.ArenaAllocator.init(t.allocator) };
        const a = f.arena.allocator();
        const st = f.ms.store();
        const A = try G.putTable(a, st, "deps", .base, 1, &.{
            .{ .key = "k1", .value = "\x00A1" },
            .{ .key = "k2", .value = "\x00A2" },
            .{ .key = "k3", .value = "\x00A3" },
        });
        const B = try G.putTable(a, st, "deps", .delta, 0, &.{
            .{ .key = "k2", .value = "\x00B2" },
            .{ .key = "k3", .value = "\x00B3" },
        });
        const C = try G.putTable(a, st, "deps", .delta, 0, &.{
            .{ .key = "k3", .value = "\x00C3" },
            .{ .key = "k4", .value = "\x00C4" },
        });
        f.n_minus_1 = try mf.put(t.allocator, st, "main", &.{ .trunk = 6, .tables = &.{ B, A }, .schema = &schema });
        f.n = try mf.put(t.allocator, st, "main", &.{ .trunk = 7, .parent_trunk = 6, .parent_manifest = f.n_minus_1, .tables = &.{ C, B, A }, .schema = &schema });
    }

    fn deinit(f: *Fixture) void {
        f.ms.deinit();
        f.arena.deinit();
    }
};

fn expectGet(r: *R.GraphReader, key: []const u8, want: ?[]const u8) !void {
    const got = try r.get("deps", key);
    if (want) |w| {
        try t.expectEqualSlices(u8, w, got orelse return error.TestExpectedValue);
    } else try t.expectEqual(@as(?[]const u8, null), got);
}

fn expectScan(r: *R.GraphReader, start: []const u8, end: ?[]const u8, want: []const T.Entry) !void {
    var s = try r.scan("deps", start, end);
    defer s.deinit();
    for (want) |w| {
        const e = (try s.next()) orelse return error.TestUnexpectedEnd;
        try t.expectEqualStrings(w.key, e.key);
        try t.expectEqualSlices(u8, w.value, e.value);
    }
    try t.expectEqual(@as(?T.Entry, null), try s.next());
}

test "resolve_manifest_layers_newest_first: at manifest N the newest delta's value wins" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    var r = try R.GraphReader.open(t.allocator, f.ms.store(), "main", .{ .manifest = f.n });
    defer r.deinit();
    try t.expectEqual(@as(u64, 7), r.manifest().trunk);
    try t.expectEqualSlices(u8, &f.n, &r.digest);
    try expectGet(&r, "k3", "\x00C3");
    try expectGet(&r, "k2", "\x00B2");
    try expectGet(&r, "k1", "\x00A1");
    try expectGet(&r, "k4", "\x00C4");
    try expectGet(&r, "k0", null);
    try expectGet(&r, "k5", null);
    try expectGet(&r, "k25", null);
    try expectScan(&r, "", null, &.{
        .{ .key = "k1", .value = "\x00A1" },
        .{ .key = "k2", .value = "\x00B2" },
        .{ .key = "k3", .value = "\x00C3" },
        .{ .key = "k4", .value = "\x00C4" },
    });
    try expectScan(&r, "k2", "k4", &.{
        .{ .key = "k2", .value = "\x00B2" },
        .{ .key = "k3", .value = "\x00C3" },
    });
    try expectScan(&r, "k5", null, &.{});
    try expectScan(&r, "", "k1", &.{});
}

test "resolve_manifest_layers_newest_first: at manifest N-1 the later delta is not seen" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    var r = try R.GraphReader.open(t.allocator, f.ms.store(), "main", .{ .manifest = f.n_minus_1 });
    defer r.deinit();
    try t.expectEqual(@as(u64, 6), r.manifest().trunk);
    try expectGet(&r, "k3", "\x00B3");
    try expectGet(&r, "k2", "\x00B2");
    try expectGet(&r, "k1", "\x00A1");
    try expectGet(&r, "k4", null);
    try expectScan(&r, "", null, &.{
        .{ .key = "k1", .value = "\x00A1" },
        .{ .key = "k2", .value = "\x00B2" },
        .{ .key = "k3", .value = "\x00B3" },
    });
}

test "resolve_manifest_layers_newest_first: a table name the schema does not list is refused" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    var r = try R.GraphReader.open(t.allocator, f.ms.store(), "main", .{ .manifest = f.n });
    defer r.deinit();
    try t.expectError(error.UnknownTable, r.get("targets", "k1"));
    try t.expectError(error.UnknownTable, r.scan("targets", "", null));
}

test "resolve_manifest_layers_newest_first: a name the schema lists with no table has no rows" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var ms: G.MemStore = .{};
    defer ms.deinit();
    const names = [_]mf.SchemaEntry{ .{ .table = "deps", .version = 1 }, .{ .table = "targets", .version = 3 } };
    const A = try G.putTable(arena.allocator(), ms.store(), "deps", .base, 1, &.{.{ .key = "k1", .value = "\x00A1" }});
    const d = try mf.put(t.allocator, ms.store(), "main", &.{ .trunk = 1, .tables = &.{A}, .schema = &names });
    var r = try R.GraphReader.open(t.allocator, ms.store(), "main", .{ .manifest = d });
    defer r.deinit();
    try t.expectEqual(@as(?[]const u8, null), try r.get("targets", "k1"));
    var s = try r.scan("targets", "", null);
    defer s.deinit();
    try t.expectEqual(@as(?T.Entry, null), try s.next());
    try t.expectEqual(@as(?u32, 3), mf.schemaVersion(r.manifest(), "targets"));
}
