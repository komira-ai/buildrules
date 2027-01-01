//! `buildrules convert`: the copies it writes, what it refuses, and that a run writes every copy or none. Each command line runs through
//! the harness (kit_test.zig), which also runs it with failing streams and failing allocations.
const std = @import("std");
const convert = @import("convert.zig");
const kit = @import("kit_test.zig");
const t = std.testing;

/// A tree with a BUCK file at the top, a BUCK and a PACKAGE file in a directory, an empty BUCK file deeper down, files with other
/// names, and BUCK files where the walk does not go.
const buck2_tree = [_]kit.Entry{
    .{ .path = "BUCK", .data = "load(\"//:defs.bzl\", \"lib\")\nlib(name = \"top\")\n" },
    // Carriage returns, bytes that are not ASCII, and no newline at the end: copied as they are.
    .{ .path = "a/BUCK", .data = "lib(name = \"a\")\r\n# \xc3\xbcn\xc3\xafc\xc3\xb6d\xc3\xa9\r\nlib(name = \"b\")" },
    .{ .path = "a/PACKAGE", .data = "package(visibility = [\"PUBLIC\"])\n" },
    .{ .path = "a/b/c/BUCK", .data = "" },
    .{ .path = "a/b/BUCK.v2", .data = "x = 1\n" },
    .{ .path = "docs/README.md", .data = "no build file here\n" },
    .{ .path = "buck-out/v2/BUCK", .data = "x = enforce_visibility_intersection\n" },
    .{ .path = ".git/BUCK", .data = "x = enforce_visibility_intersection\n" },
};

/// The copies of `buck2_tree`, as convert writes them.
const copies = [_]kit.Entry{
    .{ .path = "RULES", .data = buck2_tree[0].data },
    .{ .path = "a/RULES", .data = buck2_tree[1].data },
    .{ .path = "a/RULES.defaults", .data = buck2_tree[2].data },
    .{ .path = "a/b/c/RULES", .data = buck2_tree[3].data },
};

/// The picture (kit.picture) of `tree` planted in a scratch directory.
fn pictureOf(h: *kit.Harness, tree: []const []const kit.Entry) ![]const u8 {
    var tmp = t.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    for (tree) |part| try kit.plant(tmp.dir, part);
    return kit.picture(h.a(), tmp.dir);
}

fn err(h: *kit.Harness, lines: []const []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (lines) |l| try out.print(h.a(), "buildrules: convert: {s}\n", .{l});
    return out.items;
}

test "convert: beside each BUCK file a RULES file and beside each PACKAGE file a RULES.defaults file, byte for byte; buck-out and .git not entered" {
    var h = kit.Harness.init(&buck2_tree);
    defer h.deinit();
    const r = try h.run(&.{});
    try t.expectEqual(convert.exit_ok, r.code);
    try t.expectEqualStrings(
        \\wrote RULES
        \\wrote a/RULES
        \\wrote a/RULES.defaults
        \\wrote a/b/c/RULES
        \\Files: 4 (written: 4, same: 0)
        \\
    , r.out);
    try t.expectEqualStrings("", r.err);
    try t.expectEqualStrings(try pictureOf(&h, &.{ &buck2_tree, &copies }), r.after);
}

test "convert: the round trip, convert then --check on the same tree, finds every pair the same; a BUCK file edited after conversion is then a difference --check names with its line (defect: drift between BUCK and RULES unnoticed)" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    var tmp = t.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    try kit.plant(tmp.dir, &buck2_tree);
    var out = std.Io.Writer.Allocating.init(a);
    var e = std.Io.Writer.Allocating.init(a);
    const io: convert.Io = .{ .arena = a, .dir = tmp.dir, .out = &out.writer, .err = &e.writer };
    try t.expectEqual(convert.exit_ok, convert.run(io, &.{}));
    out.clearRetainingCapacity();
    try t.expectEqual(convert.exit_ok, convert.run(io, &.{"--check"}));
    try t.expectEqualStrings("Files: 4 (same: 4, differ: 0)\n", out.written());
    out.clearRetainingCapacity();
    // A second convert finds every copy the same and writes nothing.
    try t.expectEqual(convert.exit_ok, convert.run(io, &.{}));
    try t.expectEqualStrings("Files: 4 (written: 0, same: 4)\n", out.written());
    out.clearRetainingCapacity();
    try tmp.dir.writeFile(.{ .sub_path = "a/BUCK", .data = "lib(name = \"a\")\r\n# edited\r\nlib(name = \"b\")" });
    try tmp.dir.writeFile(.{ .sub_path = "a/PACKAGE", .data = "package(visibility = [\"PUBLIC\"])\n# one more line\n" });
    try t.expectEqual(convert.exit_fail, convert.run(io, &.{"--check"}));
    try t.expectEqualStrings(
        \\a/RULES: differs from a/BUCK from line 2
        \\a/RULES.defaults: differs from a/PACKAGE from line 2
        \\Files: 4 (same: 2, differ: 2)
        \\
    , out.written());
    try t.expectEqualStrings("", e.written());
}

