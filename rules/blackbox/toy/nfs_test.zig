//! The unit tests of nfs_proto.zig, the protocol of toy-nfs: calls built as bytes, the replies it gives compared byte for byte where the reply is short
//! enough to write out, and the record marking of a TCP stream. Nothing here opens a socket or asserts a time.

const std = @import("std");
const p = @import("nfs_proto.zig");
const t = std.testing;

/// The big-endian bytes of `words`.
fn words(a: std.mem.Allocator, ws: []const u32) ![]u8 {
    const out = try a.alloc(u8, ws.len * 4);
    for (ws, 0..) |w, i| std.mem.writeInt(u32, out[i * 4 ..][0..4], w, .big);
    return out;
}

fn cat(a: std.mem.Allocator, parts: []const []const u8) ![]u8 {
    return std.mem.concat(a, u8, parts);
}

/// XDR opaque data: the length, the bytes, the padding.
fn opq(a: std.mem.Allocator, bytes: []const u8) ![]u8 {
    const padded = std.mem.alignForward(usize, bytes.len, 4);
    const out = try a.alloc(u8, 4 + padded);
    @memset(out, 0);
    std.mem.writeInt(u32, out[0..4], @intCast(bytes.len), .big);
    @memcpy(out[4..][0..bytes.len], bytes);
    return out;
}

/// A file handle as the parameters of a call carry it.
fn fh(a: std.mem.Allocator, id: u64) ![]u8 {
    return words(a, &.{ 8, @intCast(id >> 32), @truncate(id) });
}

/// A call with the credential `AUTH_NONE` and no verifier, to `program` version `version` procedure `proc`, with `args`.
fn callOf(a: std.mem.Allocator, program: u32, version: u32, proc: u32, args: []const u8) ![]u8 {
    return cat(a, &.{ try words(a, &.{ 0x1234, 0, 2, program, version, proc, 0, 0, 0, 0 }), args });
}

fn nfs(a: std.mem.Allocator, proc: u32, args: []const u8) ![]u8 {
    return (try p.answer(a, try callOf(a, p.NFS_PROGRAM, 3, proc, args))).?;
}

/// The head of an accepted reply with the status `stat`.
fn head(a: std.mem.Allocator, stat: u32) ![]u8 {
    return words(a, &.{ 0x1234, 1, 0, 0, 0, stat });
}

/// The attributes of the file 2 and of the root, as the 84 bytes `fattr3` is.
fn fileAttrs(a: std.mem.Allocator) ![]u8 {
    return words(a, &.{ 1, 0o444, 1, 0, 0, 0, p.FILE_BODY.len, 0, p.FILE_BODY.len, 0, 0, 0, 1, 0, 2, 1_000_000, 0, 1_000_000, 0, 1_000_000, 0 });
}

fn rootAttrs(a: std.mem.Allocator) ![]u8 {
    return words(a, &.{ 2, 0o555, 2, 0, 0, 0, 4096, 0, 4096, 0, 0, 0, 1, 0, 1, 1_000_000, 0, 1_000_000, 0, 1_000_000, 0 });
}

/// `post_op_attr` of the root (`root`) or the file.
fn post(a: std.mem.Allocator, root: bool) ![]u8 {
    return cat(a, &.{ try words(a, &.{1}), if (root) try rootAttrs(a) else try fileAttrs(a) });
}

fn expectBytes(want: []const u8, got: []const u8) !void {
    try t.expectEqualSlices(u8, want, got);
}

/// Asserts that the NFS reply to `proc` with `args` is a success whose results are exactly `results`.
fn expectNfs(a: std.mem.Allocator, proc: u32, args: []const u8, results: []const u8) !void {
    try expectBytes(try cat(a, &.{ try head(a, p.SUCCESS), results }), try nfs(a, proc, args));
}

fn arena() std.heap.ArenaAllocator {
    return std.heap.ArenaAllocator.init(t.allocator);
}

