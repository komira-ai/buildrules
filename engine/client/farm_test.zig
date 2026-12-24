//! The farm runner (farm.zig) against the fake farm of farm_kit_test.zig: the worked example's three packages sent in three waves, one job
//! per key whoever asks for it, the probe that answers a key from the store, the resources of a job, the retries (a submit the farm does
//! not answer, a job that ends in an error of the store or is lost), keep-going and its end, ^C, a client started again under the same
//! request, what begin refuses, the request's log and build report, the keyer that analyses a target here, and every allocation failing
//! in turn. No test reads a clock or waits on time: the pause counts.
const std = @import("std");
const runner = @import("runner");
const events = @import("events");
const job = @import("job");
const tree = @import("tree");
const engine_store = @import("store");
const farm = @import("farm.zig");
const kit = @import("farm_kit_test.zig");
const t = std.testing;
const Allocator = std.mem.Allocator;

const Digest = kit.Digest;

/// The worked example: three packages, `base` (wave 0), `lib` on base (wave 1) and `app` on lib and base (wave 2).
const example = [_]kit.Spec{
    .{ .label = "root//app:app", .deps = &.{ "root//lib:lib", "root//base:base" } },
    .{ .label = "root//lib:lib", .deps = &.{"root//base:base"} },
    .{ .label = "root//base:base" },
};

/// Two targets with no dependency (wave 0) and one on the first of them.
const siblings = [_]kit.Spec{
    .{ .label = "root//p:a" },
    .{ .label = "root//p:b" },
    .{ .label = "root//p:c", .deps = &.{"root//p:a"} },
};

fn target(text: []const u8) runner.Pattern {
    return .{ .target = kit.label(text) };
}

fn package(cell: []const u8, path: []const u8) runner.Pattern {
    return .{ .package = .{ .cell = cell, .path = path } };
}

/// The keys of the worked example's targets, as the fake keyer makes them.
const Keys = struct { base: Digest, lib: Digest, app: Digest };

fn exampleKeys(a: Allocator) !Keys {
    const base = kit.fakeKey("root//base:base", &.{});
    const lib = kit.fakeKey("root//lib:lib", &.{.{ .label = try kit.configured(a, "root//base:base"), .key = base }});
    const app = kit.fakeKey("root//app:app", &.{
        .{ .label = try kit.configured(a, "root//lib:lib"), .key = lib },
        .{ .label = try kit.configured(a, "root//base:base"), .key = base },
    });
    return .{ .base = base, .lib = lib, .app = app };
}

fn leaf(text: []const u8) [64]u8 {
    return kit.hex(kit.fakeKey(text, &.{}));
}

fn begin(c: *kit.Client, a: Allocator, w: kit.World, keep_going: bool) ![]const u8 {
    return c.farm.runner().begin(a, &.{ .verb = .build, .tree = w.tree, .keep_going = keep_going });
}

/// A client of `w` with `cfg`, begun.
fn client(c: *kit.Client, a: Allocator, w: kit.World, cfg: farm.Config, keep_going: bool) !void {
    c.init(w, cfg, null);
    _ = try begin(c, a, w, keep_going);
}

fn find(b: runner.Batch, label: []const u8) ?runner.Built {
    for (b.targets) |x| if (std.mem.eql(u8, x.label, label)) return x;
    return null;
}

fn expectLog(a: Allocator, w: kit.World, want: []const []const u8) !void {
    const got = try w.gateway.log(a);
    for (want, 0..) |x, i| {
        if (i >= got.len) return error.TestExpectedEqual;
        try t.expectEqualStrings(x, got[i]);
    }
    try t.expectEqual(want.len, got.len);
}

fn resultOf(a: Allocator, id: []const u8) ![]const u8 {
    return std.fmt.allocPrint(a, "GET /v1/jobs/{s}/result", .{id});
}

const submit = "POST /v1/jobs";

/// The id of the second and later jobs of a key in the request `request`.
fn retryId(a: Allocator, key: []const u8, request: []const u8, attempt: u32) ![]const u8 {
    const tag = kit.hex(kit.sha(request));
    return std.fmt.allocPrint(a, "{s}-{s}-{d}", .{ key, tag[0..8], attempt });
}

/// The events of the request `id`, read back.
fn follow(a: Allocator, w: kit.World, id: []const u8) !events.Follower {
    var f = events.Follower.init(a, w.store.store(), try events.writer.Id.init(id));
    _ = try f.poll();
    return f;
}

fn named(c: farm.Config, request: []const u8) farm.Config {
    var x = c;
    x.request = request;
    return x;
}

test "farm: the worked example's three packages are sent in three waves, each after the wave before it ended (defect: a target sent before its dependency's result)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const w = try kit.World.init(&example);
    const k = try exampleKeys(a);
    var c: kit.Client = undefined;
    try client(&c, a, w, kit.config(), true);
    const b = try c.farm.runner().build(a, target("root//app:app"));
    try t.expectEqual(@as(usize, 1), b.targets.len);
    try t.expectEqual(runner.Status.ran, find(b, "root//app:app").?.status);
    try t.expectEqual(runner.Summary{ .jobs = 3, .ran = 3 }, b.jobs);
    try expectLog(a, w, &.{
        submit, try resultOf(a, &kit.hex(k.base)),
        submit, try resultOf(a, &kit.hex(k.lib)),
        submit, try resultOf(a, &kit.hex(k.app)),
    });
    // Each job is given the key of each of its dependencies, by its configured label.
    const specs = try w.gateway.specs(a);
    const dep_arg = try std.fmt.allocPrint(a, "\"--dep\",\"root//base:base (cfg)={s}\"", .{&kit.hex(k.base)});
    try t.expect(std.mem.indexOf(u8, specs[0], "--dep") == null);
    try t.expect(std.mem.indexOf(u8, specs[1], dep_arg) != null);
    try t.expect(std.mem.indexOf(u8, specs[2], dep_arg) != null);
    try t.expectEqual(@as(usize, 3), w.gateway.executions);
}

const Both = struct {
    client: kit.Client = undefined,
    batch: ?runner.Batch = null,
    err: ?anyerror = null,
};

fn buildBase(both: *Both, w: kit.World) void {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    const a = arena.allocator();
    const r = both.client.farm.runner();
    _ = r.begin(a, &.{ .verb = .build, .tree = w.tree }) catch |e| {
        both.err = e;
        return;
    };
    both.batch = r.build(a, target("root//base:base")) catch |e| {
        both.err = e;
        return;
    };
}

test "farm: a duplicate request for one key submits one job and both clients get its result (defect: two executions)" {
    const w = try kit.World.init(&example);
    // The job ends only once both clients submitted it, so neither finds the other's record: both submits meet the one job.
    w.gateway.submits = 2;
    var one: Both = .{};
    var two: Both = .{};
    one.client.init(w, named(kit.config(), "one"), null);
    two.client.init(w, named(kit.config(), "two"), null);
    one.client.pause.yield = true;
    two.client.pause.yield = true;
    const t1 = try std.Thread.spawn(.{}, buildBase, .{ &one, w });
    const t2 = try std.Thread.spawn(.{}, buildBase, .{ &two, w });
    t1.join();
    t2.join();
    try t.expectEqual(@as(?anyerror, null), one.err);
    try t.expectEqual(@as(?anyerror, null), two.err);
    try t.expectEqual(runner.Status.ran, one.batch.?.targets[0].status);
    try t.expectEqual(runner.Status.ran, two.batch.?.targets[0].status);
    try t.expectEqual(@as(usize, 1), w.gateway.executions);
    try t.expectEqual(@as(u32, 2), w.gateway.job(&leaf("root//base:base")).?.submits);
}

