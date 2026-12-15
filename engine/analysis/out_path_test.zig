//! The paths of artifacts (out_path.zig): Buck2's check of a path, the parts of a path, where a call was written, and the path of an
//! output below the project's root.

const std = @import("std");
const labels = @import("labels");
const analysis = @import("analysis.zig");
const out_path = analysis.out_path;
const t = std.testing;

test "out_path: a path is refused with Buck2's words for a leading slash, a backslash, an empty part, and a `.` or `..` part" {
    for ([_][]const u8{ "", "a", "a/b.c", "a/.b", "a/b..", "...", "a/..b/c" }) |p| try t.expectEqual(@as(?[]const u8, null), out_path.refusal(p));
    const cases = [_][2][]const u8{
        .{ "/a", "expected a relative path but got an absolute path instead" },
        // The leading slash is named before a backslash, a backslash before any part.
        .{ "/a\\b", "expected a relative path but got an absolute path instead" },
        .{ "a\\b", "Relative path contains a backslash" },
        .{ "../a\\b", "Relative path contains a backslash" },
        .{ "a//b", "Relative path contains an empty path component" },
        .{ "a/", "Relative path contains an empty path component" },
        // Of the parts, the first from the left is named.
        .{ "a//..", "Relative path contains an empty path component" },
        .{ "../a//b", "expected a normalized path but got an un-normalized path instead" },
        .{ "..", "expected a normalized path but got an un-normalized path instead" },
        .{ ".", "expected a normalized path but got an un-normalized path instead" },
        .{ "a/./b", "expected a normalized path but got an un-normalized path instead" },
        .{ "a/b/..", "expected a normalized path but got an un-normalized path instead" },
    };
    for (cases) |c| try t.expectEqualStrings(c[1], out_path.refusal(c[0]).?);
}

test "out_path: the parts of a path: how many, joined, the first ones dropped, the last, and its extension" {
    try t.expectEqual(@as(usize, 0), out_path.parts(""));
    try t.expectEqual(@as(usize, 1), out_path.parts("a"));
    try t.expectEqual(@as(usize, 3), out_path.parts("a/b/c"));
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings("b", try out_path.join(a, "", "b"));
    try t.expectEqualStrings("a", try out_path.join(a, "a", ""));
    try t.expectEqualStrings("a/b", try out_path.join(a, "a", "b"));
    try t.expectEqualStrings("a/b/c", out_path.dropParts("a/b/c", 0));
    try t.expectEqualStrings("c", out_path.dropParts("a/b/c", 2));
    try t.expectEqualStrings("", out_path.dropParts("a/b/c", 3));
    try t.expectEqualStrings("", out_path.dropParts("a/b/c", 5));
    try t.expectEqual(@as(?[]const u8, null), out_path.fileName(""));
    try t.expectEqualStrings("a.c", out_path.fileName("a.c").?);
    try t.expectEqualStrings("c.d", out_path.fileName("a/b/c.d").?);
    // Buck2's `extension`: after the last `.`, not when the `.` is the name's first byte.
    const exts = [_]struct { []const u8, ?[]const u8 }{
        .{ "a", null },         .{ ".bashrc", null }, .{ "a.", "" },  .{ "a.b.c", "c" },
        .{ "..", "" },          .{ "a.tar.gz", "gz" }, .{ ".a.b", "b" },
    };
    for (exts) |e| {
        const got = out_path.extension(e[0]);
        if (e[1]) |want| try t.expectEqualStrings(want, got.?) else try t.expectEqual(@as(?[]const u8, null), got);
    }
}

test "out_path: paths are ordered part by part, and a directory is above the paths below it only" {
    var paths = [_][]const u8{ "a/b-c", "b", "a/b/d", "a/b", "a", "a/b/c" };
    std.mem.sort([]const u8, &paths, {}, out_path.lessThan);
    const want = [_][]const u8{ "a", "a/b", "a/b/c", "a/b/d", "a/b-c", "b" };
    for (want, paths) |w, p| try t.expectEqualStrings(w, p);
    try t.expect(!out_path.lessThan({}, "a/b", "a/b"));
    try t.expect(!out_path.lessThan({}, "a/c", "a/b/d"));
    try t.expect(out_path.above("a", "a/b"));
    try t.expect(out_path.above("a/b", "a/b/c/d"));
    try t.expect(!out_path.above("a", "a"));
    try t.expect(!out_path.above("a", "ab"));
    try t.expect(!out_path.above("a/b", "a"));
}

