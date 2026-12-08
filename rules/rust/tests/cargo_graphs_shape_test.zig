//! The unit graphs of each example workspace made over its shape (crates//:graph_<member>_<verb>, gitcrates//..., over `:cargo_shape`) held
//! equal, byte for byte, to the graphs made over its whole tree (`:<cell>_tree_graph_<member>_<verb>` of this package, over the copy of the
//! workspace `:sync` starts from), for every member and verb: cargo reads no byte of a file the shape leaves empty. That is a fact of the pinned
//! cargo, not a promise of cargo's: a cargo that starts reading one turns this red, naming the member, the verb and the first line that
//! differs (docs/design/cargo-units.md, section 3.3). Each cell's `:units` is built from its graphs: every member has the three verbs.
//!
//! The test's data: `<cell>/shape/graph_<member>_<verb>` and `<cell>/tree/graph_<member>_<verb>`, each a directory holding the one graph
//! `<package>.<verb>.json`, and `<cell>/units.json`.

const std = @import("std");
const t = std.testing;
const Allocator = std.mem.Allocator;

const verbs = [_][]const u8{ "build", "test", "release" };

/// The first line at which `x` and `y` differ (from 1), or null when they are the same bytes.
pub fn firstDifference(x: []const u8, y: []const u8) ?usize {
    if (std.mem.eql(u8, x, y)) return null;
    var line: usize = 1;
    for (x[0..@min(x.len, y.len)], 0..) |c, i| {
        if (c != y[i]) return line;
        if (c == '\n') line += 1;
    }
    return line;
}

/// The text of the line `n` (from 1) of `s`, or "" past its end.
fn lineOf(s: []const u8, n: usize) []const u8 {
    var it = std.mem.splitScalar(u8, s, '\n');
    var i: usize = 1;
    while (it.next()) |l| : (i += 1) if (i == n) return l;
    return "";
}

/// The one file of the directory `path` of `dir`: its name and bytes.
fn onlyFile(a: Allocator, dir: std.fs.Dir, path: []const u8) !struct { name: []const u8, text: []const u8 } {
    var d = try dir.openDir(path, .{ .iterate = true });
    defer d.close();
    var it = d.iterate();
    const e = (try it.next()) orelse {
        std.debug.print("{s} holds no graph\n", .{path});
        return error.NoGraph;
    };
    if (try it.next() != null) {
        std.debug.print("{s} holds more than one file\n", .{path});
        return error.TwoGraphs;
    }
    return .{ .name = try a.dupe(u8, e.name), .text = try d.readFileAlloc(a, e.name, 64 << 20) };
}

/// Every member's graph for every verb over the shape equals the graph over the tree; the problems, one line each, are appended to `out`.
fn compareCell(a: Allocator, work: std.fs.Dir, cell: []const u8, members: []const []const u8, out: *std.ArrayList(u8)) !void {
    for (members) |m| for (verbs) |v| {
        const target = try std.fmt.allocPrint(a, "graph_{s}_{s}", .{ m, v });
        const shape = try onlyFile(a, work, try std.fmt.allocPrint(a, "{s}/shape/{s}", .{ cell, target }));
        const tree = try onlyFile(a, work, try std.fmt.allocPrint(a, "{s}/tree/{s}", .{ cell, target }));
        const want = try std.fmt.allocPrint(a, "{s}.{s}.json", .{ m, v });
        if (!std.mem.eql(u8, shape.name, want) or !std.mem.eql(u8, tree.name, want)) {
            try out.print(a, "{s} {s} {s}: the graphs are {s} and {s}, not {s}\n", .{ cell, m, v, shape.name, tree.name, want });
            continue;
        }
        if (firstDifference(shape.text, tree.text)) |n| {
            try out.print(a, "{s} {s} {s}: the graph over the shape differs from the graph over the tree at line {d}:\n  shape: {s}\n  tree:  {s}\n", .{ cell, m, v, n, lineOf(shape.text, n), lineOf(tree.text, n) });
        }
    };
}

