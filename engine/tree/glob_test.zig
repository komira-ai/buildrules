//! glob() (glob.zig) over trees: the package's files (subpackages, symlinks, ignored paths and nested cells left out or kept as Buck2
//! does), patterns that would leave the package, the same answer from two checkouts, each directory listed once, `allow_empty`, the
//! crate's pattern syntax at its edges, and every allocation failing. Buck2's own cases are cases.tsv (cases_test.zig).

const std = @import("std");
const tree = @import("tree.zig");
const labels = @import("labels");
const kit = @import("kit_test.zig");
const t = std.testing;
const Allocator = std.mem.Allocator;
const glob = tree.glob;

/// glob() of `pkg` as one line: the files joined by a space, or `failed <class> <input>: <message>`.
fn run(a: Allocator, pkg: glob.Package, include: []const []const u8, exclude: []const []const u8, allow_empty: bool) ![]const u8 {
    var f: tree.Failure = .{};
    const files = glob.glob(a, pkg, include, exclude, allow_empty, &f) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.TreeFailed => return std.fmt.allocPrint(a, "failed {s} {s}: {s}", .{ @tagName(f.class), f.input, f.message }),
    };
    return std.mem.join(a, " ", files);
}

fn memPackage(mem: *tree.MemTree) glob.Package {
    return .{ .tree = mem.tree(), .dir = "pkg", .build_files = &.{ "BUCK", "BUCK.v2" } };
}

test "glob: a path that escapes the package with .. is refused, before the tree is read" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var mem = try tree.MemTree.init(a);
    try mem.addFile("pkg/a.c", "a");
    try mem.addFile("other/secret.c", "s");
    var rec = tree.Recording.init(a, mem.tree());
    const pkg: glob.Package = .{ .tree = rec.tree(), .dir = "pkg", .build_files = &.{"BUCK"} };
    const cases = [_]struct { []const u8, []const u8, []const u8 }{
        .{ "../other/*.c", "", "failed dot_dot ../other/*.c: Pattern must not contain `..`: `../other/*.c` (this pattern cannot match anything)" },
        .{ "a/../../other/*", "", "failed dot_dot a/../../other/*: Pattern must not contain `..`: `a/../../other/*` (this pattern cannot match anything)" },
        .{ "../other/secret.c", "", "failed exact_not_forward ../other/secret.c: Exact pattern must be valid forward relative path: `../other/secret.c` (this pattern cannot match anything)" },
        .{ "/other/*", "", "failed leading_slash /other/*: Pattern must not start with `/`: `/other/*` (this pattern cannot match anything)" },
        .{ "/other/secret.c", "", "failed exact_not_forward /other/secret.c: Exact pattern must be valid forward relative path: `/other/secret.c` (this pattern cannot match anything)" },
        .{ "*.c", "../*", "failed dot_dot ../*: Pattern must not contain `..`: `../*` (this pattern cannot match anything)" },
        .{ "**/*.c", "./a.c", "failed dot ./a.c: Pattern must not contain `.`: `./a.c` (this pattern cannot match anything)" },
    };
    for (cases) |c| {
        const exclude: []const []const u8 = if (c[1].len == 0) &.{} else &.{c[1]};
        try t.expectEqualStrings(c[2], try run(a, pkg, &.{c[0]}, exclude, true));
    }
    try t.expectEqual(@as(usize, 0), rec.records.items.len);
    // The same patterns, valid, find only the package's file.
    try t.expectEqualStrings("a.c", try run(a, pkg, &.{ "**/*.c", "secret.c" }, &.{}, true));
}

fn writeCheckout(dir: std.fs.Dir) !void {
    const files = [_][]const u8{ "pkg/BUCK", "pkg/a.c", "pkg/b.h", "pkg/src/c.c", "pkg/src/deep/d.c", "pkg/.hidden.c", "pkg/sub/BUCK", "pkg/sub/e.c" };
    for (files) |f| {
        try dir.makePath(std.fs.path.dirname(f).?);
        try dir.writeFile(.{ .sub_path = f, .data = f });
    }
    try dir.symLink("src", "pkg/src_link", .{});
}

