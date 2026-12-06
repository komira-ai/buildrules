// SPDX-License-Identifier: Apache-2.0
//! tarball.zig: the gzip stream and its trailer, every bound of the ustar reader, each way an archive fails to unpack to the tree, each
//! field that makes two builds differ, and where two byte strings first differ. The archives are written by the kit (kit_test.zig) and
//! edited byte by byte here.

const std = @import("std");
const tarball = @import("tarball.zig");
const tree = @import("tree.zig");
const kit = @import("kit_test.zig");
const t = std.testing;
const Allocator = std.mem.Allocator;

fn bad(r: anytype) ![]const u8 {
    return switch (r) {
        .bad => |why| why,
        else => error.NotRefused,
    };
}

fn entriesOf(r: tarball.Parsed) ![]const tarball.Entry {
    return switch (r) {
        .entries => |e| e,
        .bad => |why| {
            std.debug.print("refused: {s}\n", .{why});
            return error.Refused;
        },
    };
}

/// A ustar archive of one file `demo/SKILL.md` holding `body`, with its directory first.
fn oneFile(a: Allocator, body: []const u8) ![]u8 {
    return kit.tarOfItems(a, &.{ .{ .path = "demo", .bytes = null }, .{ .path = "demo/SKILL.md", .bytes = body } }, 0);
}

test "gunzip_round_trip_and_trailer: the stored stream inflates; a broken stream, a wrong trailer and too many bytes are refused" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const tar = try oneFile(a, "hello");
    const gz = try kit.gzipStored(a, tar);
    switch (try tarball.gunzip(a, gz)) {
        .tar => |x| try t.expectEqualSlices(u8, tar, x),
        .bad => return error.Refused,
    }
    try t.expectEqualStrings("not a gzip stream", try bad(try tarball.gunzip(a, "short")));
    try t.expectEqualStrings("not a gzip stream", try bad(try tarball.gunzip(a, tar)));
    const crc = try a.dupe(u8, gz);
    crc[crc.len - 8] ^= 1;
    try t.expectEqualStrings("the gzip trailer does not match the bytes it holds", try bad(try tarball.gunzip(a, crc)));
    const len = try a.dupe(u8, gz);
    len[len.len - 4] ^= 1;
    try t.expectEqualStrings("the gzip trailer does not match the bytes it holds", try bad(try tarball.gunzip(a, len)));
    const block = try a.dupe(u8, gz);
    block[10] = 0x07; // BFINAL 1, BTYPE 11: a reserved block type
    try t.expectEqualStrings("the gzip stream is broken", try bad(try tarball.gunzip(a, block)));
    try t.expectEqualStrings("inflates to more than 512 bytes", try bad(try tarball.gunzipAtMost(a, gz, 512)));
}

test "parse_reads_files_and_directories: name and prefix joined, a trailing / dropped, the fields stable reads" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const long = "demo/references/" ++ "d" ** 90 ++ "/" ++ "f" ** 60 ++ ".md";
    const tar = try kit.tarOfItems(a, &.{ .{ .path = "demo", .bytes = null }, .{ .path = long, .bytes = "x" } }, 7);
    const edited = try a.dupe(u8, tar);
    // The directory "demo" written as "demo/" (a name may end in `/`): byte 4 of the first header, the checksum mended.
    edited[4] = '/';
    kit.fixChecksum(edited[0..512]);
    const entries = try entriesOf(try tarball.parse(a, edited));
    try t.expectEqual(@as(usize, 2), entries.len);
    try t.expectEqualStrings("demo", entries[0].name);
    try t.expectEqual(tarball.Kind.dir, entries[0].kind);
    try t.expectEqual(@as(u64, 0o755), entries[0].mode);
    try t.expectEqualStrings(long, entries[1].name);
    try t.expectEqual(tarball.Kind.file, entries[1].kind);
    try t.expectEqualStrings("x", entries[1].bytes);
    try t.expectEqual(@as(u64, 7), entries[1].mtime);
    try t.expectEqual(@as(u64, 0), entries[1].uid);
    try t.expectEqualStrings("", entries[1].uname);
}

