//! The executor's `npm_tree` (npm.zig): the node_modules tree laid out from unpacked directories, by the listing of what it gives, and
//! each refusal by its words, exactly. The unpacked directories are the outputs of `npm_unpack` runs in the same store (kit_test.zig).
const std = @import("std");
const Allocator = std.mem.Allocator;
const record = @import("actions").record;
const executor = @import("executor.zig");
const kit = @import("kit_test.zig");
const t = std.testing;

const Pkg = record.NpmPackage;
const bin_js: kit.TarEntry = .{ .path = "package/bin/x.js", .data = "#!x", .mode = 0o644 };

fn pair(k: []const u8, v: []const u8) record.Pair {
    return .{ .key = k, .value = v };
}

/// The listing of the tree of `packages` over `inputs`, run in `m`.
fn listing(a: Allocator, m: *kit.MemStore, packages: []const Pkg, inputs: []const executor.Input) ![]const u8 {
    var failure: executor.Failure = .{};
    return kit.dump(a, m.store(), kit.directoryOf(try kit.exec(a, m.store(), try kit.treeAction(a, packages, inputs), &failure)));
}

/// The tree of `packages` over `inputs` must be refused with `message`.
fn expectRefused(a: Allocator, m: *kit.MemStore, packages: []const Pkg, inputs: []const executor.Input, message: []const u8) !void {
    var failure: executor.Failure = .{};
    try t.expectError(error.NpmRefused, kit.exec(a, m.store(), try kit.treeAction(a, packages, inputs), &failure));
    try t.expectEqualStrings(message, failure.message);
    try t.expectEqualStrings("npm_tree", failure.action);
}

test "npm_tree: a package nested below another is placed inside it, in either order of the record (defect: the nested package lost or the ancestor replacing it)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: kit.MemStore = .{ .a = a };
    const inputs = [_]executor.Input{
        try kit.unpacked(a, m.store(), "a", "1.0.0", &.{}),
        try kit.unpacked(a, m.store(), "b", "1.0.0", &.{}),
        try kit.unpacked(a, m.store(), "@scope/eta", "1.0.0", &.{}),
    };
    const want =
        \\node_modules/ 755
        \\node_modules/@scope/ 755
        \\node_modules/@scope/eta/ 755
        \\node_modules/@scope/eta/package.json 644 {"name":"@scope/eta","version":"1.0.0"}
        \\node_modules/a/ 755
        \\node_modules/a/node_modules/ 755
        \\node_modules/a/node_modules/b/ 755
        \\node_modules/a/node_modules/b/package.json 644 {"name":"b","version":"1.0.0"}
        \\node_modules/a/package.json 644 {"name":"a","version":"1.0.0"}
        \\
    ;
    try t.expectEqualStrings(want, try listing(a, &m, &.{
        .{ .path = "node_modules/a", .input = 0 },
        .{ .path = "node_modules/a/node_modules/b", .input = 1 },
        .{ .path = "node_modules/@scope/eta", .input = 2 },
    }, &inputs));
    try t.expectEqualStrings(want, try listing(a, &m, &.{
        .{ .path = "node_modules/@scope/eta", .input = 2 },
        .{ .path = "node_modules/a/node_modules/b", .input = 1 },
        .{ .path = "node_modules/a", .input = 0 },
    }, &inputs));
}

