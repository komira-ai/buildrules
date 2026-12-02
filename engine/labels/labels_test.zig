//! The tests of the `labels` module, one file each: the grammar (label_test.zig), the ignore globs (glob_test.zig), the cell resolver
//! (cells_test.zig), and the round trip over a table of labels (roundtrip_test.zig). This file tests the values of labels.zig: their
//! printing, their equality and whether a pattern matches a label.

const std = @import("std");
const labels = @import("labels.zig");
const t = std.testing;

test {
    _ = @import("label_test.zig");
    _ = @import("glob_test.zig");
    _ = @import("cells_test.zig");
    _ = @import("roundtrip_test.zig");
}

fn lbl(cell: []const u8, package: []const u8, name: []const u8) labels.Label {
    return .{ .cell = cell, .package = package, .name = name };
}

test "labels: a pattern matches the targets Buck2's parsed_pattern_contains says it matches, and no other" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const targets = [_]labels.Label{
        lbl("root", "package/path", "target"),
        lbl("root", "package/path", "target2"),
        lbl("root", "package", "target"),
        lbl("root", "package2", "target"),
        lbl("cell1", "package/path", "target"),
    };
    const cases = [_]struct { labels.Pattern, [5]bool }{
        .{ .{ .target = lbl("root", "package/path", "target") }, .{ true, false, false, false, false } },
        .{ .{ .package = .{ .cell = "root", .path = "package/path" } }, .{ true, true, false, false, false } },
        .{ .{ .package = .{ .cell = "root", .path = "package" } }, .{ false, false, true, false, false } },
        .{ .{ .recursive = .{ .cell = "root", .path = "package/path" } }, .{ true, true, false, false, false } },
        .{ .{ .recursive = .{ .cell = "root", .path = "package" } }, .{ true, true, true, false, false } },
        .{ .{ .recursive = .{ .cell = "root", .path = "" } }, .{ true, true, true, true, false } },
        .{ .{ .recursive = .{ .cell = "cell1", .path = "" } }, .{ false, false, false, false, true } },
    };
    for (cases) |c| {
        errdefer std.debug.print("pattern: {s}\n", .{c[0].text(a) catch ""});
        for (targets, c[1]) |l, want| try t.expectEqual(want, c[0].matches(l));
    }
    // A sub-target of the target is the target for a pattern.
    var with_sub = lbl("root", "package/path", "target");
    with_sub.sub = &.{"x"};
    try t.expect(cases[0][0].matches(with_sub));
}

test "labels: each value prints as Buck2 prints it" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings("root//", try (labels.CellPath{ .cell = "root", .path = "" }).text(a));
    try t.expectEqualStrings("foo//bar/baz", try (labels.CellPath{ .cell = "foo", .path = "bar/baz" }).text(a));
    try t.expectEqualStrings("foo//:t", try lbl("foo", "", "t").text(a));
    const sub: labels.Label = .{ .cell = "foo", .package = "bar", .name = "baz", .sub = &.{ "a", "b" } };
    try t.expectEqualStrings("foo//bar:baz[a][b]", try sub.text(a));
    try t.expectEqualStrings("foo//bar:", try (labels.Pattern{ .package = .{ .cell = "foo", .path = "bar" } }).text(a));
    try t.expectEqualStrings("foo//:", try (labels.Pattern{ .package = .{ .cell = "foo", .path = "" } }).text(a));
    try t.expectEqualStrings("foo//bar/...", try (labels.Pattern{ .recursive = .{ .cell = "foo", .path = "bar" } }).text(a));
    try t.expectEqualStrings("foo//...", try (labels.Pattern{ .recursive = .{ .cell = "foo", .path = "" } }).text(a));
    try t.expectEqualStrings("foo//bar:baz[a][b]", try (labels.Pattern{ .target = sub }).text(a));
    const c: labels.ConfiguredLabel = .{ .label = sub, .cfg = .{ .name = "cfg//:x", .hash = "0123456789abcdef" } };
    try t.expectEqualStrings("foo//bar:baz[a][b] (cfg//:x#0123456789abcdef)", try c.text(a));
    const e: labels.ConfiguredLabel = .{ .label = lbl("r", "p", "tc"), .cfg = .{ .name = "<unspecified>" }, .exec = .{ .name = "ex", .hash = "fedcba9876543210" } };
    try t.expectEqualStrings("r//p:tc (<unspecified>) (ex#fedcba9876543210)", try e.text(a));
}

test "labels: equality and prefixes compare every part, and a path prefix is whole parts" {
    const base = lbl("c", "p/q", "n");
    try t.expect(base.eql(lbl("c", "p/q", "n")));
    try t.expect(!base.eql(lbl("d", "p/q", "n")));
    try t.expect(!base.eql(lbl("c", "p", "n")));
    try t.expect(!base.eql(lbl("c", "p/q", "m")));
    var one = base;
    one.sub = &.{"a"};
    var other = base;
    other.sub = &.{"b"};
    try t.expect(!base.eql(one));
    try t.expect(!one.eql(other));
    try t.expect(one.eql(one));
    const cp: labels.CellPath = .{ .cell = "c", .path = "p/q" };
    try t.expect(cp.startsWith(.{ .cell = "c", .path = "p" }));
    try t.expect(cp.startsWith(.{ .cell = "c", .path = "" }));
    try t.expect(cp.startsWith(cp));
    try t.expect(!cp.startsWith(.{ .cell = "d", .path = "" }));
    try t.expect(!cp.startsWith(.{ .cell = "c", .path = "p/q/r" }));
    try t.expect(!(labels.CellPath{ .cell = "c", .path = "package2" }).startsWith(.{ .cell = "c", .path = "package" }));
    try t.expect(!cp.eql(.{ .cell = "c", .path = "p" }));
}

test "labels: each allocation failing in turn gives error.OutOfMemory from every printer, and then the text" {
    const sub: labels.Label = .{ .cell = "foo", .package = "bar", .name = "baz", .sub = &.{ "a", "b" } };
    const c: labels.ConfiguredLabel = .{ .label = sub, .cfg = .{ .name = "cfg", .hash = "0123456789abcdef" }, .exec = .{ .name = "ex" } };
    var i: usize = 0;
    while (true) : (i += 1) {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        var failing = std.testing.FailingAllocator.init(arena.allocator(), .{ .fail_index = i });
        const s = c.text(failing.allocator()) catch continue;
        try t.expectEqualStrings("foo//bar:baz[a][b] (cfg#0123456789abcdef) (ex)", s);
        break;
    }
    var f: labels.Failure = .{};
    var outer = std.heap.ArenaAllocator.init(t.allocator);
    defer outer.deinit();
    var none = std.testing.FailingAllocator.init(outer.allocator(), .{ .fail_index = 0 });
    try t.expectEqual(error.OutOfMemory, labels.fail(none.allocator(), &f, .flavor, "x", &.{ "a", "b" }));
}