test "NULL of NFS and of MOUNT is answered with no results" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    try expectNfs(a, 0, &.{}, &.{});
    const reply = (try p.answer(a, try callOf(a, p.MOUNT_PROGRAM, 3, 0, &.{}))).?;
    try expectBytes(try head(a, p.SUCCESS), reply);
}

test "MNT of / gives the root handle and AUTH_SYS" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    const reply = (try p.answer(a, try callOf(a, p.MOUNT_PROGRAM, 3, p.MNT, try opq(a, "/")))).?;
    try expectBytes(try cat(a, &.{ try head(a, p.SUCCESS), try words(a, &.{ 0, 8, 0, 1, 1, 1 }) }), reply);
}

test "MNT of another path is MNT3ERR_NOENT" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    const reply = (try p.answer(a, try callOf(a, p.MOUNT_PROGRAM, 3, p.MNT, try opq(a, "/other")))).?;
    try expectBytes(try cat(a, &.{ try head(a, p.SUCCESS), try words(a, &.{p.MNT3ERR_NOENT}) }), reply);
}

test "an unknown MOUNT procedure is PROC_UNAVAIL" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    const reply = (try p.answer(a, try callOf(a, p.MOUNT_PROGRAM, 3, 5, &.{}))).?;
    try expectBytes(try head(a, p.PROC_UNAVAIL), reply);
}

test "GETATTR of the root and of the file gives their type, mode and size" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    try expectNfs(a, p.GETATTR, try fh(a, 1), try cat(a, &.{ try words(a, &.{p.OK}), try rootAttrs(a) }));
    try expectNfs(a, p.GETATTR, try fh(a, 2), try cat(a, &.{ try words(a, &.{p.OK}), try fileAttrs(a) }));
}

test "GETATTR of a handle this server did not make is STALE" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    try expectNfs(a, p.GETATTR, try fh(a, 3), try words(a, &.{p.STALE}));
    // A handle of another length is as foreign as another id.
    try expectNfs(a, p.GETATTR, try words(a, &.{ 4, 0 }), try words(a, &.{p.STALE}));
}

test "LOOKUP finds the file, . and .., and says NOENT and NOTDIR" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    const root = try fh(a, 1);
    const file_handle = try words(a, &.{ 8, 0, 2 });
    const found = try cat(a, &.{ try words(a, &.{p.OK}), file_handle, try post(a, false), try post(a, true) });
    try expectNfs(a, p.LOOKUP, try cat(a, &.{ root, try opq(a, "greeting.txt") }), found);
    const dot = try cat(a, &.{ try words(a, &.{p.OK}), try words(a, &.{ 8, 0, 1 }), try post(a, true), try post(a, true) });
    try expectNfs(a, p.LOOKUP, try cat(a, &.{ root, try opq(a, ".") }), dot);
    try expectNfs(a, p.LOOKUP, try cat(a, &.{ root, try opq(a, "..") }), dot);
    try expectNfs(a, p.LOOKUP, try cat(a, &.{ root, try opq(a, "missing") }), try cat(a, &.{ try words(a, &.{p.NOENT}), try post(a, true) }));
    try expectNfs(a, p.LOOKUP, try cat(a, &.{ try fh(a, 2), try opq(a, "greeting.txt") }), try cat(a, &.{ try words(a, &.{p.NOTDIR}), try post(a, false) }));
    try expectNfs(a, p.LOOKUP, try cat(a, &.{ try fh(a, 9), try opq(a, "x") }), try words(a, &.{ p.STALE, 0 }));
}

