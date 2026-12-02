//! graph_table_rows: the bytes of the four tables' rows and the parts the producer reads them from. Each value decodes to what was encoded; a
//! later writer's extra fields are ignored; another version byte, a tombstone and a value that ends inside a field are refused by name; the
//! keys are laid out as the document says. Labels and source files are told apart as Buck2 prints them, and a path in the checkout is a file
//! (its SHA-256), a directory or absent.
const std = @import("std");
const keys = @import("keys.zig");
const gt = @import("graph_tables.zig");
const fb = @import("from_buck2.zig");
const t = std.testing;

const target = gt.Target{ .label = "c//p:t", .kind = "zig_test", .deps = &.{ "c//p:a", "other//q:b" }, .srcs = &.{ "p/a.zig", "p/b.zig" } };
const file = gt.File{ .path = "p/a.zig", .owners = &.{ "c//p:t", "c//p:u" }, .language = "zig", .state = .file, .sha256 = @splat(0xab), .symbols = 300 };

test "graph_table_rows: values decode to what was encoded, and the bytes are the document's" {
    const tv = try gt.encodeTarget(t.allocator, target);
    defer t.allocator.free(tv);
    try t.expectEqualSlices(u8, "\x00\x06c//p:t\x08zig_test\x02\x06c//p:a\x0aother//q:b\x02\x07p/a.zig\x07p/b.zig", tv);
    const td = try gt.decodeTarget(t.allocator, tv);
    defer gt.freeTarget(t.allocator, td);
    try t.expectEqualStrings(target.label, td.label);
    try t.expectEqualStrings(target.kind, td.kind);
    try t.expectEqual(@as(usize, 2), td.deps.len);
    try t.expectEqualStrings("other//q:b", td.deps[1]);
    try t.expectEqualStrings("p/b.zig", td.srcs[1]);

    const ev = try gt.encodeEdge(t.allocator, "c//p:a");
    defer t.allocator.free(ev);
    try t.expectEqualSlices(u8, "\x00\x06c//p:a", ev);
    try t.expectEqualStrings("c//p:a", try gt.decodeEdge(ev));

    const fv = try gt.encodeFile(t.allocator, file);
    defer t.allocator.free(fv);
    try t.expectEqualSlices(u8, "\x00\x07p/a.zig\x02\x06c//p:t\x06c//p:u\x03zig\x00" ++ "\xab" ** 32 ++ "\xac\x02", fv);
    const fd = try gt.decodeFile(t.allocator, fv);
    defer t.allocator.free(fd.owners);
    try t.expectEqualStrings(file.path, fd.path);
    try t.expectEqualStrings("c//p:u", fd.owners[1]);
    try t.expectEqualStrings("zig", fd.language);
    try t.expectEqual(gt.FileState.file, fd.state);
    try t.expectEqualSlices(u8, &file.sha256, &fd.sha256);
    try t.expectEqual(@as(u64, 300), fd.symbols);
}

test "graph_table_rows: a later field is ignored; another version, a tombstone, a cut value and a bad state are refused" {
    const tv = try gt.encodeTarget(t.allocator, target);
    defer t.allocator.free(tv);
    const fv = try gt.encodeFile(t.allocator, file);
    defer t.allocator.free(fv);
    const ev = try gt.encodeEdge(t.allocator, "c//p:a");
    defer t.allocator.free(ev);

    // Bytes after the last field a reader knows: a field a later writer added.
    const tl = try std.mem.concat(t.allocator, u8, &.{ tv, "\x03new" });
    defer t.allocator.free(tl);
    const td = try gt.decodeTarget(t.allocator, tl);
    gt.freeTarget(t.allocator, td);
    const fl = try std.mem.concat(t.allocator, u8, &.{ fv, "\x01" });
    defer t.allocator.free(fl);
    const fd = try gt.decodeFile(t.allocator, fl);
    t.allocator.free(fd.owners);
    try t.expectEqualStrings("c//p:a", try gt.decodeEdge("\x00\x06c//p:a\x09"));

    for ([_][]const u8{ "\x01\x00", "\xff" }) |v| {
        try t.expectError(error.UnknownRowVersion, gt.decodeTarget(t.allocator, v));
        try t.expectError(error.UnknownRowVersion, gt.decodeEdge(v));
        try t.expectError(error.UnknownRowVersion, gt.decodeFile(t.allocator, v));
    }
    // Every cut of each value ends inside a field.
    for (0..tv.len) |n| try t.expectError(error.BadRow, gt.decodeTarget(t.allocator, tv[0..n]));
    for (0..ev.len) |n| try t.expectError(error.BadRow, gt.decodeEdge(ev[0..n]));
    for (0..fv.len) |n| try t.expectError(error.BadRow, gt.decodeFile(t.allocator, fv[0..n]));
    // A list longer than the bytes left is refused before it is allocated.
    try t.expectError(error.BadRow, gt.decodeTarget(t.allocator, "\x00\x00\x00\xff\x01"));
    // A file state this table does not define.
    const bad = try t.allocator.dupe(u8, fv);
    defer t.allocator.free(bad);
    bad[1 + 8 + 1 + 7 + 7 + 4] = 3;
    try t.expectError(error.BadRow, gt.decodeFile(t.allocator, bad));
}

