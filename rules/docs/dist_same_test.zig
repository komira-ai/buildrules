//! dist_same (dist_same.zig), run in-process through `entry`. Each case writes two renders by hand into a temporary directory of its
//! own and reads back the exit status, the exact message and the exact listing, or that no listing was written.
const std = @import("std");
const same = @import("dist_same.zig");
const t = std.testing;

const Case = struct {
    arena: std.heap.ArenaAllocator,
    tmp: std.testing.TmpDir,

    fn init() Case {
        return .{ .arena = std.heap.ArenaAllocator.init(t.allocator), .tmp = t.tmpDir(.{ .iterate = true }) };
    }

    fn deinit(c: *Case) void {
        c.tmp.cleanup();
        c.arena.deinit();
    }

    fn a(c: *Case) std.mem.Allocator {
        return c.arena.allocator();
    }

    /// The file `path` holding `bytes`, its directories made.
    fn put(c: *Case, path: []const u8, bytes: []const u8) !void {
        if (std.fs.path.dirname(path)) |d| try c.tmp.dir.makePath(d);
        try c.tmp.dir.writeFile(.{ .sub_path = path, .data = bytes });
    }

    /// `dist_same --first one --second two --out listing.txt`, from the case's directory.
    fn run(c: *Case) !same.Outcome {
        return same.entry(c.a(), c.tmp.dir, &.{ "--first", "one", "--second", "two", "--out", "listing.txt" });
    }

    /// The run passes and writes exactly `want` as the listing.
    fn expectSame(c: *Case, want: []const u8) !void {
        const o = try c.run();
        try t.expectEqualStrings("", o.message);
        try t.expectEqual(@as(u8, 0), o.code);
        try t.expectEqualStrings(want, try c.tmp.dir.readFileAlloc(c.a(), "listing.txt", 1 << 16));
    }

    /// The run fails with exactly the lines `want` and the line after them, and writes no listing.
    fn expectDiffer(c: *Case, comptime want: []const []const u8) !void {
        const o = try c.run();
        comptime var text: []const u8 = "";
        inline for (want) |w| text = text ++ "docs_repro: " ++ w ++ "\n";
        const why = try std.fmt.allocPrint(c.a(), "docs_repro: {d} path(s) differ between two renders of the same tree at two paths: the site must depend on the bytes of its tree alone, not on a path, the clock or the order of a map\n", .{want.len});
        try t.expectEqualStrings(try std.mem.concat(c.a(), u8, &.{ text, why }), o.message);
        try t.expectEqual(@as(u8, 1), o.code);
        try t.expectError(error.FileNotFound, c.tmp.dir.access("listing.txt", .{}));
    }
};

/// The same file under both renders.
fn both(c: *Case, path: []const u8, bytes: []const u8) !void {
    try c.put(try std.fs.path.join(c.a(), &.{ "one", path }), bytes);
    try c.put(try std.fs.path.join(c.a(), &.{ "two", path }), bytes);
}

test "same_renders_pass_and_list_their_files_in_path_order" {
    var c = Case.init();
    defer c.deinit();
    try both(&c, "index.html", "<p>home</p>\n");
    try both(&c, "assets/0123456789abcdef/site.css", "body {}\n");
    try both(&c, "guide/index.html", "<p>guide</p>\n");
    try both(&c, "empty.txt", "");
    try both(&c, "z/y/x.md", "# X\n");
    try c.tmp.dir.makePath("one/empty-dir");
    try c.tmp.dir.makePath("two/empty-dir");
    try c.expectSame("assets/0123456789abcdef/site.css\nempty.txt\nguide/index.html\nindex.html\nz/y/x.md\n");
}

test "empty_renders_pass_with_an_empty_listing" {
    var c = Case.init();
    defer c.deinit();
    try c.tmp.dir.makePath("one");
    try c.tmp.dir.makePath("two");
    try c.expectSame("");
}

test "file_in_the_first_render_only_is_named_at_its_place" {
    var c = Case.init();
    defer c.deinit();
    try both(&c, "a.txt", "a");
    try both(&c, "c.txt", "c");
    try c.put("one/b.txt", "b");
    try c.put("one/z.txt", "z");
    try c.expectDiffer(&.{ "b.txt: in the first render only", "z.txt: in the first render only" });
}