test "ACCESS grants read, lookup and execute and no more" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    const file = try fh(a, 2);
    // Asked for read, lookup, modify, extend, delete, execute (0x3f): granted 1 | 2 | 32.
    try expectNfs(a, p.ACCESS, try cat(a, &.{ file, try words(a, &.{0x3f}) }), try cat(a, &.{ try words(a, &.{p.OK}), try post(a, false), try words(a, &.{35}) }));
    try expectNfs(a, p.ACCESS, try cat(a, &.{ file, try words(a, &.{4}) }), try cat(a, &.{ try words(a, &.{p.OK}), try post(a, false), try words(a, &.{0}) }));
    try expectNfs(a, p.ACCESS, try cat(a, &.{ try fh(a, 7), try words(a, &.{1}) }), try words(a, &.{ p.STALE, 0 }));
}

/// The arguments of READ: the handle, the offset, the count.
fn readArgs(a: std.mem.Allocator, id: u64, offset: u64, count: u32) ![]u8 {
    return cat(a, &.{ try fh(a, id), try words(a, &.{ @intCast(offset >> 32), @truncate(offset), count }) });
}

fn readResults(a: std.mem.Allocator, bytes: []const u8, eof: u32) ![]u8 {
    return cat(a, &.{ try words(a, &.{p.OK}), try post(a, false), try words(a, &.{ @intCast(bytes.len), eof }), try opq(a, bytes) });
}

test "READ gives the whole file, from an offset, and nothing past the end" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    try expectNfs(a, p.READ, try readArgs(a, 2, 0, 4096), try readResults(a, p.FILE_BODY, 1));
    try expectNfs(a, p.READ, try readArgs(a, 2, 7, 4096), try readResults(a, p.FILE_BODY[7..], 1));
    // A short count is not the end of the file.
    try expectNfs(a, p.READ, try readArgs(a, 2, 0, 6), try readResults(a, p.FILE_BODY[0..6], 0));
    try expectNfs(a, p.READ, try readArgs(a, 2, p.FILE_BODY.len, 10), try readResults(a, "", 1));
    try expectNfs(a, p.READ, try readArgs(a, 2, 1 << 40, 10), try readResults(a, "", 1));
}

test "READ of the directory is ISDIR and of a foreign handle STALE" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    try expectNfs(a, p.READ, try readArgs(a, 1, 0, 10), try cat(a, &.{ try words(a, &.{p.ISDIR}), try post(a, true) }));
    try expectNfs(a, p.READ, try readArgs(a, 5, 0, 10), try words(a, &.{ p.STALE, 0 }));
}

fn entry(a: std.mem.Allocator, id: u32, name: []const u8, cookie: u32, plus: bool) ![]u8 {
    const base = try cat(a, &.{ try words(a, &.{ 1, 0, id }), try opq(a, name), try words(a, &.{ 0, cookie }) });
    if (!plus) return base;
    const node = try post(a, id == 1);
    return cat(a, &.{ base, node, try words(a, &.{ 1, 8, 0, id }) });
}

fn dirResults(a: std.mem.Allocator, from: usize, plus: bool) ![]u8 {
    var out = try cat(a, &.{ try words(a, &.{p.OK}), try post(a, true), try words(a, &.{ 0, 0 }) });
    const names = [_][]const u8{ ".", "..", "greeting.txt" };
    const ids = [_]u32{ 1, 1, 2 };
    for (from..3) |n| out = try cat(a, &.{ out, try entry(a, ids[n], names[n], @intCast(n + 1), plus) });
    return cat(a, &.{ out, try words(a, &.{ 0, 1 }) });
}

test "READDIR and READDIRPLUS list every entry from cookie 0 and none after the last" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    const args = struct {
        fn of(al: std.mem.Allocator, cookie: u32) ![]u8 {
            return cat(al, &.{ try fh(al, 1), try words(al, &.{ 0, cookie }) });
        }
    }.of;
    try expectNfs(a, p.READDIR, try args(a, 0), try dirResults(a, 0, false));
    try expectNfs(a, p.READDIR, try args(a, 2), try dirResults(a, 2, false));
    try expectNfs(a, p.READDIR, try args(a, 3), try dirResults(a, 3, false));
    try expectNfs(a, p.READDIR, try args(a, 99), try dirResults(a, 3, false));
    try expectNfs(a, p.READDIRPLUS, try args(a, 0), try dirResults(a, 0, true));
    try expectNfs(a, p.READDIRPLUS, try args(a, 3), try dirResults(a, 3, true));
}

