//! reconfigure.zig: the rows of table `configured` of a delta. A row of the base graph outside the closure of what the edits touch is the
//! base's own, and one inside it is made again; the tests alter a row of the base (its rule), so that the row that was kept and the row that was
//! made again differ.

const std = @import("std");
const Allocator = std.mem.Allocator;
const bg = @import("buck2_graph");
const base = @import("base.zig");
const delta = @import("delta.zig");
const kit = @import("kit_test.zig");
const ct = bg.configured;
const table = bg.graph.table;
const t = std.testing;

/// `rows` with the rule of each node row of the target `label` altered, so that it is no row a configuration would make.
fn tamperRule(a: Allocator, rows: []const table.Entry, label: []const u8) ![]const table.Entry {
    const out = try a.dupe(table.Entry, rows);
    var n: usize = 0;
    for (out) |*e| {
        if (e.key[0] != ct.node_row) continue;
        var node = try ct.decodeNode(a, e.value);
        if (!std.mem.eql(u8, node.label, label)) continue;
        node.rule = "tampered";
        e.value = try ct.encodeNode(a, node);
        n += 1;
    }
    try t.expect(n > 0);
    return out;
}

/// The rules of the node rows of the target `label` among `rows`, joined by spaces, in the order of the rows.
fn rulesOf(a: Allocator, rows: []const table.Entry, label: []const u8) ![]const u8 {
    var rules: std.ArrayList([]const u8) = .empty;
    for (rows) |e| {
        if (e.key[0] != ct.node_row) continue;
        const node = try ct.decodeNode(a, e.value);
        if (std.mem.eql(u8, node.label, label)) try rules.append(a, node.rule);
    }
    return std.mem.join(a, " ", rules.items);
}

/// Whether a target row of `label` is among `rows`.
fn hasTarget(rows: []const table.Entry, label: []const u8) !bool {
    for (rows) |e| {
        if (e.key[0] != ct.target_row) continue;
        if (std.mem.eql(u8, (try ct.decodeTarget(e.value)).label, label)) return true;
    }
    return false;
}

test "reconfigure: the rows of targets an edit does not reach are the base's own, and those of the targets it reaches are made again" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const before = try kit.world(a);
    var old: kit.Fixture = undefined;
    try old.init(a, before);
    var b = try kit.baseOf(a, &old, kit.configure);
    // The rows of `p:base` (for the platform and for the execution platform) and of `p:own` are altered: the edit of `q/BUCK` reaches
    // neither, so the delta leaves the alterations in the graph.
    b.configured = try tamperRule(a, try tamperRule(a, b.configured.?, "root//p:base"), "root//p:own");

    // `q` gains a target, and the target that depends on it (`root//:all` on `q:top`) is made again with it.
    const q = try std.mem.concat(a, u8, &.{ kit.q_build, "lib(name = \"extra\", deps = [\":solo\"])\n" });
    var new: kit.Fixture = undefined;
    try new.init(a, try kit.replacing(a, before, "q/BUCK", q));
    var why: []const u8 = "";
    var made = try delta.delta(a, new.options(t.allocator, kit.configure), b, &.{"q/BUCK"}, &why);
    defer made.graph.deinit();
    try t.expectEqual(@as(usize, 1), made.evaluated);
    const rows = made.graph.configured.?;
    try t.expectEqualStrings("tampered tampered", try rulesOf(a, rows, "root//p:base"));
    try t.expectEqualStrings("tampered", try rulesOf(a, rows, "root//p:own"));
    try t.expectEqualStrings("root//defs.bzl:lib", try rulesOf(a, rows, "root//q:extra"));
    try t.expectEqualStrings("root//defs.bzl:lib", try rulesOf(a, rows, "root//:all"));
    try t.expect(try hasTarget(rows, "root//q:extra"));
    try t.expect(try hasTarget(rows, "root//p:base"));
}

test "reconfigure: an edit of a source file makes the rows of the targets that read it again, and of those that depend on them, and no other" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const before = try kit.world(a);
    var old: kit.Fixture = undefined;
    try old.init(a, before);
    var b = try kit.baseOf(a, &old, kit.configure);
    // `p/base.c` is read by `p:base` and `p:globbed`; `p:lib`, `p:gen` (an execution dependency) and, through `p:lib`, `q:top` and
    // `root//:all` depend on `p:base`. `p:own`, `p:viaext` and `q:solo` reach none of them.
    for ([_][]const u8{ "root//p:base", "root//p:globbed", "root//p:lib", "root//p:gen", "root//q:top", "root//:all", "root//p:own", "root//p:viaext", "root//q:solo" }) |label| {
        b.configured = try tamperRule(a, b.configured.?, label);
    }
    // The bytes of the source change and its size does not: no package is evaluated again.
    var new: kit.Fixture = undefined;
    try new.init(a, try kit.replacing(a, before, "p/base.c", "int bass;\n"));
    var why: []const u8 = "";
    var made = try delta.delta(a, new.options(t.allocator, kit.configure), b, &.{"p/base.c"}, &why);
    defer made.graph.deinit();
    try t.expectEqual(@as(usize, 0), made.evaluated);
    const rows = made.graph.configured.?;
    for ([_][]const u8{ "root//p:base", "root//p:globbed", "root//p:lib", "root//p:gen", "root//q:top", "root//:all" }) |label| {
        try t.expect(!std.mem.containsAtLeast(u8, try rulesOf(a, rows, label), 1, "tampered"));
    }
    for ([_][]const u8{ "root//p:own", "root//p:viaext", "root//q:solo" }) |label| {
        try t.expectEqualStrings("tampered", try rulesOf(a, rows, label));
    }
    // The target rows are those the base's: every one is still there.
    try t.expect(try hasTarget(rows, "root//p:base"));
    try t.expect(try hasTarget(rows, "root//q:solo"));
    // The node row of `base` for the execution platform is made again with the one for the platform, as `gen` reaches it.
    try t.expect(!std.mem.containsAtLeast(u8, try rulesOf(a, rows, "root//p:base"), 1, "tampered"));
}