test "parse_refuses_each_bound: end blocks, bytes after, checksum, magic, octal, type, directory size, size past the end" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const tar = try oneFile(a, "hello");
    try t.expectEqualStrings("the archive ends without its two zero blocks", try bad(try tarball.parse(a, tar[0 .. tar.len - 1024])));
    try t.expectEqualStrings("the archive ends without its two zero blocks", try bad(try tarball.parse(a, tar[0 .. tar.len - 512])));
    try t.expectEqualStrings("the archive ends without its two zero blocks", try bad(try tarball.parse(a, tar[0..100])));
    var after = try std.mem.concat(a, u8, &.{ tar, "\x00\x01" });
    try t.expectEqualStrings("bytes other than zero after the end of the archive", try bad(try tarball.parse(a, after)));
    after = try std.mem.concat(a, u8, &.{ tar, "\x00\x00" });
    _ = try entriesOf(try tarball.parse(a, after));

    const sum = try a.dupe(u8, tar);
    sum[0] = 'X';
    try t.expectEqualStrings("the header at byte 0 has a wrong checksum", try bad(try tarball.parse(a, sum)));
    const magic = try a.dupe(u8, tar);
    @memcpy(magic[257..265], "ustar  \x00");
    kit.fixChecksum(magic[0..512]);
    try t.expectEqualStrings("the header at byte 0 is not a ustar header", try bad(try tarball.parse(a, magic)));
    const version = try a.dupe(u8, tar);
    @memcpy(version[263..265], "01");
    kit.fixChecksum(version[0..512]);
    try t.expectEqualStrings("the header at byte 0 is not a ustar header", try bad(try tarball.parse(a, version)));
    const oct = try a.dupe(u8, tar);
    oct[512 + 124] = '9';
    kit.fixChecksum(oct[512..1024]);
    try t.expectEqualStrings("the header at byte 512 has a field that is not octal", try bad(try tarball.parse(a, oct)));
    const junk = try a.dupe(u8, tar);
    junk[512 + 135] = 'z';
    kit.fixChecksum(junk[512..1024]);
    try t.expectEqualStrings("the header at byte 512 has a field that is not octal", try bad(try tarball.parse(a, junk)));
    const big = try a.dupe(u8, tar);
    @memcpy(big[512 + 124 .. 512 + 136], "77777777777\x00");
    kit.fixChecksum(big[512..1024]);
    try t.expectEqualStrings("the header at byte 512 has a size past the end of the archive", try bad(try tarball.parse(a, big)));
    const link = try a.dupe(u8, tar);
    link[512 + 156] = '2';
    kit.fixChecksum(link[512..1024]);
    try t.expectEqualStrings("the header at byte 512 is of type '2'; a bundle's tarball holds files and directories", try bad(try tarball.parse(a, link)));
    const dir_size = try a.dupe(u8, tar);
    @memcpy(dir_size[124..136], "00000000001\x00");
    kit.fixChecksum(dir_size[0..512]);
    try t.expectEqualStrings("the header at byte 0 is a directory with a size", try bad(try tarball.parse(a, dir_size)));
    const nul_type = try a.dupe(u8, tar);
    nul_type[512 + 156] = 0;
    kit.fixChecksum(nul_type[512..1024]);
    try t.expectEqual(tarball.Kind.file, (try entriesOf(try tarball.parse(a, nul_type)))[1].kind);
    const full = try a.dupe(u8, tar);
    @memcpy(full[512 + 136 .. 512 + 148], "000000000007");
    @memset(full[512 + 108 .. 512 + 116], ' ');
    @memset(full[512 + 265 .. 512 + 297], 'u');
    kit.fixChecksum(full[512..1024]);
    const got = (try entriesOf(try tarball.parse(a, full)))[1];
    try t.expectEqual(@as(u64, 7), got.mtime);
    try t.expectEqual(@as(u64, 0), got.uid);
    try t.expectEqualStrings("u" ** 32, got.uname);
    const spaced = try a.dupe(u8, tar);
    @memcpy(spaced[512 + 108 .. 512 + 116], "     0 \x00");
    kit.fixChecksum(spaced[512..1024]);
    try t.expectEqual(@as(u64, 0), (try entriesOf(try tarball.parse(a, spaced)))[1].uid);
}

