// SPDX-License-Identifier: Apache-2.0
//! What the tests share: a tarball of a directory written as the assembler is to write it (the design's step 6: `<name>/` and the
//! files and directories below it, in byte order, owner 0, mode 0644 for a file and 0755 for a directory, time 0 unless the test asks for
//! another), a gzip of stored blocks so no compressor is needed, and the header checksum for a test that edits a header. No tarball is
//! checked in: each test writes the ones it reads. The tests of this file check that the kit's tarball holds what it was written from.

const std = @import("std");
const tree = @import("tree.zig");
const t = std.testing;
const Allocator = std.mem.Allocator;

const Item = struct { path: []const u8, bytes: ?[]const u8 };

fn itemBefore(_: void, a: Item, b: Item) bool {
    return std.mem.lessThan(u8, a.path, b.path);
}

/// The ustar archive of `items` in the order given, each entry with time `mtime`.
pub fn tarOfItems(a: Allocator, items: []const Item, mtime: u64) ![]u8 {
    var buf = std.Io.Writer.Allocating.init(a);
    var w: std.tar.Writer = .{ .underlying_writer = &buf.writer };
    for (items) |it| {
        if (it.bytes) |b| {
            try w.writeFileBytes(it.path, b, .{ .mode = 0o644, .mtime = mtime });
        } else {
            try w.writeDir(it.path, .{ .mode = 0o755, .mtime = mtime });
        }
    }
    try w.finishPedantically();
    return buf.written();
}

/// The ustar archive of the bundle directory `dir` named `name`, as the assembler writes it.
pub fn tarOf(a: Allocator, dir: std.fs.Dir, name: []const u8, mtime: u64) ![]u8 {
    const got = switch (try tree.read(a, dir, name)) {
        .tree => |x| x,
        .unreadable => return error.Unreadable,
    };
    var items: std.ArrayList(Item) = .empty;
    try items.append(a, .{ .path = name, .bytes = null });
    for (got.dirs) |d| try items.append(a, .{ .path = try std.mem.concat(a, u8, &.{ name, "/", d }), .bytes = null });
    for (got.files) |f| try items.append(a, .{ .path = try std.mem.concat(a, u8, &.{ name, "/", f.path }), .bytes = f.bytes });
    std.mem.sort(Item, items.items, {}, itemBefore);
    return tarOfItems(a, items.items, mtime);
}

/// The tarball (gzip of `tarOf`) of the bundle directory at `path`, its last part the name.
pub fn tarballOf(a: Allocator, path: []const u8, mtime: u64) ![]u8 {
    var dir = try std.fs.cwd().openDir(path, .{ .iterate = true });
    defer dir.close();
    return gzipStored(a, try tarOf(a, dir, std.fs.path.basename(path), mtime));
}

/// `data` as a gzip member of stored (uncompressed) deflate blocks.
pub fn gzipStored(a: Allocator, data: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(a, &.{ 0x1f, 0x8b, 8, 0, 0, 0, 0, 0, 0, 0xff });
    var rest = data;
    while (true) {
        const n: u16 = @intCast(@min(rest.len, 0xffff));
        const last = n == rest.len;
        try out.append(a, if (last) 1 else 0);
        try out.appendSlice(a, &std.mem.toBytes(std.mem.nativeToLittle(u16, n)));
        try out.appendSlice(a, &std.mem.toBytes(std.mem.nativeToLittle(u16, ~n)));
        try out.appendSlice(a, rest[0..n]);
        rest = rest[n..];
        if (last) break;
    }
    try out.appendSlice(a, &std.mem.toBytes(std.mem.nativeToLittle(u32, std.hash.Crc32.hash(data))));
    try out.appendSlice(a, &std.mem.toBytes(std.mem.nativeToLittle(u32, @as(u32, @truncate(data.len)))));
    return out.items;
}

/// Sets the checksum field of the 512-byte header `h` to the sum of its bytes, the field read as spaces.
pub fn fixChecksum(h: []u8) void {
    @memset(h[148..156], ' ');
    var sum: u32 = 0;
    for (h[0..512]) |c| sum += c;
    _ = std.fmt.bufPrint(h[148..155], "{o:0>6}\x00", .{sum}) catch unreachable;
}

