//! `buildrules convert --check`: each RULES and RULES.defaults held to its BUCK or PACKAGE file byte for byte, a line for each that is
//! not, and the count. It writes nothing.
const std = @import("std");
const convert = @import("convert.zig");
const kit = @import("kit_test.zig");
const t = std.testing;

const same_pairs = [_]kit.Entry{
    .{ .path = "BUCK", .data = "x = 1\n" },
    .{ .path = "RULES", .data = "x = 1\n" },
    .{ .path = "a/PACKAGE", .data = "package()\n" },
    .{ .path = "a/RULES.defaults", .data = "package()\n" },
};

fn checked(tree: []const kit.Entry, argv: []const []const u8, code: u8, out: []const u8, err: []const u8) !void {
    var h = kit.Harness.init(tree);
    defer h.deinit();
    const r = try h.run(argv);
    try t.expectEqualStrings(out, r.out);
    try t.expectEqualStrings(err, r.err);
    try t.expectEqual(code, r.code);
    var tmp = t.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    try kit.plant(tmp.dir, tree);
    try t.expectEqualStrings(try kit.picture(h.a(), tmp.dir), r.after);
}

test "check: every pair the same is exit 0, and writes nothing" {
    try checked(&same_pairs, &.{"--check"}, convert.exit_ok, "Files: 2 (same: 2, differ: 0)\n", "");
}

test "check: a BUCK or PACKAGE file with no copy is a difference, and nothing is written (defect: a package Buck2 builds and the engine does not see)" {
    try checked(&(same_pairs ++ [_]kit.Entry{ .{ .path = "b/BUCK", .data = "y = 2\n" }, .{ .path = "b/PACKAGE", .data = "package()\n" } }), &.{"--check"}, convert.exit_fail,
        \\b/RULES: is missing: b/BUCK has no copy
        \\b/RULES.defaults: is missing: b/PACKAGE has no copy
        \\Files: 4 (same: 2, differ: 2)
        \\
    , "");
}

test "check: a copy with no BUCK or PACKAGE file beside it is a difference (defect: a package the engine builds and Buck2 does not)" {
    try checked(&(same_pairs ++ [_]kit.Entry{ .{ .path = "c/RULES", .data = "y = 2\n" }, .{ .path = "c/RULES.defaults", .data = "package()\n" } }), &.{"--check"}, convert.exit_fail,
        \\c/RULES: has no BUCK beside it
        \\c/RULES.defaults: has no PACKAGE beside it
        \\Files: 4 (same: 2, differ: 2)
        \\
    , "");
}

test "check: a copy with other bytes is a difference with the line of the first one, a copy shorter or longer than its file included" {
    try checked(&.{
        .{ .path = "a/BUCK", .data = "a\nb\nc\n" },
        .{ .path = "a/RULES", .data = "a\nB\nc\n" },
        .{ .path = "b/BUCK", .data = "a\nb\n" },
        .{ .path = "b/RULES", .data = "a\n" },
        .{ .path = "c/BUCK", .data = "a\n" },
        .{ .path = "c/RULES", .data = "a\n\n\n" },
        .{ .path = "d/BUCK", .data = "a\r\n" },
        .{ .path = "d/RULES", .data = "a\n" },
    }, &.{"--check"}, convert.exit_fail,
        \\a/RULES: differs from a/BUCK from line 2
        \\b/RULES: differs from b/BUCK from line 2
        \\c/RULES: differs from c/BUCK from line 2
        \\d/RULES: differs from d/BUCK from line 1
        \\Files: 4 (same: 0, differ: 4)
        \\
    , "");
}

test "check: a copy, or a BUCK file, that is a symbolic link or not a regular file is a difference (defect: a link that points at its pair counted the same)" {
    try checked(&.{
        .{ .path = "a/BUCK", .data = "x\n" },
        .{ .path = "a/RULES", .link = "BUCK" },
        .{ .path = "b/BUCK", .link = "RULES" },
        .{ .path = "b/RULES", .data = "x\n" },
        .{ .path = "c/BUCK", .data = "x\n" },
        .{ .path = "c/RULES", .dir = true },
    }, &.{"--check"}, convert.exit_fail,
        \\a/RULES: is a symbolic link, not a regular file
        \\b/BUCK: is a symbolic link, not a regular file
        \\c/RULES: is not a regular file
        \\Files: 3 (same: 0, differ: 3)
        \\
    , "");
}

test "check: a DIR that cannot be opened is named and is exit 1, the pairs of the others still checked" {
    try checked(&same_pairs, &.{ "--check", "missing", "." }, convert.exit_fail, "Files: 2 (same: 2, differ: 0)\n", "buildrules: convert: missing: cannot list the directory: FileNotFound\n");
}

test "check: a copy, or its BUCK file, that cannot be read is a difference that names it" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    inline for (.{ "RULES", "BUCK" }) |path| {
        var fake: kit.FakeFs = .{ .keep = ar.allocator(), .fail_read = path };
        var h = kit.Harness.init(&same_pairs);
        defer h.deinit();
        h.fake = &fake;
        const r = try h.run(&.{"--check"});
        try t.expectEqual(convert.exit_fail, r.code);
        try t.expectEqualStrings(path ++ ": cannot be read: AccessDenied\nFiles: 2 (same: 1, differ: 1)\n", r.out);
    }
}

test "check: firstDifferentLine is the line of the first byte that differs, or the line after the shorter one's end" {
    try t.expectEqual(@as(usize, 1), convert.firstDifferentLine("a", "b"));
    try t.expectEqual(@as(usize, 1), convert.firstDifferentLine("", "b"));
    try t.expectEqual(@as(usize, 3), convert.firstDifferentLine("a\nb\nc", "a\nb\nd"));
    try t.expectEqual(@as(usize, 2), convert.firstDifferentLine("a\n", "a\nb"));
    try t.expectEqual(@as(usize, 2), convert.firstDifferentLine("a\nb", "a\n"));
    // One the start of the other in the same memory.
    const s = "a\nb\nc";
    try t.expectEqual(@as(usize, 2), convert.firstDifferentLine(s, s[0..3]));
}
