//! The executor's `npm_unpack` (npm.zig): a tarball unpacked as npm unpacks it, each rule by the directory it gives, and each refusal by
//! its words, exactly. The tarballs are written by hand (kit_test.zig).
const std = @import("std");
const Allocator = std.mem.Allocator;
const executor = @import("executor.zig");
const kit = @import("kit_test.zig");
const t = std.testing;

/// The listing of the directory `tarball` unpacks to as `delta` at 1.0.0.
fn listing(a: Allocator, m: *kit.MemStore, tarball: []const u8) ![]const u8 {
    var failure: executor.Failure = .{};
    const act = try kit.unpackAction(a, m.store(), "delta", "1.0.0", tarball, "out/delta");
    return kit.dump(a, m.store(), kit.directoryOf(try kit.exec(a, m.store(), act, &failure)));
}

/// Unpacks `tarball` as `name` at `version`, which must be refused with `message`, and stores nothing but the tarball.
fn expectRefused(a: Allocator, name: []const u8, version: []const u8, tarball: []const u8, message: []const u8) !void {
    var m: kit.MemStore = .{ .a = a };
    var failure: executor.Failure = .{};
    const act = try kit.unpackAction(a, m.store(), name, version, tarball, "out/p");
    const before = m.objects.count();
    try t.expectError(error.NpmRefused, kit.exec(a, m.store(), act, &failure));
    try t.expectEqualStrings(message, failure.message);
    try t.expectEqualStrings("npm_unpack", failure.action);
    try t.expectEqual(before, m.objects.count());
}

fn delta(a: Allocator, entries: []const kit.TarEntry) ![]u8 {
    return kit.packageTar(a, "delta", "1.0.0", entries);
}

test "npm_unpack: the first name of every path is dropped, whatever it is, and the package's files are the output (defect: a tree rooted at package/ only)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: kit.MemStore = .{ .a = a };
    const tarball = try kit.tarGz(a, &.{
        .{ .path = "README", .data = "no directory above it" },
        .{ .path = "delta-1.0.0/", .kind = .dir },
        .{ .path = "delta-1.0.0/package.json", .data = try kit.pkgJson(a, "delta", "1.0.0") },
        .{ .path = "delta-1.0.0/lib/a.js", .data = "A" },
        .{ .path = "delta-1.0.0/./b.js", .data = "B" },
        .{ .path = "delta-1.0.0//c.js", .data = "C" },
        .{ .path = "delta-1.0.0/lib/package.json", .data = "{}" },
        .{ .path = "delta-1.0.0/.", .kind = .dir },
        .{ .path = "delta-1.0.0/empty/", .kind = .dir },
    });
    try t.expectEqualStrings(
        \\b.js 644 B
        \\c.js 644 C
        \\empty/ 755
        \\lib/ 755
        \\lib/a.js 644 A
        \\lib/package.json 644 {}
        \\package.json 644 {"name":"delta","version":"1.0.0"}
        \\
    , try listing(a, &m, tarball));
}

test "npm_unpack: a file's mode is 0644 with the executable bits of its header, and every directory is 0755 (defect: header modes kept as they are)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: kit.MemStore = .{ .a = a };
    const tarball = try delta(a, &.{
        .{ .path = "package/d/", .kind = .dir, .mode = 0o700 },
        .{ .path = "package/d/owner", .data = "1", .mode = 0o700 },
        .{ .path = "package/d/private", .data = "2", .mode = 0o600 },
        .{ .path = "package/d/exec", .data = "3", .mode = 0o755 },
        .{ .path = "package/d/plain", .data = "4", .mode = 0o644 },
        .{ .path = "package/d/group", .data = "5", .mode = 0o070 },
    });
    try t.expectEqualStrings(
        \\d/ 755
        \\d/exec 755 3
        \\d/group 654 5
        \\d/owner 744 1
        \\d/plain 644 4
        \\d/private 644 2
        \\package.json 644 {"name":"delta","version":"1.0.0"}
        \\
    , try listing(a, &m, tarball));
}

test "npm_unpack: symbolic links and hard links are dropped, and a long name is kept (defect: a link written into the package)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: kit.MemStore = .{ .a = a };
    const long = "package/" ++ "0123456789/" ** 12 ++ "leaf.js";
    const tarball = try delta(a, &.{
        .{ .path = "package/soft", .kind = .symlink, .link = "package.json" },
        .{ .path = "package/hard", .kind = .hardlink, .link = "package/package.json" },
        .{ .path = long, .data = "L" },
        .{ .path = "package/last.js", .data = "after the links" },
    });
    const want = "0123456789/" ** 12 ++ "leaf.js";
    const lines = try listing(a, &m, tarball);
    try t.expect(std.mem.indexOf(u8, lines, "soft") == null);
    try t.expect(std.mem.indexOf(u8, lines, "hard") == null);
    try t.expect(std.mem.indexOf(u8, lines, want ++ " 644 L\n") != null);
    try t.expect(std.mem.indexOf(u8, lines, "last.js 644 after the links\n") != null);
}