test "farm: an id the farm holds with another spec (another tree, the same key) is the same build (defect: a job-id-conflict answered as a failure or as a second job)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const w = try kit.World.init(&example);
    const id = leaf("root//base:base");
    try w.gateway.hold(&id, "root//base:base", kit.fakeKey("root//base:base", &.{}));
    var c: kit.Client = undefined;
    try client(&c, a, w, kit.config(), true);
    const b = try c.farm.runner().build(a, target("root//base:base"));
    try t.expectEqual(runner.Status.ran, b.targets[0].status);
    try t.expectEqual(@as(usize, 1), w.gateway.executions);
    try expectLog(a, w, &.{ submit, submit, try resultOf(a, &id) });

    // A 409 of another kind is the farm's refusal.
    const w2 = try kit.World.init(&example);
    w2.gateway.fault(.{ .route = .submit, .status = 409, .body = "{\"error\":\"other\"}" });
    var d: kit.Client = undefined;
    try client(&d, a, w2, kit.config(), true);
    try t.expectError(error.FarmRefused, d.farm.runner().build(a, target("root//base:base")));
    try t.expectEqualStrings(try std.fmt.allocPrint(a, "the farm answered 409 other to the submit of the job {s}", .{&id}), d.farm.message);
}

test "farm: a failed wave member does not stop its siblings, and its dependents are skipped (defect: keep-going stopped at the first failure)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const w = try kit.World.init(&siblings);
    w.gateway.end("root//p:a", &.{.{ .state = "JOB_STATE_FAILED", .exit = 1, .stderr = "buildrules: job-build: action `cc a` exited 1\n" }});
    var c: kit.Client = undefined;
    try client(&c, a, w, named(kit.config(), "kg"), true);
    const b = try c.farm.runner().build(a, package("root", "p"));
    const fa = find(b, "root//p:a").?;
    try t.expectEqual(runner.Status.failed, fa.status);
    const id = leaf("root//p:a");
    try t.expectEqualStrings(try std.fmt.allocPrint(a, "the job {s} exited 1: buildrules: job-build: action `cc a` exited 1", .{&id}), fa.message);
    try t.expectEqual(runner.Status.ran, find(b, "root//p:b").?.status);
    try t.expectEqual(runner.Status.skipped, find(b, "root//p:c").?.status);
    try t.expectEqual(runner.Summary{ .jobs = 2, .ran = 1, .failed = 1 }, b.jobs);
    try t.expectEqual(@as(usize, 2), w.gateway.executions);
    // The client's stream says why c was skipped.
    const f = try follow(a, w, "kg");
    var found = false;
    for (f.streams.items) |s| if (s.isClient()) for (s.events.items) |e| if (e.body == .skip) {
        try t.expectEqualStrings("root//p:c", e.body.skip.target);
        try t.expectEqualStrings(farm.reason_dependency, e.body.skip.reason);
        found = true;
    };
    try t.expect(found);
}

test "farm: with --no-keep-going no job is sent after a target failed, and the targets not sent are skipped (defect: a request that does not keep going went on)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const w = try kit.World.init(&siblings);
    w.gateway.end("root//p:a", &.{.{ .state = "JOB_STATE_FAILED", .exit = 1 }});
    var cfg = kit.config();
    cfg.width = 1;
    var c: kit.Client = undefined;
    try client(&c, a, w, cfg, false);
    const b = try c.farm.runner().build(a, package("root", "p"));
    try t.expectEqual(runner.Status.failed, find(b, "root//p:a").?.status);
    try t.expectEqual(runner.Status.skipped, find(b, "root//p:b").?.status);
    try t.expectEqual(runner.Status.skipped, find(b, "root//p:c").?.status);
    try t.expectEqual(@as(usize, 1), w.gateway.count(.submit));
    try t.expectEqual(runner.Summary{ .jobs = 1, .failed = 1 }, b.jobs);
}

test "farm: with --no-keep-going a target of a later pattern is not sent after a target of an earlier one failed (defect: each pattern starting afresh)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const w = try kit.World.init(&siblings);
    w.gateway.end("root//p:a", &.{.{ .state = "JOB_STATE_FAILED", .exit = 1 }});
    var c: kit.Client = undefined;
    try client(&c, a, w, kit.config(), false);
    const b1 = try c.farm.runner().build(a, target("root//p:a"));
    try t.expectEqual(runner.Status.failed, b1.targets[0].status);
    const b2 = try c.farm.runner().build(a, target("root//p:b"));
    try t.expectEqual(runner.Status.skipped, b2.targets[0].status);
    try t.expectEqual(@as(usize, 1), w.gateway.count(.submit));
    try t.expectEqual(@as(usize, 1), w.keyer.asked.items.len);
}

test "farm: ^C cancels the jobs of the request on the farm and sends no more (defect: a job left running, or one sent after ^C)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const w = try kit.World.init(&siblings);
    w.gateway.asks = 5;
    var cfg = named(kit.config(), "stop");
    cfg.width = 1;
    var c: kit.Client = undefined;
    try client(&c, a, w, cfg, true);
    c.pause.cancel_at = 1;
    const ida = leaf("root//p:a");
    try t.expectError(error.Cancelled, c.farm.runner().build(a, package("root", "p")));
    try t.expectEqualStrings("cancelled: 1 jobs on the farm were asked to stop, 0 of them did not answer", c.farm.message);
    try expectLog(a, w, &.{ submit, try std.fmt.allocPrint(a, "POST /v1/jobs/{s}:cancel", .{&ida}) });
    try t.expect(w.gateway.job(&ida).?.cancelled);
    // The request's log is ended, the job's stream finished as failed.
    const f = try follow(a, w, "stop");
    try t.expect(f.done());
    try t.expectEqual(events.log.Summary{ .jobs = 1, .failed = 1 }, f.summary());

    // A cancel the farm does not answer is counted.
    const w2 = try kit.World.init(&siblings);
    w2.gateway.asks = 5;
    w2.gateway.fault(.{ .route = .cancel, .err = error.ConnectionRefused });
    var d: kit.Client = undefined;
    try client(&d, a, w2, cfg, true);
    d.pause.cancel_at = 1;
    try t.expectError(error.Cancelled, d.farm.runner().build(a, package("root", "p")));
    try t.expectEqualStrings("cancelled: 1 jobs on the farm were asked to stop, 1 of them did not answer", d.farm.message);
    // A cancel answered with another status is counted too, and a cancel before a job is sent sends none.
    const w3 = try kit.World.init(&siblings);
    w3.gateway.asks = 5;
    w3.gateway.fault(.{ .route = .cancel, .status = 404, .body = "{\"error\":\"unknown-job\"}" });
    var e: kit.Client = undefined;
    try client(&e, a, w3, cfg, true);
    e.pause.cancel_at = 1;
    try t.expectError(error.Cancelled, e.farm.runner().build(a, package("root", "p")));
    try t.expectEqualStrings("cancelled: 1 jobs on the farm were asked to stop, 1 of them did not answer", e.farm.message);
    e.pause.cancel.store(true, .release);
    try t.expectError(error.Cancelled, e.farm.runner().build(a, target("root//p:b")));
    try t.expectEqualStrings("cancelled: 0 jobs on the farm were asked to stop, 0 of them did not answer", e.farm.message);
    try t.expectEqual(@as(usize, 1), w3.gateway.count(.submit));
}