test "glob: two trees with identical content and different absolute paths produce the same glob result and the same recorded paths" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.makePath("one/checkout");
    try tmp.dir.makePath("two/elsewhere/checkout");
    var one = try tmp.dir.openDir("one/checkout", .{});
    defer one.close();
    var two = try tmp.dir.openDir("two/elsewhere/checkout", .{});
    defer two.close();
    try writeCheckout(one);
    try writeCheckout(two);
    var tree_one = tree.DirTree.init(one);
    var tree_two = tree.DirTree.init(two);
    var rec_one = tree.Recording.init(a, tree_one.tree());
    var rec_two = tree.Recording.init(a, tree_two.tree());
    const got_one = try run(a, .{ .tree = rec_one.tree(), .dir = "pkg", .build_files = &.{"BUCK"} }, &.{ "**/*.c", "src_link" }, &.{"**/deep/*"}, true);
    const got_two = try run(a, .{ .tree = rec_two.tree(), .dir = "pkg", .build_files = &.{"BUCK"} }, &.{ "**/*.c", "src_link" }, &.{"**/deep/*"}, true);
    try t.expectEqualStrings("a.c src/c.c src_link", got_one);
    try t.expectEqualStrings(got_one, got_two);
    try t.expectEqual(rec_one.records.items.len, rec_two.records.items.len);
    for (rec_one.records.items, rec_two.records.items) |x, y| {
        try t.expectEqual(x.op, y.op);
        try t.expectEqualStrings(x.path, y.path);
        try t.expect(std.meta.eql(x.seen, y.seen));
    }
    // Every directory of the package, the subpackage's too, and nothing above the package.
    var paths: std.ArrayList([]const u8) = .empty;
    for (rec_one.records.items) |r| try paths.append(a, r.path);
    std.mem.sort([]const u8, paths.items, {}, struct {
        fn f(_: void, x: []const u8, y: []const u8) bool {
            return std.mem.lessThan(u8, x, y);
        }
    }.f);
    try t.expectEqualStrings("pkg pkg/src pkg/src/deep pkg/sub", try std.mem.join(a, " ", paths.items));
}

test "glob: over 10,000 entries lists each directory once" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var mem = try tree.MemTree.init(a);
    // 100 directories of 100 files: 10,000 files, and 10,100 entries with the directories.
    for (0..100) |d| {
        for (0..100) |n| {
            const ext = if (n % 2 == 0) "c" else "h";
            try mem.addFile(try std.fmt.allocPrint(a, "pkg/d{d}/f{d}.{s}", .{ d, n, ext }), "x");
        }
    }
    var rec = tree.Recording.init(a, mem.tree());
    var f: tree.Failure = .{};
    const pkg: glob.Package = .{ .tree = rec.tree(), .dir = "pkg", .build_files = &.{"BUCK"} };
    const files = try glob.glob(a, pkg, &.{ "**/*.c", "d1*/*.h", "d99/f99.h" }, &.{"d5*/**"}, false, &f);
    // .c: 50 per directory in the 89 directories not d5 or d50..d59; .h: 50 in each of d1 and d10..d19 (11 directories); and d99/f99.h.
    try t.expectEqual(@as(usize, 89 * 50 + 11 * 50 + 1), files.len);
    try t.expectEqualStrings("d0/f0.c", files[0]);
    try t.expectEqualStrings("d99/f99.h", files[files.len - 1]);
    // Sorted byte for byte: d10 comes before d2, f10 before f2.
    for (files[0 .. files.len - 1], files[1..]) |x, y| try t.expect(std.mem.lessThan(u8, x, y));
    try t.expectEqual(@as(usize, 101), rec.records.items.len);
    var seen = std.StringHashMapUnmanaged(void).empty;
    for (rec.records.items) |r| {
        try t.expectEqual(tree.Recording.Op.list, r.op);
        try t.expect(!(try seen.getOrPut(a, r.path)).found_existing);
    }
}