/// `<cell>/units.json`: every member has a graph of each verb.
fn unitsHaveMembers(a: Allocator, work: std.fs.Dir, cell: []const u8, members: []const []const u8) !void {
    const text = try work.readFileAlloc(a, try std.fmt.allocPrint(a, "{s}/units.json", .{cell}), 64 << 20);
    const doc = try std.json.parseFromSliceLeaky(std.json.Value, a, text, .{});
    try t.expectEqual(@as(i64, 1), doc.object.get("schema").?.integer);
    const got = doc.object.get("members").?.object;
    try t.expectEqual(members.len, got.count());
    for (members) |m| {
        const rec = got.get(m) orelse {
            std.debug.print("{s}/units.json has no member {s}\n", .{ cell, m });
            return error.MissingMember;
        };
        try t.expectEqual(verbs.len, rec.object.count());
        for (verbs) |v| try t.expect(rec.object.get(v).?.object.get("roots").?.array.items.len > 0);
    }
}

fn workDir(a: Allocator) !std.fs.Dir {
    const work = std.process.getEnvVarOwned(a, "BUILDRULES_TEST_WORK") catch |e| {
        std.debug.print("BUILDRULES_TEST_WORK is not in the environment (the zig_test's data)\n", .{});
        return e;
    };
    return std.fs.cwd().openDir(work, .{});
}

fn holds(cell: []const u8, members: []const []const u8) !void {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    var work = try workDir(a);
    defer work.close();
    var problems = std.ArrayList(u8).empty;
    try compareCell(a, work, cell, members, &problems);
    try t.expectEqualStrings("", problems.items);
    try unitsHaveMembers(a, work, cell, members);
}

test "examples/crates: the graph of every member and verb over the shape is the graph over the whole tree, and :units has them all" {
    try holds("crates", &.{ "covdemo", "hook", "linked", "linkuser", "macros", "pgdemo", "protos", "selfdev", "stamped", "zdemo" });
}

test "examples/gitcrates: the graph of every verb over the shape is the graph over the whole tree, and :units has them all" {
    try holds("gitcrates", &.{"gdemo"});
}

test "a graph over the shape that is not the graph over the tree is reported with the member, the verb and the first line that differs" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    for (verbs) |v| {
        const name = try std.fmt.allocPrint(a, "m.{s}.json", .{v});
        try tmp.dir.makePath(try std.fmt.allocPrint(a, "c/shape/graph_m_{s}", .{v}));
        try tmp.dir.makePath(try std.fmt.allocPrint(a, "c/tree/graph_m_{s}", .{v}));
        try tmp.dir.writeFile(.{ .sub_path = try std.fmt.allocPrint(a, "c/shape/graph_m_{s}/{s}", .{ v, name }), .data = "{\n\"a\": 1,\n\"b\": 2\n}\n" });
        const tree = if (std.mem.eql(u8, v, "test")) "{\n\"a\": 1,\n\"b\": 3\n}\n" else "{\n\"a\": 1,\n\"b\": 2\n}\n";
        try tmp.dir.writeFile(.{ .sub_path = try std.fmt.allocPrint(a, "c/tree/graph_m_{s}/{s}", .{ v, name }), .data = tree });
    }
    var problems = std.ArrayList(u8).empty;
    try compareCell(a, tmp.dir, "c", &.{"m"}, &problems);
    try t.expectEqualStrings("c m test: the graph over the shape differs from the graph over the tree at line 3:\n  shape: \"b\": 2\n  tree:  \"b\": 3\n", problems.items);
    // a graph named for another package is reported too
    try tmp.dir.rename("c/tree/graph_m_build/m.build.json", "c/tree/graph_m_build/n.build.json");
    problems.clearRetainingCapacity();
    try compareCell(a, tmp.dir, "c", &.{"m"}, &problems);
    try t.expect(std.mem.startsWith(u8, problems.items, "c m build: the graphs are m.build.json and n.build.json, not m.build.json\n"));
    // a graph that is a prefix of the other differs at the line after it
    try t.expectEqual(@as(?usize, 2), firstDifference("a\n", "a\nb\n"));
    try t.expectEqual(@as(?usize, null), firstDifference("a\n", "a\n"));
    try t.expectEqualStrings("", lineOf("a", 5));
}