test "npm_tree: a package nothing is placed in keeps the digest of its unpacked directory, and only the changed directories are new objects (defect: every package's folder records made again)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: kit.MemStore = .{ .a = a };
    const inputs = [_]executor.Input{
        try kit.unpacked(a, m.store(), "a", "1.0.0", &.{.{ .path = "package/lib/l.js", .data = "L" }}),
        try kit.unpacked(a, m.store(), "b", "1.0.0", &.{}),
        try kit.unpacked(a, m.store(), "c", "1.0.0", &.{}),
    };
    var failure: executor.Failure = .{};
    const before = m.objects.count();
    const plain = try kit.exec(a, m.store(), try kit.treeAction(a, &.{
        .{ .path = "node_modules/a", .input = 0 },
        .{ .path = "node_modules/c", .input = 2 },
    }, &inputs), &failure);
    const root = kit.directoryOf(plain);
    try t.expectEqualSlices(u8, &inputs[0].what.directory, &try kit.digestAt(a, m.store(), root, "node_modules/a"));
    try t.expectEqualSlices(u8, &inputs[2].what.directory, &try kit.digestAt(a, m.store(), root, "node_modules/c"));
    // The root, node_modules, and the action's record.
    try t.expectEqual(before + 3, m.objects.count());

    const nested = try kit.exec(a, m.store(), try kit.treeAction(a, &.{
        .{ .path = "node_modules/a", .input = 0 },
        .{ .path = "node_modules/c", .input = 2 },
        .{ .path = "node_modules/a/node_modules/b", .input = 1 },
    }, &inputs), &failure);
    const changed = kit.directoryOf(nested);
    try t.expect(!std.mem.eql(u8, &inputs[0].what.directory, &try kit.digestAt(a, m.store(), changed, "node_modules/a")));
    try t.expectEqualSlices(u8, &inputs[2].what.directory, &try kit.digestAt(a, m.store(), changed, "node_modules/c"));
    // Its lib directory is the digest it had.
    try t.expectEqualSlices(
        u8,
        &try kit.digestAt(a, m.store(), root, "node_modules/a/lib"),
        &try kit.digestAt(a, m.store(), changed, "node_modules/a/lib"),
    );
}

test "npm_tree: each bin is a link in the .bin of its node_modules, scoped, nested and bundled ones too, and its file is mode 0755 (defect: a bin link to the wrong depth or a bin not executable)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: kit.MemStore = .{ .a = a };
    const inputs = [_]executor.Input{
        try kit.unpacked(a, m.store(), "a", "1.0.0", &.{
            bin_js,
            .{ .path = "package/node_modules/k/package.json", .data = "{}" },
            .{ .path = "package/node_modules/k/cli.js", .data = "K" },
        }),
        try kit.unpacked(a, m.store(), "b", "1.0.0", &.{bin_js}),
        try kit.unpacked(a, m.store(), "@scope/eta", "1.0.0", &.{bin_js}),
    };
    try t.expectEqualStrings(
        \\node_modules/ 755
        \\node_modules/.bin/ 755
        \\node_modules/.bin/a -> ../a/bin/x.js
        \\node_modules/.bin/eta -> ../@scope/eta/bin/x.js
        \\node_modules/@scope/ 755
        \\node_modules/@scope/eta/ 755
        \\node_modules/@scope/eta/bin/ 755
        \\node_modules/@scope/eta/bin/x.js 755 #!x
        \\node_modules/@scope/eta/package.json 644 {"name":"@scope/eta","version":"1.0.0"}
        \\node_modules/a/ 755
        \\node_modules/a/bin/ 755
        \\node_modules/a/bin/x.js 755 #!x
        \\node_modules/a/node_modules/ 755
        \\node_modules/a/node_modules/.bin/ 755
        \\node_modules/a/node_modules/.bin/b -> ../b/bin/x.js
        \\node_modules/a/node_modules/.bin/bb -> ../b/bin/x.js
        \\node_modules/a/node_modules/.bin/k -> ../k/cli.js
        \\node_modules/a/node_modules/b/ 755
        \\node_modules/a/node_modules/b/bin/ 755
        \\node_modules/a/node_modules/b/bin/x.js 755 #!x
        \\node_modules/a/node_modules/b/package.json 644 {"name":"b","version":"1.0.0"}
        \\node_modules/a/node_modules/k/ 755
        \\node_modules/a/node_modules/k/cli.js 755 K
        \\node_modules/a/node_modules/k/package.json 644 {}
        \\node_modules/a/package.json 644 {"name":"a","version":"1.0.0"}
        \\
    , try listing(a, &m, &.{
        .{ .path = "node_modules/a", .input = 0, .bin = &.{pair("a", "bin/x.js")} },
        .{ .path = "node_modules/a/node_modules/b", .input = 1, .bin = &.{ pair("b", "bin/x.js"), pair("bb", "bin/x.js") } },
        .{ .path = "node_modules/a/node_modules/k", .input = null, .bin = &.{pair("k", "cli.js")} },
        .{ .path = "node_modules/@scope/eta", .input = 2, .bin = &.{pair("eta", "bin/x.js")} },
    }, &inputs));
}