test "glob: subpackages are listed and left out, symlinks are files never entered, directories never match" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var mem = try tree.MemTree.init(a);
    try mem.addFile("pkg/BUCK", "");
    try mem.addFile("pkg/a.c", "");
    try mem.addFile("pkg/lib/b.c", "");
    try mem.addFile("pkg/lib/inner/BUCK.v2", "");
    try mem.addFile("pkg/lib/inner/c.c", "");
    // A directory named as a build file makes a subpackage too: Buck2 looks for the name only.
    try mem.addFile("pkg/odd/BUCK/d.c", "");
    try mem.addFile("pkg/odd2/e.c", "");
    try mem.addSymlink("pkg/to_lib", "lib");
    try mem.addSymlink("pkg/to_a", "a.c");
    try mem.addSymlink("pkg/dangling", "nowhere");
    try mem.addDir("pkg/empty");
    var rec = tree.Recording.init(a, mem.tree());
    const pkg: glob.Package = .{ .tree = rec.tree(), .dir = "pkg", .build_files = &.{ "BUCK", "BUCK.v2" } };
    try t.expectEqualStrings("BUCK a.c dangling lib/b.c odd2/e.c to_a to_lib", try run(a, pkg, &.{"**"}, &.{}, true));
    try t.expectEqualStrings("a.c lib/b.c odd2/e.c", try run(a, pkg, &.{"**/*.c"}, &.{}, true));
    // A pattern naming a directory, or a file of a subpackage or behind a symlink, finds nothing.
    try t.expectEqualStrings("", try run(a, pkg, &.{ "lib", "empty", "lib/inner/c.c", "to_lib/b.c", "lib/*", "*/inner" }, &.{"lib/b.c"}, true));
    try t.expectEqualStrings("to_lib", try run(a, pkg, &.{"to_l*"}, &.{}, true));
    // The subpackages were listed: a build file removed from one changes what the recording saw.
    var listed: std.ArrayList([]const u8) = .empty;
    for (rec.records.items[0..6]) |r| try listed.append(a, r.path);
    try t.expectEqualStrings("pkg pkg/odd2 pkg/odd pkg/lib pkg/lib/inner pkg/empty", try std.mem.join(a, " ", listed.items));
}

test "glob: an ignored path and the root of a nested cell are not files of the package" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var mem = try tree.MemTree.init(a);
    for ([_][]const u8{ "pkg/a.c", "pkg/out/gen.c", "pkg/x.tmp", "pkg/deep/y.tmp", "pkg/deep/z.c", "pkg/nested/n.c", "pkg/nestedx/m.c" }) |p| try mem.addFile(p, "");
    var lf: labels.Failure = .{};
    const resolver: labels.Resolver = .{
        .root = "root",
        .cells = &.{ .{ .name = "inner", .path = "pkg/nested" }, .{ .name = "root", .path = "" } },
        .aliases = &.{},
        .ignore = try labels.glob.compile(a, &.{ "pkg/out", "**/*.tmp" }, &lf),
    };
    var rec = tree.Recording.init(a, mem.tree());
    const pkg: glob.Package = .{ .tree = rec.tree(), .dir = "pkg", .build_files = &.{"BUCK"}, .cells = &resolver };
    try t.expectEqualStrings("a.c deep/z.c nestedx/m.c", try run(a, pkg, &.{"**"}, &.{}, true));
    // Neither the ignored directory nor the nested cell was listed.
    try t.expectEqual(@as(usize, 3), rec.records.items.len);
    // A package inside the nested cell globs its own files.
    try t.expectEqualStrings("n.c", try run(a, .{ .tree = mem.tree(), .dir = "pkg/nested", .build_files = &.{"BUCK"}, .cells = &resolver }, &.{"*"}, &.{}, true));
    // Without cells, nothing is left out.
    try t.expectEqualStrings("a.c deep/y.tmp deep/z.c nested/n.c nestedx/m.c out/gen.c x.tmp", try run(a, memPackage(&mem), &.{"**"}, &.{}, true));
}

