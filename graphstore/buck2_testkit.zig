//! Shared helpers of the build graph table tests: the pinned uquery inputs and Buck2's answers for them (testdata/buck2/, written for the
//! inputs by Buck2's rules: `deps(X, 1)` is X and its `buck.deps`, `rdeps(//..., X, 1)` is X and the targets of the cell whose `buck.deps` name
//! it, `owner(path)` every target of the cell with the path, or a directory above it, among its source files, and none for a directory), the
//! checkout their file digests are read from, and the producer run over them into a store.
const std = @import("std");
const Allocator = std.mem.Allocator;
const os = @import("object_store.zig");
const mf = @import("manifest.zig");
const fb = @import("from_buck2.zig");
const gt = @import("graph_tables.zig");
const R = @import("reader.zig");
const t = std.testing;

/// Trunk 1: thirteen targets of the cell `buildrules`, one of another cell (left out), eighteen source paths.
pub const subset = @embedFile("testdata/buck2/uquery_subset.json");
pub const subset_deps = @embedFile("testdata/buck2/subset_deps.json");
pub const subset_rdeps = @embedFile("testdata/buck2/subset_rdeps.json");
pub const subset_owner = @embedFile("testdata/buck2/subset_owner.json");
/// Trunk 2: `//cli:main.zig` removed (and `//site:test`'s dependency on it), `//graphstore:from_buck2_test` added, `//graphstore:graph`'s
/// sources changed, `//rules/pins:zig_next`'s rule type changed; `graphstore/table.zig` has other bytes in the checkout.
pub const next = @embedFile("testdata/buck2/uquery_next.json");
pub const next_deps = @embedFile("testdata/buck2/next_deps.json");
pub const next_rdeps = @embedFile("testdata/buck2/next_rdeps.json");
pub const next_owner = @embedFile("testdata/buck2/next_owner.json");

pub const cell = "buildrules";
pub const space = "main";

/// The regular files of the checkout. `graphstore/gone.zig` is not among them (a source the checkout lacks) and `graphstore/testdata` is a
/// directory.
pub const checkout_files = [_][]const u8{
    "VERSION",                    "cli/src/ctx.zig",            "cli/src/main.zig",        "graphstore/from_buck2.zig",
    "graphstore/from_buck2_test.zig", "graphstore/graph.zig",    "graphstore/head.zig",     "graphstore/key_order_test.zig",
    "graphstore/keys.zig",        "graphstore/merge.zig",       "graphstore/object_store.zig", "graphstore/reader.zig",
    "graphstore/table.zig",       "graphstore/testkit.zig",     "site/README.md",          "site/static/a.css",
    "tools/zig_launch.zig",       "tools/zig_launch_mac.zig",   "tools/zig_launch_posix.zig",
};

/// Writes the checkout of `trunk` (1 or 2) into `dir`: each file holds its path, and at trunk 2 `graphstore/table.zig` holds more.
pub fn checkout(dir: std.fs.Dir, trunk: u64) !void {
    for (checkout_files) |p| {
        if (std.fs.path.dirname(p)) |d| try dir.makePath(d);
        const extra: []const u8 = if (trunk == 2 and std.mem.eql(u8, p, "graphstore/table.zig")) " (trunk 2)" else "";
        var buf: [128]u8 = undefined;
        try dir.writeFile(.{ .sub_path = p, .data = try std.fmt.bufPrint(&buf, "{s}{s}\n", .{ p, extra }) });
    }
    try dir.makePath("graphstore/testdata");
}

/// A temporary directory holding the checkout of `trunk` in `repo/`, with room for stores beside it.
pub const Tmp = struct {
    tmp: std.testing.TmpDir,
    repo: std.fs.Dir,

    pub fn init(trunk: u64) !Tmp {
        var tmp = std.testing.tmpDir(.{});
        errdefer tmp.cleanup();
        var repo = try tmp.dir.makeOpenPath("repo", .{});
        errdefer repo.close();
        try checkout(repo, trunk);
        return .{ .tmp = tmp, .repo = repo };
    }

    /// Rewrites the checkout as it is at `trunk`.
    pub fn at(x: *Tmp, trunk: u64) !void {
        try checkout(x.repo, trunk);
    }

    pub fn deinit(x: *Tmp) void {
        x.repo.close();
        x.tmp.cleanup();
    }
};

/// The rows of `json` for the cell `buildrules`, from the checkout `repo`.
pub fn build(gpa: Allocator, json: []const u8, repo: std.fs.Dir) !fb.Graph {
    return fb.build(gpa, json, repo, .{ .cell = cell }, null);
}

/// Every object of a store in memory, sorted by key, one line each: `<key> <sha256 of the bytes>`. Two stores with equal listings hold the
/// same bytes under the same keys.
pub fn listing(gpa: Allocator, objects: anytype) ![]u8 {
    const ks = try gpa.dupe([]const u8, objects.keys());
    defer gpa.free(ks);
    std.mem.sort([]const u8, ks, {}, struct {
        fn less(_: void, x: []const u8, y: []const u8) bool {
            return std.mem.lessThan(u8, x, y);
        }
    }.less);
    var aw: std.Io.Writer.Allocating = .init(gpa);
    defer aw.deinit();
    for (ks) |k| try aw.writer.print("{s} {x}\n", .{ k, os.tagOf(objects.get(k).?)[0..] });
    return aw.toOwnedSlice();
}

/// The canonical dump (graph_tables.zig `dump`) of the graph a manifest names.
pub fn dumpAt(gpa: Allocator, store: os.ObjectStore, d: mf.Digest) ![]u8 {
    var r = try R.GraphReader.open(gpa, store, space, .{ .manifest = d });
    defer r.deinit();
    var aw: std.Io.Writer.Allocating = .init(gpa);
    defer aw.deinit();
    try gt.dump(&r, &aw.writer);
    return aw.toOwnedSlice();
}

/// A coverage build counts how often each block ran in one byte that wraps, so a block a sweep runs 256 times reads as one that did not run. A
/// counter that is not zero is set to one here, after each run of a sweep (the count itself is not used; cli/src/testkit.zig does the same). In
/// a build without the counters this does nothing.
pub fn saturateCounters() void {
    @disableInstrumentation();
    if (!@import("builtin").fuzz) return;
    const cs = @extern([*]u8, .{ .name = "__start___sancov_cntrs", .linkage = .weak }) orelse return;
    const ce = @extern([*]u8, .{ .name = "__stop___sancov_cntrs", .linkage = .weak }) orelse return;
    for (cs[0 .. ce - cs]) |*b| {
        if (b.* != 0) b.* = 1;
    }
}

/// Runs `f(gpa, ctx)` with the allocator failing at its 1st, 2nd, ... allocation, until a run meets no failure (which must succeed). A run that
/// meets one must fail with `OutOfMemory`; every run frees what it allocated (`std.testing.allocator` finds a leak).
pub fn sweepOom(ctx: anytype, comptime f: fn (Allocator, @TypeOf(ctx)) anyerror!void) !void {
    var i: usize = 0;
    while (true) : (i += 1) {
        var fa = std.testing.FailingAllocator.init(t.allocator, .{ .fail_index = i });
        const r = f(fa.allocator(), ctx);
        saturateCounters();
        if (!fa.has_induced_failure) return r;
        try t.expectError(error.OutOfMemory, r);
    }
}