test "npm_tree: of two bins of one name the first package's is linked, and the other's file is still mode 0755 (defect: the later package's link replacing the first)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: kit.MemStore = .{ .a = a };
    const inputs = [_]executor.Input{
        try kit.unpacked(a, m.store(), "a", "1.0.0", &.{bin_js}),
        try kit.unpacked(a, m.store(), "c", "1.0.0", &.{bin_js}),
    };
    try t.expectEqualStrings(
        \\node_modules/ 755
        \\node_modules/.bin/ 755
        \\node_modules/.bin/other -> ../c/bin/x.js
        \\node_modules/.bin/tool -> ../a/bin/x.js
        \\node_modules/a/ 755
        \\node_modules/a/bin/ 755
        \\node_modules/a/bin/x.js 755 #!x
        \\node_modules/a/package.json 644 {"name":"a","version":"1.0.0"}
        \\node_modules/c/ 755
        \\node_modules/c/bin/ 755
        \\node_modules/c/bin/x.js 755 #!x
        \\node_modules/c/package.json 644 {"name":"c","version":"1.0.0"}
        \\
    , try listing(a, &m, &.{
        .{ .path = "node_modules/a", .input = 0, .bin = &.{pair("tool", "bin/x.js")} },
        .{ .path = "node_modules/c", .input = 1, .bin = &.{ pair("tool", "bin/x.js"), pair("other", "bin/x.js") } },
    }, &inputs));
}

test "npm_tree: a bin whose file is missing, is a directory, or is below a file makes no link, no .bin and no change (defect: a link to nothing)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: kit.MemStore = .{ .a = a };
    const inputs = [_]executor.Input{
        try kit.unpacked(a, m.store(), "a", "1.0.0", &.{
            .{ .path = "package/dir/", .kind = .dir },
            .{ .path = "package/file", .data = "F" },
        }),
    };
    try t.expectEqualStrings(
        \\node_modules/ 755
        \\node_modules/a/ 755
        \\node_modules/a/dir/ 755
        \\node_modules/a/file 644 F
        \\node_modules/a/package.json 644 {"name":"a","version":"1.0.0"}
        \\
    , try listing(a, &m, &.{.{ .path = "node_modules/a", .input = 0, .bin = &.{
        pair("missing", "none.js"),
        pair("dir", "dir"),
        pair("nodir", "absent/x.js"),
        pair("under", "file/x.js"),
    } }}, &inputs));
}

test "npm_tree: a bundled package without the package.json its tarball should hold is refused by its words (defect: a bundled package that is not there)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: kit.MemStore = .{ .a = a };
    const inputs = [_]executor.Input{
        try kit.unpacked(a, m.store(), "a", "1.0.0", &.{.{ .path = "package/node_modules/dir/package.json/", .kind = .dir }}),
    };
    try expectRefused(a, &m, &.{
        .{ .path = "node_modules/a", .input = 0 },
        .{ .path = "node_modules/a/node_modules/k", .input = null },
    }, &inputs, "npm_tree: `node_modules/a/node_modules/k` is bundled, and the tarball of the package it is below has no `node_modules/a/node_modules/k/package.json`");
    try expectRefused(a, &m, &.{
        .{ .path = "node_modules/a", .input = 0 },
        .{ .path = "node_modules/a/node_modules/dir", .input = null },
    }, &inputs, "npm_tree: `node_modules/a/node_modules/dir` is bundled, and the tarball of the package it is below has no `node_modules/a/node_modules/dir/package.json`");
    try expectRefused(a, &m, &.{.{ .path = "node_modules/zz", .input = null }}, &.{}, "npm_tree: `node_modules/zz` is bundled, and the tarball of the package it is below has no `node_modules/zz/package.json`");
}

