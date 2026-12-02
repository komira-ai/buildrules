//! The runner against a real process, fake_interp (its path is FAKE_INTERP, the test target's `exec_tools`), whose table ends each chunk of the
//! script below one way: every way a chunk passes or fails, read back as the exact line of the report.

const std = @import("std");
const t = std.testing;
const kit = @import("testkit.zig");
const sys = @import("sys.zig");

const fake_star =
    \\ok = 1
    \\---
    \\x ### "boom, said here$"
    \\---
    \\y ### "anything"
    \\---
    \\z = 1
    \\---
    \\w ### "wanted .* message"
    \\---
    \\v = 1
    \\---
    \\u ### `x`
    \\
;

test "fake_interp: an expected error that exits 0, an ordinary chunk that exits 1, an error that does not match, a signal: each FAIL, with its line" {
    var c = kit.Case.init();
    defer c.deinit();
    const a = c.alloc();
    const p = try kit.fixture(&c, &.{.{ .name = "fake.star", .text = fake_star }}, kit.no_rules, kit.no_rules, "");
    const r = kit.run(a, sys.real(), try p.args(a, try kit.env(a, "FAKE_INTERP"), &.{ "--out", p.out }));
    try t.expectEqualStrings("", r.err);
    try t.expectEqualStrings(
        \\fake.star chunk 1 (line 1) PASS
        \\fake.star chunk 2 (line 3) PASS
        \\fake.star chunk 3 (line 5) FAIL: exited 0, want an error matching "anything"
        \\fake.star chunk 4 (line 7) FAIL: exited 1, want 0: not good
        \\fake.star chunk 5 (line 9) FAIL: exited 1, and the error does not match "wanted .* message": another message
        \\fake.star chunk 6 (line 11) FAIL: killed by a signal: about to abort
        \\fake.star chunk 7 (line 13) FAIL: exited 2, and the error does not match "x": (nothing on stderr)
        \\fake.star 2/7 FAIL
        \\scripts 0/1 chunks 2/7
        \\
    , r.out);
    // The ratchet holds (nothing listed, nothing passed), so the report is also written to --out.
    try t.expectEqual(@as(u8, 0), r.status);
    try t.expectEqualStrings(r.out, try c.read("report.txt"));
    // What the interpreter was given: the chunk as a file of its own, and asserts.star in the module directory (fake_interp exits 4 without it).
    try t.expectEqualStrings("z = 1\n", try c.read("work/fake.star/4.star"));
    try t.expectEqualStrings("asserts = None\n", try c.read("work/modules/asserts.star"));
}

test "fake_interp: a script all of whose chunks pass is PASS, and the ratchet then wants it listed" {
    var c = kit.Case.init();
    defer c.deinit();
    const a = c.alloc();
    const p = try kit.fixture(&c, &.{.{ .name = "fake.star", .text = "ok = 1\n---\nx ### \"said here\"\n" }}, kit.no_rules, kit.no_rules, "fake.star\n");
    const r = kit.run(a, sys.real(), try p.args(a, try kit.env(a, "FAKE_INTERP"), &.{ "--dialect", "standard" }));
    try t.expectEqualStrings("fake.star chunk 1 (line 1) PASS\nfake.star chunk 2 (line 3) PASS\nfake.star 2/2 PASS\nscripts 1/1 chunks 2/2\n", r.out);
    try t.expectEqualStrings("", r.err);
    try t.expectEqual(@as(u8, 0), r.status);
}

test "an interpreter that cannot be started stops the run: exit 2, naming it and why" {
    var c = kit.Case.init();
    defer c.deinit();
    const a = c.alloc();
    const p = try kit.fixture(&c, &.{.{ .name = "fake.star", .text = "ok = 1\n" }}, kit.no_rules, kit.no_rules, "");
    const missing = try c.at("no-such-interpreter");
    const r = kit.run(a, sys.real(), try p.args(a, missing, &.{}));
    try t.expectEqual(@as(u8, 2), r.status);
    try t.expectEqualStrings("", r.out);
    try t.expectEqualStrings(try std.fmt.allocPrint(a, "starlark_conformance: cannot run the interpreter {s}: FileNotFound\n", .{missing}), r.err);
}
