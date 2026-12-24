//! The farm runner (farm.zig) with every allocation failing in turn, over requests that take each path of the runner a failure can end
//! on: targets that fail in each way, a request that does not keep going, a cancel, a request begun with no id and a platform, a hit in a
//! principal's own namespace; and the store failing at each call of a request's start. Each failure is the request's error, and once no
//! failure is made the request ends as it would.
const std = @import("std");
const Allocator = std.mem.Allocator;
const farm = @import("farm.zig");
const runner = @import("runner");
const kit = @import("farm_kit_test.zig");
const t = std.testing;

fn target(text: []const u8) runner.Pattern {
    return .{ .target = kit.label(text) };
}

fn package(cell: []const u8, path: []const u8) runner.Pattern {
    return .{ .package = .{ .cell = cell, .path = path } };
}

fn named(c: farm.Config, request: []const u8) farm.Config {
    var x = c;
    x.request = request;
    return x;
}

/// Runs `scenario` with the `i`-th allocation failing, for each `i` until a run makes no failure. A run with a failure ends in
/// `error.OutOfMemory`; the run with none ends without error, or with `end` when the scenario ends in it.
fn sweep(comptime scenario: fn (Allocator) anyerror!void, end: ?anyerror) !void {
    var i: usize = 0;
    while (true) : (i += 1) {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        var fa = std.testing.FailingAllocator.init(arena.allocator(), .{ .fail_index = i });
        if (scenario(fa.allocator())) |_| {
            try t.expect(!fa.has_induced_failure);
            try t.expectEqual(@as(?anyerror, null), end);
            return;
        } else |e| {
            if (!fa.has_induced_failure) {
                try t.expectEqual(end, @as(?anyerror, e));
                return;
            }
            try t.expectEqual(error.OutOfMemory, e);
        }
    }
}

/// Targets that each end in another way: no host (422), a key refused, a result the client cannot read (404), the wall limit, the last
/// attempt, an answer that is not `job-build`'s, one skipped for its failed dependency and one built; then a target answered earlier.
const failing = [_]kit.Spec{
    .{ .label = "root//p:a" },
    .{ .label = "root//p:b" },
    .{ .label = "root//p:c", .deps = &.{"root//p:a"} },
    .{ .label = "root//p:d" },
    .{ .label = "root//p:e" },
    .{ .label = "root//p:f" },
    .{ .label = "root//p:g" },
    .{ .label = "root//p:h" },
};

fn failures(gpa: Allocator) anyerror!void {
    const w = try kit.World.init(&failing);
    try w.keyer.refused.put(kit.keep, "root//p:b", "root//p:b: no rule `nope`");
    try w.keyer.cores.put(kit.keep, "root//p:g", 2);
    // Submits go a, d, e, f, g, h: the first is refused; results are asked d, e, f, g, h: the first is not this client's.
    w.gateway.fault(.{ .route = .submit, .status = 422, .body = "{\"error\":\"no-capable-host\"}" });
    w.gateway.fault(.{ .route = .result, .status = 404, .body = "{\"error\":\"unknown-job\"}" });
    w.gateway.end("root//p:e", &.{.{ .state = "JOB_STATE_FAILED", .exit = null, .reason = "RESULT_REASON_WALL_LIMIT" }});
    w.gateway.end("root//p:f", &.{.{ .state = "JOB_STATE_LOST", .exit = null }});
    w.gateway.end("root//p:g", &.{.{ .stdout = "what\n" }});
    var cfg = named(kit.config(), "failures");
    cfg.attempts = 1;
    var c: kit.Client = undefined;
    c.init(w, cfg, null);
    const r = c.farm.runner();
    _ = try r.begin(gpa, &.{ .verb = .build, .tree = w.tree });
    const b = try r.build(gpa, package("root", "p"));
    if (b.ok()) return error.TestUnexpectedResult;
    _ = try r.build(gpa, target("root//p:c"));
    _ = try r.report(gpa);
}

