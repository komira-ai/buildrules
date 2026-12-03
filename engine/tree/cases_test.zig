//! Buck2's glob cases (cases.tsv), each row run through glob(): a `match` row over a package holding its one path, a `resolve` row over a
//! package holding its files, an `error` row compiled. cases_excluded.tsv names the upstream tests not carried, and none of them is in
//! cases.tsv.

const std = @import("std");
const tree = @import("tree.zig");
const t = std.testing;
const Allocator = std.mem.Allocator;

const table = @embedFile("cases.tsv");
const excluded = @embedFile("cases_excluded.tsv");

/// The rows of a table: its lines that are not comments, the header left out.
fn rows(a: Allocator, text: []const u8) ![]const []const []const u8 {
    var out: std.ArrayList([]const []const u8) = .empty;
    var lines = std.mem.splitScalar(u8, text, '\n');
    var header = true;
    while (lines.next()) |line| {
        if (line.len == 0 or line[0] == '#') continue;
        if (header) {
            header = false;
            continue;
        }
        var cols: std.ArrayList([]const u8) = .empty;
        var it = std.mem.splitScalar(u8, line, '\t');
        while (it.next()) |c| try cols.append(a, c);
        try out.append(a, cols.items);
    }
    return out.items;
}

/// A list column: its items, none for `-`.
fn items(a: Allocator, col: []const u8) ![]const []const u8 {
    if (std.mem.eql(u8, col, "-")) return &.{};
    var out: std.ArrayList([]const u8) = .empty;
    var it = std.mem.splitScalar(u8, col, ' ');
    while (it.next()) |x| try out.append(a, x);
    return out.items;
}

/// glob() of a package (the root of a tree) holding `files`: its answer joined by spaces, or `error <class>`.
fn globOver(a: Allocator, files: []const []const u8, include: []const []const u8, exclude: []const []const u8) ![]const u8 {
    var mem = try tree.MemTree.init(a);
    for (files) |f| try mem.addFile(f, f);
    var failure: tree.Failure = .{};
    const got = tree.glob.glob(a, .{ .tree = mem.tree(), .dir = "", .build_files = &.{"BUCK"} }, include, exclude, true, &failure) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.TreeFailed => return std.mem.concat(a, u8, &.{ "error ", @tagName(failure.class) }),
    };
    return std.mem.join(a, " ", got);
}

test "cases: every row of Buck2's glob cases answers as Buck2 does" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const all = try rows(a, table);
    try t.expectEqual(@as(usize, 49), all.len);
    for (all) |row| {
        try t.expectEqual(@as(usize, 6), row.len);
        const include = try items(a, row[2]);
        const exclude = try items(a, row[3]);
        var got: []const u8 = undefined;
        var want: []const u8 = row[5];
        if (std.mem.eql(u8, row[1], "match")) {
            got = if ((try globOver(a, &.{row[4]}, include, exclude)).len != 0) "yes" else "no";
        } else if (std.mem.eql(u8, row[1], "resolve")) {
            got = try globOver(a, try items(a, row[4]), include, exclude);
        } else {
            try t.expectEqualStrings("error", row[1]);
            got = try globOver(a, &.{}, include, exclude);
            want = try std.mem.concat(a, u8, &.{ "error ", row[5] });
        }
        t.expectEqualStrings(want, got) catch |e| {
            std.debug.print("row: {s} {s} include `{s}` exclude `{s}` subject `{s}`\n", .{ row[0], row[1], row[2], row[3], row[4] });
            return e;
        };
    }
}

test "cases: no upstream test is both carried and excluded, and each exclusion gives its reason" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const carried = try rows(a, table);
    const left = try rows(a, excluded);
    try t.expect(left.len != 0);
    for (left) |x| {
        try t.expectEqual(@as(usize, 2), x.len);
        try t.expect(x[1].len != 0);
        for (carried) |row| try t.expect(!std.mem.eql(u8, row[0], x[0]));
    }
}
