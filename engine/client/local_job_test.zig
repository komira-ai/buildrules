//! The local runner's scheduling and its refusals: targets built in this process or by child commands (`--jobs`), a target or a
//! dependency that fails, a request that does not keep going, the patterns and options a local runner cannot answer, and the failures of
//! the host, the store and the allocator.
const std = @import("std");
const Allocator = std.mem.Allocator;
const graph = @import("buck2_graph").graph;
const labels = @import("labels");
const runner = @import("runner");
const kit = @import("local_kit_test.zig");
const t = std.testing;

fn arena() std.heap.ArenaAllocator {
    return std.heap.ArenaAllocator.init(t.allocator);
}

fn open(a: Allocator, s: *kit.Setup, opts: kit.Setup.Options) !void {
    try s.init(a, try kit.Checkout.memory(a, &kit.files), opts);
}

fn countOf(argv: []const []const u8, word: []const u8) usize {
    var n: usize = 0;
    for (argv) |x| {
        if (std.mem.eql(u8, x, word)) n += 1;
    }
    return n;
}

test "local runner: with --jobs 2 two independent targets start before either is waited for, and a dependent waits for both (defect: children run one at a time, or a dependent started early)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var s: kit.Setup = undefined;
    try open(a, &s, .{});
    defer s.deinit();
    const patterns = [_]labels.Pattern{kit.target("p", "app")};
    var rq = kit.requestOf(.build, &patterns);
    rq.jobs = 2;
    const bs = try kit.buildAll(a, s.rn(), &rq);
    try kit.expectStatusAt(bs[0], 0, .ran);
    try kit.expectSummary(bs[0], runner.Summary{ .jobs = 3, .ran = 3 });
    try kit.expectStarts(s.host, 3, bs);
    try t.expectEqual(@as(usize, 6), s.host.ops.items.len);
    try kit.expectOp(s.host, 0, "start root//p:a");
    try kit.expectOp(s.host, 1, "start root//p:b");
    try kit.expectOp(s.host, 2, "wait");
    try kit.expectOp(s.host, 3, "wait");
    try kit.expectOp(s.host, 4, "start root//p:app");
    try kit.expectOp(s.host, 5, "wait");
    // What each child is told: no dependency for a leaf, both for the dependent; the program, the principal and the request.
    const first = try kit.argvOf(s.host, 0);
    try t.expect(first.len >= 2);
    try t.expectEqualStrings("buildrules", first[0]);
    try t.expectEqualStrings("job-build", first[1]);
    try t.expectEqual(@as(usize, 0), countOf(first, "--dep"));
    try t.expectEqualStrings("local", try kit.flagOf(first, "--principal"));
    try t.expectEqualStrings("trusted", try kit.flagOf(first, "--class"));
    try t.expectEqualStrings("req1", try kit.flagOf(first, "--request"));
    try t.expectEqualStrings("STORE", try kit.flagOf(first, "--store"));
    try t.expectEqualStrings("engine 1", try kit.flagOf(first, "--engine"));
    try t.expectEqual(@as(usize, 2), countOf(try kit.argvOf(s.host, 2), "--dep"));
    // The child's providers of its dependencies were made on demand, and the build is the same as one in this process: a second runner
    // over the same store, with one job, finds all three.
    try t.expectEqual(@as(usize, 3), s.sandbox.runs);
    var again: kit.Setup = undefined;
    try again.init(a, s.host.co, .{ .store = s.host.store, .request = "req2" });
    defer again.deinit();
    rq.jobs = 1;
    const two = try kit.buildAll(a, again.rn(), &rq);
    try kit.expectSummary(two[0], runner.Summary{ .jobs = 3, .cached = 3 });
}

