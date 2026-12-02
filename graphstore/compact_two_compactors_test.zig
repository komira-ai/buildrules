//! two_compactors_same_input_same_bytes: two compactors that run the same job in two stores write byte-identical output tables, the same
//! replacement manifest and the same job id, and the output is a pinned digest (no timestamp, no map order, no randomness in it). A second
//! run in the same store finds the result object and writes nothing; a run of the same job on another manifest (same inputs) writes no
//! table bytes the store lacks, only its own manifest. Red if the output depends on anything but the inputs, or a repeated job writes again.
const std = @import("std");
const mf = @import("manifest.zig");
const C = @import("compact.zig");
const G = @import("graph_testkit.zig");
const K = @import("compact_testkit.zig");
const t = std.testing;

const cfg = C.Config{ .level = 0, .table_bytes = 1024 };

/// The job id and replacement manifest of the seeded nine-landing space (compact_testkit.zig `Landed`, seed 0x5eed): pinned.
const pinned_job = "743bf2ee157303fb31382d751e209510d1c9b85f9fc020955093079c7c027b6c";
const pinned_manifest = "aee15585afcac0f2ef6a5b74fe113d7b4b08b4dc061860524ddfa2df9c49230f";

fn hex(d: mf.Digest) [64]u8 {
    return std.fmt.bytesToHex(d, .lower);
}

test "two_compactors_same_input_same_bytes: two stores, one job, the same bytes, a pinned digest" {
    var a: G.MemStore = .{};
    defer a.deinit();
    var b: G.MemStore = .{};
    defer b.deinit();
    var la = try K.Landed.init(a.store(), 9, 0x5eed);
    defer la.deinit();
    var lb = try K.Landed.init(b.store(), 9, 0x5eed);
    defer lb.deinit();
    try t.expectEqualSlices(u8, &la.trunks[8], &lb.trunks[8]);

    const oa = (try C.compact(t.allocator, a.store(), K.space, la.trunks[8], cfg, &.{})).?;
    const ob = (try C.compact(t.allocator, b.store(), K.space, lb.trunks[8], cfg, &.{})).?;
    try t.expectEqualSlices(u8, &oa.job, &ob.job);
    try t.expectEqualSlices(u8, &oa.manifest, &ob.manifest);
    try t.expectEqualStrings(pinned_job, &hex(oa.job));
    try t.expectEqualStrings(pinned_manifest, &hex(oa.manifest));

    // The output tables are the same bytes in both stores.
    var m1 = try mf.read(t.allocator, a.store(), K.space, oa.manifest);
    defer m1.deinit();
    try t.expect(m1.manifest.tables.len >= 2);
    for (m1.manifest.tables) |tb| {
        const x = try a.store().get(t.allocator, tb.key);
        defer t.allocator.free(x);
        const y = try b.store().get(t.allocator, tb.key);
        defer t.allocator.free(y);
        try t.expectEqualSlices(u8, x, y);
        try t.expectEqualSlices(u8, &tb.sha256, &@import("object_store.zig").tagOf(x));
    }
}

test "two_compactors_same_input_same_bytes: the second run of a job finds its result and writes nothing" {
    var ms: G.MemStore = .{};
    defer ms.deinit();
    var l = try K.Landed.init(ms.store(), 9, 0x5eed);
    defer l.deinit();
    const first = (try C.compact(t.allocator, ms.store(), K.space, l.trunks[8], cfg, &.{})).?;
    try t.expect(!first.reused);
    const creates = ms.creates;
    const objects = ms.objects.count();
    const second = (try C.compact(t.allocator, ms.store(), K.space, l.trunks[8], cfg, &.{})).?;
    try t.expect(second.reused);
    try t.expectEqualSlices(u8, &first.job, &second.job);
    try t.expectEqualSlices(u8, &first.manifest, &second.manifest);
    try t.expectEqual(creates, ms.creates);
    try t.expectEqual(objects, ms.objects.count());

    // The same inputs under another manifest (trunk 10 lists the same tables): the same job, whose tables are there already; only the
    // replacement manifest of trunk 10 is new, and the result object stays the first run's.
    const m10 = try K.manifest(ms.store(), 10, l.trunks[8], l.tables);
    const before = ms.objects.count();
    const third = (try C.compact(t.allocator, ms.store(), K.space, m10, cfg, &.{})).?;
    try t.expect(!third.reused);
    try t.expectEqualSlices(u8, &first.job, &third.job);
    try t.expect(!std.mem.eql(u8, &first.manifest, &third.manifest));
    try t.expectEqual(before + 1, ms.objects.count());
    var kb: [C.max_result_key_len]u8 = undefined;
    const rbytes = try ms.store().get(t.allocator, try C.resultKey(&kb, K.space, first.job));
    defer t.allocator.free(rbytes);
    const r = try C.decodeResult(t.allocator, rbytes);
    try t.expectEqualSlices(u8, &l.trunks[8], &r.from);
    try t.expectEqualSlices(u8, &first.manifest, &r.manifest);
}
