//! plan_triggers_by_count: level 0 is compacted at 8 tables and not at 7; its plan takes every level-0 table and the level-1 tables whose
//! range meets theirs, and not the others. Level 1 is compacted once it holds more than its byte limit, taking its first table and the level-2
//! tables that meet it. The tables below the target that meet the inputs are named (they keep tombstones). A manifest whose levels are out of
//! order, an unknown table name and a trigger of 0 are refused by name. Red if the count is off by one or a non-overlapping table goes in.
const std = @import("std");
const mf = @import("manifest.zig");
const C = @import("compact.zig");
const K = @import("compact_testkit.zig");
const t = std.testing;

const two = [_]mf.SchemaEntry{ .{ .table = "deps", .version = 1 }, .{ .table = "targets", .version = 1 } };

fn manifestOf(tables: []const mf.TableRef) mf.Manifest {
    return .{ .trunk = 9, .tables = tables, .schema = &two };
}

/// `n` level-0 tables of `deps` over k0100..k0200, then the tables in `rest`.
fn withLevel0(buf: []mf.TableRef, n: usize, rest: []const mf.TableRef) []mf.TableRef {
    for (buf[0..n], 0..) |*x, i| x.* = K.ref("deps", 0, if (i % 2 == 0) "k0100" else "k0150", "k0200", 10);
    @memcpy(buf[n..][0..rest.len], rest);
    return buf[0 .. n + rest.len];
}

const level1 = [_]mf.TableRef{
    K.ref("deps", 1, "k0000", "k0050", 100), // below every level-0 key: stays
    K.ref("deps", 1, "k0060", "k0120", 100), // meets k0100: goes in
    K.ref("deps", 1, "k0190", "k0300", 100), // meets k0200: goes in
    K.ref("deps", 1, "k0400", "k0500", 100), // above: stays
    K.ref("deps", 2, "k0000", "k0055", 1000), // meets k0060..k0300 not: not below
    K.ref("deps", 2, "k0056", "k0999", 1000), // meets the inputs: below
};

test "plan_triggers_by_count: 7 level-0 tables are no plan, 8 are" {
    var buf: [16]mf.TableRef = undefined;
    const m7 = manifestOf(withLevel0(&buf, 7, &level1));
    try t.expect(try C.plan(t.allocator, &m7, .{ .level = 0 }) == null);

    var buf8: [16]mf.TableRef = undefined;
    const m8 = manifestOf(withLevel0(&buf8, 8, &level1));
    var p = (try C.plan(t.allocator, &m8, .{ .level = 0 })).?;
    defer p.deinit(t.allocator);
    try t.expectEqualStrings("deps", p.name);
    try t.expectEqual(@as(u32, 0), p.level);
    try t.expectEqual(@as(u32, 1), p.target);
    // Every level-0 table (indexes 0..7), then the level-1 tables at 9 and 10, in manifest order.
    try t.expectEqualSlices(usize, &.{ 0, 1, 2, 3, 4, 5, 6, 7, 9, 10 }, p.inputs);
    try t.expectEqualSlices(usize, &.{13}, p.below);
}

test "plan_triggers_by_count: the trigger is a flag" {
    var buf: [16]mf.TableRef = undefined;
    const m = manifestOf(withLevel0(&buf, 3, &.{}));
    try t.expect(try C.plan(t.allocator, &m, .{ .level = 0, .l0_tables = 4 }) == null);
    var p = (try C.plan(t.allocator, &m, .{ .level = 0, .l0_tables = 3 })).?;
    defer p.deinit(t.allocator);
    try t.expectEqualSlices(usize, &.{ 0, 1, 2 }, p.inputs);
    try t.expectEqual(@as(usize, 0), p.below.len);
}

test "plan_triggers_by_count: level 1 over its limit takes its first table and the level-2 tables that meet it" {
    const tables = [_]mf.TableRef{
        K.ref("deps", 0, "k0000", "k0999", 10),
        K.ref("deps", 1, "k0100", "k0200", 600),
        K.ref("deps", 1, "k0300", "k0400", 600),
        K.ref("deps", 2, "k0000", "k0099", 50),
        K.ref("deps", 2, "k0150", "k0250", 50),
        K.ref("deps", 2, "k0260", "k0350", 50),
        K.ref("deps", 3, "k0000", "k0120", 50),
        K.ref("deps", 3, "k0300", "k0999", 50),
    };
    const m = manifestOf(&tables);
    // 1200 bytes at level 1: over a limit of 100 * 10 = 1000, not over 120 * 10 = 1200.
    try t.expect(try C.plan(t.allocator, &m, .{ .level = 1, .level_bytes = 120 }) == null);
    var p = (try C.plan(t.allocator, &m, .{ .level = 1, .level_bytes = 100 })).?;
    defer p.deinit(t.allocator);
    try t.expectEqual(@as(u32, 2), p.target);
    // The first level-1 table (k0100..k0200) and the one level-2 table that meets it; the union k0100..k0250 meets the first level-3 table.
    try t.expectEqualSlices(usize, &.{ 1, 4 }, p.inputs);
    try t.expectEqualSlices(usize, &.{6}, p.below);
    // Level 2 holds 150 bytes: over 1 * 10^2, not over 2 * 10^2.
    try t.expect(try C.plan(t.allocator, &m, .{ .level = 2, .level_bytes = 2 }) == null);
    var p2 = (try C.plan(t.allocator, &m, .{ .level = 2, .level_bytes = 1 })).?;
    defer p2.deinit(t.allocator);
    try t.expectEqualSlices(usize, &.{ 3, 6 }, p2.inputs);
    try t.expectEqual(@as(usize, 0), p2.below.len);
    // A level with no table is no plan.
    try t.expect(try C.plan(t.allocator, &m, .{ .level = 5, .level_bytes = 1, .level_ratio = 1 }) == null);
}

