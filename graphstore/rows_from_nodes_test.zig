//! rows_from_nodes: `rows` (from_buck2.zig), the one builder of the graph's rows, over the nodes, packages and path states a producer gives it.
//! Over the nodes the uquery output gives it makes the very bytes `build` makes of that output, whatever the order and the repeats in a
//! target's deps and sources; with no checkout (`unread`) every path is a file with no digest; a path's state that cannot be read is the error
//! of the read; the loads, validity and configured rows are made sorted, each edge once, and copied (nothing of the input is kept); every
//! allocation of it, refused in turn, is `OutOfMemory`.
const std = @import("std");
const Allocator = std.mem.Allocator;
const fb = @import("from_buck2.zig");
const gt = @import("graph_tables.zig");
const at = @import("attrs_table.zig");
const vt = @import("validity_table.zig");
const table = @import("table.zig");
const keys = @import("keys.zig");
const B = @import("buck2_testkit.zig");
const t = std.testing;

const json =
    \\{"buildrules//p:a": {"buck.type": "rule_a", "buck.deps": ["buildrules//p:b", "buildrules//q:c"], "buck.package": "buildrules//p/BUCK",
    \\   "srcs": ["buildrules//p/a.zig", "buildrules//p/gone.zig"], "name": "a"},
    \\ "buildrules//p:b": {"buck.type": "rule_b", "buck.deps": [], "buck.package": "buildrules//p/BUCK", "srcs": ["buildrules//p/a.zig"], "name": "b"},
    \\ "other//x:y": {"buck.type": "rule_c", "buck.deps": []}}
;

/// The nodes and the package that `json` is, written as a producer that does not read JSON gives them: the deps and sources of `a` in another
/// order and with a repeat.
fn nodesOf(a: Allocator) !struct { nodes: []const fb.Node, packages: []const fb.Package } {
    const attrs_a = try at.encodeNode(a, .{
        .label = "buildrules//p:a",
        .buildfile = "BUCK",
        .deps = &.{ "buildrules//p:b", "buildrules//q:c" },
        .inputs = &.{ "buildrules//p/a.zig", "buildrules//p/gone.zig" },
        .attrs = &.{
            .{ .name = "name", .value = .{ .string = "a" } },
            .{ .name = "srcs", .value = .{ .list = &.{ .{ .string = "buildrules//p/a.zig" }, .{ .string = "buildrules//p/gone.zig" } } } },
        },
    });
    const attrs_b = try at.encodeNode(a, .{
        .label = "buildrules//p:b",
        .buildfile = "BUCK",
        .inputs = &.{"buildrules//p/a.zig"},
        .attrs = &.{
            .{ .name = "name", .value = .{ .string = "b" } },
            .{ .name = "srcs", .value = .{ .list = &.{.{ .string = "buildrules//p/a.zig" }} } },
        },
    });
    const nodes = try a.dupe(fb.Node, &.{
        .{ .target = .{
            .label = "buildrules//p:a",
            .kind = "rule_a",
            .deps = &.{ "buildrules//q:c", "buildrules//p:b", "buildrules//q:c" },
            .srcs = &.{ "p/gone.zig", "p/a.zig", "p/gone.zig" },
        }, .attrs = attrs_a },
        .{ .target = .{ .label = "buildrules//p:b", .kind = "rule_b", .deps = &.{}, .srcs = &.{"p/a.zig"} }, .attrs = attrs_b },
    });
    const packages = try a.dupe(fb.Package, &.{.{
        .package = "buildrules//p",
        .value = try at.encodePackage(a, .{ .cell = "buildrules", .path = "p", .names = &.{ "a", "b" } }),
    }});
    return .{ .nodes = nodes, .packages = packages };
}