test "convert: a copy already there with the same bytes is left as it is, and counted same" {
    var h = kit.Harness.init(&.{ buck2_tree[0], buck2_tree[1], copies[1] });
    defer h.deinit();
    const r = try h.run(&.{});
    try t.expectEqual(convert.exit_ok, r.code);
    try t.expectEqualStrings("wrote RULES\nFiles: 2 (written: 1, same: 1)\n", r.out);
    try t.expectEqualStrings(try pictureOf(&h, &.{ &.{ buck2_tree[0], buck2_tree[1], copies[1] }, &.{copies[0]} }), r.after);
}

test "convert: a tree with no BUCK or PACKAGE file writes nothing, exit 0" {
    var h = kit.Harness.init(&.{.{ .path = "docs/a.md", .data = "x" }});
    defer h.deinit();
    const r = try h.run(&.{});
    try t.expectEqual(convert.exit_ok, r.code);
    try t.expectEqualStrings("Files: 0 (written: 0, same: 0)\n", r.out);
}

test "convert: only the DIRs given are converted" {
    var h = kit.Harness.init(&buck2_tree);
    defer h.deinit();
    const r = try h.run(&.{"a/b"});
    try t.expectEqual(convert.exit_ok, r.code);
    try t.expectEqualStrings("wrote a/b/c/RULES\nFiles: 1 (written: 1, same: 0)\n", r.out);
}

test "convert: a symbolic link named BUCK is refused, and nothing is written (defect: RULES made a copy of a file outside its package)" {
    const tree = buck2_tree ++ [_]kit.Entry{
        .{ .path = "shared/lib.bzl.in", .data = "lib(name = \"s\")\n" },
        .{ .path = "s/BUCK", .link = "../shared/lib.bzl.in" },
    };
    var h = kit.Harness.init(&tree);
    defer h.deinit();
    const r = try h.run(&.{});
    try t.expectEqual(convert.exit_fail, r.code);
    try t.expectEqualStrings("", r.out);
    try t.expectEqualStrings(try err(&h, &.{ "s/BUCK: is a symbolic link, not a regular file", "nothing written" }), r.err);
    try t.expectEqualStrings(try pictureOf(&h, &.{&tree}), r.after);
}

test "convert: all or nothing: one file that uses a refused construct, among files that do not, and no copy is written; each use is named with its file and line (defect: a partial RULES tree)" {
    const tree = buck2_tree ++ [_]kit.Entry{
        .{ .path = "z/BUCK", .data = "lib(name = \"z\")\nx = enforce_visibility_intersection\n# enforce_visibility_intersection in a comment\ny = native.enforce_visibility_intersection\n" },
        .{ .path = "z/PACKAGE", .data = "package()\nenforce_visibility_intersection()\n" },
    };
    var h = kit.Harness.init(&tree);
    defer h.deinit();
    const r = try h.run(&.{});
    try t.expectEqual(convert.exit_fail, r.code);
    try t.expectEqualStrings("", r.out);
    try t.expectEqualStrings(try err(&h, &.{
        "z/BUCK:2: `enforce_visibility_intersection`: the build engine does not read it (engine/rule/package_file.zig), so a package's visibility is not intersected with its parent's",
        "z/BUCK:4: `enforce_visibility_intersection`: the build engine does not read it (engine/rule/package_file.zig), so a package's visibility is not intersected with its parent's",
        "z/PACKAGE:2: `enforce_visibility_intersection`: the build engine does not read it (engine/rule/package_file.zig), so a package's visibility is not intersected with its parent's",
        "nothing written",
    }), r.err);
    try t.expectEqualStrings(try pictureOf(&h, &.{&tree}), r.after);
}

test "convert: a BUCK file that is not Starlark is refused with the line of the lexer's error" {
    var h = kit.Harness.init(&.{.{ .path = "a/BUCK", .data = "lib(name = \"a\")\nlib(name = \"open)\n" }});
    defer h.deinit();
    const r = try h.run(&.{});
    try t.expectEqual(convert.exit_fail, r.code);
    try t.expectEqualStrings(try err(&h, &.{ "a/BUCK:2: is not Starlark: Parse error: unfinished string literal", "nothing written" }), r.err);
}

test "convert: a copy already there with other bytes is refused, with the line of the first difference, and not overwritten (defect: an edit of RULES lost)" {
    const tree = [_]kit.Entry{
        buck2_tree[0],
        .{ .path = "RULES", .data = "load(\"//:defs.bzl\", \"lib\")\nlib(name = \"edited\")\n" },
    };
    var h = kit.Harness.init(&tree);
    defer h.deinit();
    const r = try h.run(&.{});
    try t.expectEqual(convert.exit_fail, r.code);
    try t.expectEqualStrings(try err(&h, &.{ "RULES: is already there and differs from BUCK from line 2: convert does not overwrite it", "nothing written" }), r.err);
    try t.expectEqualStrings(try pictureOf(&h, &.{&tree}), r.after);
}

