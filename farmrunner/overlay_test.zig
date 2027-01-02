//! The graph of a checkout as a delta on a stored graph through the C ABI's `fr_graph_overlay` (plan.zig, capi.zig, the engine's
//! engine/graph_use/overlay.zig): a checkout in a scratch directory, its graph written by the engine's own producer to a directory store, an
//! edit of the checkout, and the overlay the library writes of it, opened by its digest and asked what an edit affects; and each refusal, by
//! its code and its message.
const std = @import("std");
const Allocator = std.mem.Allocator;
const bg = @import("buck2_graph");
const graph_use = @import("graph_use");
const tree = @import("tree");
const capi = @import("capi.zig");
const kit = @import("plan_kit.zig");
const gs = bg.graph;
const t = std.testing;

const prelude =
    \\def _impl(ctx):
    \\    return [DefaultInfo()]
    \\
    \\lib = rule(impl = _impl, attrs = {
    \\    "srcs": attrs.list(attrs.source(), default = []),
    \\    "deps": attrs.list(attrs.dep(), default = []),
    \\})
    \\
;

fn expect(code: capi.Code, got: i32) !void {
    if (@intFromEnum(code) != got) std.debug.print("the last error is {s}\n", .{capi.lastError()});
    try t.expectEqual(@intFromEnum(code), got);
}

/// A checkout in `repo` of the packages `a` (a target with a source) and `b` (a target that depends on it), and its graph at trunk 1 in
/// the store `store`, space `main`, the head naming it.
const Checkout = struct {
    tmp: t.TmpDir,
    repo: []u8,
    store: []u8,

    fn init(c: *Checkout) !void {
        c.tmp = t.tmpDir(.{ .iterate = true });
        errdefer c.tmp.cleanup();
        const d = c.tmp.dir;
        try d.makePath("repo/a");
        try d.makePath("repo/b");
        try d.makePath("store");
        try d.writeFile(.{ .sub_path = "repo/RULES.toml", .data = "globals = \"prelude.bzl\"\n\n[cells]\nroot = \".\"\n" });
        try d.writeFile(.{ .sub_path = "repo/prelude.bzl", .data = prelude });
        try d.writeFile(.{ .sub_path = "repo/a/BUCK", .data = "lib(name = \"x\", srcs = [\"x.c\"], visibility = [\"PUBLIC\"])\n" });
        try d.writeFile(.{ .sub_path = "repo/a/x.c", .data = "int x;\n" });
        try d.writeFile(.{ .sub_path = "repo/b/BUCK", .data = "lib(name = \"y\", deps = [\"//a:x\"])\n" });
        c.repo = try d.realpathAlloc(t.allocator, "repo");
        errdefer t.allocator.free(c.repo);
        c.store = try d.realpathAlloc(t.allocator, "store");
        errdefer t.allocator.free(c.store);

        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        var repo_dir = try d.openDir("repo", .{ .iterate = true });
        defer repo_dir.close();
        var files = tree.DirTree.init(repo_dir);
        var why: []const u8 = "";
        const o = try graph_use.checkout.open(a, .{ .gpa = t.allocator, .repo = files.tree() }, &why);
        var made = try graph_use.produce.full(a, o, &why);
        defer made.graph.deinit();
        var store_dir = try d.openDir("store", .{});
        defer store_dir.close();
        var objects = gs.DirStore.init(t.allocator, store_dir);
        _ = try bg.from_buck2.writeBase(t.allocator, objects.store(), kit.space, 1, &made.graph);
    }

    fn deinit(c: *Checkout) void {
        t.allocator.free(c.repo);
        t.allocator.free(c.store);
        c.tmp.cleanup();
    }

    fn write(c: *Checkout, path: []const u8, data: []const u8) !void {
        try c.tmp.dir.writeFile(.{ .sub_path = path, .data = data });
    }
};

/// The paths of `names`, as `fr_graph_overlay` takes them.
fn pathsOf(comptime names: []const []const u8) capi.Api.Paths {
    const S = struct {
        const ps = blk: {
            var out: [names.len]?[*]const u8 = undefined;
            for (names, &out) |p, *o| o.* = p.ptr;
            break :blk out;
        };
        const ls = blk: {
            var out: [names.len]usize = undefined;
            for (names, &out) |p, *o| o.* = p.len;
            break :blk out;
        };
    };
    return .{ .count = names.len, .paths = &S.ps, .path_lens = &S.ls };
}

/// The text of the message of `handle`.
fn message(api: *capi.Api, handle: u64) ![]const u8 {
    var p: ?[*]const u8 = null;
    var n: usize = 0;
    try expect(.ok, api.message(handle, &p, &n));
    return p.?[0..n];
}

