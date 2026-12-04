//! c_program_commit_moves_head: a C program (testdata/capi_commits_head.c), compiled against graphstore.h and linked with the built
//! libgraphstore.so, opens the graph of the golden fixtures (head at trunk 2), takes the head's digest with the reader functions, writes a
//! delta of `multi` (a tombstone for key00030, a new key00300) and commits it with a builder from the head while a second builder from the
//! same head, committed after it, is `GS_E_STALE_PARENT` and a first manifest of the space is refused the same way. The store is not closed
//! while builders are open. Read back through the C ABI, the head names the first builder's manifest: key00030 is gone, key00300 is there,
//! the older layers still answer. Read with the Zig API, the head is trunk 3 naming the digest the program printed, and that manifest's
//! parent is trunk 2 with the delta as its newest table. Red if the head does not move, moves to the stale builder's manifest (the last
//! writer winning), or the manifest the library writes is not the parent's tables with the delta on top.
const std = @import("std");
const T = @import("table.zig");
const K = @import("testkit.zig");
const os = @import("object_store.zig");
const mf = @import("manifest.zig");
const hd = @import("head.zig");
const C = @import("capi_testkit.zig");
const CK = @import("capi_c_kit.zig");
const t = std.testing;

test "c_program_commit_moves_head: the C program's commit moves the head to its manifest, and the stale one does not" {
    var s = try C.Scratch.init();
    defer s.deinit();
    var work = t.tmpDir(.{});
    defer work.cleanup();
    const work_path = try work.dir.realpathAlloc(t.allocator, ".");
    defer t.allocator.free(work_path);

    const r = try CK.buildAndRun(work.dir, work_path, @embedFile("testdata/capi_commits_head.c"), &.{s.path});
    defer t.allocator.free(r.stdout);
    defer t.allocator.free(r.stderr);

    var ds = os.DirStore.init(t.allocator, s.tmp.dir);
    const st = ds.store();
    const head = (try hd.read(t.allocator, st, C.space)).head;
    const want = try std.fmt.allocPrint(t.allocator,
        \\store with builders 13
        \\commit a 0 {x}
        \\commit b 63 StaleParent
        \\close b 0
        \\first manifest over a head 63
        \\head is a yes
        \\key00030 1
        \\key00300 0 new
        \\key00031 0 v00031
        \\key00020 0 w00020
        \\close store 0
        \\
    , .{head.manifest[0..]});
    defer t.allocator.free(want);
    try CK.expectOutput(r, want);

    try t.expectEqual(@as(u64, 3), head.trunk);
    var decoded = try mf.read(t.allocator, st, C.space, head.manifest);
    defer decoded.deinit();
    const m = &decoded.manifest;
    try t.expectEqual(@as(?u64, 2), m.parent_trunk);
    try t.expectEqual(@as(?mf.Digest, s.graph.trunk2), m.parent_manifest);
    var parent = try mf.read(t.allocator, st, C.space, s.graph.trunk2);
    defer parent.deinit();
    try t.expectEqual(parent.manifest.tables.len + 1, m.tables.len);
    for (parent.manifest.tables, m.tables[1..]) |p, n| try t.expectEqualSlices(u8, &p.sha256, &n.sha256);
    const delta = try K.buildFrom(&.{
        .{ .key = "key00030", .value = &T.tombstone },
        .{ .key = "key00300", .value = "\x00new" },
    }, .{});
    defer t.allocator.free(delta);
    const top = m.tables[0];
    try t.expectEqualSlices(u8, &os.tagOf(delta), &top.sha256);
    try t.expectEqualStrings("multi", top.name);
    try t.expectEqual(mf.TableKind.delta, top.kind);
    try t.expectEqual(@as(u32, 0), top.level);
    try t.expectEqual(@as(u64, delta.len), top.size);
    try t.expectEqualStrings("key00030", top.first_key);
    try t.expectEqualStrings("key00300", top.last_key);
    // The stale builder's schema change (t1 at version 2) is in no manifest the head names.
    try t.expectEqual(@as(?u32, 1), mf.schemaVersion(m, "t1"));
}
