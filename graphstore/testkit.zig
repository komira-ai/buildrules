//! Shared helpers of the graphstore tests: the fixtures' entry lists, a table built from them, a source that counts (and can fail) reads, and
//! raw block bytes for tables a correct writer never makes.
const std = @import("std");
const T = @import("table.zig");
const t = std.testing;

/// The fixtures' entry list (docs/table-format.md, "Golden fixtures"): entry i has the key `key` + i in 5 zero-padded digits and the value 0x00
/// (the live version byte) + `v` + the same digits.
pub fn key(buf: *[8]u8, i: usize) []const u8 {
    return std.fmt.bufPrint(buf, "key{d:0>5}", .{i}) catch unreachable;
}

pub fn value(buf: *[7]u8, i: usize) []const u8 {
    buf[0] = T.live_version;
    _ = std.fmt.bufPrint(buf[1..], "v{d:0>5}", .{i}) catch unreachable;
    return buf;
}

/// The table of entries 0..n-1, written by `gpa`; the bytes are allocated by `out_gpa` (so a test that fails the writer's allocations does not
/// fail the sink's).
pub fn buildWith(gpa: std.mem.Allocator, out_gpa: std.mem.Allocator, n: usize, opts: T.Options) ![]u8 {
    var aw: std.Io.Writer.Allocating = .init(out_gpa);
    defer aw.deinit();
    var w = T.TableWriter.init(gpa, &aw.writer, opts);
    defer w.deinit();
    for (0..n) |i| {
        var kb: [8]u8 = undefined;
        var vb: [7]u8 = undefined;
        try w.add(key(&kb, i), value(&vb, i));
    }
    try w.finish();
    return aw.toOwnedSlice();
}

pub fn build(n: usize, opts: T.Options) ![]u8 {
    return buildWith(t.allocator, t.allocator, n, opts);
}

/// The table of the given entries, in the order given.
pub fn buildFrom(entries: []const T.Entry, opts: T.Options) ![]u8 {
    var aw: std.Io.Writer.Allocating = .init(t.allocator);
    defer aw.deinit();
    var w = T.TableWriter.init(t.allocator, &aw.writer, opts);
    defer w.deinit();
    for (entries) |e| try w.add(e.key, e.value);
    try w.finish();
    return aw.toOwnedSlice();
}

/// Expects `it` to return entries from..to-1 of the fixtures' list, then null.
pub fn expectRun(it: *T.Iterator, from: usize, to: usize) !void {
    try expectEntries(it, from, to);
    try t.expectEqual(@as(?T.Entry, null), try it.next());
}

/// Expects `it` to return entries from..to-1 of the fixtures' list next (more may follow).
pub fn expectEntries(it: *T.Iterator, from: usize, to: usize) !void {
    var i = from;
    while (i < to) : (i += 1) {
        var kb: [8]u8 = undefined;
        var vb: [7]u8 = undefined;
        const e = (try it.next()) orelse return error.TestUnexpectedEnd;
        try t.expectEqualStrings(key(&kb, i), e.key);
        try t.expectEqualSlices(u8, value(&vb, i), e.value);
    }
}

/// Opens `bytes` and expects its entries to be 0..n-1 of the fixtures' list.
pub fn expectTable(bytes: []const u8, n: usize) !void {
    const src = T.MemorySource{ .bytes = bytes };
    var tbl = try T.Table.open(t.allocator, src.reader());
    defer tbl.deinit();
    var it = tbl.iterator();
    defer it.deinit();
    try expectRun(&it, 0, n);
}

/// Opens `bytes` and reads every entry; the first error of the open or the scan.
pub fn readAll(bytes: []const u8) !usize {
    const src = T.MemorySource{ .bytes = bytes };
    var tbl = try T.Table.open(t.allocator, src.reader());
    defer tbl.deinit();
    var it = tbl.iterator();
    defer it.deinit();
    var n: usize = 0;
    while (try it.next()) |_| n += 1;
    return n;
}

/// A source over memory that counts its reads and, when `fail_at` is k, fails the k-th read (1-based) with `error.InjectedReadFailure`.
pub const Counting = struct {
    mem: T.MemorySource,
    reads: usize = 0,
    fail_at: usize = 0,

    pub fn reader(c: *Counting) T.RangeReader {
        return .{ .ctx = c, .readFn = read, .size = c.mem.bytes.len };
    }

    fn read(ctx: *const anyopaque, offset: u64, out: []u8) anyerror!void {
        const cc: *const Counting = @ptrCast(@alignCast(ctx));
        const c = @constCast(cc);
        c.reads += 1;
        if (c.reads == c.fail_at) return error.InjectedReadFailure;
        return c.mem.reader().read(offset, out);
    }
};

/// Raw table bytes, block by block: for the tables a correct writer never makes (and the fixture with an unreferenced block).
pub const Raw = struct {
    bytes: std.ArrayList(u8) = .empty,

    pub fn deinit(r: *Raw) void {
        r.bytes.deinit(t.allocator);
    }

    /// Appends `body` and a trailer with `compression` and the matching CRC; returns the block's handle.
    pub fn block(r: *Raw, body: []const u8, compression: u8) !T.Handle {
        const h = T.Handle{ .offset = r.bytes.items.len, .size = body.len };
        try r.bytes.appendSlice(t.allocator, body);
        try r.bytes.append(t.allocator, compression);
        var crc: [4]u8 = undefined;
        std.mem.writeInt(u32, &crc, T.blockCrc(body, compression), .little);
        try r.bytes.appendSlice(t.allocator, &crc);
        return h;
    }

    /// Appends a footer whose 40-byte handle area is `handle_area` (zero-padded), then the magic.
    pub fn footerBytes(r: *Raw, handle_area: []const u8) !void {
        var f = [_]u8{0} ** T.footer_len;
        @memcpy(f[0..handle_area.len], handle_area);
        @memcpy(f[T.footer_len - T.magic.len ..], T.magic);
        try r.bytes.appendSlice(t.allocator, &f);
    }

    pub fn footer(r: *Raw, h: T.Handle) !void {
        var hb: [2 * T.max_varint]u8 = undefined;
        try r.footerBytes(hb[0..T.encodeHandle(&hb, h)]);
    }
};

/// Block contents: `entries` (already encoded), then the restart offsets and their count.
pub fn contents(buf: *std.ArrayList(u8), entries: []const u8, restarts: []const u32) ![]const u8 {
    buf.clearRetainingCapacity();
    try buf.appendSlice(t.allocator, entries);
    for (restarts) |x| try appendU32(buf, x);
    try appendU32(buf, @intCast(restarts.len));
    return buf.items;
}

pub fn appendU32(buf: *std.ArrayList(u8), v: u32) !void {
    var b: [4]u8 = undefined;
    std.mem.writeInt(u32, &b, v, .little);
    try buf.appendSlice(t.allocator, &b);
}

/// One encoded entry (each length below 128, so each varint is one byte).
pub fn entry(buf: *std.ArrayList(u8), shared: u8, suffix: []const u8, val: []const u8) !void {
    try buf.appendSlice(t.allocator, &.{ shared, @intCast(suffix.len), @intCast(val.len) });
    try buf.appendSlice(t.allocator, suffix);
    try buf.appendSlice(t.allocator, val);
}

/// The value of an index entry: the encoded handle.
pub fn handleValue(hb: *[2 * T.max_varint]u8, h: T.Handle) []const u8 {
    return hb[0..T.encodeHandle(hb, h)];
}