test "npm_tree: a package placed where a tarball above it holds a directory, a file or a link is refused by its words (defect: a package silently merged into another's files)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: kit.MemStore = .{ .a = a };
    const link = try kit.putFolder(m.store(), try kit.folder(a, 0o755, &.{.{ .symlink = .{ .name = "node_modules", .target = "elsewhere" } }}));
    const inputs = [_]executor.Input{
        try kit.unpacked(a, m.store(), "a", "1.0.0", &.{.{ .path = "package/node_modules/b/x.js", .data = "X" }}),
        try kit.unpacked(a, m.store(), "b", "1.0.0", &.{}),
        try kit.unpacked(a, m.store(), "f", "1.0.0", &.{.{ .path = "package/node_modules", .data = "a file" }}),
        .{ .path = "out/l", .mode = 0o755, .what = .{ .directory = link } },
    };
    const words = "npm_tree: the package at `node_modules/{s}/node_modules/b` meets what the tarball of a package above it holds there";
    try expectRefused(a, &m, &.{
        .{ .path = "node_modules/a", .input = 0 },
        .{ .path = "node_modules/a/node_modules/b", .input = 1 },
    }, &inputs, try std.fmt.allocPrint(a, words, .{"a"}));
    try expectRefused(a, &m, &.{
        .{ .path = "node_modules/f", .input = 2 },
        .{ .path = "node_modules/f/node_modules/b", .input = 1 },
    }, &inputs, try std.fmt.allocPrint(a, words, .{"f"}));
    try expectRefused(a, &m, &.{
        .{ .path = "node_modules/l", .input = 3 },
        .{ .path = "node_modules/l/node_modules/b", .input = 1 },
    }, &inputs, try std.fmt.allocPrint(a, words, .{"l"}));
    // The same path twice is a collision too.
    try expectRefused(a, &m, &.{
        .{ .path = "node_modules/b", .input = 1 },
        .{ .path = "node_modules/b", .input = 1 },
    }, &inputs, "npm_tree: the package at `node_modules/b` meets what the tarball of a package above it holds there");
}

test "npm_tree: a package whose input is not a directory is refused by its words (defect: a file placed as a package)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: kit.MemStore = .{ .a = a };
    const inputs = [_]executor.Input{try kit.fileInput(m.store(), "out/f", 0o644, "bytes")};
    try expectRefused(a, &m, &.{.{ .path = "node_modules/a", .input = 0 }}, &inputs, "npm_tree: the package at `node_modules/a` is not a directory");
}

test "npm_tree: an unpacked directory the store lost under a nested package is InputMissing at the path being expanded (defect: a tree built over a lost folder record)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var expanded = false;
    var n: usize = 0;
    while (true) : (n += 1) {
        var m: kit.MemStore = .{ .a = a };
        const inputs = [_]executor.Input{
            try kit.unpacked(a, m.store(), "a", "1.0.0", &.{}),
            try kit.unpacked(a, m.store(), "b", "1.0.0", &.{}),
        };
        m.calls = 0;
        m.lose_from = n;
        m.lose_prefix = "trees/";
        var failure: executor.Failure = .{};
        const act = try kit.treeAction(a, &.{
            .{ .path = "node_modules/a", .input = 0 },
            .{ .path = "node_modules/a/node_modules/b", .input = 1 },
        }, &inputs);
        _ = kit.exec(a, m.store(), act, &failure) catch |e| {
            try t.expectEqual(error.InputMissing, e);
            if (std.mem.eql(u8, failure.path, "node_modules/a")) expanded = true;
            continue;
        };
        break;
    }
    try t.expect(expanded);
}

test "npm_tree: a path or a bin that is not below the tree, or a bin outside a node_modules, is refused by the package's path (defect: a name that climbs out of the tree)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: kit.MemStore = .{ .a = a };
    const inputs = [_]executor.Input{try kit.unpacked(a, m.store(), "a", "1.0.0", &.{bin_js})};
    var failure: executor.Failure = .{};
    const cases = [_]struct { packages: []const Pkg, path: []const u8 }{
        .{ .packages = &.{.{ .path = "node_modules//a", .input = 0 }}, .path = "node_modules//a" },
        .{ .packages = &.{.{ .path = "node_modules/a", .input = 0, .bin = &.{pair("a/b", "bin/x.js")} }}, .path = "node_modules/a" },
        .{ .packages = &.{.{ .path = "node_modules/a", .input = 0, .bin = &.{pair("a", "../x.js")} }}, .path = "node_modules/a" },
        .{ .packages = &.{.{ .path = "tool", .input = 0, .bin = &.{pair("a", "bin/x.js")} }}, .path = "tool" },
        .{ .packages = &.{.{ .path = "node_modules", .input = 0, .bin = &.{pair("a", "bin/x.js")} }}, .path = "node_modules" },
    };
    for (cases) |c| {
        try t.expectError(error.BadOutputEntry, kit.exec(a, m.store(), try kit.treeAction(a, c.packages, &inputs), &failure));
        try t.expectEqualStrings(c.path, failure.path);
    }
    // Outside any node_modules a package without bins is placed, as it is.
    try t.expectEqualStrings(
        \\tool/ 755
        \\tool/bin/ 755
        \\tool/bin/x.js 644 #!x
        \\tool/package.json 644 {"name":"a","version":"1.0.0"}
        \\
    , try listing(a, &m, &.{.{ .path = "tool", .input = 0 }}, &inputs));
}