test "local runner: a target whose result the store holds is not given to a child (defect: a child started for a result found)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var s: kit.Setup = undefined;
    try open(a, &s, .{});
    defer s.deinit();
    const patterns = [_]labels.Pattern{kit.target("p", "app")};
    var rq = kit.requestOf(.build, &patterns);
    rq.jobs = 1;
    _ = try kit.buildAll(a, s.rn(), &rq);
    var again: kit.Setup = undefined;
    try again.init(a, s.host.co, .{ .store = s.host.store, .request = "req2" });
    defer again.deinit();
    rq.jobs = 4;
    const bs = try kit.buildAll(a, again.rn(), &rq);
    try kit.expectSummary(bs[0], runner.Summary{ .jobs = 3, .cached = 3 });
    try kit.expectStarts(again.host, 0, bs);
    try t.expectEqual(@as(usize, 0), again.sandbox.runs);
}

test "local runner: with --jobs 2, targets named as patterns of their own are each started and waited for before the next pattern is read (defect: a pattern answered before its targets ended)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var s: kit.Setup = undefined;
    try open(a, &s, .{});
    defer s.deinit();
    // Three independent targets, each a pattern of its own, and a limit of two.
    const patterns = [_]labels.Pattern{ kit.target("p", "a"), kit.target("p", "b"), kit.target("q", "c") };
    var rq = kit.requestOf(.build, &patterns);
    rq.jobs = 2;
    const bs = try kit.buildAll(a, s.rn(), &rq);
    // Each pattern is answered before the next is asked for: its targets start and end within it.
    try kit.expectStarts(s.host, 3, bs);
    try t.expectEqual(@as(usize, 3), s.host.waits());
    try kit.expectOp(s.host, 0, "start root//p:a");
    try kit.expectOp(s.host, 1, "wait");
}

test "local runner: a package pattern builds its targets with up to --jobs children at once (defect: a package pattern built one target at a time)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    const fs = try kit.filesWith(a, "q/RULES", "load(\"//p:defs.bzl\", \"lib\")\nlib(name = \"c1\", src = \"c.c\")\nlib(name = \"c2\", src = \"c.c\")\nlib(name = \"c3\", src = \"c.c\")\n");
    var s: kit.Setup = undefined;
    try s.init(a, try kit.Checkout.memory(a, fs), .{});
    defer s.deinit();
    const patterns = [_]labels.Pattern{kit.pkg("q")};
    var rq = kit.requestOf(.build, &patterns);
    rq.jobs = 2;
    const bs = try kit.buildAll(a, s.rn(), &rq);
    try kit.expectTargets(bs[0], 3);
    try kit.expectSummary(bs[0], runner.Summary{ .jobs = 3, .ran = 3 });
    try kit.expectStarts(s.host, 3, bs);
    try kit.expectOp(s.host, 0, "start root//q:c1");
    try kit.expectOp(s.host, 1, "start root//q:c2");
    try kit.expectOp(s.host, 2, "wait");
    try kit.expectOp(s.host, 3, "start root//q:c3");
}

test "local runner: a failed action fails its target with the exit and the digests of its log, and its dependent is not built (defect: a failure reported as success, or a dependent built over it)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var s: kit.Setup = undefined;
    try open(a, &s, .{});
    defer s.deinit();
    const patterns = [_]labels.Pattern{ kit.target("p", "over_bad"), kit.target("p", "bad"), kit.target("p", "a") };
    const rq = kit.requestOf(.build, &patterns);
    const bs = try kit.buildAll(a, s.rn(), &rq);
    try kit.expectStatusAt(bs[0], 0, .failed);
    try kit.expectMessageAt(bs[0], 0, "its dependency root//p:bad failed");
    try kit.expectSummary(bs[0], runner.Summary{ .jobs = 1, .failed = 1 });
    const bad = try kit.builtOf(bs, 1, 0);
    try kit.expectStatusAt(bs[1], 0, .failed);
    try kit.expectContains(bad.message, "exited 3");
    try kit.expectContains(bad.message, "stdout ");
    try kit.expectContains(bad.message, "(8 bytes)");
    try kit.expectContains(bad.message, "(5 bytes)");
    try t.expect(!bs[1].ok());
    // A failure does not stop what is asked for next.
    try kit.expectStatusAt(bs[2], 0, .ran);
    try t.expectEqual(@as(usize, 2), s.sandbox.runs);
}