test "reconfigure: an edit of a package that holds a configuration target makes every row again" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const before = try kit.world(a);
    var old: kit.Fixture = undefined;
    try old.init(a, before);
    var b = try kit.baseOf(a, &old, kit.configure);
    b.configured = try tamperRule(a, b.configured.?, "root//q:solo");
    const build = try std.mem.concat(a, u8, &.{ kit.cfg_build, "constraint_value(name = \"win_os\", constraint_setting = \":os\")\n" });
    var new: kit.Fixture = undefined;
    try new.init(a, try kit.replacing(a, before, "cfg/BUCK", build));
    var why: []const u8 = "";
    var made = try delta.delta(a, new.options(t.allocator, kit.configure), b, &.{"cfg/BUCK"}, &why);
    defer made.graph.deinit();
    try t.expectEqualStrings("root//defs.bzl:lib", try rulesOf(a, made.graph.configured.?, "root//q:solo"));
}

test "reconfigure: a node row of a package the graph does not hold makes every row again when a path is edited, and not when none is" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // `b:viaother` depends on a target of the cell `other`, whose packages the graph does not hold (it lists those of the root cell).
    const with_other = try kit.replacing(a, try kit.world(a), "other/BUCK", kit.other_build);
    const before = try kit.adding(a, with_other, "b/BUCK", "load(\"//:defs.bzl\", \"lib\")\nlib(name = \"viaother\", deps = [\"other//:o\"])\n");
    var old: kit.Fixture = undefined;
    try old.init(a, before);
    var b = try kit.baseOf(a, &old, kit.configure);
    try t.expect(try hasTarget(b.configured.?, "root//b:viaother"));
    b.configured = try tamperRule(a, b.configured.?, "root//q:solo");
    var why: []const u8 = "";

    // No path edited: the base's rows hold, the altered one among them.
    var same = try delta.delta(a, old.options(t.allocator, kit.configure), b, &.{}, &why);
    defer same.graph.deinit();
    try t.expectEqualStrings("tampered", try rulesOf(a, same.graph.configured.?, "root//q:solo"));

    // A path edited: nothing says what `other//`'s build file read, so every row is made again.
    const after = try kit.replacing(a, before, "docs/notes.txt", "other notes, longer\n");
    var new: kit.Fixture = undefined;
    try new.init(a, after);
    var made = try delta.delta(a, new.options(t.allocator, kit.configure), b, &.{"docs/notes.txt"}, &why);
    defer made.graph.deinit();
    try t.expectEqualStrings("root//defs.bzl:lib", try rulesOf(a, made.graph.configured.?, "root//q:solo"));
}

test "reconfigure: a node row of a package of an external cell is not a package the edits leave unknown" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const before = try kit.world(a);
    var old: kit.Fixture = undefined;
    try old.init(a, before);
    var b = try kit.baseOf(a, &old, kit.configure);
    // `p:viaext` reaches `ext//pkg:e`, a node of an external cell, and the rows are still the base's after an edit of a path.
    b.configured = try tamperRule(a, b.configured.?, "root//q:solo");
    var new: kit.Fixture = undefined;
    try new.init(a, try kit.replacing(a, before, "docs/notes.txt", "other notes, longer\n"));
    var why: []const u8 = "";
    var made = try delta.delta(a, new.options(t.allocator, kit.configure), b, &.{"docs/notes.txt"}, &why);
    defer made.graph.deinit();
    try t.expectEqualStrings("tampered", try rulesOf(a, made.graph.configured.?, "root//q:solo"));
    try t.expectEqualStrings("ext//defs.bzl:ext_lib", try rulesOf(a, made.graph.configured.?, "ext//pkg:e"));
}

test "reconfigure: a node row the base lacks, though another row names it as a dependency, is left out, and the rows that name it are kept" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const before = try kit.world(a);
    var old: kit.Fixture = undefined;
    try old.init(a, before);
    var b = try kit.baseOf(a, &old, kit.configure);
    // The node row of `p:base` for the platform is gone from the base, and `p:base`'s target row and the node row of `p:lib` name it still.
    var gone: ?[]const u8 = null;
    for (b.configured.?) |e| {
        if (e.key[0] != ct.node_row) continue;
        const node = try ct.decodeNode(a, e.value);
        if (std.mem.startsWith(u8, node.configured, "root//p:base (root//cfg:linux#")) gone = e.key;
    }
    b.configured = try kit.tampered(a, b.configured.?, gone.?, null);
    var new: kit.Fixture = undefined;
    try new.init(a, try kit.replacing(a, before, "docs/notes.txt", "other notes, longer\n"));
    var why: []const u8 = "";
    var made = try delta.delta(a, new.options(t.allocator, kit.configure), b, &.{"docs/notes.txt"}, &why);
    defer made.graph.deinit();
    const rows = made.graph.configured.?;
    try t.expectEqual(b.configured.?.len, rows.len);
    try t.expect(try hasTarget(rows, "root//p:base"));
    // The node rows of `p:base` that remain are those for the execution platform.
    try t.expect(std.mem.indexOf(u8, try rulesOf(a, rows, "root//p:base"), "defs.bzl:lib") != null);
    try t.expectEqualStrings("root//defs.bzl:lib", try rulesOf(a, rows, "root//p:lib"));
}
