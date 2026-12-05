//! The package-lock.json of each npm package of this repository that the engine will build (docs/design/npm-from-package-lock.md,
//! section 1: examples/node, infra/site, beta/node/web and beta/mixed/web), read from the tests' data directory (BUILDRULES_TEST_WORK,
//! engine/npm_lock/BUCK) at its path in the repository: each reads with no refusal, and every registry entry has a SHA-512 pin.

const std = @import("std");
const npm = @import("npm_lock.zig");
const t = std.testing;

/// The lockfiles, by their paths in the repository; engine/npm_lock/BUCK stages each at the same path.
const lockfiles = [_][]const u8{
    "beta/mixed/web/package-lock.json",
    "beta/node/web/package-lock.json",
    "examples/node/package-lock.json",
    "infra/site/package-lock.json",
};

test "the package-lock.json of each npm package the engine will build is read with no refusal" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const work = try std.process.getEnvVarOwned(a, "BUILDRULES_TEST_WORK");
    for (lockfiles) |path| {
        errdefer std.debug.print("lockfile: {s}\n", .{path});
        const bytes = try std.fs.cwd().readFileAlloc(a, try std.fs.path.join(a, &.{ work, path }), 64 << 20);
        const lock = switch (try npm.read(a, bytes, false)) {
            .lock => |l| l,
            .refused => |messages| {
                for (messages) |m| std.debug.print("refused: {s}\n", .{m});
                return error.TestUnexpectedResult;
            },
        };
        try t.expectEqual(@as(u8, 3), lock.lockfile_version);
        try t.expectEqual(npm.Kind.root, lock.entries[0].kind);
        for (lock.entries) |e| {
            if (e.kind == .registry) try t.expectEqual(npm.Algo.sha512, e.pin.?.algo);
        }
    }
}

test "the lockfile of examples/node is its one registry package" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const work = try std.process.getEnvVarOwned(a, "BUILDRULES_TEST_WORK");
    const bytes = try std.fs.cwd().readFileAlloc(a, try std.fs.path.join(a, &.{ work, "examples/node/package-lock.json" }), 1 << 20);
    const lock = (try npm.read(a, bytes, false)).lock;
    try t.expectEqual(@as(usize, 2), lock.entries.len);
    try t.expectEqual(@as(usize, 1), lock.downloads.len);
    try t.expectEqualStrings("tslib", lock.downloads[0].name);
    try t.expectEqualStrings("tslib/-/tslib-2.8.1.tgz", lock.downloads[0].tarball);
    try t.expectEqualDeep(@as([]const []const u8, &.{"node_modules/tslib"}), lock.downloads[0].paths);
}