test "local runner: a request that does not keep going skips every target after the first failure (defect: builds continued after a failure)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var s: kit.Setup = undefined;
    try open(a, &s, .{});
    defer s.deinit();
    const patterns = [_]labels.Pattern{ kit.target("p", "bad"), kit.target("p", "a"), kit.target("p", "app") };
    var rq = kit.requestOf(.build, &patterns);
    rq.keep_going = false;
    const bs = try kit.buildAll(a, s.rn(), &rq);
    try kit.expectStatusAt(bs[0], 0, .failed);
    try kit.expectStatusAt(bs[1], 0, .skipped);
    try kit.expectMessageAt(bs[1], 0, "an earlier target failed, and the request does not keep going");
    // `app` depends on targets skipped: it is skipped too, for that.
    try kit.expectStatusAt(bs[2], 0, .skipped);
    try t.expectEqual(@as(usize, 1), s.sandbox.runs);
    try kit.expectSummary(bs[1], runner.Summary{});
    // The report counts the skipped targets as such.
    const report = try s.rn().report(a);
    try kit.expectContains(report, "skipped");
}

test "local runner: a target whose dependency was skipped is skipped, not failed (defect: a skip reported as a failure of the dependent)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var s: kit.Setup = undefined;
    try open(a, &s, .{});
    defer s.deinit();
    const patterns = [_]labels.Pattern{ kit.target("p", "bad"), kit.target("p", "a"), kit.target("p", "fwd") };
    var rq = kit.requestOf(.build, &patterns);
    rq.keep_going = false;
    const bs = try kit.buildAll(a, s.rn(), &rq);
    try kit.expectStatusAt(bs[1], 0, .skipped);
    // `fwd` depends on `a`, which is skipped.
    try kit.expectStatusAt(bs[2], 0, .skipped);
    try kit.expectMessageAt(bs[1], 0, "an earlier target failed, and the request does not keep going");
}

test "local runner: a child that exits 1 fails its target with what it wrote to its standard error (defect: a child's failure lost)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var s: kit.Setup = undefined;
    try open(a, &s, .{});
    defer s.deinit();
    const patterns = [_]labels.Pattern{ kit.target("p", "bad"), kit.target("p", "over_bad") };
    var rq = kit.requestOf(.build, &patterns);
    rq.jobs = 2;
    const bs = try kit.buildAll(a, s.rn(), &rq);
    try kit.expectStatusAt(bs[0], 0, .failed);
    try kit.expectContains((try kit.builtOf(bs, 0, 0)).message, "job-build: action");
    try kit.expectSummary(bs[0], runner.Summary{ .jobs = 1, .failed = 1 });
    try kit.expectMessageAt(bs[1], 0, "its dependency root//p:bad failed");
}

test "local runner: a child's exit code, its signal and its answer are told apart (defect: a failed child counted as built)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    const patterns = [_]labels.Pattern{kit.target("p", "a")};
    const cases = [_]struct { forced: kit.Forced, status: runner.Status, message: []const u8 }{
        .{ .forced = .{ .code = 3, .stderr = "  the store broke\n" }, .status = .failed, .message = "the store broke" },
        .{ .forced = .{ .code = 3 }, .status = .failed, .message = "job-build exited 3" },
        .{ .forced = .{ .code = null }, .status = .failed, .message = "job-build was ended by a signal" },
        .{ .forced = .{ .code = null, .stderr = "killed\n" }, .status = .failed, .message = "killed" },
        .{ .forced = .{ .code = 0, .stdout = "done\n" }, .status = .failed, .message = "job-build gave an answer this runner does not read: `done`" },
        .{ .forced = .{ .code = 0, .stdout = "hit 00 shared\n" }, .status = .failed, .message = "job-build ended well, and the store holds no result under the target's key" },
    };
    for (cases) |c| {
        var s: kit.Setup = undefined;
        try open(a, &s, .{});
        defer s.deinit();
        s.host.forced = c.forced;
        var rq = kit.requestOf(.build, &patterns);
        rq.jobs = 2;
        const bs = try kit.buildAll(a, s.rn(), &rq);
        try kit.expectStatusAt(bs[0], 0, c.status);
        try kit.expectMessageAt(bs[0], 0, c.message);
        try kit.expectSummary(bs[0], runner.Summary{ .jobs = 1, .failed = 1 });
    }
}