test "npm_unpack: a later file at a path replaces the earlier one (defect: the first file kept)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: kit.MemStore = .{ .a = a };
    const tarball = try delta(a, &.{
        .{ .path = "package/x.js", .data = "first", .mode = 0o755 },
        .{ .path = "package/x.js", .data = "second" },
    });
    try t.expectEqualStrings(
        \\package.json 644 {"name":"delta","version":"1.0.0"}
        \\x.js 644 second
        \\
    , try listing(a, &m, tarball));
}

test "npm_unpack: the same action again is a hit and stores nothing (defect: a tarball unpacked at every build)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: kit.MemStore = .{ .a = a };
    var failure: executor.Failure = .{};
    const act = try kit.unpackAction(a, m.store(), "delta", "1.0.0", try delta(a, &.{.{ .path = "package/i.js", .data = "I" }}), "out/delta");
    const first = try kit.exec(a, m.store(), act, &failure);
    const stored = m.objects.count();
    const second = try kit.exec(a, m.store(), act, &failure);
    try t.expect(first == .ran and second == .hit);
    try t.expectEqual(stored, m.objects.count());
    try t.expectEqualSlices(u8, &kit.directoryOf(first), &second.hit.outputs[0].what.directory);
}

test "npm_unpack: an absolute path and a path that climbs are refused by their words (defect: a file written outside the package)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try expectRefused(a, "delta", "1.0.0", try delta(a, &.{.{ .path = "/etc/x", .data = "x" }}), "delta@1.0.0: the tarball holds the absolute path `/etc/x`");
    try expectRefused(a, "delta", "1.0.0", try delta(a, &.{.{ .path = "package/lib/../../x", .data = "x" }}), "delta@1.0.0: the tarball holds the path `package/lib/../../x`, which climbs out of the package");
    try expectRefused(a, "delta", "1.0.0", try delta(a, &.{.{ .path = "package/..", .kind = .symlink, .link = "x" }}), "delta@1.0.0: the tarball holds the path `package/..`, which climbs out of the package");
}

test "npm_unpack: a path that is a file and a directory is refused by its words, whichever entry comes first (defect: a file replaced by a directory)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const words = "delta@1.0.0: the tarball holds `a` as a file and as a directory";
    try expectRefused(a, "delta", "1.0.0", try delta(a, &.{ .{ .path = "package/a", .data = "x" }, .{ .path = "package/a/b", .data = "y" } }), words);
    try expectRefused(a, "delta", "1.0.0", try delta(a, &.{ .{ .path = "package/a", .data = "x" }, .{ .path = "package/a/", .kind = .dir } }), words);
    try expectRefused(a, "delta", "1.0.0", try delta(a, &.{ .{ .path = "package/a/", .kind = .dir }, .{ .path = "package/a", .data = "x" } }), words);
    try expectRefused(a, "delta", "1.0.0", try delta(a, &.{ .{ .path = "package/z/a", .data = "x" }, .{ .path = "package/z/a/b", .data = "y" } }), "delta@1.0.0: the tarball holds `z/a` as a file and as a directory");
}

test "npm_unpack: bytes that are not a gzip tar are refused by the decompressor's or the reader's error (defect: a damaged tarball unpacked as far as it reads)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try expectRefused(a, "delta", "1.0.0", "this is not gzip", "delta@1.0.0: the tarball is not a gzip stream: BadGzipHeader");
    try expectRefused(a, "delta", "1.0.0", try kit.gzipStored(a, "x" ** 600), "delta@1.0.0: the tarball is not a tar archive: TarHeader");
    try expectRefused(a, "delta", "1.0.0", try kit.gzipStored(a, "short"), "delta@1.0.0: the tarball is not a tar archive: UnexpectedEndOfStream");
    try expectRefused(a, "delta", "1.0.0", try delta(a, &.{.{ .path = "package/big", .kind = .cut }}), "delta@1.0.0: the tarball is not a tar archive: EndOfStream");
}