/// Calls `f(alloc, args...)` with its n-th allocation failing, for n = 0, 1, ... until a call allocates no more than n times: every call
/// before returns error.OutOfMemory, and the last returns what `f` returns. A call that succeeds after an allocation failed swallowed
/// the failure, and fails the test.
pub fn everyAllocationFails(comptime f: anytype, args: anytype) !void {
    return sweep(f, args, std.math.maxInt(usize));
}

/// `everyAllocationFails` with no allocation grown or shrunk in place: a list that grows takes a new allocation each time, so each
/// growth is one the sweep fails, wherever in the list's filling it falls. (FailingAllocator refuses each resize once the count of
/// resizes done equals `resize_fail_index`, and a refused one is not counted: with 0, it refuses every one.)
pub fn everyGrowthFails(comptime f: anytype, args: anytype) !void {
    return sweep(f, args, 0);
}

/// The coverage runner's step between runs (rules/coverage/tools/zig_cov_runner.zig, `saturateCounters`): a block that runs once in
/// each of the many runs of a sweep must not count round to zero. Nothing under zig's own test runner.
pub fn betweenRuns() void {
    const root = @import("root");
    if (@hasDecl(root, "saturateCounters")) root.saturateCounters();
}

fn sweep(comptime f: anytype, args: anytype, resize_fail_index: usize) !void {
    var n: usize = 0;
    while (true) : (n += 1) {
        defer betweenRuns();
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        var failing = std.testing.FailingAllocator.init(arena.allocator(), .{ .fail_index = n, .resize_fail_index = resize_fail_index });
        if (@call(.auto, f, .{failing.allocator()} ++ args)) |_| {
            if (failing.has_induced_failure) {
                std.debug.print("allocation {d} failed and the call succeeded\n", .{n});
                return error.SwallowedOutOfMemory;
            }
            return;
        } else |e| {
            if (e != error.OutOfMemory or !failing.has_induced_failure) return e;
        }
    }
}

test "the kit's tarball holds the directory in byte order, gzip of stored blocks a reader inflates" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    try tmp.dir.makePath("demo/references");
    try tmp.dir.writeFile(.{ .sub_path = "demo/SKILL.md", .data = "x" });
    try tmp.dir.writeFile(.{ .sub_path = "demo/references/a.md", .data = "y" ** 70000 });
    var dir = try tmp.dir.openDir("demo", .{ .iterate = true });
    defer dir.close();
    const tar = try tarOf(a, dir, "demo", 0);
    var r: std.Io.Reader = .fixed(tar);
    var name_buf: [std.fs.max_path_bytes]u8 = undefined;
    var link_buf: [std.fs.max_path_bytes]u8 = undefined;
    var it = std.tar.Iterator.init(&r, .{ .file_name_buffer = &name_buf, .link_name_buffer = &link_buf });
    var names: std.ArrayList(u8) = .empty;
    while (try it.next()) |f| try names.print(a, "{s} {d}\n", .{ f.name, f.size });
    try t.expectEqualStrings("demo 0\ndemo/SKILL.md 1\ndemo/references 0\ndemo/references/a.md 70000\n", names.items);
    const gz = try gzipStored(a, tar);
    var in: std.Io.Reader = .fixed(gz);
    var window: [std.compress.flate.max_window_len]u8 = undefined;
    var d: std.compress.flate.Decompress = .init(&in, .gzip, &window);
    try t.expectEqualSlices(u8, tar, try d.reader.allocRemaining(a, .unlimited));
}

test "fixChecksum gives the checksum a ustar reader takes" {
    var h = [_]u8{0} ** 512;
    @memcpy(h[0..4], "name");
    fixChecksum(&h);
    var sum: u32 = 0;
    for (h, 0..) |c, i| sum += if (i >= 148 and i < 156) ' ' else c;
    try t.expectEqual(sum, try std.fmt.parseInt(u32, h[148..154], 8));
}