test "npm_tree: a .bin that a tarball made a file gets no link and no error (defect: a link written over a file)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: kit.MemStore = .{ .a = a };
    const inputs = [_]executor.Input{
        try kit.unpacked(a, m.store(), "a", "1.0.0", &.{.{ .path = "package/node_modules/.bin", .data = "a file" }}),
        try kit.unpacked(a, m.store(), "b", "1.0.0", &.{bin_js}),
    };
    try t.expectEqualStrings(
        \\node_modules/ 755
        \\node_modules/a/ 755
        \\node_modules/a/node_modules/ 755
        \\node_modules/a/node_modules/.bin 644 a file
        \\node_modules/a/node_modules/b/ 755
        \\node_modules/a/node_modules/b/bin/ 755
        \\node_modules/a/node_modules/b/bin/x.js 755 #!x
        \\node_modules/a/node_modules/b/package.json 644 {"name":"b","version":"1.0.0"}
        \\node_modules/a/package.json 644 {"name":"a","version":"1.0.0"}
        \\
    , try listing(a, &m, &.{
        .{ .path = "node_modules/a", .input = 0 },
        .{ .path = "node_modules/a/node_modules/b", .input = 1, .bin = &.{pair("b", "bin/x.js")} },
    }, &inputs));
}

test "npm_tree: no packages is an empty directory, and the same action again is a hit (defect: a tree laid out again at every build)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: kit.MemStore = .{ .a = a };
    var failure: executor.Failure = .{};
    const act = try kit.treeAction(a, &.{}, &.{});
    const first = try kit.exec(a, m.store(), act, &failure);
    const stored = m.objects.count();
    const second = try kit.exec(a, m.store(), act, &failure);
    try t.expect(first == .ran and second == .hit);
    try t.expectEqual(stored, m.objects.count());
    try t.expectEqualStrings("", try kit.dump(a, m.store(), kit.directoryOf(first)));
}

/// The listing of the tree of `packages` and `links` over `inputs`, run in `m`.
fn linkedListing(a: Allocator, m: *kit.MemStore, packages: []const Pkg, links: []const record.NpmLink, inputs: []const executor.Input) ![]const u8 {
    var failure: executor.Failure = .{};
    return kit.dump(a, m.store(), kit.directoryOf(try kit.exec(a, m.store(), try kit.linkedTreeAction(a, packages, links, inputs), &failure)));
}