test "convert: a copy that is a symbolic link or a directory, and a BUCK that is a directory, are refused" {
    const tree = [_]kit.Entry{
        .{ .path = "a/BUCK", .data = "x = 1\n" },
        .{ .path = "a/RULES", .link = "BUCK" },
        .{ .path = "b/BUCK", .data = "x = 1\n" },
        .{ .path = "b/RULES", .dir = true },
        .{ .path = "c/BUCK", .dir = true },
    };
    var h = kit.Harness.init(&tree);
    defer h.deinit();
    const r = try h.run(&.{});
    try t.expectEqual(convert.exit_fail, r.code);
    try t.expectEqualStrings(try err(&h, &.{
        "a/RULES: is a symbolic link, not a regular file",
        "b/RULES: is not a regular file",
        "c/BUCK: is not a regular file",
        "nothing written",
    }), r.err);
    try t.expectEqualStrings(try pictureOf(&h, &.{&tree}), r.after);
}

test "convert: a DIR that cannot be opened is named, and nothing is written in the DIRs that could" {
    var h = kit.Harness.init(&buck2_tree);
    defer h.deinit();
    const r = try h.run(&.{ "a", "missing" });
    try t.expectEqual(convert.exit_fail, r.code);
    try t.expectEqualStrings(try err(&h, &.{ "missing: cannot list the directory: FileNotFound", "nothing written" }), r.err);
    try t.expectEqualStrings(try pictureOf(&h, &.{&buck2_tree}), r.after);
}

test "convert: a BUCK file, or a copy already there, that cannot be read is refused by name" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    inline for (.{ "a/BUCK", "a/RULES" }) |path| {
        var fake: kit.FakeFs = .{ .keep = ar.allocator(), .fail_read = path };
        var h = kit.Harness.init(&.{ buck2_tree[0], buck2_tree[1], copies[1] });
        defer h.deinit();
        h.fake = &fake;
        const r = try h.run(&.{});
        try t.expectEqual(convert.exit_fail, r.code);
        try t.expectEqualStrings(try err(&h, &.{ path ++ ": cannot be read: AccessDenied", "nothing written" }), r.err);
    }
}

test "convert: a copy that cannot be written removes the copies this run wrote before it, so the run writes none (defect: a half-written RULES tree)" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    var fake: kit.FakeFs = .{ .keep = ar.allocator(), .fail_write = 2 };
    var h = kit.Harness.init(&buck2_tree);
    defer h.deinit();
    h.fake = &fake;
    const r = try h.run(&.{});
    try t.expectEqual(convert.exit_fail, r.code);
    try t.expectEqualStrings("", r.out);
    try t.expectEqualStrings(try err(&h, &.{ "cannot write a/RULES.defaults: NoSpaceLeft", "nothing written" }), r.err);
    try t.expectEqualStrings(try pictureOf(&h, &.{&buck2_tree}), r.after);
    try t.expectEqual(@as(usize, 2), fake.removed.items.len);
    try t.expectEqualStrings("RULES", fake.removed.items[0]);
    try t.expectEqualStrings("a/RULES", fake.removed.items[1]);
}

test "convert: the first copy that cannot be written leaves nothing to remove" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    var fake: kit.FakeFs = .{ .keep = ar.allocator(), .fail_write = 0 };
    var h = kit.Harness.init(&buck2_tree);
    defer h.deinit();
    h.fake = &fake;
    const r = try h.run(&.{});
    try t.expectEqual(convert.exit_fail, r.code);
    try t.expectEqualStrings(try err(&h, &.{ "cannot write RULES: NoSpaceLeft", "nothing written" }), r.err);
    try t.expectEqual(@as(usize, 0), fake.removed.items.len);
}

test "convert: a copy written by the run that cannot be removed again is named, and the count of those left is said" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    var fake: kit.FakeFs = .{ .keep = ar.allocator(), .fail_write = 1, .fail_remove = true };
    var h = kit.Harness.init(&buck2_tree);
    defer h.deinit();
    h.fake = &fake;
    h.oom_after = try pictureOf(&h, &.{ &buck2_tree, &.{copies[0]} });
    const r = try h.run(&.{});
    try t.expectEqual(convert.exit_fail, r.code);
    try t.expectEqualStrings(try err(&h, &.{
        "cannot write a/RULES: NoSpaceLeft",
        "cannot remove RULES, written by this run: AccessDenied",
        "1 of the copies written are still there",
    }), r.err);
    try t.expectEqualStrings(try pictureOf(&h, &.{ &buck2_tree, &.{copies[0]} }), r.after);
}

test "convert: a file that uses a refused construct is refused even when its copy is already there with the same bytes" {
    const tree = [_]kit.Entry{
        .{ .path = "z/BUCK", .data = "x = enforce_visibility_intersection\n" },
        .{ .path = "z/RULES", .data = "x = enforce_visibility_intersection\n" },
    };
    var h = kit.Harness.init(&tree);
    defer h.deinit();
    const r = try h.run(&.{});
    try t.expectEqual(convert.exit_fail, r.code);
    try t.expectEqualStrings(try err(&h, &.{ "z/BUCK:1: `enforce_visibility_intersection`: the build engine does not read it (engine/rule/package_file.zig), so a package's visibility is not intersected with its parent's", "nothing written" }), r.err);
}
