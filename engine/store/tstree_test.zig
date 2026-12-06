//! The version 2 list writer: the bytes of a small list field by field, the order of the entries, the directories the paths imply, the
//! names, keys and ranges, the same bytes for the same entries in any order, and what it refuses.
const std = @import("std");
const t = std.testing;
const tstree = @import("tstree.zig");
const kit = @import("kit_test.zig");

const Entry = tstree.Entry;

fn file(path: []const u8, size: u64, source: ?tstree.Source, sha: u8) Entry {
    return .{ .path = path, .kind = .{ .file = .{ .mode = 0o644, .size = size, .source = source, .sha256 = kit.fill(sha) } } };
}

fn packed_file(path: []const u8, key: []const u8, offset: u64, size: u64) Entry {
    return file(path, size, .{ .key = key, .offset = offset }, 1);
}

fn encode(a: std.mem.Allocator, entries: []const Entry) ![]u8 {
    var fault: tstree.Fault = .{};
    return tstree.encode(a, entries, &fault);
}

/// Appends `v` to `out`, little endian.
fn put(a: std.mem.Allocator, out: *std.ArrayList(u8), comptime T: type, v: T) !void {
    var b: [@sizeOf(T)]u8 = undefined;
    std.mem.writeInt(T, &b, v, .little);
    try out.appendSlice(a, &b);
}

/// The ranges of the list `bytes`: {key, offset, length}.
fn ranges(a: std.mem.Allocator, bytes: []const u8) ![]const [3]u64 {
    const at = std.mem.readInt(u32, bytes[56..60], .little);
    const count = std.mem.readInt(u32, bytes[60..64], .little);
    const out = try a.alloc([3]u64, count);
    for (out, 0..) |*r, i| {
        const rec = bytes[at + 24 * i ..][0..24];
        r.* = .{ std.mem.readInt(u32, rec[0..4], .little), std.mem.readInt(u64, rec[8..16], .little), std.mem.readInt(u64, rec[16..24], .little) };
    }
    return out;
}

/// The keys of the list `bytes`, in the order of the key table.
fn keys(a: std.mem.Allocator, bytes: []const u8) ![]const []const u8 {
    const offsets_at = std.mem.readInt(u32, bytes[32..36], .little);
    const count = std.mem.readInt(u32, bytes[36..40], .little);
    const blob_at = std.mem.readInt(u32, bytes[40..44], .little);
    const out = try a.alloc([]const u8, count);
    for (out, 0..) |*k, i| {
        const start = std.mem.readInt(u32, bytes[offsets_at + 4 * i ..][0..4], .little);
        const end = std.mem.readInt(u32, bytes[offsets_at + 4 * i + 4 ..][0..4], .little);
        k.* = bytes[blob_at + start .. blob_at + end];
    }
    return out;
}

test "tstree: a list of one file in one pack is written as exactly these bytes" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const bytes = try encode(a, &.{file("a", 3, .{ .key = "k", .offset = 5 }, 0x5a)});
    var want: std.ArrayList(u8) = .empty;
    const w = &want;
    // Header: magic, major 1, minor 0, flags 0, then (offset, count) of entries, digests, key offsets, keys, names and ranges.
    try want.appendSlice(a, "TSTREE\x00\x00");
    try put(a, w, u16, 1);
    try put(a, w, u16, 0);
    try put(a, w, u32, 0);
    for ([_][2]u32{ .{ 64, 2 }, .{ 128, 2 }, .{ 192, 1 }, .{ 200, 1 }, .{ 208, 1 }, .{ 216, 1 } }) |p| {
        try put(a, w, u32, p[0]);
        try put(a, w, u32, p[1]);
    }
    try t.expectEqual(@as(usize, 64), want.items.len);
    // The root: parent 0, name 0, first child 1, directory 0755, name length 0, flags 0, one child, 0.
    for ([_]u32{ 0, 0, 1 }) |v| try put(a, w, u32, v);
    try put(a, w, u16, 0x11ed);
    try want.appendSlice(a, &.{ 0, 0 });
    try put(a, w, u64, 1);
    try put(a, w, u64, 0);
    // The file: parent 0, name 0, key 0, file 0644, name length 1, flags 0, offset 5, size 3.
    for ([_]u32{ 0, 0, 0 }) |v| try put(a, w, u32, v);
    try put(a, w, u16, 0o644);
    try want.appendSlice(a, &.{ 1, 0 });
    try put(a, w, u64, 5);
    try put(a, w, u64, 3);
    try t.expectEqual(@as(usize, 128), want.items.len);
    // The digests: zero for the root, the file's.
    try want.appendSlice(a, &([_]u8{0} ** 32));
    try want.appendSlice(a, &kit.fill(0x5a));
    // The key offsets 0 and 1, the key padded to 208, the name padded to 216.
    try put(a, w, u32, 0);
    try put(a, w, u32, 1);
    try want.appendSlice(a, "k" ++ "\x00" ** 7 ++ "a" ++ "\x00" ** 7);
    // The range: key 0, 4 zero bytes, offset 5, length 3.
    try put(a, w, u32, 0);
    try put(a, w, u32, 0);
    try put(a, w, u64, 5);
    try put(a, w, u64, 3);
    try t.expectEqualSlices(u8, want.items, bytes);
}