test "farm: a client killed and started again with the same request id goes on without sending again the jobs that ended (defect: a finished job sent again)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const w = try kit.World.init(&example);
    const k = try exampleKeys(a);
    // The first client dies while lib's job runs: base's ended and stored its record.
    var first: kit.Client = undefined;
    try client(&first, a, w, named(kit.config(), "again"), true);
    w.gateway.asks = 1;
    _ = try first.farm.runner().build(a, target("root//base:base"));
    w.gateway.asks = 3;
    w.gateway.fault(.{ .route = .result, .status = 409, .body = "{\"error\":\"not-finished\"}" });
    w.gateway.fault(.{ .route = .result, .err = error.ConnectionResetByPeer });
    try t.expectError(error.FarmUnavailable, first.farm.runner().build(a, target("root//app:app")));
    try t.expectEqual(@as(usize, 2), w.gateway.executions);

    // The second client, the same request id: base is found, lib's job is the one on the farm, app is sent.
    w.gateway.asks = 1;
    var second: kit.Client = undefined;
    try client(&second, a, w, named(kit.config(), "again"), true);
    const b = try second.farm.runner().build(a, target("root//app:app"));
    try t.expectEqual(runner.Status.ran, b.targets[0].status);
    try t.expectEqual(runner.Summary{ .jobs = 3, .cached = 1, .ran = 2 }, b.jobs);
    try t.expectEqual(@as(usize, 3), w.gateway.executions);
    try t.expectEqual(@as(u32, 1), w.gateway.job(&kit.hex(k.base)).?.submits);
    try t.expectEqual(@as(u32, 2), w.gateway.job(&kit.hex(k.lib)).?.submits);
    // One log: the streams of both clients under the one request.
    const f = try follow(a, w, "again");
    try t.expectEqual(@as(u64, 3), f.summary().jobs);
}

test "farm: a key whose record the store holds is answered by the probe and no job is sent (defect: a job sent for a hit)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const w = try kit.World.init(&example);
    const k = try exampleKeys(a);
    _ = w.store.record(k.base);
    var c: kit.Client = undefined;
    try client(&c, a, w, kit.config(), true);
    const b = try c.farm.runner().build(a, target("root//app:app"));
    try t.expectEqual(runner.Status.ran, b.targets[0].status);
    try t.expectEqual(runner.Summary{ .jobs = 3, .cached = 1, .ran = 2 }, b.jobs);
    try expectLog(a, w, &.{ submit, try resultOf(a, &kit.hex(k.lib)), submit, try resultOf(a, &kit.hex(k.app)) });
    const named_base = try c.farm.runner().build(a, target("root//base:base"));
    try t.expectEqual(runner.Status.hit, named_base.targets[0].status);
}

test "farm: a job's resources come from the target's weight, and with none the farm sizes it from the target's history (defect: a job asking for what the target does not weigh)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const w = try kit.World.init(&example);
    const k = try exampleKeys(a);
    try w.keyer.cores.put(kit.keep, "root//base:base", 4);
    var cfg = kit.config();
    cfg.isa_level = "x86-64-v3";
    cfg.store_host = "/srv/store";
    var c: kit.Client = undefined;
    try client(&c, a, w, cfg, true);
    _ = try c.farm.runner().build(a, target("root//lib:lib"));
    var refusal: engine_store.input_tree.Refusal = .{};
    const list = try engine_store.inputTree(a, w.store.store(), w.tree, &.{ "RULES.toml", "src" }, &.{}, &refusal);
    const base = kit.hex(k.base);
    const want = try std.fmt.allocPrint(a, "{{\"spec\":{{\"jobId\":\"{s}\",\"image\":\"registry/buildrules@sha256:{s}\",\"command\":\"/usr/bin/buildrules\"," ++
        "\"args\":[\"job-build\",\"--tree\",\"/work/tree\",\"--store\",\"/store\",\"--target\",\"root//base:base\",\"--platform\",\"root//cfg:linux\"," ++
        "\"--principal\",\"ci\",\"--class\",\"trusted\",\"--key\",\"{s}\",\"--engine\",\"engine 1\"]," ++
        "\"needs\":{{\"cpuMillis\":\"4000\",\"memoryBytes\":\"8589934592\"}}," ++
        "\"constraints\":{{\"os\":\"linux\",\"arch\":\"x86_64\",\"isaLevel\":\"x86-64-v3\"}},\"wallLimitSeconds\":\"3600\"," ++
        "\"labels\":{{\"class\":\"target\"}},\"historyKey\":\"root//base:base job-build\"," ++
        "\"mounts\":[{{\"provider\":{{\"provider\":\"tree\",\"ref\":\"{s}\"}},\"target\":\"/work/tree\",\"mode\":\"MOUNT_MODE_READ_ONLY\"}}," ++
        "{{\"hostPath\":\"/srv/store\",\"target\":\"/store\",\"mode\":\"MOUNT_MODE_READ_WRITE\"}}]}}}}", .{ &base, "ab" ** 32, &base, &list.key });
    const specs = try w.gateway.specs(a);
    try t.expectEqualStrings(want, specs[0]);
    // lib has no weight: no needs, so the farm sizes it from the history of `root//lib:lib job-build`.
    try t.expect(std.mem.indexOf(u8, specs[1], "\"needs\"") == null);
    try t.expect(std.mem.indexOf(u8, specs[1], "\"historyKey\":\"root//lib:lib job-build\"") != null);
    // The tree's input list is in the store: the mount's ref names it.
    try t.expect(w.store.has(&list.key));
}

