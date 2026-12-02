//! errors_propagate: every failure of what the library calls reaches its caller as that error, and nothing leaks. Each read of a read workload
//! (open, gets, scans, a seek, a merge) is failed in turn and the workload returns that read's error; each allocation of a write-and-read
//! workload is failed in turn (std.testing.checkAllAllocationFailures) and it returns `error.OutOfMemory`; a sink that takes fewer bytes than the
//! table makes the writer return `error.WriteFailed`, at every length below the table's.
const std = @import("std");
const T = @import("table.zig");
const K = @import("testkit.zig");
const t = std.testing;

const multi = @embedFile("testdata/tbl_multi_block.tbl");

fn readWorkload(src: T.RangeReader) !void {
    var tbl = try T.Table.open(t.allocator, src);
    defer tbl.deinit();
    _ = (try tbl.get("key00150")).?;
    _ = (try tbl.get("key00299")).?;
    var it = tbl.iterator();
    defer it.deinit();
    var n: usize = 0;
    while (try it.next()) |_| n += 1;
    try t.expectEqual(@as(usize, 300), n);
    try it.seek("key00200");
    _ = (try it.next()).?;
    var its = [2]T.Iterator{ tbl.iterator(), tbl.iterator() };
    defer for (&its) |*x| x.deinit();
    var m = try T.MergeIterator.init(t.allocator, &its);
    defer m.deinit();
    n = 0;
    while (try m.next()) |_| n += 1;
    try t.expectEqual(@as(usize, 300), n);
}

test "errors_propagate: each read failure reaches the caller" {
    var total = K.Counting{ .mem = .{ .bytes = multi } };
    try readWorkload(total.reader());
    try t.expect(total.reads > 10);
    var k: usize = 1;
    while (k <= total.reads) : (k += 1) {
        var src = K.Counting{ .mem = .{ .bytes = multi }, .fail_at = k };
        try t.expectError(error.InjectedReadFailure, readWorkload(src.reader()));
    }
}

test "errors_propagate: after a failed block read, the next call reads the same block again and loses no entry" {
    // Reads 1 and 2 are the open's (footer, index block); read 3 is the first data block's.
    var src = K.Counting{ .mem = .{ .bytes = multi }, .fail_at = 3 };
    var tbl = try T.Table.open(t.allocator, src.reader());
    defer tbl.deinit();
    var it = tbl.iterator();
    defer it.deinit();
    try t.expectError(error.InjectedReadFailure, it.next());
    try K.expectRun(&it, 0, 300);
}

fn allocWorkload(gpa: std.mem.Allocator) !void {
    for ([_]usize{ 0, 300 }) |n| {
        const bytes = try K.buildWith(gpa, t.allocator, n, .{ .block_size = 1024 });
        defer t.allocator.free(bytes);
        const src = T.MemorySource{ .bytes = bytes };
        var tbl = try T.Table.open(gpa, src.reader());
        defer tbl.deinit();
        _ = try tbl.get("key00100");
        var its = [1]T.Iterator{tbl.iterator()};
        defer its[0].deinit();
        var m = try T.MergeIterator.init(gpa, &its);
        defer m.deinit();
        var count: usize = 0;
        while (try m.next()) |_| count += 1;
        try t.expectEqual(n, count);
    }
}

test "errors_propagate: each allocation failure is OutOfMemory, and nothing leaks" {
    try t.checkAllAllocationFailures(t.allocator, allocWorkload, .{});
}

test "errors_propagate: a sink that takes fewer bytes than the table fails the writer with WriteFailed" {
    const buf = try t.allocator.alloc(u8, multi.len);
    defer t.allocator.free(buf);
    var size: usize = 0;
    while (size <= multi.len) : (size += 1) {
        var fw = std.Io.Writer.fixed(buf[0..size]);
        var w = T.TableWriter.init(t.allocator, &fw, .{ .block_size = 1024 });
        defer w.deinit();
        const done = blk: {
            for (0..300) |i| {
                var kb: [8]u8 = undefined;
                var vb: [7]u8 = undefined;
                w.add(K.key(&kb, i), K.value(&vb, i)) catch |e| break :blk e;
            }
            break :blk w.finish();
        };
        if (size < multi.len) {
            try t.expectError(error.WriteFailed, done);
        } else {
            try done;
            try t.expectEqualSlices(u8, multi, fw.buffered());
        }
    }
}
