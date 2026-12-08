//! The unit graphs and units.json of each example workspace for each release platform (docs/design/cargo-units.md, section 5, task 11):
//! `<cell>//:graph_<member>_<verb>` and `:units` for linux-x86_64, `:graph_<member>_<verb>_linux_arm64` and `:units_linux_arm64`, and the
//! same with `_macos_arm64` (rules/rust/units.bzl). Each graph is cargo's for its platform's triple: every unit built for the target names
//! that triple. Each units.json names its host and target, and a unit built for the target has an id of its own per platform, while a unit
//! built for the host (a build script, a proc macro) is one id, one body, wherever it appears.
//!
//! The test's data: `<cell>/<platform>/graph_<member>_<verb>`, each a directory holding the one graph `<package>.<verb>.json`, and
//! `<cell>/<platform>/units.json`.

const std = @import("std");
const t = std.testing;
const Allocator = std.mem.Allocator;
const Value = std.json.Value;

const verbs = [_][]const u8{ "build", "test", "release" };

/// The host every graph is made on: the triple whose cargo rules/rust/pins.bzl pins.
const host = "x86_64-unknown-linux-gnu";

/// The release platforms and the triple of each, as rules/rust/units.bzl gives cargo `--target`.
const Platform = struct { name: []const u8, triple: []const u8 };
const platforms = [_]Platform{
    .{ .name = "linux-x86_64", .triple = "x86_64-unknown-linux-gnu" },
    .{ .name = "linux-arm64", .triple = "aarch64-unknown-linux-gnu" },
    .{ .name = "macos-arm64", .triple = "aarch64-apple-darwin" },
};

/// The triple the table's units are built for: a body names its triple only when it is another.
const table_triple = "x86_64-unknown-linux-gnu";

fn str(v: ?Value) ?[]const u8 {
    const x = v orelse return null;
    return if (x == .string) x.string else null;
}

fn readJson(a: Allocator, dir: std.fs.Dir, path: []const u8) !Value {
    const text = try dir.readFileAlloc(a, path, 64 << 20);
    return std.json.parseFromSliceLeaky(Value, a, text, .{});
}

/// The one file of the directory `path` of `dir`: its name and parsed JSON.
fn onlyGraph(a: Allocator, dir: std.fs.Dir, path: []const u8) !struct { name: []const u8, doc: Value } {
    var d = try dir.openDir(path, .{ .iterate = true });
    defer d.close();
    var it = d.iterate();
    const e = (try it.next()) orelse return error.NoGraph;
    if (try it.next() != null) return error.TwoGraphs;
    return .{ .name = try a.dupe(u8, e.name), .doc = try readJson(a, d, e.name) };
}

/// Every member's graph for every verb of `p` is cargo's for `p`'s triple: each unit built for the target (a platform that is not null)
/// names that triple, and there is at least one. The problems, one line each, are appended to `out`.
fn checkGraphs(a: Allocator, work: std.fs.Dir, cell: []const u8, p: Platform, members: []const []const u8, out: *std.ArrayList(u8)) !void {
    for (members) |m| for (verbs) |v| {
        const g = try onlyGraph(a, work, try std.fmt.allocPrint(a, "{s}/{s}/graph_{s}_{s}", .{ cell, p.name, m, v }));
        const want = try std.fmt.allocPrint(a, "{s}.{s}.json", .{ m, v });
        if (!std.mem.eql(u8, g.name, want)) {
            try out.print(a, "{s} {s} {s} {s}: the graph is {s}, not {s}\n", .{ cell, p.name, m, v, g.name, want });
            continue;
        }
        var for_target: usize = 0;
        const other: ?[]const u8 = for (g.doc.object.get("units").?.array.items) |u| {
            const plat = str(u.object.get("platform")) orelse continue;
            if (!std.mem.eql(u8, plat, p.triple)) break plat;
            for_target += 1;
        } else null;
        if (other) |plat| {
            try out.print(a, "{s} {s} {s} {s}: a unit for {s} in the graph for {s}\n", .{ cell, p.name, m, v, plat, p.triple });
        } else if (for_target == 0) try out.print(a, "{s} {s} {s} {s}: no unit is built for {s}\n", .{ cell, p.name, m, v, p.triple });
    };
}

