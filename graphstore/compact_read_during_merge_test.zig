//! read_during_merge_equals_read_after_cut: nine landings each add a level-0 table (M0, trunk 9, lists all nine). The answers of 200 fixed
//! point reads and 20 fixed scans are recorded at every trunk 1..9. Level 0 is then compacted through a store that, after each output table
//! is written, reads every trunk again and checks the answers are the recorded ones; after the cut, the replacement manifest M1 of trunk 9
//! gives trunk 9's answers and every trunk still gives its own. Proves a reader at any retained trunk is unharmed while a compaction runs and
//! after it publishes. Red if the compaction deletes or rewrites an input table, writes over any object, or drops a row a manifest sees.
const std = @import("std");
const mf = @import("manifest.zig");
const os = @import("object_store.zig");
const C = @import("compact.zig");
const G = @import("graph_testkit.zig");
const K = @import("compact_testkit.zig");
const t = std.testing;

/// The store the compaction writes through: the test's store, and after each output table it writes, every retained trunk read again.
const Watching = struct {
    inner: *G.MemStore,
    landed: *const K.Landed,
    answers: []const K.Answers,
    reads: *const K.Reads,
    tables_written: usize = 0,
    checks: usize = 0,

    fn store(w: *Watching) os.ObjectStore {
        return .{ .ctx = w, .vtable = &vtable };
    }

    const vtable = os.ObjectStore.VTable{ .get = get, .get_range = getRange, .put_create_only = putCreateOnly, .put_replace = putReplace };

    fn self(ctx: *anyopaque) *Watching {
        return @ptrCast(@alignCast(ctx));
    }

    fn get(ctx: *anyopaque, gpa: std.mem.Allocator, key: []const u8) anyerror![]u8 {
        return self(ctx).inner.store().get(gpa, key);
    }

    fn getRange(ctx: *anyopaque, key: []const u8, offset: u64, out: []u8) anyerror!void {
        return self(ctx).inner.store().get_range(key, offset, out);
    }

    fn putCreateOnly(ctx: *anyopaque, key: []const u8, bytes: []const u8) anyerror!void {
        const w = self(ctx);
        // An input table is never written again: its key exists, and a create-only put of different bytes there would be a rewrite.
        for (w.landed.tables) |in| try t.expect(!std.mem.eql(u8, in.key, key));
        try w.inner.store().put_create_only(key, bytes);
        if (!std.mem.startsWith(u8, key, "cas/l/")) return;
        w.tables_written += 1;
        try w.checkAll();
    }

    fn putReplace(_: *anyopaque, _: []const u8, _: []const u8, _: os.Tag) anyerror!void {
        @panic("a compaction replaced an object");
    }

    /// Every retained trunk, read now, gives its recorded answers.
    fn checkAll(w: *Watching) !void {
        for (w.landed.trunks, w.answers) |d, *x| try x.expectAt(w.inner.store(), d, &w.reads.keys, &K.Reads.spans);
        w.checks += 1;
    }
};

test "read_during_merge_equals_read_after_cut: every retained trunk reads the same during the merge and after the cut" {
    var ms: G.MemStore = .{};
    defer ms.deinit();
    var landed = try K.Landed.init(ms.store(), 9, 0x5eed);
    defer landed.deinit();
    var reads: K.Reads = .{};
    reads.init();

    var answers: [9]K.Answers = undefined;
    var recorded: usize = 0;
    defer for (answers[0..recorded]) |*x| x.deinit();
    for (landed.trunks, &answers) |d, *x| {
        x.* = try K.Answers.record(ms.store(), d, &reads.keys, &K.Reads.spans);
        recorded += 1;
    }
    // The reads see each landing: trunk 9 has more rows than trunk 1.
    try t.expect(answers[0].scans[0].len < answers[8].scans[0].len);

    var w = Watching{ .inner = &ms, .landed = &landed, .answers = &answers, .reads = &reads };
    const m0 = landed.trunks[8];
    // Small output tables, so the merge writes several and the trunks are read between them.
    const out = (try C.compact(t.allocator, w.store(), K.space, m0, .{ .level = 0, .table_bytes = 512 }, landed.trunks)).?;
    try t.expect(!out.reused);
    try t.expect(w.tables_written >= 4);
    try t.expectEqual(w.tables_written, w.checks);

    // After the cut: M1 is trunk 9 with the inputs replaced by level-1 tables, and gives trunk 9's answers.
    var m1 = try mf.read(t.allocator, ms.store(), K.space, out.manifest);
    defer m1.deinit();
    try t.expectEqual(@as(u64, 9), m1.manifest.trunk);
    try t.expectEqual(@as(?u64, 8), m1.manifest.parent_trunk);
    try t.expectEqual(w.tables_written, m1.manifest.tables.len);
    for (m1.manifest.tables) |tb| {
        try t.expectEqual(@as(u32, 1), tb.level);
        try t.expectEqual(mf.TableKind.delta, tb.kind);
    }
    try answers[8].expectAt(ms.store(), out.manifest, &reads.keys, &K.Reads.spans);
    // And every trunk, M0 among them, still reads as it did: its manifest and tables are where they were.
    try w.checkAll();
}
