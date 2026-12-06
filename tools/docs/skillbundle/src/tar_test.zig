//! tar.zig: where a long path is split between the prefix and name fields and when it cannot be; the exact bytes of a ustar header, field
//! by field, its checksum and the padding and end of an archive; entries in path order with the mode of a directory, a program and any other
//! file; a path given twice or too long refused; the gzip member's exact header and footer, one stored block and several, read back by the
//! library's own inflate; `read` giving back what `archive` wrote and refusing each corrupt archive; and every allocation failing.

const std = @import("std");
const tar = @import("tar.zig");
const t = std.testing;
const Allocator = std.mem.Allocator;

fn repeat(a: Allocator, c: u8, n: usize) ![]u8 {
    const s = try a.alloc(u8, n);
    @memset(s, c);
    return s;
}

test "a path of 100 bytes or fewer goes whole in the name field" {
    const got = tar.split("skill/SKILL.md").?;
    try t.expectEqualStrings("", got.prefix);
    try t.expectEqualStrings("skill/SKILL.md", got.name);
    var hundred: [100]u8 = undefined;
    @memset(&hundred, 'a');
    try t.expectEqualStrings("", tar.split(&hundred).?.prefix);
}

test "a longer path is split at the last slash that leaves at most 100 bytes after it and 155 before it" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const long = try std.mem.concat(a, u8, &.{ try repeat(a, 'p', 60), "/", try repeat(a, 'q', 30), "/", try repeat(a, 'n', 50) });
    const got = tar.split(long).?;
    try t.expectEqualStrings(long[0..91], got.prefix);
    try t.expectEqualStrings(long[92..], got.name);
    // A directory's trailing slash is never the split: it stays in the name.
    const dir = try std.mem.concat(a, u8, &.{ try repeat(a, 'p', 60), "/", try repeat(a, 'n', 60), "/" });
    const d = tar.split(dir).?;
    try t.expectEqualStrings(dir[0..60], d.prefix);
    try t.expectEqualStrings(dir[61..], d.name);
}

test "a path no split fits has no fields: no slash, a last part over 100 bytes, or every fitting slash past 155 bytes" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expect(tar.split(try repeat(a, 'x', 101)) == null);
    try t.expect(tar.split(try std.mem.concat(a, u8, &.{ "a/", try repeat(a, 'x', 101) })) == null);
    try t.expect(tar.split(try std.mem.concat(a, u8, &.{ try repeat(a, 'x', 200), "/", try repeat(a, 'y', 10) })) == null);
}

/// The checksum a header should hold: its bytes summed with the checksum field as spaces.
fn checksum(h: []const u8) u64 {
    var sum: u64 = 0;
    for (h, 0..) |c, i| sum += if (i >= 148 and i < 156) ' ' else c;
    return sum;
}

test "the header of a file is ustar, field by field, with its checksum, then the data padded to a block and two zero blocks" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const got = try tar.archive(a, &.{.{ .path = "a/b.txt", .data = "hi" }});
    try t.expectEqual(@as(usize, 512 + 512 + 1024), got.len);
    const h = got[0..512];
    try t.expectEqualStrings("a/b.txt", h[0..7]);
    try t.expect(std.mem.allEqual(u8, h[7..100], 0));
    try t.expectEqualStrings("0000644\x00", h[100..108]);
    try t.expectEqualStrings("0000000\x00", h[108..116]);
    try t.expectEqualStrings("0000000\x00", h[116..124]);
    try t.expectEqualStrings("00000000002\x00", h[124..136]);
    try t.expectEqualStrings("00000000000\x00", h[136..148]);
    var want: [8]u8 = undefined;
    _ = try std.fmt.bufPrint(&want, "{o:0>6}\x00 ", .{checksum(h)});
    try t.expectEqualStrings(&want, h[148..156]);
    try t.expectEqual(@as(u8, '0'), h[156]);
    try t.expect(std.mem.allEqual(u8, h[157..257], 0));
    try t.expectEqualStrings("ustar\x0000", h[257..265]);
    try t.expectEqualStrings("root", h[265..269]);
    try t.expect(std.mem.allEqual(u8, h[269..297], 0));
    try t.expectEqualStrings("root", h[297..301]);
    try t.expect(std.mem.allEqual(u8, h[301..329], 0));
    try t.expectEqualStrings("0000000\x00", h[329..337]);
    try t.expectEqualStrings("0000000\x00", h[337..345]);
    try t.expect(std.mem.allEqual(u8, h[345..512], 0));
    try t.expectEqualStrings("hi", got[512..514]);
    try t.expect(std.mem.allEqual(u8, got[514..], 0));
}