test "glob: allow_empty false fails an empty result, naming the patterns; true answers it" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var mem = try tree.MemTree.init(a);
    try mem.addFile("pkg/a.c", "");
    const pkg = memPackage(&mem);
    try t.expectEqualStrings(
        "failed empty pkg: glob(include = [\"*.h\", \"b.c\"], exclude = []) matched no file of the package, and allow_empty is False",
        try run(a, pkg, &.{ "*.h", "b.c" }, &.{}, false),
    );
    try t.expectEqualStrings(
        "failed empty pkg: glob(include = [\"*.c\"], exclude = [\"a.*\", \"*\"]) matched no file of the package, and allow_empty is False",
        try run(a, pkg, &.{"*.c"}, &.{ "a.*", "*" }, false),
    );
    try t.expectEqualStrings("", try run(a, pkg, &.{"*.h"}, &.{}, true));
    try t.expectEqualStrings("a.c", try run(a, pkg, &.{"*.c"}, &.{}, false));
    try t.expectEqualStrings("failed empty pkg: glob(include = [], exclude = []) matched no file of the package, and allow_empty is False", try run(a, pkg, &.{}, &.{}, false));
}

test "glob: a name that is not UTF-8 fails with its path, as Buck2's listing does" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var mem = try tree.MemTree.init(a);
    try mem.addFile("pkg/ok.c", "");
    try mem.addFile("pkg/sub/bad\xff.c", "");
    try t.expectEqualStrings("failed not_utf8 pkg/sub/bad\xff.c: `pkg/sub/bad\xff.c`: a name in the package that is not UTF-8", try run(a, memPackage(&mem), &.{"*.c"}, &.{}, true));
    try t.expectEqualStrings("failed pattern \xff*: `\xff*` is not UTF-8", try run(a, memPackage(&mem), &.{"\xff*"}, &.{}, true));
}

test "glob: the answer does not depend on the number of files, as in Buck2" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var small = try tree.MemTree.init(a);
    var large = try tree.MemTree.init(a);
    for ([_][]const u8{ "pkg/SRC/foo", "pkg/src/bar", "pkg/\u{e9}x" }) |p| {
        try small.addFile(p, "");
        try large.addFile(p, "");
    }
    // 97 more: 100 files.
    for (0..97) |n| try large.addFile(try std.fmt.allocPrint(a, "pkg/fill/f{d}", .{n}), "");
    // The pattern matches either case of `src/` whatever the size of the package.
    try t.expectEqualStrings("SRC/foo src/bar", try run(a, memPackage(&small), &.{"src/**/*"}, &.{}, true));
    try t.expectEqualStrings("SRC/foo src/bar", try run(a, memPackage(&large), &.{"src/**/*"}, &.{}, true));
    try t.expectEqualStrings("\u{e9}x", try run(a, memPackage(&small), &.{"\u{e9}*"}, &.{}, true));
    try t.expectEqualStrings("\u{e9}x", try run(a, memPackage(&large), &.{"\u{e9}*"}, &.{}, true));
    // An include starting with a wildcard has no prefix: every file is matched.
    try t.expectEqualStrings("SRC/foo src/bar", try run(a, memPackage(&large), &.{"*/*"}, &.{"fill/*"}, true));
}

test "glob: the common prefix of includes counts characters, not bytes" {
    try t.expectEqualStrings("\u{e9}", glob.commonPrefix(&.{"\u{e9}*"}));
    try t.expectEqualStrings("donn\u{e9}es/", glob.commonPrefix(&.{ "donn\u{e9}es/*.h", "donn\u{e9}es/*.c" }));
    try t.expectEqualStrings("\u{e9}", glob.commonPrefix(&.{"\u{e9}"}));
    try t.expectEqualStrings("", glob.commonPrefix(&.{}));
    try t.expectEqualStrings("", glob.commonPrefix(&.{ "*.h", "a/*.c" }));
}