/// The tree of a bundle `demo` holding `SKILL.md` ("x") and `references/a.md` ("y").
fn demoTree() tree.Tree {
    return .{
        .files = &.{ .{ .path = "SKILL.md", .bytes = "x" }, .{ .path = "references/a.md", .bytes = "y" } },
        .dirs = &.{"references"},
    };
}

fn entry(name: []const u8, kind: tarball.Kind, bytes: []const u8) tarball.Entry {
    return .{ .name = name, .kind = kind, .bytes = bytes, .mode = if (kind == .dir) 0o755 else 0o644, .mtime = 0, .uid = 0, .gid = 0, .uname = "", .gname = "" };
}

/// `entries` and then `extra`.
fn with(a: Allocator, entries: []const tarball.Entry, extra: tarball.Entry) ![]const tarball.Entry {
    return std.mem.concat(a, tarball.Entry, &.{ entries, &.{extra} });
}

fn findingsOf(a: Allocator, entries: []const tarball.Entry) ![]const u8 {
    var f: tarball.Findings = .empty;
    try tarball.unpacksTo(a, &f, "demo", entries, demoTree());
    return std.mem.join(a, "\n", f.items);
}

test "unpacks_to_tree: equal archive passes; each way it differs is named" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const good = [_]tarball.Entry{ entry("demo", .dir, ""), entry("demo/SKILL.md", .file, "x"), entry("demo/references", .dir, ""), entry("demo/references/a.md", .file, "y") };
    try t.expectEqualStrings("", try findingsOf(a, &good));
    try t.expectEqualStrings("", try findingsOf(a, &.{ good[1], good[3] }));
    try t.expectEqualStrings("demo/references/a.md of the tree is not in the tarball", try findingsOf(a, good[0..3]));
    try t.expectEqualStrings("demo/SKILL.md differs from demo/SKILL.md of the tree", try findingsOf(a, &.{ good[0], entry("demo/SKILL.md", .file, "z"), good[3] }));
    try t.expectEqualStrings("demo/x.md is not a file of the tree", try findingsOf(a, try with(a, &good, entry("demo/x.md", .file, ""))));
    try t.expectEqualStrings("directory demo/scripts is not in the tree", try findingsOf(a, try with(a, &good, entry("demo/scripts", .dir, ""))));
    try t.expectEqualStrings("demo/SKILL.md is in the tarball twice", try findingsOf(a, try with(a, &good, good[1])));
    try t.expectEqualStrings("demo is a file where the bundle directory is", try findingsOf(a, &.{ entry("demo", .file, ""), good[1], good[3] }));
    const outside = [_][]const u8{ "other/SKILL.md", "demox/SKILL.md", "demo/", "demo/../x", "demo/./x", "demo//x", "/demo/x", "dem" };
    for (outside) |name| {
        const want = try std.fmt.allocPrint(a, "{s} is not below demo/, or has an empty, `.` or `..` part", .{name});
        try t.expectEqualStrings(want, try findingsOf(a, try with(a, &good, entry(name, .file, ""))));
    }
}

fn stableOf(a: Allocator, entries: []const tarball.Entry) ![]const u8 {
    var f: tarball.Findings = .empty;
    try tarball.stable(a, &f, entries);
    return std.mem.join(a, "\n", f.items);
}

