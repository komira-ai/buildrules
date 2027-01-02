//! The rows of table `configured` (configured.zig) of kit_test.zig's checkout, read back with graphstore's decoder: which targets have a
//! target row and which do not, the node rows a dependency, an execution dependency and a dependency in an external cell reach, the parts each
//! holds and each kind of read, a target whose own platform is no platform, a platform that is no platform, a package that does not evaluate,
//! the rows of some targets only, and an allocation refused at each call site.

const std = @import("std");
const Allocator = std.mem.Allocator;
const tree = @import("tree");
const labels = @import("labels");
const bg = @import("buck2_graph");
const configured = @import("configured.zig");
const kit = @import("kit_test.zig");
const ct = bg.configured;
const gs = bg.graph;
const t = std.testing;

/// What `configured.rows` reads of the checkout `f`, its sessions from `gpa`.
fn repoOf(f: *kit.Fixture, files: tree.Tree) configured.Repository {
    return .{ .files = files, .external = &f.mounts, .rules = f.rules, .resolver = f.resolver };
}

fn packagesOf(a: Allocator, dirs: []const []const u8) ![]const labels.CellPath {
    const out = try a.alloc(labels.CellPath, dirs.len);
    for (dirs, out) |d, *p| p.* = .{ .cell = "root", .path = d };
    return out;
}

/// The rows of the packages `dirs` of `files`, configured as `options` says.
fn rowsOf(a: Allocator, gpa: Allocator, files: []const kit.File, dirs: []const []const u8, options: configured.Configure, why: *[]const u8) ![]const gs.table.Entry {
    var f: kit.Fixture = undefined;
    try f.init(a, files);
    return configured.rows(a, gpa, repoOf(&f, f.repo.tree()), try packagesOf(a, dirs), options, null, why);
}

/// What the rows say, one line each, sorted: `target <label> -> <configured>`, and `node <configured> <rule> deps=<deps> exec=<platform>`.
fn describe(a: Allocator, rows: []const gs.table.Entry) ![]const u8 {
    var lines: std.ArrayList([]const u8) = .empty;
    for (rows, 0..) |e, i| {
        if (i > 0) try t.expect(std.mem.lessThan(u8, rows[i - 1].key, e.key));
        switch (e.key[0]) {
            ct.target_row => {
                const x = try ct.decodeTarget(e.value);
                try t.expectEqualSlices(u8, &ct.key(ct.target_row, gs.table.keys.h64(x.label)), e.key);
                try lines.append(a, try std.fmt.allocPrint(a, "target {s} -> {s}", .{ x.label, x.configured }));
            },
            ct.node_row => {
                const n = try ct.decodeNode(a, e.value);
                try t.expectEqualSlices(u8, &ct.key(ct.node_row, gs.table.keys.h64(n.configured)), e.key);
                const exec = if (n.execution) |x| x.name else "-";
                try lines.append(a, try std.fmt.allocPrint(a, "node {s} {s} deps={s} exec={s}", .{ n.configured, n.rule, try std.mem.join(a, ",", n.deps), exec }));
            },
            else => return error.TestUnexpectedResult,
        }
    }
    std.mem.sort([]const u8, lines.items, {}, struct {
        fn less(_: void, x: []const u8, y: []const u8) bool {
            return std.mem.lessThan(u8, x, y);
        }
    }.less);
    return std.mem.join(a, "\n", lines.items);
}

/// `text` with each configuration hash (`#` and the hex digits after it) cut, so that a test does not pin them.
pub fn unhashed(a: Allocator, text: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < text.len) : (i += 1) {
        try out.append(a, text[i]);
        if (text[i] != '#') continue;
        while (i + 1 < text.len and std.ascii.isHex(text[i + 1])) i += 1;
    }
    return out.items;
}