test "tstree: no entries give the root alone, with no keys, names or ranges" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const bytes = try encode(a, &.{});
    const rows = try kit.rows(a, bytes);
    try t.expectEqual(@as(usize, 1), rows.len);
    try t.expectEqual(@as(u4, 1), rows[0].kind);
    try t.expectEqual(@as(u12, 0o755), rows[0].mode);
    try t.expectEqual(@as(u32, 1), rows[0].x);
    try t.expectEqual(@as(u64, 0), rows[0].a);
    try t.expectEqual(@as(usize, 136), bytes.len);
}

test "tstree: a directory the paths imply is an entry of mode 0755 at each level, and a mode given to a directory wins in any order" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const rows = try kit.rows(a, try encode(a, &.{file("a/b/c", 0, null, 0)}));
    try t.expectEqualDeep(&[_][]const u8{ "a", "a/b", "a/b/c" }, try kit.paths(a, rows));
    try t.expectEqual(@as(u12, 0o755), kit.row(rows, "a").?.mode);
    try t.expectEqual(@as(u12, 0o755), kit.row(rows, "a/b").?.mode);
    try t.expectEqual(@as(u64, 1), kit.row(rows, "a/b").?.a);
    try t.expectEqual(@as(u4, 0), kit.row(rows, "a/b/c").?.kind);
    for ([_][2]Entry{
        .{ .{ .path = "a", .kind = .{ .dir = 0o700 } }, file("a/f", 0, null, 0) },
        .{ file("a/f", 0, null, 0), .{ .path = "a", .kind = .{ .dir = 0o700 } } },
    }) |pair| try t.expectEqual(@as(u12, 0o700), kit.row(try kit.rows(a, try encode(a, &pair)), "a").?.mode);
    const empty = try kit.rows(a, try encode(a, &.{ .{ .path = "x/y", .kind = .{ .dir = 0o1777 } }, .{ .path = "e", .kind = .{ .dir = 0o500 } } }));
    try t.expectEqual(@as(u12, 0o755), kit.row(empty, "x").?.mode);
    try t.expectEqual(@as(u12, 0o1777), kit.row(empty, "x/y").?.mode);
    try t.expectEqual(@as(u12, 0o500), kit.row(empty, "e").?.mode);
    try t.expectEqual(@as(u64, 0), kit.row(empty, "e").?.a);
}

test "tstree: the entries are breadth first, each directory's children together and sorted bytewise" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const rows = try kit.rows(a, try encode(a, &.{ file("b/z", 0, null, 0), file("a.txt", 0, null, 0), file("B", 0, null, 0), file("b/a", 0, null, 0), file("c/d/e", 0, null, 0) }));
    const want = [_][]const u8{ "", "B", "a.txt", "b", "c", "b/a", "b/z", "c/d", "c/d/e" };
    try t.expectEqual(want.len, rows.len);
    for (want, rows) |w, r| try t.expectEqualStrings(w, r.path);
    // b holds entries 5 and 6, c entry 7, c/d entry 8; a file's first child stays 0.
    try t.expectEqual(@as(u32, 5), rows[3].x);
    try t.expectEqual(@as(u64, 2), rows[3].a);
    try t.expectEqual(@as(u32, 7), rows[4].x);
    try t.expectEqual(@as(u32, 8), rows[7].x);
    try t.expectEqual(@as(u32, 0), rows[1].x);
}

test "tstree: a name is in the names once, and a link's target follows its name" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const bytes = try encode(a, &.{ file("x/n", 0, null, 0), file("y/n", 0, null, 0), .{ .path = "n", .kind = .{ .symlink = "target" } } });
    const names_at = std.mem.readInt(u32, bytes[48..52], .little);
    const names_len = std.mem.readInt(u32, bytes[52..56], .little);
    // Breadth first the names are met as n (the link), x, y, then n again twice: n is written once, the target right after it.
    try t.expectEqualStrings("ntargetxy", bytes[names_at..][0..names_len]);
    const rows = try kit.rows(a, bytes);
    const l = kit.row(rows, "n").?;
    try t.expectEqual(@as(u4, 2), l.kind);
    try t.expectEqual(@as(u12, 0), l.mode);
    try t.expectEqual(@as(u64, 1), l.a);
    try t.expectEqual(@as(u64, 6), l.b);
    try t.expectEqualStrings("x/n", kit.row(rows, "x/n").?.path);
}