test "glob: an ignored build file does not make a subpackage, and a name that is not UTF-8 in a subpackage still fails" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var mem = try tree.MemTree.init(a);
    for ([_][]const u8{ "pkg/a.c", "pkg/sub/BUCK", "pkg/sub/x.c", "pkg/inner/BUCK", "pkg/inner/y.c" }) |p| try mem.addFile(p, "");
    var lf: labels.Failure = .{};
    const resolver: labels.Resolver = .{
        .root = "root",
        .cells = &.{.{ .name = "root", .path = "" }},
        .aliases = &.{},
        .ignore = try labels.glob.compile(a, &.{"pkg/sub/BUCK"}, &lf),
    };
    var pkg = memPackage(&mem);
    pkg.cells = &resolver;
    try t.expectEqualStrings("a.c sub/x.c", try run(a, pkg, &.{"**"}, &.{}, true));
    try mem.addFile("pkg/inner/bad\xff", "");
    try t.expectEqualStrings("failed not_utf8 pkg/inner/bad\xff: `pkg/inner/bad\xff`: a name in the package that is not UTF-8", try run(a, pkg, &.{"**"}, &.{}, true));
    try t.expectEqualStrings("failed pattern a\xff: `a\xff` is not UTF-8", try run(a, pkg, &.{"a\xff"}, &.{}, true));
}

/// Whether `pattern` (an include) matches `path`.
fn matches(a: Allocator, pattern: []const u8, path: []const u8) !bool {
    var f: tree.Failure = .{};
    const spec = try glob.Spec.compile(a, &.{pattern}, &.{}, &f);
    return spec.matches(path);
}

test "glob: classes, case, characters beyond ASCII, and the parts a wildcard may not start" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const cases = [_]struct { []const u8, []const u8, bool }{
        // A `]` right after `[` or `[!` is a member; a `-` first or last is a member.
        .{ "*[]]", "a]", true },  .{ "*[]]", "a[", false }, .{ "*[!]]", "ab", true }, .{ "*[!]]", "a]", false },
        .{ "*[a-]", "x-", true }, .{ "*[a-]", "xa", true }, .{ "*[a-]", "xb", false }, .{ "*[-a]", "x-", true },
        .{ "*[!a-c]", "xd", true }, .{ "*[!a-c]", "xB", false },
        // Case: letters either way, in a pattern's characters and in a range of letters; a range of other characters exactly.
        .{ "*.C", "a.c", true }, .{ "[A-C]*", "b.txt", true }, .{ "[a-c]*", "B.txt", true }, .{ "[!A-C]*", "b.txt", false },
        .{ "*[Z-a]", "x_", true }, .{ "*[Z-a]", "xb", false }, .{ "*[0-9]", "x5", true }, .{ "*[0-9]", "xa", false },
        // An exact include matches its bytes only.
        .{ "A.c", "a.c", false }, .{ "a.c", "a.c", true }, .{ "a?c", "abc", false }, .{ "a?c", "a?c", true },
        // `?` and a class are one character, of any length in bytes; a range of characters beyond ASCII.
        .{ "?*", "é", true },     .{ "*?", "x€", true }, .{ "*?", "x𝄞", true }, .{ "x?y*", "x𝄞y", true }, .{ "x??y*", "x𝄞y", false },
        .{ "*[à-ÿ]", "xé", true }, .{ "*[à-ÿ]", "xÉ", false }, .{ "*É", "xé", false },
        // No wildcard matches `/`, nor a `.` that starts a part (a `.` of the pattern does: `*.c` takes `.c`); `**` enters no part that
        // starts with `.`.
        .{ "*", "a/b", false },  .{ "a?b*", "a/b", false }, .{ "a[/]b*", "a/b", false }, .{ "*/?x", "d/.x", false }, .{ "*/[.]x", "d/.x", false },
        .{ "**/x", ".d/x", false }, .{ "**/x", "d/x", true }, .{ "**/x", "x", true }, .{ "a/**", "a/b/c", true }, .{ "a/**", "a/.b", false },
        .{ "a/**/b", "a/xb", false }, .{ "a/**/b", "a/x/y/b", true }, .{ "**/**/x", "a/x", true }, .{ "a/**/**/b", "a/x/b", true }, .{ "a/**/**/b", "a/b", true }, .{ "**/**", "a/b", true },
        .{ "a*b*c", "aXbYc", true }, .{ "a*b*c", "aXbY", false }, .{ "*.c", ".c", true }, .{ "*c", ".c", false }, .{ ".*", ".c", true },
    };
    for (cases) |c| {
        t.expectEqual(c[2], try matches(a, c[0], c[1])) catch |e| {
            std.debug.print("pattern `{s}` path `{s}`\n", .{ c[0], c[1] });
            return e;
        };
    }
}