/// Where a unit id was seen first: the platform, and whether the unit is built for the target.
const Seen = struct { platform: []const u8, body: Value, target_side: bool };

/// `<cell>/<p>/units.json` names the host and `p`'s target, and has every member's three verbs; a unit built for the target names `p`'s
/// triple (none for the table's), a unit built for the host names none. A unit id seen for another platform is a unit built for the host
/// both times, with the same body. The problems are appended to `out`.
fn checkUnits(a: Allocator, work: std.fs.Dir, cell: []const u8, p: Platform, members: []const []const u8, seen: *std.StringHashMap(Seen), out: *std.ArrayList(u8)) !void {
    const doc = try readJson(a, work, try std.fmt.allocPrint(a, "{s}/{s}/units.json", .{ cell, p.name }));
    const o = doc.object;
    if (!std.mem.eql(u8, str(o.get("host")) orelse "", host) or !std.mem.eql(u8, str(o.get("target")) orelse "", p.triple)) {
        try out.print(a, "{s} {s}: units.json is for host {s} and target {s}, not {s} and {s}\n", .{ cell, p.name, str(o.get("host")) orelse "-", str(o.get("target")) orelse "-", host, p.triple });
    }
    const got = o.get("members").?.object;
    for (members) |m| {
        const rec = got.get(m) orelse {
            try out.print(a, "{s} {s}: units.json has no member {s}\n", .{ cell, p.name, m });
            continue;
        };
        for (verbs) |v| if (rec.object.get(v) == null) try out.print(a, "{s} {s}: units.json has no {s} of {s}\n", .{ cell, p.name, v, m });
    }
    var it = o.get("units").?.object.iterator();
    while (it.next()) |e| {
        const id = e.key_ptr.*;
        const body = e.value_ptr.*;
        const target_side = std.mem.eql(u8, str(body.object.get("side")) orelse "", "target");
        const want: ?[]const u8 = if (target_side and !std.mem.eql(u8, p.triple, table_triple)) p.triple else null;
        const have = str(body.object.get("triple"));
        if (!std.mem.eql(u8, want orelse "-", have orelse "-")) try out.print(a, "{s} {s}: {s} names the triple {s}, not {s}\n", .{ cell, p.name, id, have orelse "-", want orelse "-" });
        const gop = try seen.getOrPut(id);
        if (!gop.found_existing) {
            gop.value_ptr.* = .{ .platform = p.name, .body = body, .target_side = target_side };
            continue;
        }
        if (gop.value_ptr.target_side or target_side) {
            try out.print(a, "{s}: {s} is a unit of both {s} and {s}, and is built for the target\n", .{ cell, id, gop.value_ptr.platform, p.name });
        } else if (!eqlJson(a, gop.value_ptr.body, body)) {
            try out.print(a, "{s}: {s} has two bodies, for {s} and {s}\n", .{ cell, id, gop.value_ptr.platform, p.name });
        }
    }
}

fn eqlJson(a: Allocator, x: Value, y: Value) bool {
    const sx = std.json.Stringify.valueAlloc(a, x, .{}) catch return false;
    const sy = std.json.Stringify.valueAlloc(a, y, .{}) catch return false;
    return std.mem.eql(u8, sx, sy);
}

/// Every check of a cell over every platform; the problems, one line each.
fn checkCell(a: Allocator, work: std.fs.Dir, cell: []const u8, members: []const []const u8, ps: []const Platform) ![]const u8 {
    var out = std.ArrayList(u8).empty;
    var seen = std.StringHashMap(Seen).init(a);
    for (ps) |p| {
        try checkGraphs(a, work, cell, p, members, &out);
        try checkUnits(a, work, cell, p, members, &seen, &out);
    }
    return out.items;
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
    try t.expectEqualStrings("", try checkCell(a, work, cell, members, &platforms));
}

