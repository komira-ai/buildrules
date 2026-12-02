//! The two lists copied from go.rs: the lines dropped before a script is split (data/exclusions.tsv) and the chunks allowed to fail
//! (data/tolerated.tsv).

const std = @import("std");
const t = std.testing;
const kit = @import("testkit.zig");
const script = @import("script.zig");
const tables = @import("tables.zig");
const text = @import("text.zig");

test "exclusions: a line holding a listed substring is dropped before the run, and a similar line that does not hold it is kept" {
    var c = kit.Case.init();
    defer c.deinit();
    const a = c.alloc();
    const p = try kit.fixture(&c, &.{
        .{ .name = "ex.star", .text = "keep_me()\ndrop_me(1)\ndrop_m(1)\nDROP_ME()\n" },
        .{ .name = "other.star", .text = "drop_me(2)\n" },
    }, kit.no_rules ++ "ex.star\tdrop_me\tbecause\n", kit.no_rules, "ex.star\nother.star\n");
    var s = kit.Scripted{};
    const r = kit.run(a, s.sys(), try p.args(a, "interp", &.{}));
    try t.expectEqual(@as(u8, 0), r.status);
    try t.expectEqualStrings("keep_me()\ndrop_m(1)\nDROP_ME()\n", try c.read("work/ex.star/1.star"));
    // The row names ex.star; other.star keeps the same line.
    try t.expectEqualStrings("drop_me(2)\n", try c.read("work/other.star/1.star"));
}

test "exclusions: the pinned dict.star loses the assertion go.rs drops (`dict \\\\+ dict`) and keeps the comment above it" {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var d = text.Diag{};
    const rules = try tables.rules(a, "exclusions.tsv", try std.fs.cwd().readFileAlloc(a, try kit.staged(a, "data/exclusions.tsv"), 1 << 20), &d);
    var drops: std.ArrayList([]const u8) = .empty;
    for (rules) |r| {
        if (std.mem.eql(u8, r.script, "dict.star")) try drops.append(a, r.substring);
    }
    try t.expectEqualStrings("unknown binary op: dict \\\\+ dict", drops.items[0]);
    const bytes = try std.fs.cwd().readFileAlloc(a, try kit.staged(a, "data/eval_go/dict.star"), 1 << 20);
    const cs = try script.split(a, "dict.star", bytes, drops.items, &d);
    try t.expect(std.mem.indexOf(u8, bytes, "'unknown binary op: dict \\\\+ dict'") != null);
    try t.expect(std.mem.indexOf(u8, cs[0].code, "'unknown binary op: dict \\\\+ dict'") == null);
    try t.expect(std.mem.indexOf(u8, cs[0].code, "# dict + dict is no longer supported.\n") != null);
    // Every row of the table names a pinned script: the reasons are upstream's, one per row.
    try t.expectEqual(@as(usize, 30), rules.len);
}

test "exclusions: a row naming no script of PINS.tsv is an error of the data (exit 2), in either table" {
    var c = kit.Case.init();
    defer c.deinit();
    const a = c.alloc();
    const scripts = [_]kit.Script{.{ .name = "ex.star", .text = "x = 1\n" }};
    const drop = try kit.fixture(&c, &scripts, kit.no_rules ++ "nope.star\tx\twhy\n", kit.no_rules, "");
    var s = kit.Scripted{};
    const r = kit.run(a, s.sys(), try drop.args(a, "interp", &.{}));
    try t.expectEqual(@as(u8, 2), r.status);
    try t.expectEqualStrings("starlark_conformance: exclusions.tsv:2: nope.star is no script of PINS.tsv\n", r.err);
    const tol = try kit.fixture(&c, &scripts, kit.no_rules, "nope.star\tx\twhy\n", "");
    const r2 = kit.run(a, s.sys(), try tol.args(a, "interp", &.{}));
    try t.expectEqualStrings("starlark_conformance: tolerated.tsv:1: nope.star is no script of PINS.tsv\n", r2.err);
    const short = try kit.fixture(&c, &scripts, "ex.star\tx\n", kit.no_rules, "");
    const r3 = kit.run(a, s.sys(), try short.args(a, "interp", &.{}));
    try t.expectEqualStrings("starlark_conformance: exclusions.tsv:1: 2 fields, want 3, separated by tabs\n", r3.err);
    try t.expectEqual(@as(usize, 0), s.runs.items.len);
}

const tol_star =
    \\a = 1
    \\---
    \\b = 2 # second
    \\---
    \\c = 3 # first
    \\---
    \\d = 4 # second
    \\