test "npm_tree: each link to a workspace member is a symlink whose text is the member's directory relative to the link's, as npm writes it, scoped, below a member, to the root, and inside a package's node_modules (defect: a link to the wrong depth, or not a link)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: kit.MemStore = .{ .a = a };
    const inputs = [_]executor.Input{
        try kit.unpacked(a, m.store(), "a", "1.0.0", &.{}),
        try kit.unpacked(a, m.store(), "b", "1.0.0", &.{bin_js}),
    };
    try t.expectEqualStrings(
        \\node_modules/ 755
        \\node_modules/.bin/ 755
        \\node_modules/.bin/b -> ../b/bin/x.js
        \\node_modules/@s/ 755
        \\node_modules/@s/two -> ../../packages/two
        \\node_modules/a/ 755
        \\node_modules/a/node_modules/ 755
        \\node_modules/a/node_modules/here -> .
        \\node_modules/a/package.json 644 {"name":"a","version":"1.0.0"}
        \\node_modules/b/ 755
        \\node_modules/b/bin/ 755
        \\node_modules/b/bin/x.js 755 #!x
        \\node_modules/b/package.json 644 {"name":"b","version":"1.0.0"}
        \\node_modules/one -> ../packages/one
        \\node_modules/self -> ..
        \\packages/ 755
        \\packages/one/ 755
        \\packages/one/node_modules/ 755
        \\packages/one/node_modules/.bin/ 755
        \\packages/one/node_modules/.bin/b -> ../b/bin/x.js
        \\packages/one/node_modules/b/ 755
        \\packages/one/node_modules/b/bin/ 755
        \\packages/one/node_modules/b/bin/x.js 755 #!x
        \\packages/one/node_modules/b/package.json 644 {"name":"b","version":"1.0.0"}
        \\packages/one/node_modules/two -> ../../two
        \\
    , try linkedListing(a, &m, &.{
        .{ .path = "node_modules/a", .input = 0 },
        .{ .path = "node_modules/b", .input = 1, .bin = &.{pair("b", "bin/x.js")} },
        .{ .path = "packages/one/node_modules/b", .input = 1, .bin = &.{pair("b", "bin/x.js")} },
    }, &.{
        .{ .path = "node_modules/one", .target = "packages/one" },
        .{ .path = "node_modules/@s/two", .target = "packages/two" },
        .{ .path = "packages/one/node_modules/two", .target = "packages/two" },
        .{ .path = "node_modules/self", .target = "" },
        .{ .path = "node_modules/a/node_modules/here", .target = "node_modules/a/node_modules" },
    }, &inputs));
}

test "npm_tree: a link where a package is, above a package, or below a file a tarball holds is refused by its words (defect: a link written over a package's files)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: kit.MemStore = .{ .a = a };
    const inputs = [_]executor.Input{
        try kit.unpacked(a, m.store(), "a", "1.0.0", &.{}),
        try kit.unpacked(a, m.store(), "f", "1.0.0", &.{.{ .path = "package/node_modules", .data = "a file" }}),
    };
    const cases = [_]struct { packages: []const Pkg, link: []const u8 }{
        .{ .packages = &.{.{ .path = "node_modules/m", .input = 0 }}, .link = "node_modules/m" },
        .{ .packages = &.{.{ .path = "node_modules/m/node_modules/a", .input = 0 }}, .link = "node_modules/m" },
        .{ .packages = &.{.{ .path = "node_modules/f", .input = 1 }}, .link = "node_modules/f/node_modules/m" },
    };
    for (cases) |c| {
        var failure: executor.Failure = .{};
        const act = try kit.linkedTreeAction(a, c.packages, &.{.{ .path = c.link, .target = "packages/m" }}, &inputs);
        try t.expectError(error.NpmRefused, kit.exec(a, m.store(), act, &failure));
        try t.expectEqualStrings(try std.fmt.allocPrint(a, "npm_tree: the link at `{s}` meets a package of the tree there", .{c.link}), failure.message);
    }
    // Two links at one path.
    var failure: executor.Failure = .{};
    const twice = try kit.linkedTreeAction(a, &.{}, &.{ .{ .path = "node_modules/m", .target = "m" }, .{ .path = "node_modules/m", .target = "n" } }, &.{});
    try t.expectError(error.NpmRefused, kit.exec(a, m.store(), twice, &failure));
    try t.expectEqualStrings("npm_tree: the link at `node_modules/m` meets a package of the tree there", failure.message);
}

test "npm_tree: a link whose path is not below the tree, or whose directory is not the root or below it, is refused by the link's path (defect: a symlink that climbs out of the tree)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: kit.MemStore = .{ .a = a };
    const cases = [_]record.NpmLink{
        .{ .path = "", .target = "m" },
        .{ .path = "node_modules/../m", .target = "m" },
        .{ .path = "node_modules/m", .target = ".." },
        .{ .path = "node_modules/m", .target = "../outside" },
        .{ .path = "node_modules/m", .target = "packages//m" },
    };
    for (cases) |c| {
        var failure: executor.Failure = .{};
        try t.expectError(error.BadOutputEntry, kit.exec(a, m.store(), try kit.linkedTreeAction(a, &.{}, &.{c}, &.{}), &failure));
        try t.expectEqualStrings(c.path, failure.path);
    }
}