test "farm: a submit the farm does not answer is sent again, submit_tries times in all, and the job is one (defect: a submit given up at once, or sent forever)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    {
        const w = try kit.World.init(&example);
        w.gateway.fault(.{ .route = .submit, .err = error.ConnectionRefused });
        w.gateway.fault(.{ .route = .submit, .status = 503, .body = "{\"error\":\"state-write-failed\"}" });
        var c: kit.Client = undefined;
        try client(&c, a, w, kit.config(), true);
        const b = try c.farm.runner().build(a, target("root//base:base"));
        try t.expectEqual(runner.Status.ran, b.targets[0].status);
        try t.expectEqual(@as(usize, 3), w.gateway.count(.submit));
        try t.expectEqual(@as(usize, 1), w.gateway.executions);
    }
    {
        const w = try kit.World.init(&example);
        for (0..3) |_| w.gateway.fault(.{ .route = .submit, .status = 500, .body = "{\"error\":\"internal\"}" });
        var c: kit.Client = undefined;
        try client(&c, a, w, kit.config(), true);
        try t.expectError(error.FarmUnavailable, c.farm.runner().build(a, target("root//base:base")));
        try t.expectEqualStrings(try std.fmt.allocPrint(a, "the farm answered 500 internal to the submit of the job {s}", .{&leaf("root//base:base")}), c.farm.message);
        try t.expectEqual(@as(usize, 3), w.gateway.count(.submit));
    }
    {
        const w = try kit.World.init(&example);
        for (0..3) |_| w.gateway.fault(.{ .route = .submit, .err = error.ConnectionRefused });
        var c: kit.Client = undefined;
        try client(&c, a, w, kit.config(), true);
        try t.expectError(error.FarmUnavailable, c.farm.runner().build(a, target("root//base:base")));
        try t.expectEqualStrings(try std.fmt.allocPrint(a, "the farm did not answer the submit of the job {s}: ConnectionRefused", .{&leaf("root//base:base")}), c.farm.message);
        try t.expectEqual(@as(u32, 2), c.pause.waits.load(.monotonic));
    }
}

test "farm: a submit the farm refuses is its error, not sent again; one it has no host for fails the target (defect: a refusal retried, or answered as a build)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    {
        const w = try kit.World.init(&example);
        w.gateway.fault(.{ .route = .submit, .status = 400, .body = "{\"error\":\"invalid-argument\",\"field\":\"spec.image\"}" });
        var c: kit.Client = undefined;
        try client(&c, a, w, kit.config(), true);
        try t.expectError(error.FarmRefused, c.farm.runner().build(a, target("root//base:base")));
        try t.expectEqual(@as(usize, 1), w.gateway.count(.submit));
    }
    {
        const w = try kit.World.init(&example);
        w.gateway.fault(.{ .route = .submit, .status = 422, .body = "{\"error\":\"no-capable-host\"}" });
        var c: kit.Client = undefined;
        try client(&c, a, w, kit.config(), true);
        const b = try c.farm.runner().build(a, target("root//lib:lib"));
        try t.expectEqual(runner.Status.skipped, b.targets[0].status);
        try t.expectEqual(runner.Summary{ .jobs = 1, .failed = 1 }, b.jobs);
        const fb = try c.farm.runner().build(a, target("root//base:base"));
        try t.expectEqualStrings(try std.fmt.allocPrint(a, "the farm has no host for the job {s}: no-capable-host", .{&leaf("root//base:base")}), fb.targets[0].message);
    }
}

test "farm: a result the farm does not answer is not asked again: the call fails (defect: a read retried)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    {
        const w = try kit.World.init(&example);
        w.gateway.fault(.{ .route = .result, .err = error.ConnectionResetByPeer });
        var c: kit.Client = undefined;
        try client(&c, a, w, kit.config(), true);
        try t.expectError(error.FarmUnavailable, c.farm.runner().build(a, target("root//base:base")));
        try t.expectEqual(@as(usize, 1), w.gateway.count(.result));
        try t.expectEqualStrings(try std.fmt.allocPrint(a, "the farm did not answer for the job {s}: ConnectionResetByPeer", .{&leaf("root//base:base")}), c.farm.message);
    }
    {
        // A result answered 409 with another code than not-finished is the farm's refusal, not a job still running.
        const w = try kit.World.init(&example);
        w.gateway.fault(.{ .route = .result, .status = 409, .body = "{\"error\":\"no-log-sink\"}" });
        var c: kit.Client = undefined;
        try client(&c, a, w, kit.config(), true);
        try t.expectError(error.FarmRefused, c.farm.runner().build(a, target("root//base:base")));
        try t.expectEqualStrings(try std.fmt.allocPrint(a, "the farm answered 409 no-log-sink for the job {s}", .{&leaf("root//base:base")}), c.farm.message);
        try t.expectEqual(@as(usize, 1), w.gateway.count(.result));
    }
    {
        const w = try kit.World.init(&example);
        w.gateway.fault(.{ .route = .result, .status = 500, .body = "{\"error\":\"internal\"}" });
        var c: kit.Client = undefined;
        try client(&c, a, w, kit.config(), true);
        try t.expectError(error.FarmRefused, c.farm.runner().build(a, target("root//base:base")));
    }
}

test "farm: a job the client cannot read (another client's id after a job-id-conflict, or one swept) fails its target, not the request (defect: one unreadable job ending every build of the request)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const w = try kit.World.init(&siblings);
    w.gateway.fault(.{ .route = .submit, .status = 409, .body = "{\"error\":\"job-id-conflict\"}" });
    w.gateway.fault(.{ .route = .result, .status = 404, .body = "{\"error\":\"unknown-job\"}" });
    var c: kit.Client = undefined;
    try client(&c, a, w, kit.config(), true);
    const b = try c.farm.runner().build(a, package("root", "p"));
    const fa = find(b, "root//p:a").?;
    try t.expectEqual(runner.Status.failed, fa.status);
    try t.expectEqualStrings(try std.fmt.allocPrint(a, "the farm has no job {s} this client can read: unknown-job", .{&leaf("root//p:a")}), fa.message);
    try t.expectEqual(runner.Status.ran, find(b, "root//p:b").?.status);
    try t.expectEqual(runner.Status.skipped, find(b, "root//p:c").?.status);
}

test "farm: a width of 0 is taken as 1 (defect: a request that sends nothing and answers nothing)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const w = try kit.World.init(&siblings);
    var cfg = kit.config();
    cfg.width = 0;
    var c: kit.Client = undefined;
    try client(&c, a, w, cfg, true);
    const b = try c.farm.runner().build(a, package("root", "p"));
    try t.expect(b.ok());
    try t.expectEqual(@as(usize, 3), w.gateway.executions);
}

test "farm: a job that ends in an error of the store is sent again under a new id, attempts times in all; then the target fails (defect: a store error final at once, or retried forever)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const id = leaf("root//base:base");
    const store_error: kit.End = .{ .state = "JOB_STATE_FAILED", .exit = 3, .stderr = "buildrules: job-build: the store failed\n" };
    {
        const w = try kit.World.init(&example);
        w.gateway.end("root//base:base", &.{store_error});
        var c: kit.Client = undefined;
        try client(&c, a, w, named(kit.config(), "r1"), true);
        const b = try c.farm.runner().build(a, target("root//base:base"));
        try t.expectEqual(runner.Status.ran, b.targets[0].status);
        const second = try retryId(a, &id, "r1", 2);
        try expectLog(a, w, &.{ submit, try resultOf(a, &id), submit, try resultOf(a, second) });
        try t.expectEqual(runner.Summary{ .jobs = 1, .ran = 1 }, b.jobs);
    }
    {
        const w = try kit.World.init(&example);
        w.gateway.end("root//base:base", &.{ store_error, store_error, store_error });
        var c: kit.Client = undefined;
        try client(&c, a, w, named(kit.config(), "r2"), true);
        const b = try c.farm.runner().build(a, target("root//base:base"));
        try t.expectEqual(runner.Status.failed, b.targets[0].status);
        try t.expectEqualStrings(try std.fmt.allocPrint(a, "the job {s} ended an error of the store, the last of 3 attempts", .{try retryId(a, &id, "r2", 3)}), b.targets[0].message);
        try t.expectEqual(@as(usize, 3), w.gateway.executions);
    }
}