test "graph_table_rows: keys are kind and h64s; a prefix's end is the prefix plus one" {
    const a = keys.h64("c//p:a");
    const b = keys.h64("c//p:b");
    const k = gt.edgeKey(gt.edge_dep, a, b);
    try t.expectEqual(@as(u8, 1), k[0]);
    try t.expectEqualSlices(u8, &a, k[1..9]);
    try t.expectEqualSlices(u8, &b, k[9..17]);
    try t.expectEqualSlices(u8, k[0..9], &gt.edgePrefix(gt.edge_dep, a));
    var buf: [4]u8 = undefined;
    try t.expectEqualSlices(u8, "\x01\x03", gt.prefixEnd(&buf, "\x01\x02").?);
    try t.expectEqualSlices(u8, "\x02", gt.prefixEnd(&buf, "\x01\xff").?);
    try t.expectEqual(@as(?[]const u8, null), gt.prefixEnd(&buf, "\xff\xff"));
    try t.expectEqual(@as(?[]const u8, null), gt.prefixEnd(&buf, ""));
}

test "graph_table_rows: the language of a path is its extension's" {
    for (gt.languages) |l| {
        var buf: [32]u8 = undefined;
        try t.expectEqualStrings(l[1], gt.language(try std.fmt.bufPrint(&buf, "d.x/f.{s}", .{l[0]})));
    }
    try t.expectEqualStrings("", gt.language("BUCK"));
    try t.expectEqualStrings("", gt.language("d.zig/README"));
    try t.expectEqualStrings("", gt.language("f.ZIG"));
    try t.expectEqualStrings("", gt.language("f.unknown"));
    try t.expectEqualStrings("", gt.language("f."));
}

test "graph_table_rows: labels and source files as Buck2 prints them" {
    const l = fb.parseLabel("c//p/q:t").?;
    try t.expectEqualStrings("c", l.cell);
    try t.expectEqualStrings("p/q", l.pkg);
    try t.expectEqualStrings("t", l.name);
    const root = fb.parseLabel("c//:t").?;
    try t.expectEqualStrings("", root.pkg);
    for ([_][]const u8{ "c", "c//p", "//p:t", "c//p:", "c/p:t" }) |s| try t.expectEqual(@as(?fb.Label, null), fb.parseLabel(s));

    const Src = struct { pkg: []const u8, s: []const u8, path: ?[]const u8 };
    for ([_]Src{
        .{ .pkg = "p", .s = "c//p/a.zig", .path = "p/a.zig" },
        .{ .pkg = "p", .s = "c//p/d/a.zig", .path = "p/d/a.zig" },
        .{ .pkg = "", .s = "c///VERSION", .path = "VERSION" },
        .{ .pkg = "p", .s = "c//p:a", .path = null }, // a label
        .{ .pkg = "p", .s = "c//p/q:a", .path = null }, // a label in a package below
        .{ .pkg = "p", .s = "c//p/...", .path = null }, // a pattern
        .{ .pkg = "p", .s = "c//p/d/...", .path = null },
        .{ .pkg = "p", .s = "c//p", .path = null }, // the package itself
        .{ .pkg = "p", .s = "c//p/", .path = null },
        .{ .pkg = "p", .s = "c//px/a.zig", .path = null }, // another package with the same start
        .{ .pkg = "p", .s = "d//p/a.zig", .path = null }, // another cell
        .{ .pkg = "p", .s = "c:p/a.zig", .path = null },
        .{ .pkg = "p", .s = "cc//p/a.zig", .path = null },
        .{ .pkg = "p", .s = "a.zig", .path = null },
    }) |c| {
        const got = fb.sourcePath("c", c.pkg, c.s);
        if (c.path) |p| try t.expectEqualStrings(p, got.?) else try t.expectEqual(@as(?[]const u8, null), got);
    }
}

test "graph_table_rows: a path of the checkout is a file with its digest, a directory, or absent" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(.{ .sub_path = "f.txt", .data = "abc" });
    try tmp.dir.makeDir("d");
    const f = try fb.hashPath(t.allocator, tmp.dir, "f.txt");
    try t.expectEqual(gt.FileState.file, f.state);
    var want: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash("abc", &want, .{});
    try t.expectEqualSlices(u8, &want, &f.sha256);
    // A file of many pages.
    const big = try t.allocator.alloc(u8, 200 * 1024);
    defer t.allocator.free(big);
    @memset(big, 'z');
    try tmp.dir.writeFile(.{ .sub_path = "big", .data = big });
    std.crypto.hash.sha2.Sha256.hash(big, &want, .{});
    try t.expectEqualSlices(u8, &want, &(try fb.hashPath(t.allocator, tmp.dir, "big")).sha256);

    const zero: [32]u8 = @splat(0);
    const d = try fb.hashPath(t.allocator, tmp.dir, "d");
    try t.expectEqual(gt.FileState.directory, d.state);
    try t.expectEqualSlices(u8, &zero, &d.sha256);
    for ([_][]const u8{ "missing", "f.txt/below" }) |p| {
        const a = try fb.hashPath(t.allocator, tmp.dir, p);
        try t.expectEqual(gt.FileState.absent, a.state);
        try t.expectEqualSlices(u8, &zero, &a.sha256);
    }
    // Any other failure is the caller's.
    try t.expectError(error.NameTooLong, fb.hashPath(t.allocator, tmp.dir, "n" ** 300));
}