test "tstree: keys are sorted and each once, and ranges are sorted by key and offset, merged within the gap, never across keys" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const gap = tstree.range_merge_gap;
    const bytes = try encode(a, &.{
        packed_file("q/far", "k2", 1000 + 10 + gap + 5 + gap + 1, 4),
        packed_file("q/near", "k2", 1000 + 10 + gap, 5),
        packed_file("q/first", "k2", 1000, 10),
        packed_file("r/adjacent", "k1", 10, 10),
        packed_file("r/start", "k1", 0, 10),
        packed_file("r/contained", "k1", 2, 3),
        packed_file("r/overlap", "k1", 15, 20),
        packed_file("s/other", "k0", 0, 1),
    });
    try t.expectEqualDeep(&[_][]const u8{ "k0", "k1", "k2" }, try keys(a, bytes));
    try t.expectEqualDeep(&[_][3]u64{ .{ 0, 0, 1 }, .{ 1, 0, 35 }, .{ 2, 1000, 10 + gap + 5 }, .{ 2, 1000 + 10 + gap + 5 + gap + 1, 4 } }, try ranges(a, bytes));
    const rows = try kit.rows(a, bytes);
    try t.expectEqual(@as(u32, 2), kit.row(rows, "q/far").?.x);
    try t.expectEqual(@as(u64, 1000 + 10 + gap + 5 + gap + 1), kit.row(rows, "q/far").?.a);
    try t.expectEqual(@as(u64, 4), kit.row(rows, "q/far").?.b);
}

test "tstree: a file of size 0 has key and offset 0 and no range, even with a source" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const bytes = try encode(a, &.{ packed_file("z", "kz", 7, 0), packed_file("y", "ky", 9, 1) });
    const z = kit.row(try kit.rows(a, bytes), "z").?;
    try t.expectEqual(@as(u32, 0), z.x);
    try t.expectEqual(@as(u64, 0), z.a);
    try t.expectEqualDeep(&[_][3]u64{.{ 0, 9, 1 }}, try ranges(a, bytes));
}

test "tstree: the same entries in any order are the same bytes" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var entries = [_]Entry{
        packed_file("a/b/c", "k", 0, 3),
        file("a/x", 0, null, 0),
        .{ .path = "l", .kind = .{ .symlink = "a" } },
        .{ .path = "a/b", .kind = .{ .dir = 0o700 } },
        packed_file("d", "j", 4, 4),
    };
    const first = try encode(a, &entries);
    std.mem.reverse(Entry, &entries);
    try t.expectEqualSlices(u8, first, try encode(a, &entries));
    std.mem.swap(Entry, &entries[0], &entries[2]);
    try t.expectEqualSlices(u8, first, try encode(a, &entries));
}

test "tstree: a name over 255 bytes is refused naming its path; one of 255 is written" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const long = "d/" ++ "n" ** 256;
    var fault: tstree.Fault = .{};
    try t.expectError(error.NameTooLong, tstree.encode(a, &.{file(long, 0, null, 0)}, &fault));
    try t.expectEqualStrings(long, fault.path);
    const rows = try kit.rows(a, try encode(a, &.{file("d/" ++ "n" ** 255, 0, null, 0)}));
    try t.expectEqual(@as(usize, 3), rows.len);
}

test "tstree: a list over the bound is refused with its size; one at the bound is written" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const entries = [_]Entry{packed_file("f", "k", 0, 1)};
    const size = (try encode(a, &entries)).len;
    var fault: tstree.Fault = .{};
    try t.expectError(error.TooLarge, tstree.encodeBounded(a, &entries, size - 1, &fault));
    try t.expectEqual(size, fault.size);
    try t.expectEqual(size, (try tstree.encodeBounded(a, &entries, size, &fault)).len);
}

test "tstree: every allocation that fails is reported as out of memory" {
    const Run = struct {
        entries: []const Entry,
        pub fn run(r: @This(), a: std.mem.Allocator) !void {
            var fault: tstree.Fault = .{};
            _ = try tstree.encode(a, r.entries, &fault);
        }
    };
    // Which call allocates depends on what was allocated before it: two lists between them make every call allocate in one of them.
    try kit.everyAllocationFails(Run{ .entries = &.{
        packed_file("a/b/c", "k", 0, 3),
        packed_file("a/b/d", "j", 3, 3),
        .{ .path = "l", .kind = .{ .symlink = "a" } },
        .{ .path = "e", .kind = .{ .dir = 0o700 } },
    } });
    // The pack file f, before the link in the names, makes an allocation after the names', so the long target cannot grow them in place.
    try kit.everyAllocationFails(Run{ .entries = &.{
        packed_file("a/b/c", "k", 0, 3),
        packed_file("f", "k", 9, 1),
        .{ .path = "l", .kind = .{ .symlink = "a" ** 300 } },
    } });
}
