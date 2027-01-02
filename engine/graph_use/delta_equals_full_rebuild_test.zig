//! A delta equals a full rebuild: for each kind of edit, the graph written as a delta on the base graph of the checkout before the edit has, at
//! the new trunk, every table of the graph a full run writes of the checkout after it, row for row (kit_test.zig's `scenario`), and only the
//! packages the edit touches were evaluated again.

const std = @import("std");
const Allocator = std.mem.Allocator;
const kit = @import("kit_test.zig");
const produce = @import("produce.zig");
const t = std.testing;

fn counts(s: kit.Stats, packages: usize, evaluated: usize, reused: usize, failed: usize) !void {
    try t.expectEqual(packages, s.packages);
    try t.expectEqual(evaluated, s.evaluated);
    try t.expectEqual(reused, s.reused);
    try t.expectEqual(failed, s.failed.len);
}

test "delta_equals_full: an edit of the rule file that changes a target's attributes evaluates the packages that load it again, and no other" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const before = try kit.world(a);
    // `lib`'s `mode` defaults to another value: the `attrs` row of every `lib` target changes. `cfg` does not load the file.
    const defs = try std.mem.replaceOwned(u8, a, kit.defs_bzl, "default = \"a\"", "default = \"b\"");
    const after = try kit.replacing(a, before, "defs.bzl", defs);
    try counts(try kit.scenario(a, before, after, &.{"defs.bzl"}, kit.configure), 4, 3, 1, 0);
}

test "delta_equals_full: an edit of a build file that adds a target and a dependency evaluates that package again, and no other" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const before = try kit.world(a);
    const build = try std.mem.replaceOwned(u8, a, kit.p_build, "lib(name = \"lib\", deps = [\":base\"], visibility = [\"PUBLIC\"])\n", "lib(name = \"extra\", deps = [\":base\"])\nlib(name = \"lib\", deps = [\":base\", \":extra\"], visibility = [\"PUBLIC\"])\n");
    const after = try kit.replacing(a, before, "p/BUCK", build);
    try counts(try kit.scenario(a, before, after, &.{"p/BUCK"}, kit.configure), 4, 1, 3, 0);
}

test "delta_equals_full: an edit of a source file's bytes that keeps its size evaluates no package again, and changes its files row" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const before = try kit.world(a);
    const after = try kit.replacing(a, before, "p/base.c", "int bass;\n");
    try counts(try kit.scenario(a, before, after, &.{"p/base.c"}, kit.configure), 4, 0, 4, 0);
}

test "delta_equals_full: an edit of a source file that changes its size evaluates the package that stat-ed it again" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const before = try kit.world(a);
    const after = try kit.replacing(a, before, "p/base.c", "int base; int more;\n");
    try counts(try kit.scenario(a, before, after, &.{"p/base.c"}, kit.configure), 4, 1, 3, 0);
}

test "delta_equals_full: a build file that is new makes a package, evaluated, and the others are reused" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const before = try kit.world(a);
    const after = try kit.adding(a, before, "n/BUCK", "load(\"//:defs.bzl\", \"lib\")\nlib(name = \"fresh\", deps = [\"//p:base\"])\n");
    try counts(try kit.scenario(a, before, after, &.{"n/BUCK"}, kit.configure), 5, 1, 4, 0);
}

test "delta_equals_full: a build file that is removed removes its package and its targets, and evaluates nothing" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const before = try kit.world(a);
    // `root//:all` depends on `root//q:top`, whose package is gone: its configuration is refused.
    const after = try kit.removing(a, before, "q/BUCK");
    try counts(try kit.scenario(a, before, after, &.{"q/BUCK"}, kit.configure), 3, 0, 3, 0);
}

test "delta_equals_full: an edit that lists a file whose bytes did not change evaluates no package again" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const before = try kit.world(a);
    try counts(try kit.scenario(a, before, before, &.{"p/BUCK"}, kit.configure), 4, 0, 4, 0);
    try counts(try kit.scenario(a, before, before, &.{}, kit.configure), 4, 0, 4, 0);
}

test "delta_equals_full: an edit of a file that no package reads changes no package's rows" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const before = try kit.world(a);
    const after = try kit.replacing(a, before, "docs/notes.txt", "other notes, longer\n");
    try counts(try kit.scenario(a, before, after, &.{"docs/notes.txt"}, kit.configure), 4, 0, 4, 0);
}

