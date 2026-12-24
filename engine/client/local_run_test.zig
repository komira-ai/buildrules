//! The local runner's answers for `build`, `run` and `test`: the outputs it writes and where, the command line of a `RunInfo`, the results
//! of tests and their rerun key, and the events and the report a request leaves in the store.
const std = @import("std");
const Allocator = std.mem.Allocator;
const labels = @import("labels");
const runner = @import("runner");
const kit = @import("local_kit_test.zig");
const t = std.testing;

fn arena() std.heap.ArenaAllocator {
    return std.heap.ArenaAllocator.init(t.allocator);
}

/// A runner over the memory fixture `kit.files`, a store in memory.
fn open(a: Allocator, s: *kit.Setup, fs: []const [2][]const u8, opts: kit.Setup.Options) !void {
    try s.init(a, try kit.Checkout.memory(a, fs), opts);
}

test "local runner: a build writes each default output once at its path below the project root (defect: an output not written, or written twice)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var s: kit.Setup = undefined;
    try open(a, &s, &kit.files, .{});
    defer s.deinit();
    const patterns = [_]labels.Pattern{ kit.target("p", "app"), kit.target("p", "app") };
    const rq = kit.requestOf(.build, &patterns);
    const bs = try kit.buildAll(a, s.rn(), &rq);
    try t.expectEqual(@as(usize, 1), bs[0].targets[0].outputs.len);
    const path = bs[0].targets[0].outputs[0].path;
    try t.expect(std.mem.endsWith(u8, path, "/app"));
    try t.expectEqualStrings(path, bs[1].targets[0].outputs[0].path);
    try t.expectEqual(@as(usize, 1), kit.placedCount(s.host, "/app"));
    const p = kit.placedAt(s.host, "/app").?;
    try t.expectEqualStrings(path, p.path);
    try t.expect(!p.what.file.executable);
    try kit.expectContains(p.what.file.bytes, " ld ");
    // The verb `build` has no command line to give.
    try t.expect(bs[0].targets[0].run == null);
}

test "local runner: a directory output is written as the directory and each entry of it (defect: a directory output placed as nothing, or as one file)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var s: kit.Setup = undefined;
    try open(a, &s, &kit.files, .{});
    defer s.deinit();
    const patterns = [_]labels.Pattern{kit.target("p", "dirs")};
    const rq = kit.requestOf(.build, &patterns);
    const bs = try kit.buildAll(a, s.rn(), &rq);
    try t.expectEqual(runner.Status.ran, bs[0].targets[0].status);
    const dir = bs[0].targets[0].outputs[0].path;
    try t.expect(std.mem.endsWith(u8, dir, "/d"));
    try t.expect(kit.placedAt(s.host, "/d").?.what == .directory);
    try t.expect(kit.placedAt(s.host, "/d/content").?.what.file.executable);
    try t.expectEqualStrings("content", kit.placedAt(s.host, "/d/link").?.what.symlink);
    try t.expect(kit.placedAt(s.host, "/d/sub").?.what == .directory);
    try t.expect(!kit.placedAt(s.host, "/d/sub/inner").?.what.file.executable);
    try t.expectEqualStrings("inner", kit.placedAt(s.host, "/d/sub/inner").?.what.file.bytes);
}

test "local runner: a sub-target gives the output it names, and a name the target lacks is a refusal (defect: the sub-target's output taken for the target's)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var s: kit.Setup = undefined;
    try open(a, &s, &kit.files, .{});
    defer s.deinit();
    const patterns = [_]labels.Pattern{ kit.targetSub("p", "dirs", &.{"content"}), kit.targetSub("p", "dirs", &.{"nothing"}) };
    const rq = kit.requestOf(.build, &patterns);
    const bs = try kit.buildAll(a, s.rn(), &rq);
    try t.expectEqualStrings("root//p:dirs[content]", bs[0].targets[0].label);
    try t.expectEqual(runner.Status.ran, bs[0].targets[0].status);
    try t.expect(std.mem.endsWith(u8, bs[0].targets[0].outputs[0].path, "/d/content"));
    // The directory it is in is written whole.
    try t.expect(kit.placedAt(s.host, "/d/content") != null);
    try t.expectEqual(runner.Status.failed, bs[1].targets[0].status);
    try t.expectEqualStrings("root//p:dirs[nothing]", bs[1].targets[0].label);
    try t.expect(bs[1].targets[0].message.len != 0);
}

test "local runner: a source is an output that is not written, and a forwarded output is written from the dependency's record (defect: a source looked for in a result record)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var s: kit.Setup = undefined;
    try open(a, &s, &kit.files, .{});
    defer s.deinit();
    const patterns = [_]labels.Pattern{ kit.target("p", "source"), kit.target("p", "fwd"), kit.target("p", "bare") };
    const rq = kit.requestOf(.build, &patterns);
    const bs = try kit.buildAll(a, s.rn(), &rq);
    try t.expectEqual(runner.Status.ran, bs[0].targets[0].status);
    try t.expect(std.mem.endsWith(u8, bs[0].targets[0].outputs[0].path, "p/a.c"));
    try t.expectEqual(@as(usize, 0), kit.placedCount(s.host, "p/a.c"));
    try t.expectEqual(runner.Status.ran, bs[1].targets[0].status);
    try t.expect(std.mem.endsWith(u8, bs[1].targets[0].outputs[0].path, "/a.o"));
    try t.expectEqual(@as(usize, 1), kit.placedCount(s.host, "/a.o"));
    try t.expectEqual(@as(usize, 0), bs[2].targets[0].outputs.len);
}

