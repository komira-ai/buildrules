//! run: `buildrules run` against a fake runner. The target is built, then its RunInfo runs with the arguments after `--` appended
//! verbatim and the program's exit code is the command's; the lines go to standard error; a target that failed, has no RunInfo, an empty
//! one, or is more than one target runs nothing and exits 1; a program that cannot start is exit 1.
const std = @import("std");
const kit = @import("kit_test.zig");
const t = std.testing;

const bin = [_]kit.Answer{.{
    .pattern = "root//a:bin",
    .batch = .{ .targets = &.{.{ .label = "root//a:bin", .status = .ran, .outputs = &.{.{ .path = "buck-out/a/bin" }}, .run = &.{ "buck-out/a/bin", "--from-runinfo" } }}, .jobs = .{ .jobs = 1, .ran = 1 } },
}};

test "run: run X -- a b passes the arguments verbatim after the RunInfo command line, and exits with the program's code (defect: arguments dropped, split or read as flags)" {
    const h = try kit.Harness.create();
    defer h.destroy();
    h.fake.answers = &bin;
    h.spawner.code = 7;
    const r = try h.run(.run, &.{ "//a:bin", "--build-report", "r.json", "--", "a", "b c", "--json", "--", "" });
    try t.expectEqual(@as(u8, 7), r.code);
    try t.expectEqualStrings("", r.out);
    try t.expectEqualStrings("Request: req-1\nran root//a:bin\nJobs: 1 (cached: 0, ran: 1, failed: 0)\n", r.err);
    const want = [_][]const u8{ "buck-out/a/bin", "--from-runinfo", "a", "b c", "--json", "--", "" };
    const got = h.spawner.argv.?;
    try t.expectEqual(want.len, got.len);
    for (want, got) |w, g| try t.expectEqualStrings(w, g);
    try t.expectEqual(@as(usize, 1), h.fake.reports);
    try t.expectEqualStrings(h.fake.report_text, try h.read("r.json"));
    h.spawner.code = 0;
    h.spawner.argv = null;
    const plain = try h.run(.run, &.{"//a:bin"});
    try t.expectEqual(@as(u8, 0), plain.code);
    try t.expectEqual(@as(usize, 2), h.spawner.argv.?.len);
}

test "run: a target that failed, has no RunInfo, an empty one, or is more than one target runs nothing and exits 1 (defect: a program run after a failed build)" {
    const h = try kit.Harness.create();
    defer h.destroy();
    const answers = [_]kit.Answer{
        .{ .pattern = "root//a:bad", .batch = .{ .targets = &.{.{ .label = "root//a:bad", .status = .failed, .message = "exited 2" }}, .jobs = .{ .jobs = 1, .failed = 1 } } },
        .{ .pattern = "root//a:lib", .batch = .{ .targets = &.{.{ .label = "root//a:lib", .status = .hit }} } },
        .{ .pattern = "root//a:empty", .batch = .{ .targets = &.{.{ .label = "root//a:empty", .status = .ran, .run = &.{} }} } },
        .{ .pattern = "root//a:two", .batch = .{ .targets = &.{ .{ .label = "root//a:two", .status = .ran }, .{ .label = "root//a:two[x]", .status = .ran } } } },
    };
    h.fake.answers = &answers;
    const bad = try h.run(.run, &.{"//a:bad"});
    try t.expectEqual(@as(u8, 1), bad.code);
    try t.expectEqualStrings("Request: req-1\nfailed root//a:bad: exited 2\nJobs: 1 (cached: 0, ran: 0, failed: 1)\n", bad.err);
    const lib = try h.run(.run, &.{"//a:lib"});
    try t.expectEqual(@as(u8, 1), lib.code);
    try t.expectEqualStrings("Request: req-1\nhit root//a:lib\nJobs: 0 (cached: 0, ran: 0, failed: 0)\nbuildrules: run: root//a:lib has no RunInfo to run\n", lib.err);
    const empty = try h.run(.run, &.{"//a:empty"});
    try t.expectEqual(@as(u8, 1), empty.code);
    try t.expect(kit.contains(empty.err, "buildrules: run: the RunInfo of root//a:empty is an empty command line\n"));
    const two = try h.run(.run, &.{"//a:two"});
    try t.expectEqual(@as(u8, 1), two.code);
    try t.expect(kit.contains(two.err, "buildrules: run: //a:two is 2 targets, and run runs one\n"));
    try t.expect(h.spawner.argv == null);
}

test "run: a program that cannot start is exit 1 with the reason (defect: a start failure read as the program's success)" {
    const h = try kit.Harness.create();
    defer h.destroy();
    h.fake.answers = &bin;
    h.spawner.fail = error.FileNotFound;
    const r = try h.run(.run, &.{"//a:bin"});
    try t.expectEqual(@as(u8, 1), r.code);
    try t.expectEqualStrings("Request: req-1\nran root//a:bin\nJobs: 1 (cached: 0, ran: 1, failed: 0)\nbuildrules: run: cannot run buck-out/a/bin: FileNotFound\n", r.err);
}