test "delta_equals_full: an edit of RULES.toml evaluates every package again" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const before = try kit.world(a);
    const rules = try std.mem.concat(a, u8, &.{ kit.textOf(before, "RULES.toml").?, "# nothing else changes\n" });
    const after = try kit.replacing(a, before, "RULES.toml", rules);
    try counts(try kit.scenario(a, before, after, &.{"RULES.toml"}, kit.configure), 4, 4, 0, 0);
}

test "delta_equals_full: an edit of a package that holds a configuration target configures every target again" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const before = try kit.world(a);
    const build = try std.mem.concat(a, u8, &.{ kit.cfg_build, "constraint_value(name = \"win_os\", constraint_setting = \":os\")\n" });
    const after = try kit.replacing(a, before, "cfg/BUCK", build);
    try counts(try kit.scenario(a, before, after, &.{"cfg/BUCK"}, kit.configure), 4, 1, 3, 0);
}

test "delta_equals_full: a file added to a directory a build file listed evaluates that package again" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const before = try kit.world(a);
    const after = try kit.adding(a, before, "p/more.c", "int more;\n");
    try counts(try kit.scenario(a, before, after, &.{"p/more.c"}, kit.configure), 4, 1, 3, 0);
}

test "delta_equals_full: a package whose edit makes it fail is a failed package, and its targets are gone" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const before = try kit.world(a);
    const after = try kit.replacing(a, before, "q/BUCK", "fail(\"boom\")\n");
    const s = try kit.scenario(a, before, after, &.{"q/BUCK"}, kit.configure);
    try counts(s, 4, 1, 3, 1);
    try t.expectEqualStrings("root//q", s.failed[0].package);
}

test "delta_equals_full: a package that failed in the base is evaluated again, whatever the edit, and a fixed one has its targets back" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const good = try kit.world(a);
    const broken = try kit.replacing(a, good, "q/BUCK", "fail(\"boom\")\n");
    // An edit elsewhere: the failed package is still evaluated, and still fails.
    const notes = try kit.replacing(a, broken, "docs/notes.txt", "other notes, longer\n");
    try counts(try kit.scenario(a, broken, notes, &.{"docs/notes.txt"}, kit.configure), 4, 1, 3, 1);
    // The edit that fixes it.
    try counts(try kit.scenario(a, broken, good, &.{"q/BUCK"}, kit.configure), 4, 1, 3, 0);
}

test "delta_equals_full: several edits at once, a base with no table configured, and no table configured at all, each equal a full rebuild" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const before = try kit.world(a);
    var after = try kit.replacing(a, before, "p/BUCK", try std.mem.concat(a, u8, &.{ kit.p_build, "lib(name = \"more\", deps = [\":lib\"], visibility = [\"PUBLIC\"])\n" }));
    after = try kit.adding(a, after, "n/BUCK", "load(\"//:defs.bzl\", \"lib\")\nlib(name = \"fresh\", deps = [\"//p:more\"])\n");
    after = try kit.removing(a, after, "q/BUCK");
    after = try kit.replacing(a, after, "p/base.c", "int bass;\n");
    after = try kit.replacing(a, after, "docs/notes.txt", "other\n");
    const edited = [_][]const u8{ "p/BUCK", "n/BUCK", "q/BUCK", "p/base.c", "docs/notes.txt" };
    // `p` is evaluated again and `n` is new; `root` and `cfg` are reused.
    try counts(try kit.scenario(a, before, after, &edited, kit.configure), 4, 2, 2, 0);
    // The base has no table `configured`: every row of the delta's is new.
    try counts(try kit.scenarioFrom(a, before, null, after, &edited, kit.configure), 4, 2, 2, 0);
    // Neither has.
    try counts(try kit.scenario(a, before, after, &edited, null), 4, 2, 2, 0);
}

test "delta_equals_full: a configured node of a package the graph does not hold configures every target again, whatever is edited" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // `b:viaother` depends on a target of the cell `other`, whose packages the graph does not hold (it lists those of the root cell).
    const with_other = try kit.replacing(a, try kit.world(a), "other/BUCK", kit.other_build);
    const before = try kit.adding(a, with_other, "b/BUCK", "load(\"//:defs.bzl\", \"lib\")\nlib(name = \"viaother\", deps = [\"other//:o\"])\n");
    const after = try kit.replacing(a, before, "docs/notes.txt", "other notes, longer\n");
    try counts(try kit.scenario(a, before, after, &.{"docs/notes.txt"}, kit.configure), 5, 0, 5, 0);
}