test "farm: a job lost, not started or cancelled by another is sent again (defect: a job of the farm's fault failing the target)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const w = try kit.World.init(&example);
    w.gateway.end("root//base:base", &.{
        .{ .state = "JOB_STATE_LOST", .exit = null },
        .{ .state = "JOB_STATE_FAILED_TO_START", .exit = null },
        .{ .state = "JOB_STATE_CANCELLED", .exit = null },
    });
    var cfg = named(kit.config(), "lost");
    cfg.attempts = 4;
    var c: kit.Client = undefined;
    try client(&c, a, w, cfg, true);
    const b = try c.farm.runner().build(a, target("root//base:base"));
    try t.expectEqual(runner.Status.ran, b.targets[0].status);
    try t.expectEqual(@as(usize, 4), w.gateway.executions);
    try t.expect(w.gateway.job(try retryId(a, &leaf("root//base:base"), "lost", 4)) != null);

    const w2 = try kit.World.init(&example);
    w2.gateway.end("root//base:base", &.{.{ .state = "JOB_STATE_LOST", .exit = null }});
    var d: kit.Client = undefined;
    cfg.attempts = 1;
    try client(&d, a, w2, cfg, true);
    const b2 = try d.farm.runner().build(a, target("root//base:base"));
    try t.expectEqualStrings(try std.fmt.allocPrint(a, "the job {s} ended lost, the last of 1 attempts", .{&leaf("root//base:base")}), b2.targets[0].message);
}

test "farm: a job that ended with no exit code fails the target with the farm's reason (defect: a job killed for its wall time answered as built)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const w = try kit.World.init(&siblings);
    w.gateway.end("root//p:a", &.{.{ .state = "JOB_STATE_FAILED", .exit = null, .reason = "RESULT_REASON_WALL_LIMIT" }});
    w.gateway.end("root//p:b", &.{.{ .state = "JOB_STATE_FAILED", .exit = null, .reason = "RESULT_REASON_INPUT_FAILED", .input_failure = "the tree is not there" }});
    var c: kit.Client = undefined;
    try client(&c, a, w, kit.config(), true);
    const b = try c.farm.runner().build(a, package("root", "p"));
    try t.expectEqualStrings(try std.fmt.allocPrint(a, "the job {s} ended: RESULT_REASON_WALL_LIMIT", .{&leaf("root//p:a")}), find(b, "root//p:a").?.message);
    try t.expectEqualStrings(try std.fmt.allocPrint(a, "the job {s} ended: RESULT_REASON_INPUT_FAILED the tree is not there", .{&leaf("root//p:b")}), find(b, "root//p:b").?.message);
}

test "farm: job-build's line on stdout: hit is a hit, built is ran, anything else fails the target (defect: a job's answer not read)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const d = kit.hex(kit.sha("record"));
    const w = try kit.World.init(&.{
        .{ .label = "root//p:hit" },  .{ .label = "root//p:bare" }, .{ .label = "root//p:junk" },
        .{ .label = "root//p:other" }, .{ .label = "root//p:short" }, .{ .label = "root//p:noran" },
        .{ .label = "root//p:bad" },  .{ .label = "root//p:empty" }, .{ .label = "root//p:ranx" },
        .{ .label = "root//p:noexit" }, .{ .label = "root//p:zero" }, .{ .label = "root//p:ranbare" },
    });
    w.gateway.end("root//p:hit", &.{.{ .stdout = try std.fmt.allocPrint(a, "hit {s} shared\n", .{&d}) }});
    w.gateway.end("root//p:bare", &.{.{ .stdout = try std.fmt.allocPrint(a, "built {s} shared written\n", .{&d}) }});
    w.gateway.end("root//p:noran", &.{.{ .stdout = try std.fmt.allocPrint(a, "built {s} shared written nope 3\n", .{&d}) }});
    w.gateway.end("root//p:junk", &.{.{ .stdout = "what\n" }});
    w.gateway.end("root//p:other", &.{.{ .stdout = try std.fmt.allocPrint(a, "made {s}\n", .{&d}) }});
    w.gateway.end("root//p:short", &.{.{ .stdout = "hit abc shared" }});
    w.gateway.end("root//p:bad", &.{.{ .stdout = "hit " ++ "zz" ** 32 ++ " shared" }});
    w.gateway.end("root//p:empty", &.{.{ .stdout = "" }});
    w.gateway.end("root//p:ranbare", &.{.{ .stdout = try std.fmt.allocPrint(a, "built {s} shared written ran\n", .{&d}) }});
    w.gateway.end("root//p:ranx", &.{.{ .stdout = try std.fmt.allocPrint(a, "built {s} shared written ran x\n", .{&d}) }});
    // A job that succeeded with no exit code is read by its stdout; one that failed with exit 0 failed.
    w.gateway.end("root//p:noexit", &.{.{ .exit = null, .stdout = try std.fmt.allocPrint(a, "built {s} shared written ran 1\n", .{&d}) }});
    w.gateway.end("root//p:zero", &.{.{ .state = "JOB_STATE_FAILED", .exit = 0, .stdout = "", .stderr = "oom\n" }});
    var c: kit.Client = undefined;
    try client(&c, a, w, kit.config(), true);
    const b = try c.farm.runner().build(a, package("root", "p"));
    try t.expectEqual(runner.Status.hit, find(b, "root//p:hit").?.status);
    try t.expectEqual(runner.Status.ran, find(b, "root//p:bare").?.status);
    try t.expectEqual(runner.Status.ran, find(b, "root//p:noran").?.status);
    try t.expectEqualStrings(try std.fmt.allocPrint(a, "the job {s} printed no answer of job-build: what", .{&leaf("root//p:junk")}), find(b, "root//p:junk").?.message);
    try t.expectEqual(runner.Status.failed, find(b, "root//p:other").?.status);
    try t.expectEqual(runner.Status.failed, find(b, "root//p:short").?.status);
    try t.expectEqual(runner.Status.failed, find(b, "root//p:bad").?.status);
    try t.expectEqualStrings(try std.fmt.allocPrint(a, "the job {s} printed no answer of job-build: ", .{&leaf("root//p:empty")}), find(b, "root//p:empty").?.message);
    try t.expectEqual(runner.Status.ran, find(b, "root//p:ranx").?.status);
    try t.expectEqual(runner.Status.ran, find(b, "root//p:ranbare").?.status);
    try t.expectEqual(runner.Status.ran, find(b, "root//p:noexit").?.status);
    try t.expectEqualStrings(try std.fmt.allocPrint(a, "the job {s} exited 0: oom", .{&leaf("root//p:zero")}), find(b, "root//p:zero").?.message);
    try t.expectEqual(runner.Summary{ .jobs = 12, .cached = 1, .ran = 5, .failed = 6 }, b.jobs);
}