test "examples/crates: a graph and a units.json per release platform, each for its triple; a unit built for the target has an id per platform" {
    try holds("crates", &.{ "covdemo", "hook", "linked", "linkuser", "macros", "pgdemo", "protos", "selfdev", "stamped", "zdemo" });
}

test "examples/gitcrates: a graph and a units.json per release platform, each for its triple; a unit built for the target has an id per platform" {
    try holds("gitcrates", &.{"gdemo"});
}

// ---- the check itself, on files written here ---------------------------------------------------------------------

const two = [_]Platform{ platforms[0], platforms[2] };

fn put(dir: std.fs.Dir, path: []const u8, data: []const u8) !void {
    if (std.fs.path.dirname(path)) |d| try dir.makePath(d);
    try dir.writeFile(.{ .sub_path = path, .data = data });
}

/// A cell `c` with member `m`, for linux-x86_64 and macos-arm64: graphs whose one unit is built for `graph_triple[i]`, and units.json
/// files with the units `units[i]` (a JSON object's body).
fn writeCell(a: Allocator, dir: std.fs.Dir, graph_triple: [2][]const u8, units: [2][]const u8, target: [2][]const u8) !void {
    for (two, 0..) |p, i| {
        for (verbs) |v| {
            const g = try std.fmt.allocPrint(a, "{{\"version\":1,\"units\":[{{\"platform\":\"{s}\"}},{{\"platform\":null}}],\"roots\":[0]}}", .{graph_triple[i]});
            try put(dir, try std.fmt.allocPrint(a, "c/{s}/graph_m_{s}/m.{s}.json", .{ p.name, v, v }), g);
        }
        const doc = try std.fmt.allocPrint(a, "{{\"host\":\"{s}\",\"target\":\"{s}\",\"members\":{{\"m\":{{\"build\":{{}},\"test\":{{}},\"release\":{{}}}}}},\"units\":{s}}}", .{ host, target[i], units[i] });
        try put(dir, try std.fmt.allocPrint(a, "c/{s}/units.json", .{p.name}), doc);
    }
}

const script = "\"m-0.1.0:5555555555\":{\"side\":\"exec\",\"mode\":\"build\"}";