test "local runner: a child that ends as a hit or as a build is read from its result in the store (defect: a child's answer trusted over the store)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var s: kit.Setup = undefined;
    try open(a, &s, .{});
    defer s.deinit();
    // One request builds `a` with a child; another asks again after the store was filled by a build in this process, with the answer of
    // the child forced to say `hit`.
    const patterns = [_]labels.Pattern{kit.target("p", "a")};
    var rq = kit.requestOf(.build, &patterns);
    rq.jobs = 1;
    _ = try kit.buildAll(a, s.rn(), &rq);
    var again: kit.Setup = undefined;
    try again.init(a, s.host.co, .{ .store = s.host.store, .request = "req2" });
    defer again.deinit();
    again.host.forced = .{ .code = 0, .stdout = "hit 00 shared\n" };
    rq.jobs = 2;
    const bs = try kit.buildAll(a, again.rn(), &rq);
    // The store holds it: the runner finds it itself and starts nothing.
    try kit.expectStatusAt(bs[0], 0, .hit);
    try t.expectEqual(@as(usize, 0), again.host.starts());
}

test "local runner: a host that cannot start a child, or loses one, is the runner's error (defect: a host's failure turned into a build failure)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    const patterns = [_]labels.Pattern{kit.target("p", "a")};
    {
        var s: kit.Setup = undefined;
        try open(a, &s, .{});
        defer s.deinit();
        s.host.fail_start = true;
        var rq = kit.requestOf(.build, &patterns);
        rq.jobs = 2;
        const r = s.rn();
        _ = try r.begin(a, &rq);
        try t.expectError(error.NoProcess, r.build(a, patterns[0]));
    }
    {
        var s: kit.Setup = undefined;
        try open(a, &s, .{});
        defer s.deinit();
        s.host.fail_wait = true;
        var rq = kit.requestOf(.build, &patterns);
        rq.jobs = 2;
        const r = s.rn();
        _ = try r.begin(a, &rq);
        try t.expectError(error.NoProcess, r.build(a, patterns[0]));
    }
    {
        var s: kit.Setup = undefined;
        try open(a, &s, .{});
        defer s.deinit();
        s.host.wrong_id = true;
        var rq = kit.requestOf(.build, &patterns);
        rq.jobs = 2;
        const r = s.rn();
        _ = try r.begin(a, &rq);
        try t.expectError(error.UnknownChild, r.build(a, patterns[0]));
    }
    {
        var s: kit.Setup = undefined;
        try open(a, &s, .{});
        defer s.deinit();
        s.host.fail_open = true;
        const rq = kit.requestOf(.build, &patterns);
        try t.expectError(error.StoreDirectory, s.rn().begin(a, &rq));
    }
    {
        var s: kit.Setup = undefined;
        try open(a, &s, .{});
        defer s.deinit();
        s.host.fail_place = true;
        const rq = kit.requestOf(.build, &patterns);
        const r = s.rn();
        _ = try r.begin(a, &rq);
        try t.expectError(error.DiskFull, r.build(a, patterns[0]));
    }
}