test "farm: an answer of the farm that is not a job result is the farm's error (defect: a garbled answer read as a result)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const cases = [_]struct { raw: []const u8, why: []const u8 }{
        .{ .raw = "not json", .why = "SyntaxError" },
        .{ .raw = "{\"result\":{\"state\":\"JOB_STATE_RUNNING\"}}", .why = "NotTerminal" },
        .{ .raw = "{\"result\":{\"state\":\"JOB_STATE_SUCCEEDED\",\"exitCode\":0,\"stdoutTail\":\"!!!!\"}}", .why = "InvalidCharacter" },
        .{ .raw = "{\"result\":{\"state\":\"JOB_STATE_SUCCEEDED\",\"exitCode\":0,\"stdoutTail\":\"abc\"}}", .why = "InvalidPadding" },
    };
    for (cases) |x| {
        const w = try kit.World.init(&example);
        w.gateway.end("root//base:base", &.{.{ .raw = x.raw }});
        var c: kit.Client = undefined;
        try client(&c, a, w, kit.config(), true);
        try t.expectError(error.FarmBadAnswer, c.farm.runner().build(a, target("root//base:base")));
        try t.expectEqualStrings(try std.fmt.allocPrint(a, "the farm's answer for the job {s} is not a job result: {s}", .{ &leaf("root//base:base"), x.why }), c.farm.message);
    }
}

test "farm: begin refuses what the farm cannot run, naming it (defect: a request sent that no job can answer)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const w = try kit.World.init(&example);
    var c: kit.Client = undefined;
    c.init(w, kit.config(), null);
    const r = c.farm.runner();
    try t.expectError(error.FarmVerbUnsupported, r.begin(a, &.{ .verb = .@"test", .tree = w.tree }));
    try t.expectEqualStrings("the farm runs no tests yet", c.farm.message);
    try t.expectError(error.FarmConfigUnsupported, r.begin(a, &.{ .verb = .build, .tree = w.tree, .config = &.{.{ .key = "opt", .value = .{ .bool = true } }} }));
    try t.expectEqualStrings("the farm's job takes no config keys yet: --config opt", c.farm.message);
    try t.expectError(error.FarmNeedsTree, r.begin(a, &.{ .verb = .build }));
    var none = kit.config();
    none.platform = null;
    var d: kit.Client = undefined;
    d.init(w, none, null);
    try t.expectError(error.FarmNeedsPlatform, d.farm.runner().begin(a, &.{ .verb = .build, .tree = w.tree }));
    // The request's platform is the job's, over the config's.
    _ = try d.farm.runner().begin(a, &.{ .verb = .run, .tree = w.tree, .platform = kit.label("root//cfg:arm") });
    try t.expectEqualStrings("root//cfg:arm", d.farm.begun.?.platform);
    var bad: kit.Client = undefined;
    bad.init(w, named(kit.config(), "Not An Id"), null);
    try t.expectError(error.FarmBadRequest, bad.farm.runner().begin(a, &.{ .verb = .build, .tree = w.tree }));
    try t.expectError(error.FarmTreeMissing, r.begin(a, &.{ .verb = .build, .tree = kit.sha("no tree") }));
    try t.expectEqualStrings(try std.fmt.allocPrint(a, "the store holds no tree {s}", .{&kit.hex(kit.sha("no tree"))}), c.farm.message);
    // A root that is not a folder record, and one that names a directory whose record the store lacks.
    const junk = kit.sha("junk");
    w.store.put(&engine_store.tstr.keyOf(junk), "junk");
    try t.expectError(error.FarmTreeUnreadable, r.begin(a, &.{ .verb = .build, .tree = junk }));
    try t.expectEqualStrings(try std.fmt.allocPrint(a, "the root record of the tree {s} cannot be read: BadMagic", .{&kit.hex(junk)}), c.farm.message);
    var fault: engine_store.tstr.Fault = .{};
    const dir_only = try engine_store.tstr.encode(a, .{ .mode = 0o755, .children = &.{.{ .dir = .{ .name = "sub", .digest = kit.sha("absent") } }} }, &fault);
    const dir_root = engine_store.tstr.digestOf(dir_only);
    w.store.put(&engine_store.tstr.keyOf(dir_root), dir_only);
    try t.expectError(error.FarmTreeUnreadable, r.begin(a, &.{ .verb = .build, .tree = dir_root }));
    try t.expectEqualStrings(try std.fmt.allocPrint(a, "the input list of the tree {s} cannot be made: RecordMissing", .{&kit.hex(dir_root)}), c.farm.message);
    // An error of the store is the store's: at the root, and at a record below it.
    w.store.fail = error.ConnectionRefused;
    try t.expectError(error.ConnectionRefused, r.begin(a, &.{ .verb = .build, .tree = w.tree }));
    w.store.pass = 1;
    try t.expectError(error.ConnectionRefused, r.begin(a, &.{ .verb = .build, .tree = dir_root }));
    w.store.fail = null;
    // testPattern, and a build or a report before begin.
    var e: kit.Client = undefined;
    e.init(w, kit.config(), null);
    try t.expectError(error.FarmNotBegun, e.farm.runner().build(a, target("root//base:base")));
    try t.expectError(error.FarmNotBegun, e.farm.runner().report(a));
    try e.farm.end(a);
    try t.expectError(error.FarmVerbUnsupported, e.farm.runner().testPattern(a, target("root//base:base")));
}

test "farm: a request with no id given is named by its tree and the clock (defect: two requests of one tree sharing a log)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const w = try kit.World.init(&example);
    var c: kit.Client = undefined;
    c.init(w, kit.config(), null);
    const id = try begin(&c, a, w, true);
    try t.expectEqualStrings(try std.fmt.allocPrint(a, "{s}-1001", .{kit.hex(w.tree)[0..16]}), id);
    const again = try begin(&c, a, w, true);
    try t.expect(!std.mem.eql(u8, id, again));
}

test "farm: a pattern the graph refuses, or a cycle, is one failed target with the graph's message (defect: a refused pattern answered as a farm error)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const w = try kit.World.init(&.{
        .{ .label = "root//p:x", .deps = &.{"root//p:y"} },
        .{ .label = "root//p:y", .deps = &.{"root//p:x"} },
    });
    var c: kit.Client = undefined;
    try client(&c, a, w, kit.config(), true);
    const b = try c.farm.runner().build(a, target("root//p:x"));
    try t.expectEqual(@as(usize, 1), b.targets.len);
    try t.expectEqualStrings("root//p:x", b.targets[0].label);
    try t.expectEqual(runner.Status.failed, b.targets[0].status);
    try t.expectEqualStrings("a dependency cycle through root//p:x leaves no order to build in", b.targets[0].message);
    const missing = try c.farm.runner().build(a, target("root//q:z"));
    try t.expectEqual(runner.Status.failed, missing.targets[0].status);
    try t.expectEqual(@as(usize, 0), w.gateway.count(.submit));
}