test "out_path: a call is written as Buck2 writes a file span, columns counted in characters" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src = "x = 1\n  f(a)\n  g(\n    b)\né = h(c)\n";
    try t.expectEqualStrings("root//p/d.bzl:2:3-7", try out_path.site(a, "root//p/d.bzl", src, 8, 12));
    try t.expectEqualStrings("root//p/d.bzl:3:3-4:7", try out_path.site(a, "root//p/d.bzl", src, 15, 24));
    try t.expectEqualStrings("root//p/d.bzl:1:1", try out_path.site(a, "root//p/d.bzl", src, 0, 0));
    // `é` is two bytes and one character.
    const h = std.mem.indexOf(u8, src, "h(c)").?;
    try t.expectEqualStrings("root//p/d.bzl:5:5-9", try out_path.site(a, "root//p/d.bzl", src, h, h + 4));
    try t.expectEqualStrings("root//p/d.bzl:6:1", try out_path.site(a, "root//p/d.bzl", src, src.len, src.len));
}

fn configured(name: []const u8, package: []const u8, cfg: labels.Configuration, exec: ?labels.Configuration) labels.ConfiguredLabel {
    return .{ .label = .{ .cell = "root", .package = package, .name = name }, .cfg = cfg, .exec = exec };
}

test "out_path: an output's path names the cell, the package, the target, its configuration and the declared name only" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const linux: labels.Configuration = .{ .name = "root//cfg:linux", .hash = "0123456789abcdef" };
    const exec: labels.Configuration = .{ .name = "root//cfg:exec", .hash = "fedcba9876543210" };
    try t.expectEqualStrings("out/root/pkg/sub/t__0123456789abcdef/dir/a.o", try out_path.output(a, configured("t", "pkg/sub", linux, null), "dir/a.o"));
    // The root package has no directory of its own; a toolchain's output directory names the execution configuration too.
    try t.expectEqualStrings("out/root/t__0123456789abcdef/a.o", try out_path.output(a, configured("t", "", linux, null), "a.o"));
    try t.expectEqualStrings("out/root/pkg/t__0123456789abcdef-fedcba9876543210/a.o", try out_path.output(a, configured("t", "pkg", linux, exec), "a.o"));
    try t.expectEqualStrings("out/root/pkg/t__0123456789abcdef", try out_path.output(a, configured("t", "pkg", linux, null), ""));
    // The sub-target is not part of it.
    var sub = configured("t", "pkg", linux, null);
    sub.label.sub = &.{"s"};
    try t.expectEqualStrings("out/root/pkg/t__0123456789abcdef/a.o", try out_path.output(a, sub, "a.o"));
    // A name's `=`, `/` and `\` would make the path hard to quote or make directories of the name.
    try t.expectEqualStrings("out/root/pkg/a_eqsb_b_sl_c_bs_d__0123456789abcdef/x", try out_path.output(a, configured("a=b/c\\d", "pkg", linux, null), "x"));
    // Two targets whose names differ only where one has `/` are two directories.
    const slash = try out_path.output(a, configured("a/b", "pkg", linux, null), "x");
    const nested = try out_path.output(a, configured("b", "pkg/a", linux, null), "x");
    try t.expect(!std.mem.eql(u8, slash, nested));
}

test "out_path: a built-in configuration, which has no hash, is written as the SHA-256 of its name" {
    var buf: [16]u8 = undefined;
    // The first 8 bytes of SHA-256("<unspecified>").
    var d: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash("<unspecified>", &d, .{});
    const want = std.fmt.bytesToHex(d[0..8].*, .lower);
    try t.expectEqualStrings(&want, out_path.configHash(&buf, .{ .name = "<unspecified>" }));
    var other: [16]u8 = undefined;
    try t.expect(!std.mem.eql(u8, &want, out_path.configHash(&other, .{ .name = "<unbound>" })));
    try t.expectEqualStrings("0123456789abcdef", out_path.configHash(&buf, .{ .name = "root//cfg:linux", .hash = "0123456789abcdef" }));
}

test "out_path: an output's path fails with OutOfMemory at each allocation it makes" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const owner = configured("a=b", "pkg", .{ .name = "root//cfg:linux", .hash = "0123456789abcdef" }, null);
    var made = false;
    var i: usize = 0;
    while (!made) : (i += 1) {
        var failing = t.FailingAllocator.init(arena.allocator(), .{ .fail_index = i });
        if (out_path.output(failing.allocator(), owner, "x")) |p| {
            try t.expectEqualStrings("out/root/pkg/a_eqsb_b__0123456789abcdef/x", p);
            made = true;
        } else |e| try t.expectEqual(error.OutOfMemory, e);
    }
    // It fails at the first allocation (the escaped name) and the second (the path), and makes the path at the third try.
    try t.expectEqual(3, i);
}