/// The state of a path in a directory: `fb.hashPath`.
const DirPaths = struct {
    dir: std.fs.Dir,

    fn state(ctx: *anyopaque, gpa: Allocator, path: []const u8) anyerror!fb.PathState {
        const self: *DirPaths = @ptrCast(@alignCast(ctx));
        return fb.hashPath(gpa, self.dir, path);
    }

    fn paths(self: *DirPaths) fb.Paths {
        return .{ .ctx = self, .state = state };
    }
};

fn expectSameRows(want: *const fb.Graph, got: *const fb.Graph) !void {
    for (gt.names, want.rows, got.rows) |name, w, g| {
        t.expectEqual(w.len, g.len) catch |e| {
            std.debug.print("table {s}\n", .{name});
            return e;
        };
        for (w, g) |x, y| {
            try t.expectEqualSlices(u8, x.key, y.key);
            try t.expectEqualSlices(u8, x.value, y.value);
        }
    }
}

test "rows_from_nodes: rows over the nodes of the uquery output are the bytes build makes of it, whatever the order of a target's deps and sources" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.makePath("p");
    try tmp.dir.writeFile(.{ .sub_path = "p/a.zig", .data = "const a = 1;\n" });

    var built = try fb.build(t.allocator, json, tmp.dir, .{ .cell = B.cell }, null);
    defer built.deinit();
    const n = try nodesOf(arena.allocator());
    var dir = DirPaths{ .dir = tmp.dir };
    var made = try fb.rows(t.allocator, .{ .nodes = n.nodes, .packages = n.packages, .paths = dir.paths() }, null);
    defer made.deinit();
    try expectSameRows(&built, &made);
    try t.expect(made.configured == null and made.loads == null and made.validity == null);
    // Two targets, each with its node row, and the package's row; three edges' worth: a's two deps, once each.
    try t.expectEqual(@as(usize, 2), made.of(.targets).len);
    try t.expectEqual(@as(usize, 3), made.of(.attrs).len);
    try t.expectEqual(@as(usize, 2), made.of(.edges).len);
    try t.expectEqual(@as(usize, 2), made.of(.edges_rev).len);
    try t.expectEqual(@as(usize, 2), made.of(.files).len);
}

test "rows_from_nodes: with no checkout every path is a file with no digest, and the other rows are as with one" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const n = try nodesOf(arena.allocator());
    var g = try fb.rows(t.allocator, .{ .nodes = n.nodes, .packages = n.packages }, null);
    defer g.deinit();
    const zero: [32]u8 = @splat(0);
    const files = g.of(.files);
    try t.expectEqual(@as(usize, 2), files.len);
    for (files) |e| {
        const f = try gt.decodeFile(t.allocator, e.value);
        defer t.allocator.free(f.owners);
        try t.expectEqual(gt.FileState.file, f.state);
        try t.expectEqualSlices(u8, &zero, &f.sha256);
        try t.expectEqualSlices(u8, e.key, &keys.h64(f.path));
    }
    // A path two targets name lists both.
    const a_zig = try gt.decodeFile(t.allocator, files[if (std.mem.eql(u8, files[0].key, &keys.h64("p/a.zig"))) 0 else 1].value);
    defer t.allocator.free(a_zig.owners);
    try t.expectEqual(@as(usize, 2), a_zig.owners.len);
    try t.expectEqualStrings("buildrules//p:a", a_zig.owners[0]);
    try t.expectEqualStrings("buildrules//p:b", a_zig.owners[1]);
    // The targets, edges and node rows do not depend on the paths.
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var dir = DirPaths{ .dir = tmp.dir };
    var read = try fb.rows(t.allocator, .{ .nodes = n.nodes, .packages = n.packages, .paths = dir.paths() }, null);
    defer read.deinit();
    for ([_]gt.Id{ .attrs, .edges, .edges_rev, .targets }) |id| {
        try t.expectEqual(g.of(id).len, read.of(id).len);
        for (g.of(id), read.of(id)) |x, y| try t.expectEqualSlices(u8, x.value, y.value);
    }
}

