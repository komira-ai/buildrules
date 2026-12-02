//! head_advances_only_forward: the head moves only from trunk N to N + 1, through a compare-and-set on the bytes the writer read. Two writers
//! race for N + 1: the one whose write lands first wins; the other's replace fails, it reads the head again, sees N + 1 with another manifest
//! and stops with `error.HeadConflict` without writing. A writer that finds its own head is a no-op; one that skips a trunk or is behind is
//! refused by name. The race is made deterministic: the other writer runs inside the store, just before this writer's write. Red if the head
//! is written unconditionally (the loser would overwrite the winner).
const std = @import("std");
const mf = @import("manifest.zig");
const hd = @import("head.zig");
const G = @import("graph_testkit.zig");
const t = std.testing;

const dA: mf.Digest = @splat(0xaa);
const dB: mf.Digest = @splat(0xbb);
const dC: mf.Digest = @splat(0xcc);

fn headOf(ms: *G.MemStore) !hd.Head {
    return (try hd.read(t.allocator, ms.store(), "main")).head;
}

fn expectHead(ms: *G.MemStore, trunk: u64, d: mf.Digest) !void {
    const h = try headOf(ms);
    try t.expectEqual(trunk, h.trunk);
    try t.expectEqualSlices(u8, &d, &h.manifest);
}

test "head_advances_only_forward: created, then one trunk at a time; a repeat is a no-op; a skip or a step back is refused" {
    var ms: G.MemStore = .{};
    defer ms.deinit();
    const st = ms.store();
    try t.expectError(error.NotFound, hd.read(t.allocator, st, "main"));
    try t.expectEqual(hd.Advanced.advanced, try hd.advance(t.allocator, st, "main", .{ .trunk = 7, .manifest = dA }));
    try expectHead(&ms, 7, dA);
    const writes = ms.creates + ms.replaces;
    try t.expectEqual(hd.Advanced.unchanged, try hd.advance(t.allocator, st, "main", .{ .trunk = 7, .manifest = dA }));
    try t.expectEqual(writes, ms.creates + ms.replaces);
    try t.expectError(error.HeadConflict, hd.advance(t.allocator, st, "main", .{ .trunk = 7, .manifest = dB }));
    try t.expectError(error.HeadGap, hd.advance(t.allocator, st, "main", .{ .trunk = 9, .manifest = dB }));
    try t.expectError(error.HeadBehind, hd.advance(t.allocator, st, "main", .{ .trunk = 6, .manifest = dB }));
    try t.expectEqual(writes, ms.creates + ms.replaces);
    try expectHead(&ms, 7, dA);
    try t.expectEqual(hd.Advanced.advanced, try hd.advance(t.allocator, st, "main", .{ .trunk = 8, .manifest = dB }));
    try expectHead(&ms, 8, dB);
    try t.expectEqual(hd.Advanced.advanced, try hd.advance(t.allocator, st, "main", .{ .trunk = 9, .manifest = dC }));
    try expectHead(&ms, 9, dC);
    // Spaces are apart.
    try t.expectEqual(hd.Advanced.advanced, try hd.advance(t.allocator, st, "other", .{ .trunk = 1, .manifest = dA }));
    try expectHead(&ms, 9, dC);
    try t.expectError(error.BadKey, hd.advance(t.allocator, st, "no space", .{ .trunk = 1, .manifest = dA }));
    try t.expectError(error.BadKey, hd.read(t.allocator, st, ".x"));
}

/// The writer that gets there first: A moves the head to 8.
fn winnerA(s: *G.MemStore) void {
    _ = hd.advance(t.allocator, s.store(), "main", .{ .trunk = 8, .manifest = dA }) catch @panic("the winner failed");
}

/// The other writer gets there first with the same head B wanted.
fn winnerSameAsB(s: *G.MemStore) void {
    _ = hd.advance(t.allocator, s.store(), "main", .{ .trunk = 8, .manifest = dB }) catch @panic("the winner failed");
}

/// Two trunks land before B writes: the head is at 9.
fn twoAhead(s: *G.MemStore) void {
    winnerA(s);
    _ = hd.advance(t.allocator, s.store(), "main", .{ .trunk = 9, .manifest = dC }) catch @panic("the winner failed");
}

