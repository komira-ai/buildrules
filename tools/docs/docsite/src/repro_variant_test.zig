// SPDX-License-Identifier: Apache-2.0
//! repro_variant.zig, the fixture of the tests of docs_site's `:<name>_repro`, run in-process over the fixture site (fixture_test.zig):
//! with no fault it writes what docsite writes, byte for byte; each fault adds exactly its defect, and the defect of map-order and of
//! absolute-path follows the --out it is given; the flag is refused when it is missing or names no fault; and any other verb, or a
//! render docsite refuses, is docsite's outcome unchanged.

const std = @import("std");
const cli = @import("cli.zig");
const fixture = @import("fixture_test.zig");
const variant = @import("repro_variant.zig");
const t = std.testing;

const Case = struct {
    arena: std.heap.ArenaAllocator,
    tmp: std.testing.TmpDir,

    fn init() !Case {
        const c = Case{ .arena = std.heap.ArenaAllocator.init(t.allocator), .tmp = t.tmpDir(.{ .iterate = true }) };
        try fixture.write(c.tmp.dir);
        return c;
    }

    fn deinit(c: *Case) void {
        c.tmp.cleanup();
        c.arena.deinit();
    }

    fn a(c: *Case) std.mem.Allocator {
        return c.arena.allocator();
    }

    /// `repro_variant --fault <fault> render --docs docs.toml --out <out>` at the time `now_ns`, which must pass.
    fn render(c: *Case, fault: []const u8, out: []const u8, now_ns: i128) !void {
        const o = try variant.run(c.a(), c.tmp.dir, &.{ "repro_variant", "--fault", fault, "render", "--docs", "docs.toml", "--out", out }, now_ns);
        try t.expectEqualStrings("", o.stdout);
        try t.expectEqual(@as(u8, 0), o.code);
    }

    fn read(c: *Case, path: []const u8) ![]const u8 {
        return c.tmp.dir.readFileAlloc(c.a(), path, 1 << 20);
    }

    /// The paths of the files under `dir`, sorted.
    fn files(c: *Case, dir: []const u8) ![]const []const u8 {
        var d = try c.tmp.dir.openDir(dir, .{ .iterate = true });
        defer d.close();
        var list = std.ArrayList([]const u8).empty;
        var walker = try d.walk(c.a());
        defer walker.deinit();
        while (try walker.next()) |e| {
            if (e.kind == .file) try list.append(c.a(), try c.a().dupe(u8, e.path));
        }
        std.mem.sort([]const u8, list.items, {}, lessThan);
        return list.items;
    }

    /// The tree `x` and the tree `y` hold the same files with the same bytes.
    fn expectSameTree(c: *Case, x: []const u8, y: []const u8) !void {
        const xs = try c.files(x);
        const ys = try c.files(y);
        try t.expectEqual(xs.len, ys.len);
        for (xs, ys) |p, q| {
            try t.expectEqualStrings(p, q);
            try t.expectEqualStrings(try c.read(try std.fs.path.join(c.a(), &.{ x, p })), try c.read(try std.fs.path.join(c.a(), &.{ y, q })));
        }
    }
};

fn lessThan(_: void, x: []const u8, y: []const u8) bool {
    return std.mem.lessThan(u8, x, y);
}

/// The lines of `text`, each ending in a newline, sorted.
fn sortedLines(alloc: std.mem.Allocator, text: []const u8) ![]const []const u8 {
    try t.expect(std.mem.endsWith(u8, text, "\n"));
    var list = std.ArrayList([]const u8).empty;
    var it = std.mem.splitScalar(u8, text[0 .. text.len - 1], '\n');
    while (it.next()) |l| try list.append(alloc, l);
    std.mem.sort([]const u8, list.items, {}, lessThan);
    return list.items;
}

test "no_fault_writes_what_docsite_writes_byte_for_byte" {
    var c = try Case.init();
    defer c.deinit();
    try c.render("none", "variant/dist", 1);
    const o = try cli.run(c.a(), c.tmp.dir, &.{ "docsite", "render", "--docs", "docs.toml", "--out", "docsite/dist" });
    try t.expectEqual(@as(u8, 0), o.code);
    try c.expectSameTree("variant/dist", "docsite/dist");
}

test "map_order_lists_each_file_once_in_an_order_that_follows_out" {
    var c = try Case.init();
    defer c.deinit();
    try c.render("map-order", "first/dist", 1);
    try c.render("map-order", "second/deeper/dist", 1);
    const first = try c.read("first/dist/files.txt");
    const second = try c.read("second/deeper/dist/files.txt");
    // Each file of the site once, files.txt not among them.
    try c.tmp.dir.deleteFile("first/dist/files.txt");
    const want = try c.files("first/dist");
    for ([_][]const u8{ first, second }) |listing| {
        const got = try sortedLines(c.a(), listing);
        try t.expectEqual(want.len, got.len);
        for (want, got) |w, g| try t.expectEqualStrings(w, g);
    }
    // The same files, in another order: the order is that of the map's keys, which hold --out.
    try t.expect(!std.mem.eql(u8, first, second));
    // The rest of the site is docsite's.
    try c.tmp.dir.deleteFile("second/deeper/dist/files.txt");
    try c.expectSameTree("first/dist", "second/deeper/dist");
}