test "local runner: a call before begin, and a request begun twice (defect: a request used before it is opened, or one that leaks when another begins)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var s: kit.Setup = undefined;
    try open(a, &s, .{});
    defer s.deinit();
    const patterns = [_]labels.Pattern{kit.target("p", "a")};
    const r = s.rn();
    try t.expectError(error.NoRequest, r.build(a, patterns[0]));
    try t.expectError(error.NoRequest, r.testPattern(a, patterns[0]));
    try t.expectError(error.NoRequest, r.end(a));
    try t.expectError(error.NoRequest, r.report(a));
    const rq = kit.requestOf(.build, &patterns);
    _ = try r.begin(a, &rq);
    _ = try r.begin(a, &rq);
    try t.expectEqual(@as(usize, 2), s.host.opens);
    try kit.expectStatusAt(try r.build(a, patterns[0]), 0, .ran);
}

test "local runner: --store goes to the host to open, and a request with none gets the host's own (defect: --store ignored)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var s: kit.Setup = undefined;
    try open(a, &s, .{});
    defer s.deinit();
    const patterns = [_]labels.Pattern{kit.target("p", "a")};
    var rq = kit.requestOf(.build, &patterns);
    _ = try s.rn().begin(a, &rq);
    try t.expect(s.host.opened_dir == null);
    rq.store = "somewhere";
    _ = try s.rn().begin(a, &rq);
    try t.expectEqualStrings("somewhere", try kit.some([]const u8, s.host.opened_dir, "the directory the host was asked to open"));
}

// ---------------------------------------------------------------------------------------------------------------------------------
// What a local runner cannot answer.

fn refusal(a: Allocator, fs: []const [2][]const u8, rq: *const runner.Request, p: labels.Pattern) !runner.Built {
    var s: kit.Setup = undefined;
    try s.init(a, try kit.Checkout.memory(a, fs), .{});
    defer s.deinit();
    const r = s.rn();
    _ = try r.begin(a, rq);
    const b = try r.build(a, p);
    try kit.expectTargets(b, 1);
    try kit.expectStatusAt(b, 0, .failed);
    try t.expectEqual(@as(usize, 0), s.sandbox.runs);
    // A refused request still has its events, and ends.
    try r.end(a);
    return kit.builtAt(b, 0);
}

test "local runner: --tree is refused, naming the flag (defect: a captured tree built as the working directory)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    const patterns = [_]labels.Pattern{kit.target("p", "a")};
    var rq = kit.requestOf(.build, &patterns);
    rq.tree = [_]u8{7} ** 32;
    const got = try refusal(a, &kit.files, &rq, patterns[0]);
    try t.expectEqualStrings("root//p:a", got.label);
    try t.expectEqualStrings("--tree: a local runner builds the working directory, not a captured tree", got.message);
}

test "local runner: a config key but rerun is refused, and rerun's value is checked (defect: a config the key does not hold, built under the default's key)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    const patterns = [_]labels.Pattern{kit.target("p", "good_test")};
    var rq = kit.requestOf(.build, &patterns);
    const flavor = [_]runner.Setting{.{ .key = "flavor", .value = .{ .string = "x" } }};
    rq.config = &flavor;
    const got = try refusal(a, &kit.files, &rq, patterns[0]);
    try kit.expectContains(got.message, "--config flavor: a local runner builds with RULES.toml's defaults");
    try kit.expectContains(got.message, "only `rerun` can be set");

    // `rerun` for a test: a string it must be, and RULES.toml must declare it.
    const as_int = [_]runner.Setting{.{ .key = "rerun", .value = .{ .int = 3 } }};
    var rt = kit.requestOf(.@"test", &patterns);
    rt.config = &as_int;
    const rules = try kit.filesWith(a, "RULES.toml", kit.rules_rerun_src);
    const not_string = try refusal(a, rules, &rt, patterns[0]);
    try t.expectEqualStrings("--config rerun: the value is a string", not_string.message);
    const given = [_]runner.Setting{.{ .key = "rerun", .value = .{ .string = "r2" } }};
    rt.config = &given;
    const undeclared = try refusal(a, &kit.files, &rt, patterns[0]);
    try t.expectEqualStrings("--config rerun: RULES.toml declares no such key", undeclared.message);
}