test "glob: the crate's refusals, with the position in characters" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var mem = try tree.MemTree.init(a);
    try mem.addDir("pkg");
    const pkg = memPackage(&mem);
    const cases = [_]struct { []const u8, []const u8 }{
        .{ "***", "near position 2: wildcards are either regular `*` or recursive `**`" },
        .{ "a**", "near position 0: recursive wildcards must form a single path component" },
        .{ "**a", "near position 2: recursive wildcards must form a single path component" },
        .{ "é/**x", "near position 4: recursive wildcards must form a single path component" },
        .{ "éé**", "near position 1: recursive wildcards must form a single path component" },
        .{ "*[", "near position 1: invalid range pattern" },
        .{ "*[ab", "near position 1: invalid range pattern" },
        .{ "*[]", "near position 1: invalid range pattern" },
        .{ "*[!]", "near position 1: invalid range pattern" },
        .{ "*[!ab", "near position 1: invalid range pattern" },
    };
    for (cases) |c| {
        try t.expectEqualStrings(
            try std.mem.concat(a, u8, &.{ "failed pattern ", c[0], ": Pattern syntax error ", c[1] }),
            try run(a, pkg, &.{c[0]}, &.{}, true),
        );
    }
    // The crate's refusal comes before Buck2's checks; Buck2's go in their order.
    try t.expectEqualStrings("failed pattern /a**: Pattern syntax error near position 1: recursive wildcards must form a single path component", try run(a, pkg, &.{"/a**"}, &.{}, true));
    try t.expectEqualStrings("failed double_slash /a//*: Double slash in pattern: `/a//*` (this pattern cannot match anything)", try run(a, pkg, &.{"/a//*"}, &.{}, true));
    try t.expectEqualStrings("failed leading_slash /*/: Pattern must not start with `/`: `/*/` (this pattern cannot match anything)", try run(a, pkg, &.{"/*/"}, &.{}, true));
    try t.expectEqualStrings("failed trailing_slash ../*/: Pattern must not end with `/`: `../*/` (this pattern cannot match anything)", try run(a, pkg, &.{"../*/"}, &.{}, true));
    try t.expectEqualStrings("failed dot_dot ./../*: Pattern must not contain `..`: `./../*` (this pattern cannot match anything)", try run(a, pkg, &.{"./../*"}, &.{}, true));
    // The first include refused fails, then the excludes; an exact include may hold a backslash nowhere.
    try t.expectEqualStrings("failed exact_not_forward a\\b: Exact pattern must be valid forward relative path: `a\\b` (this pattern cannot match anything)", try run(a, pkg, &.{ "a\\b", "**a" }, &.{"***"}, true));
    try t.expectEqualStrings("failed pattern ***: Pattern syntax error near position 2: wildcards are either regular `*` or recursive `**`", try run(a, pkg, &.{"ok"}, &.{"***"}, true));
    try t.expectEqualStrings("", try run(a, pkg, &.{ "", "a/b" }, &.{""}, true));
}