test "configured: a target row for each target configured for the platform, a node row for each configured node reached" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var why: []const u8 = "";
    const rows = try rowsOf(a, t.allocator, try kit.world(a), &.{ "p", "cfg" }, kit.configure, &why);
    // Not `never` (incompatible) nor `bad` (a dependency incompatible), nor the configuration rules of `cfg`. `base` twice: the target's
    // and the execution dependency's, for the execution platform. `own` for the platform given, not its own. `viaext` reaches the
    // node of a target of the external cell. Only `gen`, which has an execution dependency, resolves an execution platform.
    try t.expectEqualStrings(
        \\node ext//pkg:e (root//cfg:linux#) ext//defs.bzl:ext_lib deps= exec=-
        \\node root//p:base (root//cfg:exec#) root//defs.bzl:lib deps= exec=-
        \\node root//p:base (root//cfg:linux#) root//defs.bzl:lib deps= exec=-
        \\node root//p:gen (root//cfg:linux#) root//defs.bzl:gen deps=root//p:base (root//cfg:exec#) exec=exec
        \\node root//p:globbed (root//cfg:linux#) root//defs.bzl:lib deps= exec=-
        \\node root//p:lib (root//cfg:linux#) root//defs.bzl:lib deps=root//p:base (root//cfg:linux#) exec=-
        \\node root//p:own (root//cfg:linux#) root//defs.bzl:lib deps= exec=-
        \\node root//p:viaext (root//cfg:linux#) root//defs.bzl:lib deps=ext//pkg:e (root//cfg:linux#) exec=-
        \\target root//p:base -> root//p:base (root//cfg:linux#)
        \\target root//p:gen -> root//p:gen (root//cfg:linux#)
        \\target root//p:globbed -> root//p:globbed (root//cfg:linux#)
        \\target root//p:lib -> root//p:lib (root//cfg:linux#)
        \\target root//p:own -> root//p:own (root//cfg:linux#)
        \\target root//p:viaext -> root//p:viaext (root//cfg:linux#)
    , try unhashed(a, try describe(a, rows)));

    // The node row of base holds its parts: its source and the modules its package loaded, each with what it saw, and the engine.
    var found = false;
    for (rows) |e| {
        if (e.key[0] != ct.node_row) continue;
        const n = try ct.decodeNode(a, e.value);
        if (!std.mem.startsWith(u8, n.configured, "root//p:base (root//cfg:linux#")) continue;
        found = true;
        try t.expectEqualStrings("root//p:base", n.label);
        try t.expectEqual(@as(usize, 1), n.sources.len);
        try t.expectEqualStrings("p/base.c", n.sources[0].path);
        try t.expectEqualSlices(u8, &tree.sha256("int base;\n"), &n.sources[0].seen.file);
        // RULES.toml's `globals` and the rule file the build file loads.
        try t.expectEqual(@as(usize, 2), n.modules.len);
        try t.expectEqualStrings("defs.bzl", n.modules[0].path);
        try t.expectEqualStrings("prelude/prelude.bzl", n.modules[1].path);
        try t.expectEqualStrings("engine 1", n.engine);
        try t.expectEqualStrings("root//cfg:linux", n.configuration.name);
        var names: std.ArrayList([]const u8) = .empty;
        for (n.attributes) |x| try names.append(a, x.name);
        try t.expect(std.mem.indexOf(u8, try std.mem.join(a, " ", names.items), "deps") != null);
    }
    try t.expect(found);
}

test "configured: with no platform given, a target with its own is configured, the others are not" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var why: []const u8 = "";
    const rows = try rowsOf(a, t.allocator, try kit.world(a), &.{"p"}, .{ .engine = "engine 1" }, &why);
    try t.expectEqualStrings(
        \\node root//p:own (root//cfg:linux#) root//defs.bzl:lib deps= exec=-
        \\target root//p:own -> root//p:own (root//cfg:linux#)
    , try unhashed(a, try describe(a, rows)));
}

