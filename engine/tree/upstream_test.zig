//! The prelude of this repository's RULES.toml, mounted from upstream the way the local runner mounts it: the archive of facebook/buck2 at
//! the pinned commit, unpacked by the build (engine/rules_toml/BUCK), is read from the tests' data directory (BUILDRULES_TEST_WORK) as a
//! `DirTree` of its `prelude/`, checked by an `ExternalTree` and recorded. A load of `@prelude//:rules.bzl`, the file a BUCK file loads
//! the rules from, reads it; a load of a file the prelude does not have names it. engine/rules_toml/upstream_test.zig computes the same
//! digest a second way.

const std = @import("std");
const module = @import("tree.zig");
const labels = @import("labels");
const rules_toml = @import("rules_toml");
const t = std.testing;
const Allocator = std.mem.Allocator;

fn work(a: Allocator, sub: []const u8) ![]u8 {
    const w = try std.process.getEnvVarOwned(a, "BUILDRULES_TEST_WORK");
    return std.fs.path.join(a, &.{ w, sub });
}

test "upstream: the pinned prelude mounts read-only from the archive of its commit, and @prelude//:rules.bzl loads from it" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const text = try std.fs.cwd().readFileAlloc(a, try work(a, "RULES.toml"), 1024 * 1024);
    var refusal: rules_toml.Refusal = .{};
    const rules = rules_toml.load(a, "RULES.toml", text, &refusal) catch |e| {
        std.debug.print("{s}\n", .{refusal.message});
        return e;
    };
    const cell = for (rules.external_cells) |*c| {
        if (std.mem.eql(u8, c.name, "prelude")) break c;
    } else return error.NoPreludeCell;

    const at = try std.fs.path.join(a, &.{ try work(a, "buck2"), try std.mem.concat(a, u8, &.{ "buck2-", cell.commit }), cell.subdir });
    var dir = try std.fs.cwd().openDir(at, .{});
    defer dir.close();
    var dir_tree = module.DirTree.init(dir);
    var external = module.ExternalTree.init(a, dir_tree.tree(), &rules, cell);
    var recording = module.Recording.init(a, external.tree());
    const mounts = [_]module.loader.Mount{.{ .cell = "prelude", .tree = recording.tree() }};
    var lf: labels.Failure = .{};
    const resolver = try labels.Resolver.init(a, &rules, &lf);
    var repository = try module.MemTree.init(a);
    const loader: module.Loader = .{ .resolver = &resolver, .repository = repository.tree(), .external = &mounts };

    var f: module.loader.LoadFailure = .{};
    const loaded = loader.load(a, "@prelude//:rules.bzl", .disallow, .{ .cell = "buildrules" }, &f) catch |e| {
        std.debug.print("{s}\n", .{f.message});
        return e;
    };
    try t.expectEqualStrings("prelude//rules.bzl", try loaded.file.text(a));
    try t.expect(loaded.bytes.len > 0);
    try t.expectEqual(@as(usize, 1), recording.records.items.len);
    try t.expectEqualSlices(u8, &module.sha256(loaded.bytes), &recording.records.items[0].seen.digest);

    var failure: module.Failure = .{};
    try t.expectEqualStrings(cell.sha256, &std.fmt.bytesToHex(try external.verify(a, &failure), .lower));

    try t.expectError(error.LoadFailed, loader.load(a, "@prelude//:no_such_file.bzl", .disallow, .{ .cell = "buildrules" }, &f));
    try t.expectEqualStrings("cannot load `prelude//no_such_file.bzl`: `no_such_file.bzl` does not exist in the tree", f.message);
}