const Failing = struct {
    fn state(_: *anyopaque, _: Allocator, path: []const u8) anyerror!fb.PathState {
        if (std.mem.eql(u8, path, "p/gone.zig")) return error.AccessDenied;
        return .{ .state = .file, .sha256 = @splat(1) };
    }
};

test "rows_from_nodes: a path whose state cannot be read is the error of the read, and no graph" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const n = try nodesOf(arena.allocator());
    var anchor: u8 = 0;
    const paths = fb.Paths{ .ctx = &anchor, .state = Failing.state };
    try t.expectError(error.AccessDenied, fb.rows(t.allocator, .{ .nodes = n.nodes, .packages = n.packages, .paths = paths }, null));
}

fn find(rs: []const table.Entry, key: []const u8) ?[]const u8 {
    for (rs) |e| if (std.mem.eql(u8, e.key, key)) return e.value;
    return null;
}

fn expectAscending(rs: []const table.Entry) !void {
    for (rs[1..], 0..) |e, i| try t.expect(std.mem.lessThan(u8, rs[i].key, e.key));
}

/// The loads, validity and configured rows a producer gives, out of order, one load twice, in buffers `a` owns.
const Optional = struct {
    loads: []const fb.Load,
    validity: []const fb.Validity,
    configured: []const table.Entry,

    fn make(a: Allocator) !Optional {
        const loads = try a.dupe(fb.Load, &.{
            .{ .loader = "buildrules//rules/r.bzl", .loaded = "buildrules//rules/s.bzl" },
            .{ .loader = "buildrules//p/BUCK", .loaded = "buildrules//rules/r.bzl" },
            .{ .loader = "buildrules//rules/r.bzl", .loaded = "buildrules//rules/s.bzl" },
            .{ .loader = "buildrules//q/BUCK", .loaded = "buildrules//rules/r.bzl" },
        });
        const validity = try a.dupe(fb.Validity, &.{
            .{ .package = "buildrules//q", .value = try vt.encodePackage(a, .{ .package = "buildrules//q", .build_file = "buildrules//q/BUCK", .outcome = .{ .failed = "boom" } }) },
            .{ .package = "buildrules//p", .value = try vt.encodePackage(a, .{ .package = "buildrules//p", .build_file = "buildrules//p/BUCK", .outcome = .{ .evaluated = .{ .configuration = false, .calls = &.{}, .loads = &.{} } } }) },
        });
        const configured = try a.dupe(table.Entry, &.{
            .{ .key = try a.dupe(u8, "\x02b"), .value = try a.dupe(u8, "vb") },
            .{ .key = try a.dupe(u8, "\x01z"), .value = try a.dupe(u8, "vz") },
            .{ .key = try a.dupe(u8, "\x01a"), .value = try a.dupe(u8, "va") },
        });
        return .{ .loads = loads, .validity = validity, .configured = configured };
    }
};