test "entries are in path order; a directory and a program are 0755, any other file 0644; data of a whole block takes no padding" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const block = try repeat(a, 'z', 512);
    const got = try tar.read(a, try tar.archive(a, &.{
        .{ .path = "s/run", .data = "x", .exec = true },
        .{ .path = "s/", .exec = false },
        .{ .path = "s/a.md", .data = block },
    }));
    try t.expectEqual(@as(usize, 3), got.len);
    try t.expectEqualStrings("s/", got[0].path);
    try t.expectEqual(@as(u8, '5'), got[0].kind);
    try t.expectEqual(@as(u64, 0o755), got[0].mode);
    try t.expectEqualStrings("s/a.md", got[1].path);
    try t.expectEqual(@as(u8, '0'), got[1].kind);
    try t.expectEqual(@as(u64, 0o644), got[1].mode);
    try t.expectEqualStrings(block, got[1].data);
    try t.expectEqualStrings("s/run", got[2].path);
    try t.expectEqual(@as(u64, 0o755), got[2].mode);
    try t.expectEqualStrings("x", got[2].data);
    for (got) |m| {
        try t.expectEqual(@as(u64, 0), m.uid);
        try t.expectEqual(@as(u64, 0), m.gid);
        try t.expectEqual(@as(u64, 0), m.mtime);
        try t.expectEqualStrings("root", m.uname);
        try t.expectEqualStrings("root", m.gname);
    }
}

test "the same entries in another order give the same bytes" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const one = try tar.archive(a, &.{ .{ .path = "b", .data = "2" }, .{ .path = "a", .data = "1" } });
    const two = try tar.archive(a, &.{ .{ .path = "a", .data = "1" }, .{ .path = "b", .data = "2" } });
    try t.expectEqualSlices(u8, one, two);
}

test "a path given twice and a path no split fits are refused" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectError(error.DuplicatePath, tar.archive(a, &.{ .{ .path = "a" }, .{ .path = "b" }, .{ .path = "a" } }));
    try t.expectError(error.PathTooLong, tar.archive(a, &.{.{ .path = try repeat(a, 'x', 101) }}));
}

test "a long path is written split and read back whole" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const long = try std.mem.concat(a, u8, &.{ try repeat(a, 'p', 120), "/", try repeat(a, 'n', 80) });
    const bytes = try tar.archive(a, &.{.{ .path = long, .data = "d" }});
    try t.expectEqualStrings(long[121..], bytes[0..80]);
    try t.expectEqualStrings(long[0..120], bytes[345..465]);
    const got = try tar.read(a, bytes);
    try t.expectEqual(@as(usize, 1), got.len);
    try t.expectEqualStrings(long, got[0].path);
    try t.expectEqualStrings("d", got[0].data);
}

/// `gz` inflated by the library's own reader.
fn gunzip(a: Allocator, gz: []const u8) ![]u8 {
    var in: std.Io.Reader = .fixed(gz);
    var buf: [std.compress.flate.max_window_len]u8 = undefined;
    var d: std.compress.flate.Decompress = .init(&in, .gzip, &buf);
    return d.reader.allocRemaining(a, .unlimited);
}

test "the gzip header holds no time and no name and says the system is unknown; the footer is the CRC-32 and the size" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const got = try tar.gzip(a, "skill");
    try t.expectEqualSlices(u8, &.{ 0x1f, 0x8b, 8, 0, 0, 0, 0, 0, 0, 0xff }, got[0..10]);
    // One stored block, final: its header byte, LEN and NLEN, then the bytes.
    try t.expectEqualSlices(u8, &.{ 1, 5, 0, 0xfa, 0xff }, got[10..15]);
    try t.expectEqualStrings("skill", got[15..20]);
    try t.expectEqual(std.hash.Crc32.hash("skill"), std.mem.readInt(u32, got[20..24], .little));
    try t.expectEqual(@as(u32, 5), std.mem.readInt(u32, got[24..28], .little));
    try t.expectEqual(@as(usize, 28), got.len);
    try t.expectEqualStrings("skill", try gunzip(a, got));
}