test "READDIR of the file is NOTDIR and of a foreign handle STALE" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    try expectNfs(a, p.READDIR, try cat(a, &.{ try fh(a, 2), try words(a, &.{ 0, 0 }) }), try cat(a, &.{ try words(a, &.{p.NOTDIR}), try post(a, false) }));
    try expectNfs(a, p.READDIR, try cat(a, &.{ try fh(a, 8), try words(a, &.{ 0, 0 }) }), try words(a, &.{ p.STALE, 0 }));
}

test "FSSTAT, FSINFO and PATHCONF answer for the root" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    const ok_root = try cat(a, &.{ try words(a, &.{p.OK}), try post(a, true) });
    try expectNfs(a, p.FSSTAT, try fh(a, 1), try cat(a, &.{ ok_root, try words(a, &.{ 0, 1 << 20, 0, 0, 0, 0, 0, 3, 0, 0, 0, 0, 0 }) }));
    try expectNfs(a, p.FSINFO, try fh(a, 1), try cat(a, &.{ ok_root, try words(a, &.{ 65_536, 65_536, 512, 65_536, 65_536, 512, 4096, 256, 0, 1, 0, 8 }) }));
    try expectNfs(a, p.PATHCONF, try fh(a, 1), try cat(a, &.{ ok_root, try words(a, &.{ 1, 255, 1, 1, 0, 1 }) }));
    try expectNfs(a, p.FSSTAT, try fh(a, 4), try words(a, &.{ p.STALE, 0 }));
    try expectNfs(a, p.FSINFO, try fh(a, 4), try words(a, &.{ p.STALE, 0 }));
    try expectNfs(a, p.PATHCONF, try fh(a, 4), try words(a, &.{ p.STALE, 0 }));
}

test "an unknown NFS procedure is PROC_UNAVAIL" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    try expectBytes(try head(a, p.PROC_UNAVAIL), try nfs(a, 2, &.{}));
}

test "another program is PROG_UNAVAIL" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    const reply = (try p.answer(a, try callOf(a, 100_000, 2, 0, &.{}))).?;
    try expectBytes(try head(a, p.PROG_UNAVAIL), reply);
}

test "another version of NFS or MOUNT is PROG_MISMATCH with the range 3 to 3" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    const want = try cat(a, &.{ try head(a, p.PROG_MISMATCH), try words(a, &.{ 3, 3 }) });
    try expectBytes(want, (try p.answer(a, try callOf(a, p.NFS_PROGRAM, 2, 0, &.{}))).?);
    try expectBytes(want, (try p.answer(a, try callOf(a, p.MOUNT_PROGRAM, 1, 0, &.{}))).?);
}

test "RPC version 3 is a denied RPC_MISMATCH reply naming versions 2 to 2" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    const call = try words(a, &.{ 0x77, 0, 3, p.NFS_PROGRAM, 3, 0 });
    try expectBytes(try words(a, &.{ 0x77, 1, 1, 0, 2, 2 }), (try p.answer(a, call)).?);
}

test "truncated arguments are GARBAGE_ARGS" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    try expectBytes(try head(a, p.GARBAGE_ARGS), try nfs(a, p.GETATTR, &.{}));
    try expectBytes(try head(a, p.GARBAGE_ARGS), try nfs(a, p.GETATTR, try words(a, &.{ 8, 0 })));
    try expectBytes(try head(a, p.GARBAGE_ARGS), try nfs(a, p.READ, try fh(a, 2)));
    const mnt = (try p.answer(a, try callOf(a, p.MOUNT_PROGRAM, 3, p.MNT, &.{}))).?;
    try expectBytes(try head(a, p.GARBAGE_ARGS), mnt);
}

