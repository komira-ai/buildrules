//! range_sources: the two range sources the library ships. `MemorySource` serves any range inside its bytes and refuses one past the end with
//! `error.ShortRead`; `FileSource` reads a table from a file (in the test's own temporary directory) as `MemorySource` reads it from memory,
//! refuses a range past the end of the file with `error.ShortRead`, and passes the file system's error through (a directory read as a file:
//! `error.IsDir`).
const std = @import("std");
const T = @import("table.zig");
const K = @import("testkit.zig");
const t = std.testing;

const multi = @embedFile("testdata/tbl_multi_block.tbl");

test "range_sources: MemorySource serves ranges inside its bytes and refuses ranges past the end" {
    const src = T.MemorySource{ .bytes = "abcdef" };
    const r = src.reader();
    try t.expectEqual(@as(u64, 6), r.size);
    var out: [3]u8 = undefined;
    try r.read(3, &out);
    try t.expectEqualStrings("def", &out);
    try r.read(6, out[0..0]);
    try t.expectError(error.ShortRead, r.read(4, &out));
    try t.expectError(error.ShortRead, r.read(7, out[0..0]));
    try t.expectError(error.ShortRead, r.read(std.math.maxInt(u64), &out));
}

test "range_sources: FileSource reads a table from a file; a range past the end is ShortRead; a read error passes through" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(.{ .sub_path = "t.tbl", .data = multi });
    const f = try tmp.dir.openFile("t.tbl", .{});
    defer f.close();
    const size = (try f.stat()).size;

    const fsrc = T.FileSource{ .file = f, .size = size };
    var tbl = try T.Table.open(t.allocator, fsrc.reader());
    defer tbl.deinit();
    var it = tbl.iterator();
    defer it.deinit();
    try K.expectRun(&it, 0, 300);
    try t.expectEqualSlices(u8, "\x00v00123", (try tbl.get("key00123")).?);

    // A size larger than the file: the footer read runs past the end.
    const long = T.FileSource{ .file = f, .size = size + 10 };
    try t.expectError(error.ShortRead, T.Table.open(t.allocator, long.reader()));

    // A directory's descriptor read as a file (opened to iterate, so it is a readable descriptor and not an O_PATH one).
    var d = try tmp.dir.openDir(".", .{ .iterate = true });
    defer d.close();
    const dsrc = T.FileSource{ .file = .{ .handle = d.fd }, .size = 100 };
    var out: [4]u8 = undefined;
    try t.expectError(error.IsDir, dsrc.reader().read(0, &out));
}