test "empty input is one final empty stored block" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const got = try tar.gzip(a, "");
    try t.expectEqualSlices(u8, &.{ 1, 0, 0, 0xff, 0xff }, got[10..15]);
    try t.expectEqual(@as(usize, 10 + 5 + 8), got.len);
    try t.expectEqualStrings("", try gunzip(a, got));
}

test "input past 65535 bytes is several stored blocks, the last one final, and reads back the same" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src = try a.alloc(u8, 140000);
    for (src, 0..) |*c, i| c.* = @truncate(i *% 31);
    const got = try tar.gzip(a, src);
    try t.expectEqual(@as(u8, 0), got[10]);
    try t.expectEqual(@as(u16, 65535), std.mem.readInt(u16, got[11..13], .little));
    const second = 10 + 5 + 65535;
    try t.expectEqual(@as(u8, 0), got[second]);
    const third = second + 5 + 65535;
    try t.expectEqual(@as(u8, 1), got[third]);
    try t.expectEqual(@as(u16, 140000 - 2 * 65535), std.mem.readInt(u16, got[third + 1 ..][0..2], .little));
    try t.expectEqual(@as(usize, 10 + 3 * 5 + 140000 + 8), got.len);
    try t.expectEqualSlices(u8, src, try gunzip(a, got));
    try t.expectEqualSlices(u8, got, try tar.gzip(a, src));
}

/// `bytes` with the checksum of the header at `at` made right again, after a test changed the header.
fn resum(bytes: []u8, at: usize) void {
    const h = bytes[at .. at + 512];
    _ = std.fmt.bufPrint(h[148..156], "{o:0>6}\x00 ", .{checksum(h)}) catch unreachable;
}

test "read refuses a bad checksum, a bad magic, a field that is no octal number, a member past the end and an archive with no end" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const good = try tar.archive(a, &.{.{ .path = "f", .data = "abc" }});
    try t.expectEqual(@as(usize, 1), (try tar.read(a, good)).len);

    const sum = try a.dupe(u8, good);
    sum[0] = 'g';
    try t.expectError(error.Corrupt, tar.read(a, sum));

    const magic = try a.dupe(u8, good);
    magic[257] = 'x';
    resum(magic, 0);
    try t.expectError(error.Corrupt, tar.read(a, magic));

    const mode = try a.dupe(u8, good);
    mode[100] = '9';
    resum(mode, 0);
    try t.expectError(error.Corrupt, tar.read(a, mode));

    const past = try a.dupe(u8, good[0..1024]);
    @memcpy(past[124..136], "00000002000\x00");
    resum(past, 0);
    try t.expectError(error.Corrupt, tar.read(a, past));

    try t.expectError(error.Corrupt, tar.read(a, good[0..1024]));
    try t.expectError(error.Corrupt, tar.read(a, ""));
}

test "read stops at the first zero block" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const good = try tar.archive(a, &.{.{ .path = "f", .data = "abc" }});
    const more = try std.mem.concat(a, u8, &.{ good, try repeat(a, 'j', 512) });
    try t.expectEqual(@as(usize, 1), (try tar.read(a, more)).len);
    try t.expectEqual(@as(usize, 0), (try tar.read(a, good[1024..])).len);
}

fn allocating(alloc: Allocator) !void {
    var arena = std.heap.ArenaAllocator.init(alloc);
    defer arena.deinit();
    const a = arena.allocator();
    const long = try std.mem.concat(a, u8, &.{ try repeat(a, 'p', 120), "/", try repeat(a, 'n', 80) });
    const bytes = try tar.archive(a, &.{ .{ .path = "b", .data = "2" }, .{ .path = long, .data = "1" } });
    _ = try tar.read(a, bytes);
    _ = try tar.gzip(a, bytes);
}

test "every allocation that fails is returned as OutOfMemory" {
    try t.checkAllAllocationFailures(t.allocator, allocating, .{});
}