/// The labels of the targets the edit of `path` affects in the graph `g`, wave by wave, each wave's labels joined by spaces, one line a wave.
fn affectedOf(a: Allocator, api: *capi.Api, g: u64, comptime path: []const u8) ![]const u8 {
    const ps = [_]?[*]const u8{path.ptr};
    const ls = [_]usize{path.len};
    var plan: u64 = 0;
    try expect(.ok, api.affected(g, .{ .count = 1, .paths = &ps, .path_lens = &ls, .present = null }, null, 0, &plan));
    defer _ = api.close(plan);
    var out: std.ArrayList(u8) = .empty;
    var waves: usize = 0;
    try expect(.ok, api.planWaveCount(plan, &waves));
    for (0..waves) |w| {
        var size: usize = 0;
        try expect(.ok, api.planWaveSize(plan, w, &size));
        for (0..size) |i| {
            var p: ?[*]const u8 = null;
            var pn: usize = 0;
            var k: ?[*]const u8 = null;
            var kn: usize = 0;
            var tests: usize = 0;
            try expect(.ok, api.planTarget(plan, w, i, .{ .label = &p, .label_len = &pn, .kind = &k, .kind_len = &kn, .tests = &tests }));
            if (i != 0) try out.append(a, ' ');
            try out.appendSlice(a, p.?[0..pn]);
        }
        try out.append(a, '\n');
    }
    return out.items;
}

test "graph_overlay_answers_the_checkout: an overlay of a build file edit that adds a target is the graph the affected targets of an edit are read from at the checkout, and the head does not move (defect: a new target missing from the overlay's waves)" {
    var c: Checkout = undefined;
    try c.init();
    defer c.deinit();
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var api: capi.Api = .{ .gpa = t.allocator };
    defer api.deinit();
    const g = try kit.openHead(&api, c.store);
    defer _ = api.close(g);
    try t.expectEqualStrings("root//a:x\nroot//b:y\n", try affectedOf(a, &api, g, "a/x.c"));

    try c.write("repo/b/BUCK", "lib(name = \"y\", deps = [\"//a:x\"])\nlib(name = \"z\", deps = [\":y\"])\n");
    var digest: [32]u8 = @splat(0);
    try expect(.ok, api.graphOverlay(g, c.repo.ptr, c.repo.len, pathsOf(&.{"b/BUCK"}), &digest));
    try t.expectEqualStrings("", try message(&api, g));
    var o: u64 = 0;
    try expect(.ok, api.graphOpenDigest(capi.abi_version, kit.where(c.store), &digest, &o));
    defer _ = api.close(o);
    try t.expectEqualStrings("root//a:x\nroot//b:y\nroot//b:z\n", try affectedOf(a, &api, o, "a/x.c"));
    // The overlay's trunk is the graph's: it is the graph of no trunk of its own.
    var trunk_plan: u64 = 0;
    try expect(.ok, api.affected(o, .{ .count = 0, .paths = null, .path_lens = null, .present = null }, null, 0, &trunk_plan));
    defer _ = api.close(trunk_plan);
    var trunk: u64 = 0;
    try expect(.ok, api.planTrunk(trunk_plan, &trunk));
    try t.expectEqual(@as(u64, 1), trunk);
    // The head still names the graph: a reader at the head does not see the overlay.
    const head = try kit.openHead(&api, c.store);
    defer _ = api.close(head);
    try t.expectEqualStrings("root//a:x\nroot//b:y\n", try affectedOf(a, &api, head, "a/x.c"));

    // The exported function gives what the Api call gives: the overlay is made again, to the same digest.
    const w = kit.where(c.store);
    var exported: u64 = 0;
    try expect(.ok, capi.fr_graph_open_head(capi.abi_version, w.store, w.store_len, w.space, w.space_len, w.cell, w.cell_len, &exported));
    defer _ = capi.fr_close(exported);
    var again: [32]u8 = @splat(0);
    const p = pathsOf(&.{"b/BUCK"});
    try expect(.ok, capi.fr_graph_overlay(exported, c.repo.ptr, c.repo.len, p.count, p.paths, p.path_lens, &again));
    try t.expectEqualSlices(u8, &digest, &again);
    // An overlay of no edit is the graph's own manifest, the one the head names.
    var none: [32]u8 = @splat(0);
    try expect(.ok, api.graphOverlay(g, c.repo.ptr, c.repo.len, pathsOf(&.{}), &none));
    var store_dir = try std.fs.openDirAbsolute(c.store, .{});
    defer store_dir.close();
    var objects = gs.DirStore.init(t.allocator, store_dir);
    const read = try gs.head.read(t.allocator, objects.store(), kit.space);
    try t.expectEqualSlices(u8, &read.head.manifest, &none);
}

