//! test_verb: `buildrules test` against a fake runner. The request is a test request; each test's line, the line `Tests: N (...)` and the
//! summary line say what the runner gave; a test that failed, timed out or was refused is exit 1, a skipped one is not; `--no-keep-going`
//! stops at the first pattern whose tests failed; `--json` lists the tests.
const std = @import("std");
const kit = @import("kit_test.zig");
const client = @import("client");
const t = std.testing;

const suite = [_]kit.Answer{.{
    .pattern = "root//t:suite",
    .batch = .{ .targets = &.{ .{ .label = "root//t:a", .status = .ran }, .{ .label = "root//t:b", .status = .hit } }, .jobs = .{ .jobs = 2, .cached = 1, .ran = 1 } },
    .tests = &.{
        .{ .label = "root//t:a", .status = .pass },
        .{ .label = "root//t:b", .status = .fail, .message = "exited 1, log 0a0b" },
        .{ .label = "root//t:c", .status = .skip },
        .{ .label = "root//t:d", .status = .timeout, .message = "after 60 s" },
        .{ .label = "root//t:e", .status = .refused, .message = "a test type other than custom" },
    },
}};

const passing = [_]kit.Answer{.{
    .pattern = "root//t:ok",
    .batch = .{ .targets = &.{.{ .label = "root//t:ok", .status = .hit }}, .jobs = .{ .jobs = 1, .cached = 1 } },
    .tests = &.{ .{ .label = "root//t:ok", .status = .pass }, .{ .label = "root//t:skipper", .status = .skip } },
}};

test "test_verb: each test's line, the Tests line and the summary line say what the runner gave, and a failed test is exit 1 (defect: a failed, timed-out or refused test counted as passed)" {
    const h = try kit.Harness.create();
    defer h.destroy();
    h.fake.answers = &suite;
    const r = try h.run(.@"test", &.{ "//t:suite", "--config", "jobs=2" });
    try t.expectEqual(@as(u8, 1), r.code);
    try t.expectEqualStrings("", r.err);
    try t.expectEqualStrings(
        \\Request: req-1
        \\ran root//t:a
        \\hit root//t:b
        \\pass root//t:a
        \\fail root//t:b: exited 1, log 0a0b
        \\skip root//t:c
        \\timeout root//t:d: after 60 s
        \\refused root//t:e: a test type other than custom
        \\Tests: 5 (pass: 1, fail: 1, timeout: 1, skip: 1, refused: 1)
        \\Jobs: 2 (cached: 1, ran: 1, failed: 0)
        \\
    , r.out);
    try t.expectEqual(client.runner.Verb.@"test", h.fake.begun.?.verb);
}

test "test_verb: tests that passed or skipped are exit 0 (defect: a skipped test failing the request)" {
    const h = try kit.Harness.create();
    defer h.destroy();
    h.fake.answers = &passing;
    const r = try h.run(.@"test", &.{"//t:ok"});
    try t.expectEqual(@as(u8, 0), r.code);
    try t.expectEqualStrings("Request: req-1\nhit root//t:ok\npass root//t:ok\nskip root//t:skipper\nTests: 2 (pass: 1, fail: 0, timeout: 0, skip: 1, refused: 0)\nJobs: 1 (cached: 1, ran: 0, failed: 0)\n", r.out);
}

test "test_verb: by default every pattern's tests run past a failing one, and --no-keep-going stops there (defect: keep-going ignored for tests)" {
    const h = try kit.Harness.create();
    defer h.destroy();
    h.fake.answers = &(suite ++ passing);
    const all = try h.run(.@"test", &.{ "//t:suite", "//t:ok" });
    try t.expectEqual(@as(u8, 1), all.code);
    try t.expectEqual(@as(usize, 2), h.fake.handed.items.len);
    const stop = try h.run(.@"test", &.{ "//t:suite", "//t:ok", "--no-keep-going" });
    try t.expectEqual(@as(u8, 1), stop.code);
    try t.expectEqual(@as(usize, 3), h.fake.handed.items.len);
    try t.expect(kit.contains(stop.out, "skipped root//t:ok\n"));
}

test "test_verb: --json lists the tests with their status and message (defect: the tests left out of the object)" {
    const h = try kit.Harness.create();
    defer h.destroy();
    h.fake.answers = &passing;
    const r = try h.run(.@"test", &.{ "//t:ok", "--json" });
    try t.expectEqual(@as(u8, 0), r.code);
    try t.expectEqualStrings(
        \\{
        \\  "success": true,
        \\  "request": "req-1",
        \\  "targets": [
        \\    {
        \\      "label": "root//t:ok",
        \\      "status": "hit",
        \\      "outputs": []
        \\    }
        \\  ],
        \\  "tests": [
        \\    {
        \\      "label": "root//t:ok",
        \\      "status": "pass"
        \\    },
        \\    {
        \\      "label": "root//t:skipper",
        \\      "status": "skip"
        \\    }
        \\  ],
        \\  "jobs": {
        \\    "jobs": 1,
        \\    "cached": 1,
        \\    "ran": 0,
        \\    "failed": 0
        \\  }
        \\}
        \\
    , r.out);
    h.fake.answers = &suite;
    const f = try h.run(.@"test", &.{ "//t:suite", "--json" });
    try t.expect(kit.contains(f.out, "\"status\": \"timeout\",\n      \"message\": \"after 60 s\"\n"));
    try t.expect(kit.contains(f.out, "\"success\": false,"));
}
