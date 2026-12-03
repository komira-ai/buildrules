//! The ratchet (expected_pass.txt): the run fails when a listed script fails, and when a script passes that is not listed.

const std = @import("std");
const t = std.testing;
const kit = @import("testkit.zig");

const scripts = [_]kit.Script{
    .{ .name = "bad.star", .text = "c = 3\n" },
    .{ .name = "good.star", .text = "a = 1\n---\nb = 2\n" },
};

const report =
    \\bad.star chunk 1 (line 1) FAIL: exited 1, want 0: bad
    \\bad.star 0/1 FAIL
    \\good.star chunk 1 (line 1) PASS
    \\good.star chunk 2 (line 3) PASS
    \\good.star 2/2 PASS
    \\scripts 1/2 chunks 2/3
    \\
;

/// Runs the two scripts (bad.star's chunk exits 1) with `expected` as expected_pass.txt and --out.
fn ratchet(c: *kit.Case, expected: []const u8) !kit.Result {
    const a = c.alloc();
    const p = try kit.fixture(c, &scripts, kit.no_rules, kit.no_rules, expected);
    var s = kit.Scripted{ .rows = &.{.{ .id = "bad.star/1", .outcome = .{ .exited = 1, .stderr = "bad\n" } }} };
    return kit.run(a, s.sys(), try p.args(a, "interp", &.{ "--out", p.out }));
}

test "ratchet: the passing script listed and the failing one not: exit 0, and the report is written to --out" {
    var c = kit.Case.init();
    defer c.deinit();
    const r = try ratchet(&c, "# a comment\n\ngood.star\n");
    try t.expectEqual(@as(u8, 0), r.status);
    try t.expectEqualStrings(report, r.out);
    try t.expectEqualStrings("", r.err);
    try t.expectEqualStrings(report, try c.read("report.txt"));
}

test "ratchet: a script listed in expected_pass.txt that fails makes the run exit 1, and --out is not written" {
    var c = kit.Case.init();
    defer c.deinit();
    const r = try ratchet(&c, "good.star\nbad.star\n");
    try t.expectEqual(@as(u8, 1), r.status);
    try t.expectEqualStrings(report, r.out);
    try t.expectEqualStrings("starlark_conformance: ratchet: bad.star is listed in expected_pass.txt and failed\n", r.err);
    try t.expect(!c.exists("report.txt"));
}

test "ratchet: a passing script missing from expected_pass.txt makes the run exit 1" {
    var c = kit.Case.init();
    defer c.deinit();
    const r = try ratchet(&c, "");
    try t.expectEqual(@as(u8, 1), r.status);
    try t.expectEqualStrings(report, r.out);
    try t.expectEqualStrings("starlark_conformance: ratchet: good.star passed and is not listed in expected_pass.txt: list it in the change that makes it pass\n", r.err);
    try t.expect(!c.exists("report.txt"));
}

test "ratchet: both at once are both said" {
    var c = kit.Case.init();
    defer c.deinit();
    const r = try ratchet(&c, "bad.star\n");
    try t.expectEqual(@as(u8, 1), r.status);
    try t.expectEqualStrings(
        "starlark_conformance: ratchet: bad.star is listed in expected_pass.txt and failed\n" ++
            "starlark_conformance: ratchet: good.star passed and is not listed in expected_pass.txt: list it in the change that makes it pass\n",
        r.err,
    );
}

test "ratchet: a name that is no script, or a name listed twice, is an error of the list (exit 2) before anything runs" {
    var c = kit.Case.init();
    defer c.deinit();
    const unknown = try ratchet(&c, "good.star\nnope.star\n");
    try t.expectEqual(@as(u8, 2), unknown.status);
    try t.expectEqualStrings("", unknown.out);
    try t.expectEqualStrings("starlark_conformance: expected_pass.txt:2: nope.star is no script of PINS.tsv\n", unknown.err);
    const twice = try ratchet(&c, "good.star\n\ngood.star\n");
    try t.expectEqual(@as(u8, 2), twice.status);
    try t.expectEqualStrings("starlark_conformance: expected_pass.txt:3: good.star is listed on line 1 already\n", twice.err);
    const two_fields = try ratchet(&c, "good.star\tbad.star\n");
    try t.expectEqualStrings("starlark_conformance: expected_pass.txt:1: 2 fields, want 1, separated by tabs\n", two_fields.err);
}