test "file_in_the_second_render_only_is_named_at_its_place" {
    var c = Case.init();
    defer c.deinit();
    try both(&c, "a.txt", "a");
    try both(&c, "c.txt", "c");
    try c.put("two/b.txt", "b");
    try c.put("two/z.txt", "z");
    try c.expectDiffer(&.{ "b.txt: in the second render only", "z.txt: in the second render only" });
}

test "first_render_empty_names_every_path_of_the_second" {
    var c = Case.init();
    defer c.deinit();
    try c.tmp.dir.makePath("one");
    try c.put("two/d/f.txt", "f");
    try c.expectDiffer(&.{ "d: in the second render only", "d/f.txt: in the second render only" });
}

test "bytes_differ_at_the_first_byte_that_differs_counted_from_1" {
    var c = Case.init();
    defer c.deinit();
    try c.put("one/first.txt", "abc");
    try c.put("two/first.txt", "xbc");
    try c.put("one/last.txt", "abc");
    try c.put("two/last.txt", "abd");
    try c.expectDiffer(&.{
        "first.txt: the two renders differ at byte 1 (3 and 3 bytes)",
        "last.txt: the two renders differ at byte 3 (3 and 3 bytes)",
    });
}

test "a_file_that_is_the_start_of_the_other_differs_after_its_end" {
    var c = Case.init();
    defer c.deinit();
    try c.put("one/longer.txt", "abc");
    try c.put("two/longer.txt", "ab");
    try c.put("one/none.txt", "");
    try c.put("two/none.txt", "x");
    try c.expectDiffer(&.{
        "longer.txt: the two renders differ at byte 3 (3 and 2 bytes)",
        "none.txt: the two renders differ at byte 1 (0 and 1 bytes)",
    });
}

test "a_difference_past_64_KiB_is_found_at_its_byte" {
    var c = Case.init();
    defer c.deinit();
    const x = try c.a().alloc(u8, 70000);
    @memset(x, 'a');
    try c.put("one/big.bin", x);
    x[65537] = 'b';
    try c.put("two/big.bin", x);
    try c.expectDiffer(&.{"big.bin: the two renders differ at byte 65538 (70000 and 70000 bytes)"});
}

test "a_path_of_two_kinds_is_named_with_both" {
    var c = Case.init();
    defer c.deinit();
    try c.put("one/p/child.txt", "c");
    try c.put("two/p", "p");
    try c.put("one/q", "q");
    try c.tmp.dir.makePath("two/q");
    try c.expectDiffer(&.{
        "p: a directory in the first render and a file in the second",
        "p/child.txt: in the first render only",
        "q: a file in the first render and a directory in the second",
    });
}

test "a_link_is_refused_in_both_renders_and_against_a_file" {
    var c = Case.init();
    defer c.deinit();
    try both(&c, "target.txt", "t");
    try c.tmp.dir.symLink("target.txt", "one/link", .{});
    try c.tmp.dir.symLink("target.txt", "two/link", .{});
    try c.tmp.dir.symLink("target.txt", "one/mixed", .{});
    try c.put("two/mixed", "t");
    try c.expectDiffer(&.{
        "link: a sym_link in both renders; a site holds files and directories alone",
        "mixed: a sym_link in the first render and a file in the second",
    });
}

test "a_render_that_cannot_be_opened_exits_2_naming_it" {
    var c = Case.init();
    defer c.deinit();
    try c.tmp.dir.makePath("one");
    try c.put("file", "");
    var o = try same.entry(c.a(), c.tmp.dir, &.{ "--first", "missing", "--second", "one", "--out", "l" });
    try t.expectEqualStrings("dist_same: cannot open the first render `missing`: FileNotFound\n", o.message);
    try t.expectEqual(@as(u8, 2), o.code);
    o = try same.entry(c.a(), c.tmp.dir, &.{ "--first", "one", "--second", "file", "--out", "l" });
    try t.expectEqualStrings("dist_same: cannot open the second render `file`: NotDir\n", o.message);
    try t.expectEqual(@as(u8, 2), o.code);
}

