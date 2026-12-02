//! merge_newest_wins_and_tombstone: three tables, newest first. A key in two tables yields the newest table's value; a tombstone in the newest
//! table is yielded as a tombstone and the older value under it is hidden; the merged keys come out in ascending order, each once. Also: a merge
//! of sources positioned by `range`, a merge of no source, and a key in all three tables.
const std = @import("std");
const T = @import("table.zig");
const K = @import("testkit.zig");
const t = std.testing;

const oldest = [_]T.Entry{
    .{ .key = "a", .value = "\x00a-old" },
    .{ .key = "b", .value = "\x00b-old" },
    .{ .key = "d", .value = "\x00d-old" },
    .{ .key = "f", .value = "\x00f-old" },
};
const middle = [_]T.Entry{
    .{ .key = "b", .value = "\x00b-mid" },
    .{ .key = "c", .value = "\x00c-mid" },
    .{ .key = "f", .value = "\x00f-mid" },
};
const newest = [_]T.Entry{
    .{ .key = "b", .value = "\x00b-new" },
    .{ .key = "d", .value = &T.tombstone },
    .{ .key = "e", .value = "" },
    .{ .key = "f", .value = "\x00f-new" },
};

const Opened = struct {
    bytes: [3][]u8,
    srcs: [3]T.MemorySource,
    tables: [3]T.Table,

    fn deinit(o: *Opened) void {
        for (&o.tables) |*x| x.deinit();
        for (o.bytes) |b| t.allocator.free(b);
    }
};

fn open(o: *Opened) !void {
    const lists = [3][]const T.Entry{ &newest, &middle, &oldest };
    for (lists, 0..) |l, i| {
        o.bytes[i] = try K.buildFrom(l, .{});
        o.srcs[i] = .{ .bytes = o.bytes[i] };
    }
    for (0..3) |i| o.tables[i] = try T.Table.open(t.allocator, o.srcs[i].reader());
}

fn expectMerged(m: *T.MergeIterator, want: []const T.MergeEntry) !void {
    for (want) |w| {
        const e = (try m.next()) orelse return error.TestUnexpectedEnd;
        try t.expectEqualStrings(w.key, e.key);
        try t.expectEqualSlices(u8, w.value, e.value);
        try t.expectEqual(w.kind, e.kind);
    }
    try t.expectEqual(@as(?T.MergeEntry, null), try m.next());
    try t.expectEqual(@as(?T.MergeEntry, null), try m.next());
}

test "merge_newest_wins_and_tombstone: the newest value wins, a tombstone hides the older value, keys stay in order" {
    var o: Opened = undefined;
    try open(&o);
    defer o.deinit();
    var its: [3]T.Iterator = undefined;
    for (&its, &o.tables) |*it, *x| it.* = x.iterator();
    defer for (&its) |*it| it.deinit();
    var m = try T.MergeIterator.init(t.allocator, &its);
    defer m.deinit();
    try expectMerged(&m, &.{
        .{ .key = "a", .value = "\x00a-old", .kind = .live },
        .{ .key = "b", .value = "\x00b-new", .kind = .live },
        .{ .key = "c", .value = "\x00c-mid", .kind = .live },
        .{ .key = "d", .value = &T.tombstone, .kind = .tombstone },
        .{ .key = "e", .value = "", .kind = .live },
        .{ .key = "f", .value = "\x00f-new", .kind = .live },
    });
}

test "merge_newest_wins_and_tombstone: sources positioned by range merge only the range" {
    var o: Opened = undefined;
    try open(&o);
    defer o.deinit();
    var its: [3]T.Iterator = undefined;
    for (&its, &o.tables) |*it, *x| {
        it.* = x.iterator();
        try it.range("b", "e");
    }
    defer for (&its) |*it| it.deinit();
    var m = try T.MergeIterator.init(t.allocator, &its);
    defer m.deinit();
    try expectMerged(&m, &.{
        .{ .key = "b", .value = "\x00b-new", .kind = .live },
        .{ .key = "c", .value = "\x00c-mid", .kind = .live },
        .{ .key = "d", .value = &T.tombstone, .kind = .tombstone },
    });
}

test "merge_newest_wins_and_tombstone: the older table never wins, whatever the order of the sources says" {
    var o: Opened = undefined;
    try open(&o);
    defer o.deinit();
    // Oldest given first: it is now the newest, and its values win.
    var its = [3]T.Iterator{ o.tables[2].iterator(), o.tables[1].iterator(), o.tables[0].iterator() };
    defer for (&its) |*it| it.deinit();
    var m = try T.MergeIterator.init(t.allocator, &its);
    defer m.deinit();
    try expectMerged(&m, &.{
        .{ .key = "a", .value = "\x00a-old", .kind = .live },
        .{ .key = "b", .value = "\x00b-old", .kind = .live },
        .{ .key = "c", .value = "\x00c-mid", .kind = .live },
        .{ .key = "d", .value = "\x00d-old", .kind = .live },
        .{ .key = "e", .value = "", .kind = .live },
        .{ .key = "f", .value = "\x00f-old", .kind = .live },
    });
}

test "merge_newest_wins_and_tombstone: a merge of no source ends at once" {
    var none: [0]T.Iterator = .{};
    var m = try T.MergeIterator.init(t.allocator, &none);
    defer m.deinit();
    try t.expectEqual(@as(?T.MergeEntry, null), try m.next());
}