test "npm_unpack: a tarball whose input is not a file is refused, and so is an action without its one input (defect: a directory read as bytes)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: kit.MemStore = .{ .a = a };
    var failure: executor.Failure = .{};
    var act = try kit.unpackAction(a, m.store(), "delta", "1.0.0", "x", "out/p");
    const empty = try kit.putFolder(m.store(), try kit.folder(a, 0o755, &.{}));
    for ([_]executor.Input.What{ .{ .directory = empty }, .{ .symlink = "elsewhere" } }) |what| {
        act.inputs = try a.dupe(executor.Input, &.{.{ .path = "dl/delta.tgz", .mode = 0o755, .what = what }});
        try t.expectError(error.NpmRefused, kit.exec(a, m.store(), act, &failure));
        try t.expectEqualStrings("delta@1.0.0: the tarball is not a file", failure.message);
    }
    act.inputs = &.{};
    act.record.inputs = &.{};
    try t.expectError(error.InputsMismatch, kit.exec(a, m.store(), act, &failure));
}

test "npm_unpack: a tarball the store lost is InputMissing at the input's path (defect: an empty package unpacked from a lost tarball)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: kit.MemStore = .{ .a = a };
    var failure: executor.Failure = .{};
    const act = try kit.unpackAction(a, m.store(), "delta", "1.0.0", try delta(a, &.{}), "out/p");
    m.lose_from = 0;
    m.lose_prefix = "cas/l/";
    try t.expectError(error.InputMissing, kit.exec(a, m.store(), act, &failure));
    try t.expectEqualStrings("dl/delta.tgz", failure.path);
}

test "npm_unpack: a package.json that is missing, or not an object with a string name and version, is refused by its words (defect: a package of no identity)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const none = "delta@1.0.0: the tarball has no package.json";
    try expectRefused(a, "delta", "1.0.0", try kit.tarGz(a, &.{.{ .path = "package/a.js", .data = "A" }}), none);
    try expectRefused(a, "delta", "1.0.0", try kit.tarGz(a, &.{.{ .path = "package/package.json/", .kind = .dir }}), none);
    try expectRefused(a, "delta", "1.0.0", try kit.tarGz(a, &.{.{ .path = "package/lib/package.json", .data = try kit.pkgJson(a, "delta", "1.0.0") }}), none);
    const shape = "delta@1.0.0: the tarball's package.json is not a JSON object with a string name and version";
    for ([_][]const u8{ "{bad", "[]", "{\"version\":\"1.0.0\"}", "{\"name\":\"delta\"}", "{\"name\":1,\"version\":\"1.0.0\"}", "{\"name\":\"delta\",\"version\":1}" }) |json| {
        try expectRefused(a, "delta", "1.0.0", try kit.tarGz(a, &.{.{ .path = "package/package.json", .data = json }}), shape);
    }
}

test "npm_unpack: a package.json that names another package or version is refused, saying which (defect: the wrong tarball accepted)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try expectRefused(a, "delta", "1.0.0", try kit.packageTar(a, "gamma", "1.0.0", &.{}), "delta@1.0.0: the tarball's package.json names gamma@1.0.0");
    try expectRefused(a, "delta", "1.0.0", try kit.packageTar(a, "delta", "2.0.0", &.{}), "delta@1.0.0: the tarball's package.json names delta@2.0.0");
}

test "npm_unpack: a directory output where the action declared a file is refused (defect: a file output holding a tree)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: kit.MemStore = .{ .a = a };
    var failure: executor.Failure = .{};
    var act = try kit.unpackAction(a, m.store(), "delta", "1.0.0", try delta(a, &.{}), "out/p");
    act.record.outputs = &.{kit.out("out/p", .file)};
    try t.expectError(error.OutputWrongKind, kit.exec(a, m.store(), act, &failure));
    try t.expectEqualStrings("out/p", failure.path);
}

test "npm_unpack: an unpack or a tree with not one output is refused before anything is read (defect: a second output left unmade)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: kit.MemStore = .{ .a = a };
    var failure: executor.Failure = .{};
    var act = try kit.unpackAction(a, m.store(), "delta", "1.0.0", try delta(a, &.{}), "out/p");
    act.record.outputs = &.{ kit.out("out/p", .directory), kit.out("out/q", .directory) };
    try t.expectError(error.OutputsMismatch, kit.exec(a, m.store(), act, &failure));
    var tree = try kit.treeAction(a, &.{}, &.{});
    tree.record.outputs = &.{};
    try t.expectError(error.OutputsMismatch, kit.exec(a, m.store(), tree, &failure));
}

test "npm_unpack: the same files unpacked at two names give one directory, whatever the top name (defect: the top name in the digest)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: kit.MemStore = .{ .a = a };
    const json = try kit.pkgJson(a, "delta", "1.0.0");
    const one = try listing(a, &m, try kit.tarGz(a, &.{.{ .path = "package/package.json", .data = json }}));
    const two = try listing(a, &m, try kit.tarGz(a, &.{.{ .path = "delta-1.0.0/package.json", .data = json }}));
    try t.expectEqualStrings(one, two);
}