test "plan_triggers_by_count: the first name whose trigger is met, or the one asked for" {
    var tables: [9]mf.TableRef = undefined;
    tables[0] = K.ref("deps", 0, "k0000", "k0001", 1);
    for (tables[1..]) |*x| x.* = K.ref("targets", 0, "k0000", "k0001", 1);
    const m = manifestOf(&tables);
    var p = (try C.plan(t.allocator, &m, .{ .level = 0 })).?;
    defer p.deinit(t.allocator);
    try t.expectEqualStrings("targets", p.name);
    try t.expectEqual(@as(usize, 8), p.inputs.len);
    try t.expect(try C.plan(t.allocator, &m, .{ .level = 0, .table = "deps" }) == null);
    var q = (try C.plan(t.allocator, &m, .{ .level = 0, .table = "deps", .l0_tables = 1 })).?;
    defer q.deinit(t.allocator);
    try t.expectEqualSlices(usize, &.{0}, q.inputs);
    try t.expectError(error.UnknownTable, C.plan(t.allocator, &m, .{ .level = 0, .table = "nodes" }));
}

test "plan_triggers_by_count: levels out of order and a trigger of 0 are refused" {
    const deeper_first = [_]mf.TableRef{ K.ref("deps", 2, "k0000", "k0001", 1), K.ref("deps", 1, "k0002", "k0003", 1) };
    try t.expectError(error.LevelOrder, C.plan(t.allocator, &manifestOf(&deeper_first), .{ .level = 0 }));
    const overlapping = [_]mf.TableRef{ K.ref("deps", 1, "k0000", "k0005", 1), K.ref("deps", 1, "k0005", "k0009", 1) };
    try t.expectError(error.LevelOrder, C.plan(t.allocator, &manifestOf(&overlapping), .{ .level = 0 }));
    const descending = [_]mf.TableRef{ K.ref("deps", 1, "k0006", "k0009", 1), K.ref("deps", 1, "k0000", "k0005", 1) };
    try t.expectError(error.LevelOrder, C.plan(t.allocator, &manifestOf(&descending), .{ .level = 0 }));
    // Level 0 tables overlap freely, and other names do not count.
    const fine = [_]mf.TableRef{
        K.ref("deps", 0, "k0000", "k0009", 1),
        K.ref("targets", 2, "k0000", "k0009", 1),
        K.ref("deps", 0, "k0000", "k0009", 1),
        K.ref("deps", 1, "k0000", "k0004", 1),
        K.ref("deps", 1, "k0005", "k0009", 1),
    };
    try t.expect(try C.plan(t.allocator, &manifestOf(&fine), .{ .level = 0, .table = "deps" }) == null);
    const m = manifestOf(&fine);
    for ([_]C.Config{
        .{ .level = 0, .l0_tables = 0 },
        .{ .level = 1, .level_bytes = 0 },
        .{ .level = 1, .level_ratio = 0 },
        .{ .level = 0, .table_bytes = 0 },
        .{ .level = std.math.maxInt(u32) },
    }) |cfg| try t.expectError(error.BadConfig, C.plan(t.allocator, &m, cfg));
}

test "plan_triggers_by_count: the level limit is level_bytes * level_ratio^L and saturates" {
    try t.expectEqual(@as(u64, 640 * C.mib), C.levelLimit(.{ .level = 1 }, 1));
    try t.expectEqual(@as(u64, 6400 * C.mib), C.levelLimit(.{ .level = 2 }, 2));
    try t.expectEqual(@as(u64, std.math.maxInt(u64)), C.levelLimit(.{ .level = 30 }, 30));
    try t.expectEqual(@as(u64, std.math.maxInt(u64)), C.levelLimit(.{ .level = 0, .level_ratio = 1, .level_bytes = std.math.maxInt(u64) }, 4));
}

test "plan_triggers_by_count: the allocation failures of a plan are returned with nothing leaked" {
    var buf: [16]mf.TableRef = undefined;
    const m = manifestOf(withLevel0(&buf, 8, &level1));
    try t.checkAllAllocationFailures(t.allocator, planned, .{&m});
}

fn planned(gpa: std.mem.Allocator, m: *const mf.Manifest) !void {
    var p = (try C.plan(gpa, m, .{ .level = 0 })).?;
    p.deinit(gpa);
}