fn globCalls(_: void, a: Allocator) !void {
    var mem = try tree.MemTree.init(a);
    for ([_][]const u8{ "pkg/a.c", "pkg/sub/b.c", "pkg/sub/inner/BUCK", "pkg/out/x.c", "pkg/nested/n.c" }) |p| try mem.addFile(p, "");
    var lf: labels.Failure = .{};
    const resolver: labels.Resolver = .{
        .root = "root",
        .cells = &.{ .{ .name = "inner", .path = "pkg/nested" }, .{ .name = "root", .path = "" } },
        .aliases = &.{},
        .ignore = try labels.glob.compile(a, &.{"pkg/out"}, &lf),
    };
    var pkg = memPackage(&mem);
    pkg.cells = &resolver;
    _ = try run(a, pkg, &.{ "**/*.c", "a.c", "[ab]*" }, &.{"sub/*/*"}, true);
    _ = try run(a, pkg, &.{"*.h"}, &.{"x"}, false);
    // A first token of each kind and a first range of each kind, each the allocation that may fail.
    _ = try run(a, pkg, &.{ "x*", "[!x]*", "[a-c]*", "[ab]*" }, &.{}, true);
    _ = try run(a, pkg, &.{"**a"}, &.{}, true);
    _ = try run(a, pkg, &.{"a/"}, &.{}, true);
    _ = try run(a, pkg, &.{"?*"}, &.{}, true);
    _ = try run(a, pkg, &.{"*"}, &.{"../*"}, true);
    var sf: tree.Failure = .{};
    _ = try glob.subPackages(a, pkg, &sf);
    try mem.addFile("pkg/\xff", "");
    _ = try run(a, pkg, &.{"*"}, &.{}, true);
}

test "glob: every allocation may fail, and fails glob() with OutOfMemory" {
    try kit.everyAllocationFails({}, globCalls);
}

test "glob: subPackages lists each directory below the package that holds a build file, not those below another one, sorted" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var mem = try tree.MemTree.init(a);
    for ([_][]const u8{
        "pkg/BUCK",       "pkg/a.c",             "pkg/z/BUCK",  "pkg/m/n/BUCK", "pkg/m/n/deep/BUCK", "pkg/m/plain.c", "pkg/b/BUCK.v2",
        "pkg/nested/BUCK", "pkg/out/BUCK", "other/BUCK",
    }) |p| try mem.addFile(p, "");
    var lf: labels.Failure = .{};
    const resolver: labels.Resolver = .{
        .root = "root",
        .cells = &.{ .{ .name = "inner", .path = "pkg/nested" }, .{ .name = "root", .path = "" } },
        .aliases = &.{},
        .ignore = try labels.glob.compile(a, &.{"pkg/out"}, &lf),
    };
    var pkg = memPackage(&mem);
    var f: tree.Failure = .{};
    // Without cells: every directory with a build file (`BUCK` or `BUCK.v2`) that is not below another one.
    const all = try glob.subPackages(a, pkg, &f);
    try t.expectEqualStrings("b m/n nested out z", try std.mem.join(a, " ", all));
    // With cells: the ignored path and the root of the nested cell are not entries of the listing, so are no subpackage.
    pkg.cells = &resolver;
    try t.expectEqualStrings("b m/n z", try std.mem.join(a, " ", try glob.subPackages(a, pkg, &f)));
    // glob() of the same package leaves the files of each subpackage out.
    try t.expectEqualStrings("a.c m/plain.c", try run(a, pkg, &.{"**/*.c"}, &.{}, true));
    // A package with none.
    pkg.dir = "other";
    try t.expectEqual(@as(usize, 0), (try glob.subPackages(a, pkg, &f)).len);
}
