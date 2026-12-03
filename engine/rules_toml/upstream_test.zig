//! The prelude of this repository's RULES.toml against upstream. The archive of facebook/buck2 at the commit RULES.toml pins for the
//! external cell `prelude` is fetched by its pin and unpacked by the build (engine/rules_toml/BUCK); the test reads it, and RULES.toml,
//! from its data directory (BUILDRULES_TEST_WORK). It holds:
//!
//! - the archive is of the pinned commit: it unpacks into the one directory `buck2-<commit>`, the name GitHub gives the archive of a commit;
//! - the cell's directory of it (`subdir`, `prelude`) is the tree the `sha256` of RULES.toml pins: no file added, removed or changed.
//!
//! The test lists and hashes the files itself, with the standard library's directory walk, so the digest is computed a second way, apart
//! from engine/tree's `ExternalTree`, which checks the same tree through the `Tree` interface (engine/tree/upstream_test.zig).

const std = @import("std");
const rt = @import("rules_toml.zig");
const t = std.testing;
const Allocator = std.mem.Allocator;
const Sha256 = std.crypto.hash.sha2.Sha256;

fn work(a: Allocator, sub: []const u8) ![]u8 {
    const w = try std.process.getEnvVarOwned(a, "BUILDRULES_TEST_WORK");
    return std.fs.path.join(a, &.{ w, sub });
}

fn prelude(rules: *const rt.Rules) !*const rt.ExternalCell {
    for (rules.external_cells) |*c| {
        if (std.mem.eql(u8, c.name, "prelude")) return c;
    }
    return error.NoPreludeCell;
}

test "upstream: the archive is of the commit RULES.toml pins, and its prelude/ is the pinned tree, byte for byte" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const text = try std.fs.cwd().readFileAlloc(a, try work(a, "RULES.toml"), 1024 * 1024);
    var refusal: rt.Refusal = .{};
    const rules = rt.load(a, "RULES.toml", text, &refusal) catch |e| {
        std.debug.print("{s}\n", .{refusal.message});
        return e;
    };
    const cell = try prelude(&rules);
    try t.expectEqualStrings("https://github.com/facebook/buck2.git", cell.git);
    try t.expectEqualStrings("prelude", cell.subdir);

    var archive = try std.fs.cwd().openDir(try work(a, "buck2"), .{ .iterate = true });
    defer archive.close();
    var names: std.ArrayList([]const u8) = .empty;
    var it = archive.iterate();
    while (try it.next()) |e| try names.append(a, try a.dupe(u8, e.name));
    const top = try std.mem.concat(a, u8, &.{ "buck2-", cell.commit });
    try t.expectEqual(@as(usize, 1), names.items.len);
    try t.expectEqualStrings(top, names.items[0]);

    var dir = try archive.openDir(try std.fs.path.join(a, &.{ top, cell.subdir }), .{ .iterate = true });
    defer dir.close();
    var walker = try dir.walk(a);
    defer walker.deinit();
    var files: std.ArrayList(rt.TreeFile) = .empty;
    while (try walker.next()) |e| switch (e.kind) {
        .directory => {},
        .file => {
            const bytes = try dir.readFileAlloc(a, e.path, 64 * 1024 * 1024);
            var f: rt.TreeFile = .{ .path = try a.dupe(u8, e.path), .sha256 = undefined };
            Sha256.hash(bytes, &f.sha256, .{});
            a.free(bytes);
            try files.append(a, f);
        },
        else => {
            std.debug.print("{s}: {s}, which no digest of a tree covers\n", .{ e.path, @tagName(e.kind) });
            return error.NotAFileOrDirectory;
        },
    };
    const got = rt.verifyTree(a, &rules, cell, files.items, &refusal) catch |e| {
        std.debug.print("{s}\n", .{refusal.message});
        return e;
    };
    try t.expectEqualStrings(cell.sha256, &std.fmt.bytesToHex(got, .lower));
    std.debug.print("upstream: {s} at {s}, {s}/: {d} files, tree SHA-256 {s}\n", .{ cell.git, cell.commit, cell.subdir, files.items.len, cell.sha256 });
}