test "absolute_path_ends_index_html_with_the_path_of_out" {
    var c = try Case.init();
    defer c.deinit();
    try c.render("absolute-path", "faulty/dist", 1);
    try c.render("none", "clean/dist", 1);
    const abs = try c.tmp.dir.realpathAlloc(c.a(), "faulty/dist");
    try t.expect(std.fs.path.isAbsolute(abs));
    const clean = try c.read("clean/dist/index.html");
    try t.expectEqualStrings(try std.fmt.allocPrint(c.a(), "{s}<!-- rendered into {s} -->\n", .{ clean, abs }), try c.read("faulty/dist/index.html"));
    // Nothing else is added.
    try c.tmp.dir.writeFile(.{ .sub_path = "faulty/dist/index.html", .data = clean });
    try c.expectSameTree("faulty/dist", "clean/dist");
}

test "clock_ends_sitemap_with_the_time_it_is_given" {
    var c = try Case.init();
    defer c.deinit();
    try c.render("clock", "early/dist", 1765400000000000001);
    try c.render("clock", "late/dist", 1765400000000000002);
    try c.render("none", "clean/dist", 1);
    const clean = try c.read("clean/dist/sitemap.xml");
    try t.expectEqualStrings(try std.mem.concat(c.a(), u8, &.{ clean, "<!-- rendered at 1765400000000000001 -->\n" }), try c.read("early/dist/sitemap.xml"));
    try t.expectEqualStrings(try std.mem.concat(c.a(), u8, &.{ clean, "<!-- rendered at 1765400000000000002 -->\n" }), try c.read("late/dist/sitemap.xml"));
    try c.tmp.dir.writeFile(.{ .sub_path = "early/dist/sitemap.xml", .data = clean });
    try c.expectSameTree("early/dist", "clean/dist");
}

test "out_given_as_one_word_is_found" {
    var c = try Case.init();
    defer c.deinit();
    const o = try variant.run(c.a(), c.tmp.dir, &.{ "repro_variant", "--fault", "clock", "render", "--docs=docs.toml", "--out=one/dist" }, 7);
    try t.expectEqual(@as(u8, 0), o.code);
    try t.expect(std.mem.endsWith(u8, try c.read("one/dist/sitemap.xml"), "</urlset>\n<!-- rendered at 7 -->\n"));
}

const usage_text = "usage: repro_variant --fault none|map-order|absolute-path|clock <docsite arguments>\n";

test "fault_flag_missing_or_unknown_is_refused_exit_2" {
    var c = try Case.init();
    defer c.deinit();
    for ([_][]const []const u8{
        &.{"repro_variant"},
        &.{ "repro_variant", "--fault" },
        &.{ "repro_variant", "render", "--docs", "docs.toml", "--out", "x" },
    }) |argv| {
        const o = try variant.run(c.a(), c.tmp.dir, argv, 1);
        try t.expectEqualStrings("repro_variant: the first argument is --fault FAULT\n" ++ usage_text, o.stdout);
        try t.expectEqual(@as(u8, 2), o.code);
    }
    const o = try variant.run(c.a(), c.tmp.dir, &.{ "repro_variant", "--fault", "random", "render" }, 1);
    try t.expectEqualStrings("repro_variant: unknown fault `random`\n" ++ usage_text, o.stdout);
    try t.expectEqual(@as(u8, 2), o.code);
    try t.expectError(error.FileNotFound, c.tmp.dir.access("x", .{}));
}

test "another_verb_or_a_refused_render_is_docsites_outcome_unchanged" {
    var c = try Case.init();
    defer c.deinit();
    for ([_][]const []const u8{
        &.{ "llms-lint", "--dist", "missing" },
        &.{ "render", "--docs", "missing.toml", "--out", "out" },
        &.{"render"},
    }) |args| {
        const want = try cli.run(c.a(), c.tmp.dir, try std.mem.concat(c.a(), []const u8, &.{ &.{"docsite"}, args }));
        const got = try variant.run(c.a(), c.tmp.dir, try std.mem.concat(c.a(), []const u8, &.{ &.{ "repro_variant", "--fault", "clock" }, args }), 1);
        try t.expectEqualStrings(want.stdout, got.stdout);
        try t.expectEqual(want.code, got.code);
        try t.expect(got.code != 0);
    }
    // check-dist on a site the variant wrote with no fault passes, as on docsite's.
    try c.render("none", "site", 1);
    const o = try variant.run(c.a(), c.tmp.dir, &.{ "repro_variant", "--fault", "map-order", "check-dist", "--dist", "site" }, 1);
    try t.expectEqualStrings("", o.stdout);
    try t.expectEqual(@as(u8, 0), o.code);
    try t.expectError(error.FileNotFound, c.tmp.dir.access("site/files.txt", .{}));
}