test "local runner: a test request over a RULES.toml whose rerun key is not a string is refused, naming the key (defect: tests run under a rerun value that is no string)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    const patterns = [_]labels.Pattern{kit.target("p", "good_test")};
    const rq = kit.requestOf(.@"test", &patterns);
    const rules = try kit.filesWith(a, "RULES.toml", kit.rules_rerun_int_src);
    const got = try refusal(a, rules, &rq, patterns[0]);
    try t.expectEqualStrings("root//p:good_test", got.label);
    try t.expectEqualStrings("--config rerun: RULES.toml declares it, and it is not a string", got.message);
}

test "local runner: a target with no platform is refused, naming it and the ways to give one (defect: a target built for no platform)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    const fs = try kit.filesWith(a, "RULES.toml", kit.rules_no_detector_src);
    const patterns = [_]labels.Pattern{kit.target("p", "a")};
    var rq = kit.requestOf(.build, &patterns);
    rq.platform = null;
    const got = try refusal(a, fs, &rq, patterns[0]);
    try t.expectEqualStrings("`root//p:a` has no platform: give --platform, a platform detector or default_target_platform in RULES.toml", got.message);
}

test "local runner: a pattern that names no target is refused alone, and the others are built (defect: one bad pattern failing the request)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var s: kit.Setup = undefined;
    try open(a, &s, .{});
    defer s.deinit();
    const patterns = [_]labels.Pattern{ kit.target("p", "nothing"), kit.target("p", "a"), kit.pkg("nowhere") };
    const rq = kit.requestOf(.build, &patterns);
    const bs = try kit.buildAll(a, s.rn(), &rq);
    try t.expectEqualStrings("root//p:nothing", (try kit.builtOf(bs, 0, 0)).label);
    try kit.expectStatusAt(bs[0], 0, .failed);
    try t.expect((try kit.builtOf(bs, 0, 0)).message.len != 0);
    try kit.expectStatusAt(bs[1], 0, .ran);
    try t.expectEqualStrings("root//nowhere:", (try kit.builtOf(bs, 2, 0)).label);
    try kit.expectStatusAt(bs[2], 0, .failed);
}

test "local runner: a pattern the request did not begin with is refused (defect: a pattern built that no plan holds)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var s: kit.Setup = undefined;
    try open(a, &s, .{});
    defer s.deinit();
    const patterns = [_]labels.Pattern{kit.target("p", "a")};
    const rq = kit.requestOf(.build, &patterns);
    const r = s.rn();
    _ = try r.begin(a, &rq);
    const b = try r.build(a, kit.target("p", "b"));
    try kit.expectStatusAt(b, 0, .failed);
    try kit.expectMessageAt(b, 0, "the pattern is not one of the request's");
    // A pattern asked for twice, and one asked for before an earlier one, are found.
    try kit.expectStatusAt(try r.build(a, patterns[0]), 0, .ran);
    try kit.expectStatusAt(try r.build(a, patterns[0]), 0, .hit);
}

test "local runner: a package or a directory pattern builds the targets it holds and leaves out a configuration rule (defect: platform targets built as outputs)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var s: kit.Setup = undefined;
    try open(a, &s, .{});
    defer s.deinit();
    const patterns = [_]labels.Pattern{ kit.pkg("cfg"), kit.below("q"), kit.pkg("q") };
    const rq = kit.requestOf(.build, &patterns);
    const bs = try kit.buildAll(a, s.rn(), &rq);
    try kit.expectTargets(bs[0], 0);
    try kit.expectTargets(bs[1], 1);
    try t.expectEqualStrings("root//q:c", (try kit.builtOf(bs, 1, 0)).label);
    try kit.expectStatusAt(bs[1], 0, .ran);
    try kit.expectStatusAt(bs[2], 0, .hit);
}