test "configured: a target whose own platform is no platform, and one whose detector's is no label, have no row" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var why: []const u8 = "";
    // In `d`, `lost` names a platform target that does not exist, and `x` gets the platform RULES.toml's detector gives `d`, whose target is
    // no label: neither is configured. `p:own` still is.
    const world = try kit.world(a);
    const named = try std.mem.replaceOwned(u8, a, kit.textOf(world, "RULES.toml").?, "[platforms]\n", "[platforms]\nbad = \"not a label\"\n");
    const rules = try std.mem.concat(a, u8, &.{ named, "\n[[platform_detectors]]\npath = \"d\"\nplatform = \"bad\"\n" });
    var files = try kit.replacing(a, world, "RULES.toml", rules);
    files = try kit.adding(a, files, "d/BUCK", "load(\"//:defs.bzl\", \"lib\")\nlib(name = \"lost\", default_target_platform = \"//cfg:nowhere\")\nlib(name = \"x\")\n");
    const rows = try rowsOf(a, t.allocator, files, &.{ "d", "p" }, .{ .engine = "engine 1" }, &why);
    try t.expectEqualStrings(
        \\node root//p:own (root//cfg:linux#) root//defs.bzl:lib deps= exec=-
        \\target root//p:own -> root//p:own (root//cfg:linux#)
    , try unhashed(a, try describe(a, rows)));
}

test "configured: a node row holds a read of a file, of a symlink, and one that failed, by its class" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var why: []const u8 = "";
    const files = try kit.adding(a, try kit.adding(a, try kit.adding(a, try kit.world(a), "r/BUCK", "load(\"//:defs.bzl\", \"lib\")\nlib(name = \"t\", srcs = [\"bad.c\", \"good.c\", \"link\"])\n"), "r/bad.c", "bad\n"), "r/good.c", "good\n");
    var f: kit.Fixture = undefined;
    try f.init(a, files);
    // A symlink is a file of the package (engine/attrs); its read is of another kind than a file's.
    try f.repo.addSymlink("r/link", "good.c");
    // The digest of `r/bad.c` fails: its read is the failure's class.
    var faulty: kit.Fault = .{ .inner = f.repo.tree(), .digest = "r/bad.c" };
    const rows = try configured.rows(a, t.allocator, repoOf(&f, faulty.asTree()), try packagesOf(a, &.{"r"}), kit.configure, null, &why);
    var seen: std.ArrayList([]const u8) = .empty;
    for (rows) |e| {
        if (e.key[0] != ct.node_row) continue;
        const n = try ct.decodeNode(a, e.value);
        for (n.sources) |r| try seen.append(a, try std.fmt.allocPrint(a, "{s} {s}{s}", .{ r.path, @tagName(r.seen), if (r.seen == .failed) try std.mem.concat(a, u8, &.{ " ", r.seen.failed }) else "" }));
    }
    try t.expectEqualStrings("r/bad.c failed unreadable\nr/good.c file\nr/link other", try std.mem.join(a, "\n", seen.items));
}

test "configured: a package that does not evaluate gives no row, and the others theirs" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var why: []const u8 = "";
    const world = try kit.world(a);
    // `d` fails to evaluate: its targets have no row, and `p`'s still do.
    const files = try kit.adding(a, world, "d/BUCK", "fail(\"boom\")\n");
    const rows = try rowsOf(a, t.allocator, files, &.{ "d", "p" }, kit.configure, &why);
    const all = try rowsOf(a, t.allocator, world, &.{"p"}, kit.configure, &why);
    try t.expectEqualStrings(try describe(a, all), try describe(a, rows));
}

test "configured: a platform that is no platform target refuses every row, with the configuration's message" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var why: []const u8 = "";
    const nowhere: labels.Label = .{ .cell = "root", .package = "cfg", .name = "nowhere" };
    try t.expectError(error.Refused, rowsOf(a, t.allocator, try kit.world(a), &.{"p"}, .{ .platform = nowhere, .engine = "engine 1" }, &why));
    try t.expect(std.mem.indexOf(u8, why, "nowhere") != null);
}