test "a_listing_that_cannot_be_written_exits_2_naming_it" {
    var c = Case.init();
    defer c.deinit();
    try both(&c, "a.txt", "a");
    const o = try same.entry(c.a(), c.tmp.dir, &.{ "--first", "one", "--second", "two", "--out", "missing/listing.txt" });
    try t.expectEqualStrings("dist_same: cannot write `missing/listing.txt`: FileNotFound\n", o.message);
    try t.expectEqual(@as(u8, 2), o.code);
}

const usage_text = "usage: dist_same --first DIR --second DIR --out FILE\n";

fn expectRefused(args: []const []const u8, comptime why: []const u8) !void {
    var c = Case.init();
    defer c.deinit();
    const o = try same.entry(c.a(), c.tmp.dir, args);
    try t.expectEqualStrings("dist_same: " ++ why ++ "\n" ++ usage_text, o.message);
    try t.expectEqual(@as(u8, 2), o.code);
}

test "each_bad_command_line_is_refused_with_its_reason" {
    try expectRefused(&.{}, "`--first` is required");
    try expectRefused(&.{ "--first", "a", "--out", "o" }, "`--second` is required");
    try expectRefused(&.{ "--first", "a", "--second", "b" }, "`--out` is required");
    try expectRefused(&.{"--third"}, "unknown argument `--third`");
    try expectRefused(&.{ "--first", "a", "--second" }, "`--second` has no value");
    try expectRefused(&.{ "--first", "a", "--first", "b" }, "`--first` is given twice");
    try expectRefused(&.{ "--out", "" }, "`--out` is empty");
}

/// The run with an allocator that fails at its first allocation, then its second, and so on, until a run allocates no more than it
/// is given: every one before that ends with OutOfMemory and the last with `code`.
fn everyFailure(c: *Case, args: []const []const u8, code: u8) !void {
    var n: usize = 0;
    while (true) : (n += 1) {
        var backing = std.heap.ArenaAllocator.init(t.allocator);
        defer backing.deinit();
        var failing = std.testing.FailingAllocator.init(backing.allocator(), .{ .fail_index = n });
        const got = same.entry(failing.allocator(), c.tmp.dir, args);
        if (failing.has_induced_failure) {
            try t.expectError(error.OutOfMemory, got);
        } else {
            try t.expectEqual(code, (try got).code);
            return;
        }
    }
}

test "every_allocation_failing_ends_the_run_with_OutOfMemory" {
    var c = Case.init();
    defer c.deinit();
    // one and two differ in every way the check names; three and four are the same.
    try both(&c, "d/a.txt", "a");
    try c.put("one/c.txt", "c");
    try c.put("two/c.txt", "C");
    try c.put("one/first-only.txt", "f");
    try c.put("two/second-only.txt", "s");
    try c.put("one/kind", "k");
    try c.tmp.dir.makePath("two/kind");
    try c.tmp.dir.symLink("c.txt", "one/link", .{});
    try c.tmp.dir.symLink("c.txt", "two/link", .{});
    try c.put("three/d/a.txt", "a");
    try c.put("three/b.txt", "b");
    try c.put("four/d/a.txt", "a");
    try c.put("four/b.txt", "b");
    try everyFailure(&c, &.{ "--first", "one", "--second", "two", "--out", "l" }, 1);
    try everyFailure(&c, &.{ "--first", "three", "--second", "four", "--out", "l" }, 0);
    try everyFailure(&c, &.{ "--first", "missing", "--second", "four", "--out", "l" }, 2);
    try everyFailure(&c, &.{ "--first", "three", "--second", "missing", "--out", "l" }, 2);
    try everyFailure(&c, &.{ "--first", "three", "--second", "four", "--out", "missing/l" }, 2);
    for ([_][]const []const u8{
        &.{},
        &.{"--x"},
        &.{"--first"},
        &.{ "--first", "a", "--first", "b" },
        &.{ "--first", "" },
    }) |args| try everyFailure(&c, args, 2);
}