test "rows_from_nodes: loads are sorted and each edge is once, validity and configured rows are sorted, and nothing of the input is kept" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const n = try nodesOf(a);
    const o = try Optional.make(a);
    var g = try fb.rows(t.allocator, .{ .nodes = n.nodes, .packages = n.packages, .loads = o.loads, .validity = o.validity, .configured = o.configured }, null);
    defer g.deinit();

    // Three different edges, each `0x02 ‖ h64(loaded) ‖ h64(loader)` with the loader as its value.
    const loads = g.loads.?;
    try t.expectEqual(@as(usize, 3), loads.len);
    try expectAscending(loads);
    const rs = gt.edgeKey(gt.edge_load, keys.h64("buildrules//rules/s.bzl"), keys.h64("buildrules//rules/r.bzl"));
    try t.expectEqualSlices(u8, "\x00\x17buildrules//rules/r.bzl", find(loads, &rs).?);
    const rp = gt.edgeKey(gt.edge_load, keys.h64("buildrules//rules/r.bzl"), keys.h64("buildrules//p/BUCK"));
    try t.expectEqualSlices(u8, "\x00\x12buildrules//p/BUCK", find(loads, &rp).?);

    // One validity row for each package, under its key.
    const validity = g.validity.?;
    try t.expectEqual(@as(usize, 2), validity.len);
    try expectAscending(validity);
    const kq = vt.key(keys.h64("buildrules//q"));
    const failed = try vt.decodePackage(a, find(validity, &kq).?);
    try t.expectEqualStrings("boom", failed.outcome.failed);
    const kp = vt.key(keys.h64("buildrules//p"));
    const evaluated = try vt.decodePackage(a, find(validity, &kp).?);
    try t.expectEqualStrings("buildrules//p/BUCK", evaluated.build_file);

    // The configured rows, sorted by key.
    const configured = g.configured.?;
    try t.expectEqual(@as(usize, 3), configured.len);
    try t.expectEqualStrings("\x01a", configured[0].key);
    try t.expectEqualStrings("va", configured[0].value);
    try t.expectEqualStrings("\x01z", configured[1].key);
    try t.expectEqualStrings("\x02b", configured[2].key);

    // The graph keeps its own copy: overwrite every byte of the input and of what `rows` was given.
    for (n.nodes) |x| @memset(@constCast(x.attrs), 0xaa);
    for (n.packages) |x| @memset(@constCast(x.value), 0xaa);
    for (o.validity) |x| @memset(@constCast(x.value), 0xaa);
    for (o.configured) |x| {
        @memset(@constCast(x.key), 0xaa);
        @memset(@constCast(x.value), 0xaa);
    }
    try t.expectEqualStrings("va", g.configured.?[0].value);
    try t.expectEqualStrings("\x01a", g.configured.?[0].key);
    const again = try vt.decodePackage(a, find(g.validity.?, &kp).?);
    try t.expectEqualStrings("buildrules//p/BUCK", again.build_file);
    const node = try at.decodeNode(a, find(g.of(.attrs), &at.key(at.node_row, keys.h64("buildrules//p:a"))).?);
    try t.expectEqualStrings("buildrules//p:a", node.label);
    const package = try at.decodePackage(a, find(g.of(.attrs), &at.key(at.package_row, keys.h64("buildrules//p"))).?);
    try t.expectEqualStrings("p", package.path);
}

test "rows_from_nodes: no loads given lists none, and an empty list lists a table with no row" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const n = try nodesOf(arena.allocator());
    var none = try fb.rows(t.allocator, .{ .nodes = n.nodes, .packages = n.packages }, null);
    defer none.deinit();
    try t.expect(none.loads == null and none.validity == null and none.configured == null);
    var empty = try fb.rows(t.allocator, .{ .nodes = n.nodes, .packages = n.packages, .loads = &.{}, .validity = &.{}, .configured = &.{} }, null);
    defer empty.deinit();
    try t.expectEqual(@as(usize, 0), empty.loads.?.len);
    try t.expectEqual(@as(usize, 0), empty.validity.?.len);
    try t.expectEqual(@as(usize, 0), empty.configured.?.len);
    try expectSameRows(&none, &empty);
    // No node at all: a graph with no row.
    var nothing = try fb.rows(t.allocator, .{}, null);
    defer nothing.deinit();
    for (nothing.rows) |r| try t.expectEqual(@as(usize, 0), r.len);
}

fn rowsOnce(gpa: Allocator, in: *const fb.Input) anyerror!void {
    var g = try fb.rows(gpa, in.*, null);
    g.deinit();
}

test "rows_from_nodes: each allocation of rows with every optional table set, refused in turn, is OutOfMemory" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const n = try nodesOf(a);
    const o = try Optional.make(a);
    const in = fb.Input{ .nodes = n.nodes, .packages = n.packages, .loads = o.loads, .validity = o.validity, .configured = o.configured };
    try B.sweepOom(&in, rowsOnce);
}