test "local runner: a RULES.toml that cannot be read or loaded refuses every pattern with its text (defect: a build over rules that did not load)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    const patterns = [_]labels.Pattern{kit.target("p", "a")};
    const rq = kit.requestOf(.build, &patterns);
    const none = try refusal(a, &.{.{ "p/RULES", "" }}, &rq, patterns[0]);
    try kit.expectContains(none.message, "cannot read RULES.toml");
    const bad = try refusal(a, &.{.{ "RULES.toml", "cells = 3\n" }}, &rq, patterns[0]);
    try t.expect(bad.message.len != 0);
}

// ---------------------------------------------------------------------------------------------------------------------------------
// Failures of the store and of the allocator.

const Sweep = struct {
    co: kit.Checkout,
    jobs: u32,
    patterns: []const labels.Pattern,
    verb: runner.Verb = .build,

    /// One whole request over `store`, its results allocated from `a`, `gpa` what the runner keeps; whether a target or a test failed
    /// with a message that names running out of memory, or the request's report holds such a message.
    fn run(w: Sweep, a: Allocator, gpa: Allocator, store: graph.ObjectStore) !bool {
        var scratch = arena();
        defer scratch.deinit();
        var s: kit.Setup = undefined;
        try s.init(scratch.allocator(), w.co, .{ .store = store, .gpa = gpa });
        defer s.deinit();
        var rq = kit.requestOf(w.verb, w.patterns);
        rq.jobs = w.jobs;
        const r = s.rn();
        _ = try r.begin(a, &rq);
        var named = false;
        for (w.patterns) |p| {
            if (w.verb == .@"test") {
                const tested = try r.testPattern(a, p);
                if (namesOutOfMemory(tested.batch)) named = true;
                for (tested.tests) |x| {
                    if (std.mem.indexOf(u8, x.message, out_of_memory) != null) named = true;
                }
            } else {
                const built = try r.build(a, p);
                if (namesOutOfMemory(built)) named = true;
            }
        }
        try r.end(a);
        const report = try r.report(a);
        // A dependency no pattern names is no result: its dependent's result says `its dependency X failed`, and the report, which holds
        // an entry for every target of the request, says why X failed.
        if (std.mem.indexOf(u8, report, out_of_memory) != null) named = true;
        return named;
    }
};

/// How the evaluation of a package names a failed allocation: engine/rule's package evaluation renders it as the package's failure
/// (engine/rule/package_test.zig's allocation sweep holds that), which the runner gives as a failed target, and the report as that
/// target's message; a dependency no pattern names has no result, so only the report says it.
const out_of_memory = "out of memory";

fn namesOutOfMemory(b: runner.Batch) bool {
    for (b.targets) |x| if (std.mem.indexOf(u8, x.message, out_of_memory) != null) return true;
    return false;
}

fn storeFails(w: Sweep) !void {
    var n: usize = 0;
    while (true) : (n += 1) {
        defer kit.saturateCounters();
        var ar = arena();
        defer ar.deinit();
        var m: kit.MemStore = .{ .a = ar.allocator() };
        m.fail_at = n;
        _ = w.run(ar.allocator(), t.allocator, m.store()) catch |e| {
            try t.expectEqual(error.Transport, e);
            continue;
        };
        try t.expect(m.calls < n + 1);
        return;
    }
}

/// Whether the request ended with no allocation failed. Fails when the allocation `index` failed and neither a result nor the report
/// names it, printing where that allocation was made: the call that swallowed its out-of-memory is on that stack.
fn endedWithAll(failing: *t.FailingAllocator, index: usize, named: bool) !bool {
    if (!failing.has_induced_failure) return true;
    if (named) return false;
    std.debug.print("allocation {d} failed and the request still ended well; it was made at:\n", .{index});
    std.debug.dumpStackTrace(failing.getStackTrace());
    return error.TestUnexpectedResult;
}