;

test "tolerated: entries name chunks in order, as conformance_except does; a tolerated chunk that fails does not fail its script and is not counted" {
    var c = kit.Case.init();
    defer c.deinit();
    const a = c.alloc();
    // `second` is in chunk 2, but the first entry is `first`, which only chunk 3 holds; `second` then names chunk 4.
    const p = try kit.fixture(&c, &.{.{ .name = "tol.star", .text = tol_star }}, kit.no_rules, "tol.star\tfirst\twhy one\ntol.star\tsecond\twhy two\n", "tol.star\n");
    var s = kit.Scripted{ .rows = &.{
        .{ .id = "tol.star/3", .outcome = .{ .exited = 1, .stderr = "first failed\n" } },
    } };
    const r = kit.run(a, s.sys(), try p.args(a, "interp", &.{}));
    try t.expectEqualStrings(
        \\tol.star chunk 1 (line 1) PASS
        \\tol.star chunk 2 (line 3) PASS
        \\tol.star chunk 3 (line 5) FAIL (tolerated): exited 1, want 0: first failed
        \\tol.star chunk 4 (line 7) PASS
        \\tol.star 3/4 PASS
        \\scripts 1/1 chunks 3/4
        \\
    , r.out);
    try t.expectEqual(@as(u8, 0), r.status);
    // The same with chunk 2 failing: it is not tolerated (the first entry had not been used yet), so the script fails.
    var s2 = kit.Scripted{ .rows = &.{
        .{ .id = "tol.star/2", .outcome = .{ .exited = 1, .stderr = "second failed\n" } },
    } };
    const r2 = kit.run(a, s2.sys(), try p.args(a, "interp", &.{}));
    try kit.expectLines(try kit.linesOf(a, r2.out, "tol.star 3/"), &.{"tol.star 3/4 FAIL"});
    try t.expectEqual(@as(u8, 1), r2.status);
}

test "tolerated: an entry that names no chunk after the previous entry's is an error of the data (exit 2), as upstream refuses an unused exception" {
    var c = kit.Case.init();
    defer c.deinit();
    const a = c.alloc();
    // `first` names chunk 3; nothing after it holds `a = 1`.
    const p = try kit.fixture(&c, &.{.{ .name = "tol.star", .text = tol_star }}, kit.no_rules, "tol.star\tfirst\twhy\ntol.star\ta = 1\twhy\n", "");
    var s = kit.Scripted{};
    const r = kit.run(a, s.sys(), try p.args(a, "interp", &.{}));
    try t.expectEqual(@as(u8, 2), r.status);
    try t.expectEqualStrings("starlark_conformance: tolerated.tsv: tol.star: a = 1 is in no chunk after the chunk of the entry before it\n", r.err);
}

test "tolerated: the pinned data tolerates exactly the chunks go.rs lets fail: assign 33, dict 2, 3 and 4, misc 2" {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var d = text.Diag{};
    const drops = try tables.rules(a, "exclusions.tsv", try std.fs.cwd().readFileAlloc(a, try kit.staged(a, "data/exclusions.tsv"), 1 << 20), &d);
    const tols = try tables.rules(a, "tolerated.tsv", try std.fs.cwd().readFileAlloc(a, try kit.staged(a, "data/tolerated.tsv"), 1 << 20), &d);
    var found: std.ArrayList([]const u8) = .empty;
    for ([_][]const u8{ "assign.star", "bool.star", "builtin.star", "control.star", "dict.star", "float.star", "function.star", "misc.star", "set.star", "tuple.star" }) |name| {
        var mine: std.ArrayList([]const u8) = .empty;
        var theirs: std.ArrayList([]const u8) = .empty;
        for (drops) |r| if (std.mem.eql(u8, r.script, name)) try mine.append(a, r.substring);
        for (tols) |r| if (std.mem.eql(u8, r.script, name)) try theirs.append(a, r.substring);
        const bytes = try std.fs.cwd().readFileAlloc(a, try kit.staged(a, try std.fmt.allocPrint(a, "data/eval_go/{s}", .{name})), 1 << 20);
        const cs = try script.split(a, name, bytes, mine.items, &d);
        try script.tolerate(cs, name, theirs.items, &d);
        for (cs) |ch| {
            if (ch.tolerated != null) try found.append(a, try std.fmt.allocPrint(a, "{s} {d}", .{ name, ch.index }));
        }
    }
    try kit.expectLines(found.items, &.{ "assign.star 33", "dict.star 2", "dict.star 3", "dict.star 4", "misc.star 2" });
}