test "a reply, or bytes too short to be a call, are not answered" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    try t.expectEqual(@as(?[]u8, null), try p.answer(a, try words(a, &.{ 1, 1, 0, 0, 0, 0 })));
    try t.expectEqual(@as(?[]u8, null), try p.answer(a, &.{}));
    try t.expectEqual(@as(?[]u8, null), try p.answer(a, try words(a, &.{ 1, 0 })));
    // A call whose credential is cut short.
    try t.expectEqual(@as(?[]u8, null), try p.answer(a, try words(a, &.{ 1, 0, 2, p.NFS_PROGRAM, 3, 0, 1, 20 })));
}

/// A stream over bytes that gives at most `chunk` of them per read.
const Mem = struct {
    data: []const u8,
    chunk: usize = 3,
    pos: usize = 0,

    pub fn read(m: *Mem, buf: []u8) !usize {
        const n = @min(@min(buf.len, m.chunk), m.data.len - m.pos);
        @memcpy(buf[0..n], m.data[m.pos..][0..n]);
        m.pos += n;
        return n;
    }
};

test "a record in two fragments is joined" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var m = Mem{ .data = try cat(a, &.{ try words(a, &.{2}), "ab", try words(a, &.{p.LAST_FRAGMENT | 3}), "cde" }) };
    const record = (try p.readRecord(a, &m, 100)).?;
    try t.expectEqualStrings("abcde", record);
    try t.expectEqual(@as(?[]u8, null), try p.readRecord(a, &m, 100));
}

test "two records in a row are read one at a time and the end between them is the end" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var m = Mem{ .data = try cat(a, &.{ try words(a, &.{p.LAST_FRAGMENT | 1}), "x", try words(a, &.{p.LAST_FRAGMENT}) }), .chunk = 100 };
    try t.expectEqualStrings("x", (try p.readRecord(a, &m, 100)).?);
    try t.expectEqualStrings("", (try p.readRecord(a, &m, 100)).?);
    try t.expectEqual(@as(?[]u8, null), try p.readRecord(a, &m, 100));
}

test "a record over the maximum is refused, also across fragments" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var one = Mem{ .data = try cat(a, &.{ try words(a, &.{p.LAST_FRAGMENT | 5}), "abcde" }) };
    try t.expectError(error.RecordTooLong, p.readRecord(a, &one, 4));
    var two = Mem{ .data = try cat(a, &.{ try words(a, &.{3}), "abc", try words(a, &.{p.LAST_FRAGMENT | 3}), "def" }) };
    try t.expectError(error.RecordTooLong, p.readRecord(a, &two, 5));
    var exact = Mem{ .data = try cat(a, &.{ try words(a, &.{p.LAST_FRAGMENT | 5}), "abcde" }) };
    try t.expectEqualStrings("abcde", (try p.readRecord(a, &exact, 5)).?);
}

test "a stream that ends inside a record or inside a head is an error" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var body = Mem{ .data = try cat(a, &.{ try words(a, &.{p.LAST_FRAGMENT | 5}), "ab" }) };
    try t.expectError(error.EndOfStream, p.readRecord(a, &body, 100));
    var between = Mem{ .data = try cat(a, &.{ try words(a, &.{2}), "ab" }) };
    try t.expectError(error.EndOfStream, p.readRecord(a, &between, 100));
    var cut = Mem{ .data = &.{ 0x80, 0 } };
    try t.expectError(error.EndOfStream, p.readRecord(a, &cut, 100));
}

test "frame is a head with the last-fragment bit and the length, then the reply, and reads back" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    const framed = try p.frame(a, "hello");
    try expectBytes(try cat(a, &.{ try words(a, &.{p.LAST_FRAGMENT | 5}), "hello" }), framed);
    var m = Mem{ .data = framed };
    try t.expectEqualStrings("hello", (try p.readRecord(a, &m, 100)).?);
}