test "farm sweep: every allocation failing in turn over targets that fail in each way is the request's OutOfMemory (defect: an allocation failure on a failure path swallowed)" {
    try sweep(failures, null);
}

/// A request that does not keep going: a fails, b is not sent, and q:d, a target of a later pattern, is not sent either.
fn stops(gpa: Allocator) anyerror!void {
    const w = try kit.World.init(&.{ .{ .label = "root//p:a" }, .{ .label = "root//p:b" }, .{ .label = "root//q:d" } });
    w.gateway.end("root//p:a", &.{.{ .state = "JOB_STATE_FAILED", .exit = 1, .stderr = "no\n" }});
    var cfg = named(kit.config(), "stops");
    cfg.width = 1;
    var c: kit.Client = undefined;
    c.init(w, cfg, null);
    const r = c.farm.runner();
    _ = try r.begin(gpa, &.{ .verb = .build, .tree = w.tree, .keep_going = false });
    _ = try r.build(gpa, package("root", "p"));
    const b = try r.build(gpa, target("root//q:d"));
    if (b.targets[0].status != .skipped) return error.TestUnexpectedResult;
}

test "farm sweep: every allocation failing in turn in a request that does not keep going is the request's OutOfMemory (defect: an allocation failure while skipping swallowed)" {
    try sweep(stops, null);
}

/// A cancel at the first pause, with a job on the farm.
fn cancels(gpa: Allocator) anyerror!void {
    const w = try kit.World.init(&.{ .{ .label = "root//p:a" }, .{ .label = "root//p:b" } });
    w.gateway.asks = 5;
    var cfg = named(kit.config(), "cancels");
    cfg.width = 1;
    var c: kit.Client = undefined;
    c.init(w, cfg, null);
    c.pause.cancel_at = 1;
    const r = c.farm.runner();
    _ = try r.begin(gpa, &.{ .verb = .build, .tree = w.tree });
    _ = try r.build(gpa, package("root", "p"));
}

test "farm sweep: every allocation failing in turn while a request is cancelled is the request's OutOfMemory, and with none it is cancelled (defect: a cancel that fails half done answered as cancelled)" {
    try sweep(cancels, error.Cancelled);
}

/// A request with no id given, its platform named, a probe hit in the principal's own namespace, then a test the farm refuses.
fn begins(gpa: Allocator) anyerror!void {
    const w = try kit.World.init(&.{.{ .label = "root//p:a" }});
    var cfg = kit.config();
    cfg.who = .{ .principal = .{ .name = "dev" }, .class = .untrusted };
    _ = w.store.recordIn(kit.fakeKey("root//p:a", &.{}), cfg.who.namespace());
    var c: kit.Client = undefined;
    c.init(w, cfg, null);
    const r = c.farm.runner();
    _ = try r.begin(gpa, &.{ .verb = .build, .tree = w.tree, .platform = kit.label("root//cfg:arm") });
    const b = try r.build(gpa, target("root//p:a"));
    if (b.targets[0].status != .hit) return error.TestUnexpectedResult;
    _ = try r.testPattern(gpa, target("root//p:a"));
}

test "farm sweep: every allocation failing in turn in a request begun with no id and a platform, hitting a principal's record, is its OutOfMemory (defect: a failure naming the request swallowed)" {
    try sweep(begins, error.FarmVerbUnsupported);
}

test "farm sweep: the store failing at each call of a request's start is the request's error, the store's own (defect: a store failure answered as a tree that is not there)" {
    var pass: usize = 0;
    while (true) : (pass += 1) {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        const w = try kit.World.init(&.{.{ .label = "root//p:a" }});
        w.store.fail = error.StoreBroke;
        w.store.pass = pass;
        var c: kit.Client = undefined;
        c.init(w, named(kit.config(), "store"), null);
        if (c.farm.runner().begin(a, &.{ .verb = .build, .tree = w.tree })) |_| {
            // Each call of the start passed, and there were some: the tree's record was read and its input list stored.
            try t.expect(pass > 0);
            return;
        } else |e| {
            try t.expectEqual(error.StoreBroke, e);
        }
    }
}