fn runnerAllocationFails(w: Sweep) !void {
    var index: usize = 0;
    while (true) : (index += 1) {
        defer kit.saturateCounters();
        var ar = arena();
        defer ar.deinit();
        var m: kit.MemStore = .{ .a = ar.allocator() };
        var failing = t.FailingAllocator.init(t.allocator, .{ .fail_index = index });
        const named = w.run(ar.allocator(), failing.allocator(), m.store()) catch |e| {
            try t.expectEqual(error.OutOfMemory, e);
            try t.expect(failing.has_induced_failure);
            continue;
        };
        if (try endedWithAll(&failing, index, named)) return;
    }
}

fn resultAllocationFails(w: Sweep) !void {
    var index: usize = 0;
    while (true) : (index += 1) {
        defer kit.saturateCounters();
        var ar = arena();
        defer ar.deinit();
        var m: kit.MemStore = .{ .a = ar.allocator() };
        var failing = t.FailingAllocator.init(ar.allocator(), .{ .fail_index = index });
        const named = w.run(failing.allocator(), t.allocator, m.store()) catch |e| {
            try t.expectEqual(error.OutOfMemory, e);
            try t.expect(failing.has_induced_failure);
            continue;
        };
        if (try endedWithAll(&failing, index, named)) return;
    }
}

test "local runner: every store call that fails is the request's error, unchanged, for a build in this process and one with children (defect: a store error taken for a failed target)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    const co = try kit.Checkout.memory(a, &kit.files);
    const patterns = [_]labels.Pattern{ kit.target("p", "app"), kit.target("p", "over_bad") };
    try storeFails(.{ .co = co, .jobs = 1, .patterns = &patterns });
    try storeFails(.{ .co = co, .jobs = 2, .patterns = &patterns });
    const outs = [_]labels.Pattern{ kit.target("p", "dirs"), kit.targetSub("p", "dirs", &.{"content"}) };
    try storeFails(.{ .co = co, .jobs = 1, .patterns = &outs });
    const tests = [_]labels.Pattern{kit.target("p", "good_test")};
    try storeFails(.{ .co = co, .jobs = 1, .patterns = &tests, .verb = .@"test" });
}

test "local runner: every allocation that fails is out of memory or a result that names it, and the runner frees what it kept (defect: an allocation failure swallowed, or a leak on the way out)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    const co = try kit.Checkout.memory(a, &kit.files);
    const patterns = [_]labels.Pattern{ kit.target("p", "app"), kit.target("p", "over_bad") };
    try runnerAllocationFails(.{ .co = co, .jobs = 1, .patterns = &patterns });
    try runnerAllocationFails(.{ .co = co, .jobs = 2, .patterns = &patterns });
    try resultAllocationFails(.{ .co = co, .jobs = 2, .patterns = &patterns });
    const outs = [_]labels.Pattern{ kit.target("p", "dirs"), kit.targetSub("p", "dirs", &.{"content"}), kit.target("p", "fwd") };
    try runnerAllocationFails(.{ .co = co, .jobs = 1, .patterns = &outs });
    try resultAllocationFails(.{ .co = co, .jobs = 1, .patterns = &outs });
    const runs = [_]labels.Pattern{kit.target("p", "app")};
    try runnerAllocationFails(.{ .co = co, .jobs = 1, .patterns = &runs, .verb = .run });
    try resultAllocationFails(.{ .co = co, .jobs = 1, .patterns = &runs, .verb = .run });
    const tests = [_]labels.Pattern{ kit.target("p", "good_test"), kit.target("p", "bad_test") };
    try runnerAllocationFails(.{ .co = co, .jobs = 1, .patterns = &tests, .verb = .@"test" });
    try resultAllocationFails(.{ .co = co, .jobs = 1, .patterns = &tests, .verb = .@"test" });
}