test "stable_names_each_field_two_builds_would_differ_in" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var d = entry("demo", .dir, "");
    var f = entry("demo/SKILL.md", .file, "x");
    try t.expectEqualStrings("", try stableOf(a, &.{ d, f }));
    f.mode = 0o755;
    try t.expectEqualStrings("", try stableOf(a, &.{ d, f }));
    f.mode = 0o664;
    try t.expectEqualStrings("demo/SKILL.md has mode 664, not 0644 or 0755", try stableOf(a, &.{ d, f }));
    f.mode = 0o644;
    d.mode = 0o644;
    try t.expectEqualStrings("demo has mode 644, not 0755", try stableOf(a, &.{ d, f }));
    d.mode = 0o755;
    f.mtime = 1;
    try t.expectEqualStrings("demo/SKILL.md has the time 1, not 0", try stableOf(a, &.{ d, f }));
    f.mtime = 0;
    f.uid = 1000;
    try t.expectEqualStrings("demo/SKILL.md has owner 1000 and group 0, not 0 and 0", try stableOf(a, &.{ d, f }));
    f.uid = 0;
    f.gid = 5;
    try t.expectEqualStrings("demo/SKILL.md has owner 0 and group 5, not 0 and 0", try stableOf(a, &.{ d, f }));
    f.gid = 0;
    f.uname = "builder";
    try t.expectEqualStrings("demo/SKILL.md names a user or group", try stableOf(a, &.{ d, f }));
    f.uname = "";
    f.gname = "staff";
    try t.expectEqualStrings("demo/SKILL.md names a user or group", try stableOf(a, &.{ d, f }));
    f.gname = "";
    try t.expectEqualStrings("demo comes after demo/SKILL.md; the entries are in byte order", try stableOf(a, &.{ f, d }));
    try t.expectEqualStrings("demo comes after demo; the entries are in byte order", try stableOf(a, &.{ d, d }));
}

test "first_difference: equal, a byte apart, one a prefix of the other" {
    try t.expectEqual(@as(?usize, null), tarball.firstDifference("abc", "abc"));
    try t.expectEqual(@as(?usize, null), tarball.firstDifference("", ""));
    try t.expectEqual(@as(?usize, 1), tarball.firstDifference("abc", "aXc"));
    try t.expectEqual(@as(?usize, 3), tarball.firstDifference("abc", "abcd"));
    try t.expectEqual(@as(?usize, 0), tarball.firstDifference("", "a"));
}

fn allOfTarball(x: Allocator, g: []const u8, br: []const u8, tr: []const u8, bt: []const u8, bs: []const u8, prefixed: []const u8) !void {
    _ = try tarball.parse(x, prefixed);
    _ = try tarball.gunzip(x, g);
    _ = try tarball.gunzip(x, br);
    _ = try tarball.gunzipAtMost(x, g, 10);
    _ = try tarball.parse(x, bt);
    _ = try tarball.parse(x, bs);
    const entries = switch (try tarball.parse(x, tr)) {
        .entries => |e| e,
        .bad => return error.Refused,
    };
    var fs: tarball.Findings = .empty;
    try tarball.unpacksTo(x, &fs, "demo", entries, demoTree());
    try tarball.unpacksTo(x, &fs, "demo", &.{ entry("demo", .file, ""), entry("x", .file, ""), entry("demo/scripts", .dir, ""), entry("demo/SKILL.md", .file, "q"), entry("demo/SKILL.md", .file, "q") }, demoTree());
    var bad_entry = entry("demo", .dir, "");
    bad_entry.mtime = 1;
    bad_entry.uid = 1;
    bad_entry.uname = "u";
    bad_entry.mode = 0;
    try tarball.stable(x, &fs, &.{ entry("demo/SKILL.md", .file, ""), bad_entry });
}

test "every allocation of gunzip, parse, unpacksTo and stable failing in turn returns OutOfMemory" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const tar = try oneFile(a, "x");
    const gz = try kit.gzipStored(a, tar);
    const broken = try a.dupe(u8, gz);
    broken[10] = 0x07;
    const bad_type = try a.dupe(u8, tar);
    bad_type[512 + 156] = '2';
    kit.fixChecksum(bad_type[512..1024]);
    const bad_sum = try a.dupe(u8, tar);
    bad_sum[0] = 'X';
    const long = "demo/references/" ++ "d" ** 90 ++ "/" ++ "f" ** 60 ++ ".md";
    const prefixed = try kit.tarOfItems(a, &.{.{ .path = long, .bytes = "x" }}, 0);
    try kit.everyAllocationFails(allOfTarball, .{ gz, broken, tar, bad_type, bad_sum, prefixed });
}