test "configured: only the targets asked for are configured, and a node whose row is kept is not reached again" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var why: []const u8 = "";
    var f: kit.Fixture = undefined;
    try f.init(a, try kit.world(a));
    var targets: std.StringHashMapUnmanaged(void) = .empty;
    try targets.put(a, "root//p:lib", {});
    try targets.put(a, "root//p:own", {});
    // The node of `base` for the platform is held by the base graph's rows: `lib` is configured again, and reaches `base` no more.
    const all = try configured.made(a, t.allocator, repoOf(&f, f.repo.tree()), try packagesOf(a, &.{"p"}), kit.configure, null, &why);
    var kept: std.StringHashMapUnmanaged(void) = .empty;
    for (all.nodes) |n| {
        if (std.mem.startsWith(u8, n.configured, "root//p:base (root//cfg:linux#")) try kept.put(a, n.configured, {});
    }
    try t.expectEqual(@as(u32, 1), kept.count());
    const only: configured.Only = .{ .targets = &targets, .kept = &kept };
    const made = try configured.made(a, t.allocator, repoOf(&f, f.repo.tree()), try packagesOf(a, &.{ "p", "q" }), kit.configure, only, &why);
    const rows = try configured.entries(a, made);
    try t.expectEqualStrings(
        \\node root//p:lib (root//cfg:linux#) root//defs.bzl:lib deps=root//p:base (root//cfg:linux#) exec=-
        \\node root//p:own (root//cfg:linux#) root//defs.bzl:lib deps= exec=-
        \\target root//p:lib -> root//p:lib (root//cfg:linux#)
        \\target root//p:own -> root//p:own (root//cfg:linux#)
    , try unhashed(a, try describe(a, rows)));
    // Each row is followed by what a delta follows of it.
    for (made.nodes) |n| {
        if (std.mem.startsWith(u8, n.configured, "root//p:lib ")) {
            try t.expectEqual(@as(usize, 1), n.deps.len);
            try t.expect(std.mem.startsWith(u8, n.deps[0], "root//p:base (root//cfg:linux#"));
        }
    }
}

const Swept = struct {
    fn run(_: void, a: Allocator, refused: bool) !void {
        var why: []const u8 = "";
        const files = try kit.world(a);
        const rows = try rowsOf(a, a, files, &.{ "p", "cfg" }, kit.configure, &why);
        const nowhere: labels.Label = .{ .cell = "root", .package = "cfg", .name = "nowhere" };
        if (rowsOf(a, a, files, &.{"p"}, .{ .platform = nowhere, .engine = "engine 1" }, &why)) |_| return error.TestUnexpectedResult else |e| if (e != error.Refused) return e;
        const own = try rowsOf(a, a, files, &.{"p"}, .{ .engine = "engine 1" }, &why);
        if (refused) return;
        try t.expectEqual(@as(usize, 14), rows.len);
        try t.expectEqual(@as(usize, 2), own.len);
    }
};

test "configured: with each allocation refused in turn, the rows run out of memory or are made" {
    try kit.sweep({}, Swept.run);
}

/// `madeIn` of the packages `cfg`, `m` and `x` (which fails) of kit_test.zig's `mini`, each allocation refused in turn, the evaluation of the
/// packages' included: `made` gives that evaluation an arena, which asks for memory only when a chunk is full.
const SweptIn = struct {
    repo: configured.Repository,
    packages: []const labels.CellPath,
    /// The rows a run that refuses nothing makes.
    want: []const gs.table.Entry,

    fn run(s: SweptIn, a: Allocator, refused: bool) !void {
        var why: []const u8 = "";
        const made = try configured.madeIn(a, a, a, s.repo, s.packages, kit.configure, null, &why);
        const rows = try configured.entries(a, made);
        if (refused) return;
        try kit.expectSameRows(s.want, rows);
    }
};

test "configured: with each allocation of the packages' evaluation refused in turn, the rows run out of memory or are made" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: kit.Fixture = undefined;
    try f.init(a, try kit.mini(a));
    const repo = repoOf(&f, f.repo.tree());
    const packages = try packagesOf(a, &.{ "cfg", "m", "x" });
    var why: []const u8 = "";
    const want = try configured.rows(a, t.allocator, repo, packages, kit.configure, null, &why);
    // The two targets of `m`, each with a node row of its own; the targets of `cfg` and the package `x` give none.
    try t.expectEqual(@as(usize, 4), want.len);
    try kit.sweep(SweptIn{ .repo = repo, .packages = packages, .want = want }, SweptIn.run);
}