test "graph_overlay_refusals_named_by_code: a directory that cannot be opened and RULES.toml that cannot be read are FR_E_BAD_TREE, an edit of RULES.toml is FR_E_GRAPH_REFUSED, and a NULL argument is FR_E_BAD_ARGUMENT, digest untouched (defect: a refused overlay answered with a digest)" {
    var c: Checkout = undefined;
    try c.init();
    defer c.deinit();
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var api: capi.Api = .{ .gpa = t.allocator };
    defer api.deinit();
    const g = try kit.openHead(&api, c.store);
    defer _ = api.close(g);
    const zero: [32]u8 = @splat(0);
    var digest = zero;

    const missing = try std.fmt.allocPrint(a, "{s}/missing", .{c.repo});
    try expect(.bad_tree, api.graphOverlay(g, missing.ptr, missing.len, pathsOf(&.{"b/BUCK"}), &digest));
    try t.expectEqualStrings(try std.fmt.allocPrint(a, "cannot open the directory {s}: FileNotFound", .{missing}), try message(&api, g));

    try expect(.graph_refused, api.graphOverlay(g, c.repo.ptr, c.repo.len, pathsOf(&.{"RULES.toml"}), &digest));
    try t.expectEqualStrings("an edit of RULES.toml changes what every package is evaluated with: make the graph of the tree in full (`graph build`)", try message(&api, g));

    const plain = try std.fmt.allocPrint(a, "{s}/a", .{c.repo});
    try expect(.bad_tree, api.graphOverlay(g, plain.ptr, plain.len, pathsOf(&.{"b/BUCK"}), &digest));
    try t.expect(std.mem.startsWith(u8, try message(&api, g), "cannot read RULES.toml: "));

    try expect(.bad_argument, api.graphOverlay(g, c.repo.ptr, c.repo.len, pathsOf(&.{"b/BUCK"}), null));
    try expect(.bad_argument, api.graphOverlay(g, c.repo.ptr, 0, pathsOf(&.{"b/BUCK"}), &digest));
    try expect(.bad_argument, api.graphOverlay(g, null, 4, pathsOf(&.{"b/BUCK"}), &digest));
    try expect(.bad_argument, api.graphOverlay(g, c.repo.ptr, c.repo.len, .{ .count = 1, .paths = null, .path_lens = null }, &digest));
    const ps = [_]?[*]const u8{"b/BUCK"};
    try expect(.bad_argument, api.graphOverlay(g, c.repo.ptr, c.repo.len, .{ .count = 1, .paths = &ps, .path_lens = null }, &digest));
    const nulls = [_]?[*]const u8{null};
    const lens = [_]usize{3};
    try expect(.bad_argument, api.graphOverlay(g, c.repo.ptr, c.repo.len, .{ .count = 1, .paths = &nulls, .path_lens = &lens }, &digest));
    try expect(.invalid_handle, api.graphOverlay(0, c.repo.ptr, c.repo.len, pathsOf(&.{"b/BUCK"}), &digest));
    try t.expectEqualSlices(u8, &zero, &digest);
}

fn wholeOverlay(gpa: Allocator, store: []const u8, repo: []const u8) !void {
    var api: capi.Api = .{ .gpa = gpa };
    defer api.deinit();
    const oom = @intFromEnum(capi.Code.out_of_memory);
    var g: u64 = 0;
    if (api.graphOpen(capi.abi_version, kit.where(store), .head, &g) == oom) return error.OutOfMemory;
    defer _ = api.close(g);
    var digest: [32]u8 = undefined;
    const got = api.graphOverlay(g, repo.ptr, repo.len, pathsOf(&.{"b/BUCK"}), &digest);
    if (got == oom) return error.OutOfMemory;
    try expect(.ok, got);
}

test "graph_overlay_out_of_memory_leaks_nothing: an allocation that fails in an overlay is out of memory, and nothing leaks (defect: a leak or a crash on a failed allocation)" {
    var c: Checkout = undefined;
    try c.init();
    defer c.deinit();
    try c.write("repo/b/BUCK", "lib(name = \"y\", deps = [\"//a:x\"])\nlib(name = \"z\", deps = [\":y\"])\n");
    try t.checkAllAllocationFailures(t.allocator, wholeOverlay, .{ c.store, c.repo });
}
