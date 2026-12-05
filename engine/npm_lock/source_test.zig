//! The helpers of source.zig on their edge cases: the kind of a `resolved`, the registry layout of a URL, the paths of a lockfile and the
//! target of a link.

const std = @import("std");
const source = @import("source.zig");
const t = std.testing;

test "the kind of a resolved" {
    try t.expectEqual(source.Resolved.url, source.kindOf("https://registry.npmjs.org/a/-/a-1.0.0.tgz"));
    try t.expectEqual(source.Resolved.url, source.kindOf("http://registry.example/a/-/a-1.0.0.tgz"));
    try t.expectEqual(source.Resolved.file, source.kindOf("file:../a"));
    for ([_][]const u8{ "git+ssh://git@h/a.git", "git+https://h/a.git", "git+file:///a", "git://h/a.git", "github:u/a", "gitlab:u/a", "bitbucket:u/a", "gist:1" }) |r| {
        try t.expectEqual(source.Resolved.git, source.kindOf(r));
    }
    for ([_][]const u8{ "", "ftp://h/a.tgz", "npm:a@1", "packages/a", "HTTPS://h/a/-/a-1.0.0.tgz" }) |r| {
        try t.expectEqual(source.Resolved.other, source.kindOf(r));
    }
}

test "the tarball of a name, scoped or not" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings("a/-/a-1.0.0.tgz", try source.tarball(a, "a", "1.0.0"));
    try t.expectEqualStrings("@s/a/-/a-1.0.0-rc.1.tgz", try source.tarball(a, "@s/a", "1.0.0-rc.1"));
    // A name that starts with @ and has no slash has no scope.
    try t.expectEqualStrings("@s/-/@s-1.tgz", try source.tarball(a, "@s", "1"));
}

test "the registry layout of a URL" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const yes = [_][3][]const u8{
        .{ "https://registry.npmjs.org/a/-/a-1.0.0.tgz", "a", "1.0.0" },
        .{ "https://h:8443/deep/path/a/-/a-1.0.0.tgz#sha", "a", "1.0.0" },
        .{ "https://h/@s/a/-/a-1.0.0.tgz", "@s/a", "1.0.0" },
        .{ "https://h/@s%2fa/-/a-1.0.0.tgz", "@s/a", "1.0.0" },
        .{ "https://h/@s%2Fa/-/a-1.0.0.tgz?x=1#y", "@s/a", "1.0.0" },
    };
    for (yes) |c| {
        errdefer std.debug.print("{s} {s}@{s}\n", .{ c[0], c[1], c[2] });
        try t.expect(try source.inRegistryLayout(a, c[0], c[1], c[2]));
    }
    const no = [_][3][]const u8{
        .{ "registry.npmjs.org/a/-/a-1.0.0.tgz", "a", "1.0.0" }, // no scheme
        .{ "https://registry.npmjs.org", "a", "1.0.0" }, // no path
        .{ "https:///a/-/a-1.0.0.tgz", "a", "1.0.0" }, // no host
        .{ "https://h/xa/-/a-1.0.0.tgz", "a", "1.0.0" },
        .{ "https://h/a/-/a-1.0.1.tgz", "a", "1.0.0" },
        .{ "https://h/a-1.0.0.tgz", "a", "1.0.0" },
        .{ "https://h/s/a/-/a-1.0.0.tgz", "@s/a", "1.0.0" },
        .{ "https://h/a%2fb/-/b-1.0.0.tgz", "a/b", "1.0.0" },
        .{ "https://h/x/-/a-1.0.0.tgz#/a/-/a-1.0.0.tgz", "a", "1.0.0" }, // the layout in the fragment only
    };
    for (no) |c| {
        errdefer std.debug.print("{s} {s}@{s}\n", .{ c[0], c[1], c[2] });
        try t.expect(!try source.inRegistryLayout(a, c[0], c[1], c[2]));
    }
    try t.expectError(error.OutOfMemory, source.inRegistryLayout(t.failing_allocator, "https://h/a/-/a-1.0.0.tgz", "a", "1.0.0"));
}

test "the path of a package, and the name it installs" {
    for ([_][]const u8{ "node_modules/a", "node_modules/@s/a", "node_modules/a/node_modules/b", "packages/lib", "packages/lib/node_modules/x" }) |p| {
        try t.expect(source.isPackagePath(p));
    }
    for ([_][]const u8{ "", "/node_modules/a", "node_modules\\a", "node_modules//a", "node_modules/a/", "./node_modules/a", "node_modules/../a", "node_modules", "a/node_modules" }) |p| {
        errdefer std.debug.print("path: {s}\n", .{p});
        try t.expect(!source.isPackagePath(p));
    }
    try t.expectEqualStrings("a", source.nameOfPath("node_modules/a").?);
    try t.expectEqualStrings("@s/a", source.nameOfPath("node_modules/@s/a").?);
    try t.expectEqualStrings("b", source.nameOfPath("node_modules/a/node_modules/b").?);
    try t.expectEqualStrings("x", source.nameOfPath("packages/lib/node_modules/x").?);
    try t.expectEqualStrings("node_modules_x", source.nameOfPath("node_modules/node_modules_x").?);
    try t.expect(source.nameOfPath("packages/lib") == null);
    try t.expect(source.nameOfPath("packages/node_modules_x") == null);
}

test "the name of an npm package" {
    for ([_][]const u8{ "a", "strip-ansi", "@s/a", "@types/node", "Old_Name.js", "node_modules_x" }) |n| {
        errdefer std.debug.print("name: {s}\n", .{n});
        try t.expect(source.isPackageName(n));
    }
    for ([_][]const u8{ "", ".", "..", "a/b", "@s", "@/a", "@s/", "@s/a/b", "@s/..", "../x", "a\\b", "a%2fb", "a?b", "a#b", "a:b", "a b" }) |n| {
        errdefer std.debug.print("name: {s}\n", .{n});
        try t.expect(!source.isPackageName(n));
    }
}

test "the target of a link" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings("packages/a", (try source.linkTarget(a, "packages/a")).?);
    try t.expectEqualStrings("packages/a", (try source.linkTarget(a, "./packages//a/")).?);
    try t.expectEqualStrings("b", (try source.linkTarget(a, "packages/../b")).?);
    try t.expectEqualStrings("", (try source.linkTarget(a, "")).?);
    try t.expectEqualStrings("", (try source.linkTarget(a, "a/..")).?);
    try t.expect(try source.linkTarget(a, "/abs") == null);
    try t.expect(try source.linkTarget(a, "..") == null);
    try t.expect(try source.linkTarget(a, "a/../../b") == null);
    try t.expect(try source.linkTarget(a, "a\\..\\..\\b") == null);
    try t.expect(try source.linkTarget(a, "https://h/a") == null);
    try t.expect(try source.linkTarget(a, "file:packages/a") == null);
    try t.expectError(error.OutOfMemory, source.linkTarget(t.failing_allocator, "a"));
}