test "delta_equals_full: a target removed from a build file takes the node rows only it reached with it" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const before = try kit.world(a);
    // `p:viaext` is the only target that reaches the node `ext//pkg:e`: the node row is in the base and reached by no target row after.
    const build = try std.mem.replaceOwned(u8, a, kit.p_build, "lib(name = \"viaext\", deps = [\"ext//pkg:e\"])\n", "");
    try t.expect(build.len < kit.p_build.len);
    const after = try kit.replacing(a, before, "p/BUCK", build);
    try counts(try kit.scenario(a, before, after, &.{"p/BUCK"}, kit.configure), 4, 1, 3, 0);
}

test "delta_equals_full: a file that no build file names, but every package reads, is read again: the file of the globals edited, and a package file added" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const before = try kit.world(a);
    // Every package loads the file RULES.toml names as its `globals`: the replay of each one's read of it sees other bytes.
    const prelude = try std.mem.concat(a, u8, &.{ kit.prelude_bzl, "# nothing else changes\n" });
    const edited = try kit.replacing(a, before, "prelude/prelude.bzl", prelude);
    try counts(try kit.scenario(a, before, edited, &.{"prelude/prelude.bzl"}, kit.configure), 4, 4, 0, 0);
    // Every package read that there was no package file at the root, and now there is one, which gives the targets their visibility.
    const added = try kit.adding(a, before, "PACKAGE", "package(visibility = [\"PUBLIC\"])\n");
    try counts(try kit.scenario(a, before, added, &.{"PACKAGE"}, kit.configure), 4, 4, 0, 0);
}

test "delta_equals_full: a source file that is removed evaluates the package that stat-ed it again, and its files row says it is gone" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const before = try kit.world(a);
    const after = try kit.removing(a, before, "p/base.c");
    const s = try kit.scenario(a, before, after, &.{"p/base.c"}, kit.configure);
    try t.expectEqual(@as(usize, 4), s.packages);
    try t.expectEqual(@as(usize, 1), s.evaluated);
    try t.expectEqual(@as(usize, 3), s.reused);
}

test "delta_equals_full: a delta on the graph of a delta equals a full rebuild, whatever the earlier deltas added, removed and changed" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const world = try kit.world(a);
    // A target is added to `p`.
    const c1 = try kit.replacing(a, world, "p/BUCK", try std.mem.concat(a, u8, &.{ kit.p_build, "lib(name = \"extra\", deps = [\":lib\"])\n" }));
    // `q` is gone, and `root//:all`, which depends on it, is not configured any more.
    const c2 = try kit.removing(a, c1, "q/BUCK");
    // `q` is back, with a target more, and `n` is new.
    const q = try std.mem.concat(a, u8, &.{ kit.q_build, "lib(name = \"more\", deps = [\":solo\"])\n" });
    var c3 = try kit.adding(a, c2, "q/BUCK", q);
    c3 = try kit.adding(a, c3, "n/BUCK", "load(\"//:defs.bzl\", \"lib\")\nlib(name = \"fresh\", deps = [\"//p:extra\"])\n");
    // A source of `p` changes, keeping its size.
    const c4 = try kit.replacing(a, c3, "p/base.c", "int bass;\n");
    const checkouts = [_][]const kit.File{ world, c1, c2, c3, c4 };
    const edited = [_][]const []const u8{ &.{"p/BUCK"}, &.{"q/BUCK"}, &.{ "q/BUCK", "n/BUCK" }, &.{"p/base.c"} };
    for ([_]?produce.Configure{ kit.configure, null }) |cfg| {
        const last = try kit.chain(a, &checkouts, &edited, cfg);
        try counts(last, 5, 0, 5, 0);
    }
}

test "delta_equals_full: a target that is no longer public leaves the targets of other packages that depend on it without a configured node" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const before = try kit.world(a);
    // `q:top` and `root//:all` name `//p:lib`, which only its own package may name once it is not public.
    const build = try std.mem.replaceOwned(u8, a, kit.p_build, "lib(name = \"lib\", deps = [\":base\"], visibility = [\"PUBLIC\"])\n", "lib(name = \"lib\", deps = [\":base\"])\n");
    try t.expect(build.len < kit.p_build.len);
    const after = try kit.replacing(a, before, "p/BUCK", build);
    try counts(try kit.scenario(a, before, after, &.{"p/BUCK"}, kit.configure), 4, 1, 3, 0);
}