test "farm: a target the keyer refuses fails with its message and sends no job; a keyer's error is the runner's (defect: a target with no key sent)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const w = try kit.World.init(&siblings);
    try w.keyer.refused.put(kit.keep, "root//p:a", "root//p:a: no rule `nope`");
    var c: kit.Client = undefined;
    try client(&c, a, w, named(kit.config(), "keys"), true);
    const b = try c.farm.runner().build(a, package("root", "p"));
    try t.expectEqual(runner.Status.failed, find(b, "root//p:a").?.status);
    try t.expectEqualStrings("root//p:a: no rule `nope`", find(b, "root//p:a").?.message);
    try t.expectEqual(runner.Status.skipped, find(b, "root//p:c").?.status);
    try t.expectEqual(runner.Summary{ .jobs = 1, .ran = 1 }, b.jobs);

    const w2 = try kit.World.init(&siblings);
    try w2.keyer.fails.put(kit.keep, "root//p:a", error.StoreBroke);
    var d: kit.Client = undefined;
    try client(&d, a, w2, kit.config(), true);
    try t.expectError(error.StoreBroke, d.farm.runner().build(a, package("root", "p")));
    try t.expectEqualStrings("the key of root//p:a cannot be made: StoreBroke", d.farm.message);
}

test "farm: a target an earlier pattern of the request answered is not keyed or sent again (defect: one target built twice in a request)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const w = try kit.World.init(&example);
    var c: kit.Client = undefined;
    try client(&c, a, w, kit.config(), true);
    _ = try c.farm.runner().build(a, target("root//base:base"));
    const b = try c.farm.runner().build(a, target("root//lib:lib"));
    try t.expectEqual(runner.Status.ran, b.targets[0].status);
    try t.expectEqual(runner.Summary{ .jobs = 1, .ran = 1 }, b.jobs);
    try t.expectEqual(@as(usize, 2), w.keyer.asked.items.len);
    try t.expectEqual(@as(usize, 2), w.gateway.count(.submit));
}

test "farm: a pattern of a sub-target answers by the label it was given, sub-target and all (defect: the sub-target dropped from the answer)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const w = try kit.World.init(&example);
    var c: kit.Client = undefined;
    try client(&c, a, w, kit.config(), true);
    var l = kit.label("root//base:base");
    l.sub = &.{"out"};
    const b = try c.farm.runner().build(a, .{ .target = l });
    try t.expectEqualStrings("root//base:base[out]", b.targets[0].label);
    try t.expectEqual(runner.Status.ran, b.targets[0].status);
}

test "farm: at most width jobs of a request are on the farm at once (defect: a wave sent past the width)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const w = try kit.World.init(&siblings);
    var cfg = kit.config();
    cfg.width = 1;
    var c: kit.Client = undefined;
    try client(&c, a, w, cfg, true);
    _ = try c.farm.runner().build(a, package("root", "p"));
    try expectLog(a, w, &.{
        submit, try resultOf(a, &leaf("root//p:a")),
        submit, try resultOf(a, &leaf("root//p:b")),
        submit, try resultOf(a, &kit.hex(try kit.chainKey(a, &.{ "root//p:a", "root//p:c" }))),
    });
}

test "farm: the request's log reads back as any other: its summary, a skip, and the build report (defect: a farm request `buildrules log` cannot read)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const w = try kit.World.init(&siblings);
    w.gateway.end("root//p:a", &.{.{ .state = "JOB_STATE_FAILED", .exit = 2, .stderr = "buildrules: job-build: --key: not the target's\n" }});
    var c: kit.Client = undefined;
    try client(&c, a, w, named(kit.config(), "log"), true);
    const b = try c.farm.runner().build(a, package("root", "p"));
    const text = try c.farm.runner().report(a);
    try c.farm.end(a);
    const f = try follow(a, w, "log");
    try t.expect(f.done());
    try t.expectEqual(b.jobs, f.summary());
    try t.expectEqualStrings("Jobs: 2 (cached: 0, ran: 1, failed: 1)", try f.summary().line(a));
    const v = try std.json.parseFromSliceLeaky(std.json.Value, a, text, .{});
    const results = v.object.get("results").?.object;
    try t.expectEqualStrings("failed", results.get("root//p:a").?.object.get("status").?.string);
    try t.expectEqualStrings("ran", results.get("root//p:b").?.object.get("status").?.string);
    try t.expectEqualStrings("skipped", results.get("root//p:c").?.object.get("status").?.string);
}

test "farm: the job keyer makes the key the job makes, and says what the job refuses (defect: the farm sent a key its job refuses)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var mem = try tree.MemTree.init(a);
    for (repo) |x| try mem.addFile(x[0], x[1]);
    const store = try std.heap.page_allocator.create(kit.MemStore);
    store.* = .{};
    var none: u8 = 0;
    const in: job.target_job.Inputs = .{
        .tree = mem.tree(),
        .store = store.store(),
        .target = "",
        .platform = "//cfg:linux",
        .who = .{ .principal = .{ .name = "ci" }, .class = .trusted },
        .expected = undefined,
        .engine = "engine 1",
        .project_root = "/project",
        .sandbox = .{ .ctx = &none, .vtable = &.{ .run = noRun } },
        .providers = .{ .ctx = &none, .read = noProviders },
    };
    var jk: farm.JobKeyer = .{ .inputs = in };
    const k = try jk.keyer().key(a, "//p:a", &.{});
    var direct = in;
    direct.target = "//p:a";
    var failure: job.target_job.Failure = .{};
    const want = try job.target_job.finalKey(a, direct, &failure);
    try t.expectEqualSlices(u8, &want.key.digest, &k.key.digest);
    try t.expectEqualStrings(want.key.label, k.key.label);
    try t.expectEqual(@as(?u32, null), k.key.cores);
    const refused = try jk.keyer().key(a, "//p:nope", &.{});
    try t.expect(refused == .refused);
    try t.expect(refused.refused.len > 0);
    // An allocation that fails while the key is made is the keyer's error.
    var i: usize = 0;
    while (true) : (i += 1) {
        var each = std.heap.ArenaAllocator.init(t.allocator);
        defer each.deinit();
        var fa = std.testing.FailingAllocator.init(each.allocator(), .{ .fail_index = i });
        if (jk.keyer().key(fa.allocator(), "//p:a", &.{})) |got| {
            try t.expect(got == .key);
            try t.expectEqualSlices(u8, &want.key.digest, &got.key.digest);
            break;
        } else |e| try t.expectEqual(error.OutOfMemory, e);
    }
}

fn noRun(_: *anyopaque, _: Allocator, _: job.executor.Request) anyerror!job.executor.Finished {
    return error.NoSandbox;
}

fn noProviders(_: *anyopaque, _: Allocator, _: job.target_job.ConfiguredLabel, _: []const u8) Allocator.Error!?*const job.target_job.Collection {
    return null;
}