test "head_advances_only_forward: two writers race for N + 1; exactly one wins and the loser does not overwrite it" {
    var ms: G.MemStore = .{};
    defer ms.deinit();
    const st = ms.store();
    _ = try hd.advance(t.allocator, st, "main", .{ .trunk = 7, .manifest = dC });
    // B read the head at 7; A writes 8 before B's replace lands.
    ms.before_write = winnerA;
    const replaces = ms.replaces;
    try t.expectError(error.HeadConflict, hd.advance(t.allocator, st, "main", .{ .trunk = 8, .manifest = dB }));
    // A's replace and B's failed one; nothing after it.
    try t.expectEqual(replaces + 2, ms.replaces);
    try expectHead(&ms, 8, dA);
    // B, asked again, still refuses: the head is at its trunk with another manifest.
    try t.expectError(error.HeadConflict, hd.advance(t.allocator, st, "main", .{ .trunk = 8, .manifest = dB }));
    try expectHead(&ms, 8, dA);
}

test "head_advances_only_forward: a lost race to the head the loser wanted is a no-op; to a later head a conflict" {
    var ms: G.MemStore = .{};
    defer ms.deinit();
    const st = ms.store();
    _ = try hd.advance(t.allocator, st, "main", .{ .trunk = 7, .manifest = dC });
    ms.before_write = winnerSameAsB;
    try t.expectEqual(hd.Advanced.unchanged, try hd.advance(t.allocator, st, "main", .{ .trunk = 8, .manifest = dB }));
    try expectHead(&ms, 8, dB);

    var ms2: G.MemStore = .{};
    defer ms2.deinit();
    _ = try hd.advance(t.allocator, ms2.store(), "main", .{ .trunk = 7, .manifest = dC });
    ms2.before_write = twoAhead;
    try t.expectError(error.HeadConflict, hd.advance(t.allocator, ms2.store(), "main", .{ .trunk = 8, .manifest = dB }));
    try expectHead(&ms2, 9, dC);
}

test "head_advances_only_forward: two writers race to create the first head; the loser does not overwrite it" {
    var ms: G.MemStore = .{};
    defer ms.deinit();
    const st = ms.store();
    ms.before_write = winnerA;
    try t.expectError(error.HeadConflict, hd.advance(t.allocator, st, "main", .{ .trunk = 8, .manifest = dB }));
    try expectHead(&ms, 8, dA);

    var ms2: G.MemStore = .{};
    defer ms2.deinit();
    ms2.before_write = winnerSameAsB;
    try t.expectEqual(hd.Advanced.unchanged, try hd.advance(t.allocator, ms2.store(), "main", .{ .trunk = 8, .manifest = dB }));
    try expectHead(&ms2, 8, dB);
}

test "head_advances_only_forward: a head of another version, or not a head, stops the writer by name" {
    var ms: G.MemStore = .{};
    defer ms.deinit();
    try ms.set("graph/main/head", "{\"v\":2}");
    try t.expectError(error.UnknownVersion, hd.advance(t.allocator, ms.store(), "main", .{ .trunk = 1, .manifest = dA }));
    try ms.set("graph/main/head", "{}");
    try t.expectError(error.BadManifest, hd.advance(t.allocator, ms.store(), "main", .{ .trunk = 1, .manifest = dA }));
    try t.expectEqual(@as(usize, 0), ms.creates + ms.replaces);
}

test "head_advances_only_forward: a store failure at any call reaches the writer as that error" {
    // Over a head at 7: call 1 reads the head, call 2 replaces it. In a lost race (k = 5) the winner makes calls 2 and 3, the loser's replace
    // is call 4 and its second read call 5.
    for ([_]usize{ 1, 2, 5 }) |k| {
        var ms: G.MemStore = .{};
        defer ms.deinit();
        _ = try hd.advance(t.allocator, ms.store(), "main", .{ .trunk = 7, .manifest = dC });
        ms.calls = 0;
        ms.fail_at = k;
        if (k == 5) ms.before_write = winnerA;
        try t.expectError(error.InjectedStoreFailure, hd.advance(t.allocator, ms.store(), "main", .{ .trunk = 8, .manifest = dB }));
    }
    // With no head: call 1 reads, call 2 creates.
    for ([_]usize{ 1, 2 }) |k| {
        var ms: G.MemStore = .{};
        defer ms.deinit();
        ms.fail_at = k;
        try t.expectError(error.InjectedStoreFailure, hd.advance(t.allocator, ms.store(), "main", .{ .trunk = 1, .manifest = dA }));
    }
}