test "the check: a graph or a units.json for another triple, a target unit shared by two platforms and a host unit with two bodies are each reported" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const mac = "aarch64-apple-darwin";
    const lib_x86 = "\"m-0.1.0:1111111111\":{\"side\":\"target\"}";
    const lib_mac = "\"m-0.1.0:2222222222\":{\"side\":\"target\",\"triple\":\"aarch64-apple-darwin\"}";

    // the control: each platform's files for its triple, the host unit shared with one body
    try writeCell(a, tmp.dir, .{ table_triple, mac }, .{ "{" ++ lib_x86 ++ "," ++ script ++ "}", "{" ++ lib_mac ++ "," ++ script ++ "}" }, .{ table_triple, mac });
    try t.expectEqualStrings("", try checkCell(a, tmp.dir, "c", &.{"m"}, &two));

    // macos-arm64's graphs made for linux x86_64
    try writeCell(a, tmp.dir, .{ table_triple, table_triple }, .{ "{" ++ lib_x86 ++ "}", "{" ++ lib_mac ++ "}" }, .{ table_triple, mac });
    try t.expectEqualStrings(
        "c macos-arm64 m build: a unit for x86_64-unknown-linux-gnu in the graph for aarch64-apple-darwin\n" ++
            "c macos-arm64 m test: a unit for x86_64-unknown-linux-gnu in the graph for aarch64-apple-darwin\n" ++
            "c macos-arm64 m release: a unit for x86_64-unknown-linux-gnu in the graph for aarch64-apple-darwin\n",
        try checkCell(a, tmp.dir, "c", &.{"m"}, &two),
    );

    // macos-arm64's units.json for the table's target, its target unit under linux x86_64's id and body
    try writeCell(a, tmp.dir, .{ table_triple, mac }, .{ "{" ++ lib_x86 ++ "}", "{" ++ lib_x86 ++ "}" }, .{ table_triple, table_triple });
    try t.expectEqualStrings(
        "c macos-arm64: units.json is for host x86_64-unknown-linux-gnu and target x86_64-unknown-linux-gnu, not x86_64-unknown-linux-gnu and aarch64-apple-darwin\n" ++
            "c macos-arm64: m-0.1.0:1111111111 names the triple -, not aarch64-apple-darwin\n" ++
            "c: m-0.1.0:1111111111 is a unit of both linux-x86_64 and macos-arm64, and is built for the target\n",
        try checkCell(a, tmp.dir, "c", &.{"m"}, &two),
    );

    // the host unit under one id with two bodies, a host unit that names a triple, a member and a verb missing, a graph of no target unit
    const other_script = "\"m-0.1.0:5555555555\":{\"side\":\"exec\",\"mode\":\"run-custom-build\",\"triple\":\"aarch64-apple-darwin\"}";
    try writeCell(a, tmp.dir, .{ table_triple, mac }, .{ "{" ++ lib_x86 ++ "," ++ script ++ "}", "{" ++ lib_mac ++ "," ++ other_script ++ "}" }, .{ table_triple, mac });
    try put(tmp.dir, "c/linux-x86_64/units.json", "{\"host\":\"" ++ host ++ "\",\"target\":\"" ++ table_triple ++ "\",\"members\":{\"m\":{\"build\":{}}},\"units\":{" ++ lib_x86 ++ "," ++ script ++ "}}");
    try put(tmp.dir, "c/linux-x86_64/graph_m_test/m.test.json", "{\"version\":1,\"units\":[{\"platform\":null}],\"roots\":[0]}");
    try t.expectEqualStrings(
        "c linux-x86_64 m test: no unit is built for x86_64-unknown-linux-gnu\n" ++
            "c linux-x86_64: units.json has no test of m\n" ++
            "c linux-x86_64: units.json has no release of m\n" ++
            "c macos-arm64: m-0.1.0:5555555555 names the triple aarch64-apple-darwin, not -\n" ++
            "c: m-0.1.0:5555555555 has two bodies, for linux-x86_64 and macos-arm64\n",
        try checkCell(a, tmp.dir, "c", &.{"m"}, &two),
    );
    try put(tmp.dir, "c/linux-x86_64/units.json", "{\"host\":\"" ++ host ++ "\",\"target\":\"" ++ table_triple ++ "\",\"members\":{},\"units\":{" ++ lib_x86 ++ "," ++ script ++ "}}");
    try t.expect(std.mem.indexOf(u8, try checkCell(a, tmp.dir, "c", &.{"m"}, &two), "c linux-x86_64: units.json has no member m\n") != null);

    // a graph named for another package, and a directory with two graphs
    try tmp.dir.rename("c/macos-arm64/graph_m_build/m.build.json", "c/macos-arm64/graph_m_build/n.build.json");
    const named = try checkCell(a, tmp.dir, "c", &.{"m"}, &two);
    try t.expect(std.mem.indexOf(u8, named, "c macos-arm64 m build: the graph is n.build.json, not m.build.json\n") != null);
    try put(tmp.dir, "c/macos-arm64/graph_m_build/m.build.json", "{}");
    try t.expectError(error.TwoGraphs, checkCell(a, tmp.dir, "c", &.{"m"}, &two));
    try tmp.dir.deleteTree("c/macos-arm64/graph_m_build");
    try tmp.dir.makePath("c/macos-arm64/graph_m_build");
    try t.expectError(error.NoGraph, checkCell(a, tmp.dir, "c", &.{"m"}, &two));
}
