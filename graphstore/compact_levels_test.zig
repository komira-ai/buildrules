//! leveled_levels_stay_non_overlapping: a seeded stream of 500 landings (one small level-0 table of `deps` each, some rows tombstones), with a
//! compaction tried for levels 0 to 5 after every landing, keeps every level of 1 and up a run of ascending, pairwise non-overlapping tables,
//! keeps levels in non-decreasing order in the manifest, never leaves more than `l0_tables` tables at level 0, and a reader at the current
//! manifest gives, every 25 landings and at the end, exactly what a reference model of the rows gives (every key, and a full scan). At least
//! three levels of 1 and up are compacted into. Red if a merge writes overlapping outputs into a level, a replacement manifest puts tables out
//! of level order, or a compaction loses, resurrects or reorders a row.
const std = @import("std");
const mf = @import("manifest.zig");
const C = @import("compact.zig");
const R = @import("reader.zig");
const T = @import("table.zig");
const G = @import("graph_testkit.zig");
const K = @import("compact_testkit.zig");
const t = std.testing;

const landings = 500;
const key_space = 400;
const max_level = 6;

const cfg_base = C.Config{ .level = 0, .l0_tables = 4, .level_bytes = 200, .level_ratio = 3, .table_bytes = 150 };

/// The value written by landing `n` (1-based) for key `i`; live values start with 0x00.
fn valueOf(buf: *[24]u8, n: u32, i: usize) []const u8 {
    return std.fmt.bufPrint(buf, "\x00d{d}k{d}", .{ n, i }) catch unreachable;
}

/// Checks the shape of the tables of `deps` in `m`: levels non-decreasing; each level of 1 and up ascending and non-overlapping. Returns the
/// number of tables at level 0 and fills `per_level`.
fn checkShape(m: *const mf.Manifest, per_level: *[max_level + 2]usize) !usize {
    per_level.* = @splat(0);
    var prev: ?mf.TableRef = null;
    for (m.tables) |tb| {
        if (!std.mem.eql(u8, tb.name, "deps")) continue;
        try t.expect(tb.level <= max_level);
        per_level[tb.level] += 1;
        if (prev) |p| {
            errdefer std.debug.print("level {d} after level {d}: {s}..{s} after {s}..{s}\n", .{ tb.level, p.level, tb.first_key, tb.last_key, p.first_key, p.last_key });
            try t.expect(p.level <= tb.level);
            if (p.level == tb.level and tb.level > 0) try t.expect(std.mem.lessThan(u8, p.last_key, tb.first_key));
        }
        try t.expect(std.mem.lessThan(u8, tb.first_key, tb.last_key) or std.mem.eql(u8, tb.first_key, tb.last_key));
        prev = tb;
    }
    return per_level[0];
}

/// A reader at `at` gives the model's value for every key and its scan is the model in key order.
fn expectModel(store: @import("object_store.zig").ObjectStore, at: mf.Digest, model: *const [key_space]?u32) !void {
    var r = try R.GraphReader.open(t.allocator, store, K.space, .{ .manifest = at });
    defer r.deinit();
    var vb: [24]u8 = undefined;
    var kb: [5]u8 = undefined;
    for (model, 0..) |want, i| {
        const k = K.key(&kb, i);
        errdefer std.debug.print("get {s}\n", .{k});
        const got = try r.get("deps", k);
        if (want) |n| try t.expectEqualSlices(u8, valueOf(&vb, n, i), got orelse return error.TestExpectedValue) else try t.expectEqual(@as(?[]const u8, null), got);
    }
    var s = try r.scan("deps", "", null);
    defer s.deinit();
    for (model, 0..) |want, i| {
        const n = want orelse continue;
        const e = (try s.next()) orelse return error.TestExpectedValue;
        try t.expectEqualStrings(K.key(&kb, i), e.key);
        try t.expectEqualSlices(u8, valueOf(&vb, n, i), e.value);
    }
    try t.expect((try s.next()) == null);
}

test "leveled_levels_stay_non_overlapping: 500 landings, every level stays sorted and non-overlapping, reads match the model" {
    var ms: G.MemStore = .{};
    defer ms.deinit();
    const store = ms.store();
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    var prng = std.Random.DefaultPrng.init(0x1e7e15);
    const rnd = prng.random();
    var model: [key_space]?u32 = @splat(null);
    var compactions = [_]usize{0} ** max_level;
    var per_level: [max_level + 2]usize = undefined;
    var cur: ?mf.Digest = null;

    for (1..landings + 1) |n| {
        const num: u32 = @intCast(n);
        // One small level-0 table: 3 to 6 distinct keys in ascending order, about one in five a tombstone.
        var picked: [key_space]bool = @splat(false);
        const want = 3 + rnd.uintLessThan(usize, 4);
        for (0..want) |_| picked[rnd.uintLessThan(usize, key_space)] = true;
        var entries: std.ArrayList(T.Entry) = .empty;
        for (picked, 0..) |p, i| {
            if (!p) continue;
            var kb: [5]u8 = undefined;
            const dead = rnd.uintLessThan(u8, 5) == 0;
            var vb: [24]u8 = undefined;
            const value = if (dead) &T.tombstone else try a.dupe(u8, valueOf(&vb, num, i));
            try entries.append(a, .{ .key = try a.dupe(u8, K.key(&kb, i)), .value = value });
            model[i] = if (dead) null else num;
        }
        const added = try K.put(a, store, 0, entries.items);

        // The landing: a manifest listing the new table in front of the previous manifest's tables.
        var prev_tables: []const mf.TableRef = &.{};
        var prev_read: ?mf.Decoded = null;
        defer if (prev_read) |*pr| pr.deinit();
        if (cur) |c| {
            prev_read = try mf.read(t.allocator, store, K.space, c);
            prev_tables = prev_read.?.manifest.tables;
        }
        const tables = try a.alloc(mf.TableRef, prev_tables.len + 1);
        tables[0] = added;
        @memcpy(tables[1..], prev_tables);
        cur = try K.manifest(store, n, cur, tables);

        // Compact level 0, then every level above it, as each trigger asks.
        for (0..max_level) |level| {
            var cfg = cfg_base;
            cfg.level = @intCast(level);
            const out = (try C.compact(t.allocator, store, K.space, cur.?, cfg, &.{})) orelse continue;
            try t.expect(!out.reused);
            compactions[level] += 1;
            cur = out.manifest;
        }

        var m = try mf.read(t.allocator, store, K.space, cur.?);
        defer m.deinit();
        errdefer std.debug.print("after landing {d}\n", .{n});
        const l0 = try checkShape(&m.manifest, &per_level);
        try t.expect(l0 <= cfg_base.l0_tables);
        if (n % 25 == 0 or n == landings) try expectModel(store, cur.?, &model);
    }

    std.debug.print("compactions per level 0..{d}: {any}; tables per level at the end: {any}\n", .{ max_level - 1, compactions, per_level });
    // Level 0 into 1, 1 into 2 and 2 into 3 all happened: at least three levels of 1 and up were compacted into.
    try t.expect(compactions[0] > 0);
    try t.expect(compactions[1] > 0);
    try t.expect(compactions[2] > 0);
}