test "local runner: run gives the command line of the RunInfo with the path of the output it names, and writes that output (defect: a command line of a path nothing was written at)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var s: kit.Setup = undefined;
    try open(a, &s, &kit.files, .{});
    defer s.deinit();
    const patterns = [_]labels.Pattern{ kit.target("p", "app"), kit.target("p", "bare") };
    const rq = kit.requestOf(.run, &patterns);
    const bs = try kit.buildAll(a, s.rn(), &rq);
    const run = bs[0].targets[0].run.?;
    try t.expectEqual(@as(usize, 2), run.len);
    try t.expectEqualStrings(bs[0].targets[0].outputs[0].path, run[0]);
    try t.expectEqualStrings("--flag", run[1]);
    try t.expectEqual(@as(usize, 1), kit.placedCount(s.host, "/app"));
    // A target with no RunInfo has no command line.
    try t.expect(bs[1].targets[0].run == null);
}

test "local runner: test writes no output (defect: a test request that fills the working directory)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var s: kit.Setup = undefined;
    try open(a, &s, &kit.files, .{});
    defer s.deinit();
    const patterns = [_]labels.Pattern{kit.target("p", "good_test")};
    const rq = kit.requestOf(.@"test", &patterns);
    const r = s.rn();
    _ = try r.begin(a, &rq);
    const got = try r.testPattern(a, patterns[0]);
    try r.end(a);
    try t.expect(got.ok());
    try t.expectEqual(@as(usize, 0), s.host.places.items.len);
    try t.expectEqual(@as(usize, 0), got.batch.targets[0].outputs.len);
}

test "local runner: a test passes, fails with its log, runs out of time or skips itself (defect: a verdict taken from the wrong status)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var s: kit.Setup = undefined;
    try open(a, &s, &kit.files, .{});
    defer s.deinit();
    const patterns = [_]labels.Pattern{ kit.target("p", "good_test"), kit.target("p", "bad_test"), kit.target("p", "slow_test"), kit.target("p", "skip_test") };
    const rq = kit.requestOf(.@"test", &patterns);
    const r = s.rn();
    _ = try r.begin(a, &rq);
    const good = try r.testPattern(a, patterns[0]);
    const bad = try r.testPattern(a, patterns[1]);
    const slow = try r.testPattern(a, patterns[2]);
    const skip = try r.testPattern(a, patterns[3]);
    try r.end(a);
    try t.expectEqual(runner.TestStatus.pass, good.tests[0].status);
    try t.expectEqualStrings("root//p:good_test", good.tests[0].label);
    try t.expect(good.ok());
    try t.expectEqual(runner.TestStatus.fail, bad.tests[0].status);
    try kit.expectContains(bad.tests[0].message, "stdout ");
    try kit.expectContains(bad.tests[0].message, "(4 bytes)");
    try t.expect(!bad.ok());
    try t.expectEqual(runner.TestStatus.timeout, slow.tests[0].status);
    try t.expectEqual(runner.TestStatus.skip, skip.tests[0].status);
    try t.expect(skip.ok());
}

test "local runner: a test runs again only when its rerun key changes (defect: a stale test result, or a test run at every request)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    const fs = try kit.filesWith(a, "RULES.toml", kit.rules_rerun_src);
    const co = try kit.Checkout.memory(a, fs);
    var st: kit.MemStore = .{ .a = a };
    const patterns = [_]labels.Pattern{kit.target("p", "good_test")};
    const same = [_]runner.Setting{.{ .key = "rerun", .value = .{ .string = "r1" } }};
    const other = [_]runner.Setting{.{ .key = "rerun", .value = .{ .string = "r2" } }};
    var runs: [3]usize = undefined;
    for ([_][]const runner.Setting{ &same, &same, &other }, 0..) |cfg, i| {
        var s: kit.Setup = undefined;
        try s.init(a, co, .{ .store = st.store(), .request = try std.fmt.allocPrint(a, "req{d}", .{i}) });
        defer s.deinit();
        var rq = kit.requestOf(.@"test", &patterns);
        rq.config = cfg;
        const r = s.rn();
        _ = try r.begin(a, &rq);
        const got = try r.testPattern(a, patterns[0]);
        try r.end(a);
        try t.expect(got.ok());
        runs[i] = s.sandbox.runs;
    }
    // The first request builds the case file (no process: a write) and runs the test; the same key again runs nothing; a new one runs it.
    try t.expectEqual(@as(usize, 1), runs[0]);
    try t.expectEqual(@as(usize, 0), runs[1]);
    try t.expectEqual(@as(usize, 1), runs[2]);
}

test "local runner: the events of a request are in the store, and the report names each target (defect: a request that leaves no log)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var s: kit.Setup = undefined;
    try open(a, &s, &kit.files, .{});
    defer s.deinit();
    const patterns = [_]labels.Pattern{kit.target("p", "app")};
    const rq = kit.requestOf(.build, &patterns);
    const r = s.rn();
    const id = try r.begin(a, &rq);
    try t.expectEqualStrings("req1", id);
    _ = try r.build(a, patterns[0]);
    try r.end(a);
    const log = try kit.logOf(a, s.host.store, "req1");
    try kit.expectContains(log, "root//p:app");
    try kit.expectContains(log, "Jobs: 3 (cached: 0, ran: 3, failed: 0) (ended)");
    const report = try r.report(a);
    try kit.expectContains(report, "root//p:app");
    try kit.expectContains(report, "root//p:a");
    try kit.expectContains(report, "root//p:b");
}