/// A repository of one package `p` whose target `a` writes a file.
const repo = [_][2][]const u8{
    .{ "RULES.toml", "execution_platforms = [\"exec\"]\nglobals = \"prelude/prelude.bzl\"\n\n[cells]\nroot = \".\"\n\n[platforms]\nexec = \"root//cfg:exec\"\nlinux = \"root//cfg:linux\"\n" },
    .{ "prelude/prelude.bzl",
    \\def _impl(ctx):
    \\    return [DefaultInfo()]
    \\
    \\constraint_setting = rule(impl = _impl, is_configuration_rule = True, attrs = {})
    \\constraint_value = rule(impl = _impl, is_configuration_rule = True, attrs = {
    \\    "constraint_setting": attrs.dep(providers = [ConstraintSettingInfo]),
    \\})
    \\platform = rule(impl = _impl, is_configuration_rule = True, attrs = {
    \\    "constraint_values": attrs.list(attrs.dep(providers = [ConfigurationInfo]), default = []),
    \\})
    \\
    },
    .{ "cfg/RULES",
    \\constraint_setting(name = "os")
    \\constraint_value(name = "linux_os", constraint_setting = ":os")
    \\constraint_value(name = "exec_os", constraint_setting = ":os")
    \\platform(name = "linux", constraint_values = [":linux_os"])
    \\platform(name = "exec", constraint_values = [":exec_os"])
    \\
    },
    .{ "p/defs.bzl",
    \\def _w(ctx):
    \\    out = ctx.actions.write("o.txt", "x")
    \\    return [DefaultInfo(default_output = out)]
    \\w = rule(impl = _w, attrs = {})
    \\
    },
    .{ "p/RULES", "load(\"//p:defs.bzl\", \"w\")\nw(name = \"a\")\n" },
};

test "farm: the pause of a program sleeps the thread (defect: a pause that does not wait)" {
    // Zero milliseconds: the call is made and nothing is timed. The other tests count their pauses instead.
    farm.sleeping().wait(0);
}

test "farm: over HTTP, the worked example goes through the gateway's server on the loopback interface (defect: a call the gateway does not route)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const w = try kit.World.init(&example);
    const server = try kit.Server.start(w.gateway);
    defer server.stop();
    var buf: [64]u8 = undefined;
    var hc = try farm.http.Client.init(t.allocator, .{ .endpoint = try server.endpoint(&buf), .token = "secret" });
    defer hc.deinit();
    var c: kit.Client = undefined;
    c.init(w, kit.config(), hc.transport());
    _ = try begin(&c, a, w, true);
    const b = try c.farm.runner().build(a, target("root//app:app"));
    try t.expectEqual(runner.Status.ran, b.targets[0].status);
    try t.expectEqual(@as(usize, 3), w.gateway.executions);
    try t.expectEqualStrings("Bearer secret", server.authorization);
}

/// The worked example built with one failure and one probe hit, every allocation of the runner from `gpa`.
fn sweepOnce(gpa: Allocator) !void {
    const w = try kit.World.init(&example);
    w.gateway.end("root//lib:lib", &.{
        .{ .state = "JOB_STATE_FAILED", .exit = 3 },
        .{ .state = "JOB_STATE_FAILED", .exit = 1, .stderr = "no\n" },
    });
    _ = w.store.record(kit.fakeKey("root//base:base", &.{}));
    w.gateway.fault(.{ .route = .submit, .status = 503, .body = "{\"error\":\"state-write-failed\"}" });
    w.gateway.fault(.{ .route = .result, .status = 409, .body = "{\"error\":\"not-finished\"}" });
    var c: kit.Client = undefined;
    c.init(w, named(kit.config(), "sweep"), null);
    const r = c.farm.runner();
    _ = try r.begin(gpa, &.{ .verb = .build, .tree = w.tree });
    _ = try r.build(gpa, package("root", "app"));
    _ = try r.build(gpa, target("root//base:base"));
    _ = try r.build(gpa, target("root//q:missing"));
    _ = try r.report(gpa);
}

test "farm: every allocation failing in turn fails the request with OutOfMemory, never another answer (defect: an allocation failure swallowed)" {
    var i: usize = 0;
    while (true) : (i += 1) {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        var fa = std.testing.FailingAllocator.init(arena.allocator(), .{ .fail_index = i });
        const got = sweepOnce(fa.allocator());
        if (got) |_| {
            try t.expect(!fa.has_induced_failure);
            break;
        } else |e| {
            try t.expect(fa.has_induced_failure);
            try t.expectEqual(error.OutOfMemory, e);
        }
    }
}

test "farm: a target retried after an error of the store that the farm then has no host for fails, and its job is not asked after (defect: a refused retry left in flight)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const w = try kit.World.init(&example);
    w.gateway.end("root//base:base", &.{.{ .state = "JOB_STATE_FAILED", .exit = 3 }});
    w.gateway.fault(.{ .route = .submit, .after = 1, .status = 422, .body = "{\"error\":\"no-capable-host\"}" });
    var c: kit.Client = undefined;
    try client(&c, a, w, kit.config(), true);
    const b = try c.farm.runner().build(a, target("root//base:base"));
    try t.expectEqual(runner.Status.failed, b.targets[0].status);
    try t.expect(std.mem.endsWith(u8, b.targets[0].message, "-2: no-capable-host"));
    try t.expectEqual(@as(usize, 2), w.gateway.count(.submit));
    try t.expectEqual(@as(usize, 1), w.gateway.count(.result));
}

test "farm: a runner given no cancel flag builds to the end (defect: a missing flag read as a cancel)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const w = try kit.World.init(&example);
    var c: kit.Client = undefined;
    try client(&c, a, w, kit.config(), true);
    c.farm.seams.cancel = null;
    const b = try c.farm.runner().build(a, target("root//app:app"));
    try t.expect(b.ok());
    try t.expectEqual(@as(usize, 3), w.gateway.executions);
}

test "farm: a target that depends on a skipped target is skipped too (defect: a target built on a dependency that never was)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const w = try kit.World.init(&.{
        .{ .label = "root//p:a" },
        .{ .label = "root//p:c", .deps = &.{"root//p:a"} },
        .{ .label = "root//p:d", .deps = &.{"root//p:c"} },
    });
    w.gateway.end("root//p:a", &.{.{ .state = "JOB_STATE_FAILED", .exit = 1 }});
    var c: kit.Client = undefined;
    try client(&c, a, w, kit.config(), true);
    const b = try c.farm.runner().build(a, package("root", "p"));
    try t.expectEqual(runner.Status.skipped, find(b, "root//p:c").?.status);
    try t.expectEqual(runner.Status.skipped, find(b, "root//p:d").?.status);
    try t.expectEqual(@as(usize, 1), w.gateway.count(.submit));
}

test "farm: a cancel that comes while a job is sent is seen before the next job is sent, by the check before each submit (defect: the next job sent after ^C)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const w = try kit.World.init(&siblings);
    // The submit of a waits once (a 503 answered, then sent again), and the cancel comes in that wait.
    w.gateway.fault(.{ .route = .submit, .status = 503, .body = "{\"error\":\"state-write-failed\"}" });
    var cfg = named(kit.config(), "mid");
    cfg.width = 2;
    var c: kit.Client = undefined;
    try client(&c, a, w, cfg, true);
    c.pause.cancel_at = 1;
    try t.expectError(error.Cancelled, c.farm.runner().build(a, package("root", "p")));
    try t.expectEqualStrings("cancelled: 1 jobs on the farm were asked to stop, 0 of them did not answer", c.farm.message);
    try t.expectEqual(@as(usize, 2), w.gateway.count(.submit));
    try t.expect(w.gateway.job(&leaf("root//p:a")).?.cancelled);
    try t.expect(w.gateway.job(&leaf("root//p:b")) == null);
}
