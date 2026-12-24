//! runner: the interface the commands `build`, `test` and `run` hand their targets to. Each call reaches the runner's own function with its
//! arguments unchanged and gives back what it returned; `Batch.ok` and `Tested.ok` say whether a pattern succeeded; `add` sums two summaries.
const std = @import("std");
const runner = @import("runner.zig");
const labels = @import("labels");
const t = std.testing;

test "runner: the module answers to the name engine/modules.bzl lists it by" {
    try t.expectEqualStrings("runner", runner.name());
}

/// A runner that keeps what it was handed and answers with fixed values, or fails every call with `fail`.
const Fake = struct {
    verb: ?runner.Verb = null,
    keep_going: ?bool = null,
    patterns: usize = 0,
    jobs: u32 = 0,
    store: ?[]const u8 = null,
    ended: bool = false,
    pattern: ?labels.Pattern = null,
    fail: ?anyerror = null,

    fn runnerOf(f: *Fake) runner.Runner {
        return .{ .ctx = f, .vtable = &vtable };
    }

    const vtable = runner.Runner.VTable{ .begin = begin, .build = build, .testPattern = testPattern, .end = end, .report = report };

    fn of(ctx: *anyopaque) *Fake {
        return @ptrCast(@alignCast(ctx));
    }

    fn begin(ctx: *anyopaque, a: std.mem.Allocator, request: *const runner.Request) anyerror![]const u8 {
        const f = of(ctx);
        if (f.fail) |e| return e;
        f.verb = request.verb;
        f.keep_going = request.keep_going;
        f.patterns = request.patterns.len;
        f.jobs = request.jobs;
        f.store = request.store;
        return a.dupe(u8, "req-1");
    }

    fn build(ctx: *anyopaque, a: std.mem.Allocator, pattern: labels.Pattern) anyerror!runner.Batch {
        const f = of(ctx);
        if (f.fail) |e| return e;
        f.pattern = pattern;
        const targets = try a.alloc(runner.Built, 1);
        targets[0] = .{ .label = "root//p:a", .status = .ran };
        return .{ .targets = targets, .jobs = .{ .jobs = 1, .ran = 1 } };
    }

    fn testPattern(ctx: *anyopaque, a: std.mem.Allocator, pattern: labels.Pattern) anyerror!runner.Tested {
        const batch = try build(ctx, a, pattern);
        return .{ .batch = batch, .tests = &.{.{ .label = "root//p:a", .status = .pass }} };
    }

    fn end(ctx: *anyopaque, _: std.mem.Allocator) anyerror!void {
        const f = of(ctx);
        if (f.fail) |e| return e;
        f.ended = true;
    }

    fn report(ctx: *anyopaque, a: std.mem.Allocator) anyerror![]const u8 {
        const f = of(ctx);
        if (f.fail) |e| return e;
        return a.dupe(u8, "{}");
    }
};

test "runner: each call reaches the runner with its arguments and gives back its answer (defect: a call that drops or swaps an argument)" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    var f: Fake = .{};
    const r = f.runnerOf();
    const all = [_]labels.Pattern{ .{ .package = .{ .cell = "root", .path = "p" } }, .{ .recursive = .{ .cell = "root", .path = "" } } };
    const request: runner.Request = .{ .verb = .@"test", .patterns = &all, .keep_going = false, .jobs = 4, .store = "cache" };
    try t.expectEqualStrings("req-1", try r.begin(a, &request));
    try t.expectEqual(runner.Verb.@"test", f.verb.?);
    try t.expectEqual(false, f.keep_going.?);
    try t.expectEqual(@as(usize, 2), f.patterns);
    try t.expectEqual(@as(u32, 4), f.jobs);
    try t.expectEqualStrings("cache", f.store.?);

    const sub = [_][]const u8{"s"};
    const pattern: labels.Pattern = .{ .target = .{ .cell = "root", .package = "p", .name = "a", .sub = &sub } };
    const batch = try r.build(a, pattern);
    try t.expectEqualStrings("a", f.pattern.?.target.name);
    try t.expectEqualStrings("s", f.pattern.?.target.sub[0]);
    try t.expectEqual(@as(usize, 1), batch.targets.len);
    try t.expectEqual(@as(u64, 1), batch.jobs.ran);

    f.pattern = null;
    const package: labels.Pattern = .{ .package = .{ .cell = "root", .path = "p" } };
    const tested = try r.testPattern(a, package);
    try t.expectEqualStrings("p", f.pattern.?.package.path);
    try t.expectEqual(runner.TestStatus.pass, tested.tests[0].status);

    try t.expect(!f.ended);
    try r.end(a);
    try t.expect(f.ended);
    try t.expectEqualStrings("{}", try r.report(a));
}

test "runner: a request names one job at a time and the runner's own store unless the command line says otherwise (defect: a default that runs jobs at once or moves the store)" {
    const request: runner.Request = .{ .verb = .build };
    try t.expectEqual(@as(u32, 1), request.jobs);
    try t.expect(request.store == null);
    try t.expectEqual(@as(usize, 0), request.patterns.len);
}

test "runner: an error of the runner comes back from each call unchanged (defect: a call that swallows the runner's error)" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    var f: Fake = .{ .fail = error.StoreDown };
    const r = f.runnerOf();
    try t.expectError(error.StoreDown, r.begin(a, &.{ .verb = .build }));
    try t.expectError(error.StoreDown, r.build(a, .{ .recursive = .{ .cell = "root", .path = "" } }));
    try t.expectError(error.StoreDown, r.testPattern(a, .{ .recursive = .{ .cell = "root", .path = "" } }));
    try t.expectError(error.StoreDown, r.end(a));
    try t.expectError(error.StoreDown, r.report(a));
}

test "runner: a batch is ok only when every target was found or built (defect: a failed or skipped target counted as built)" {
    const hit: runner.Built = .{ .label = "root//p:a", .status = .hit };
    const ran: runner.Built = .{ .label = "root//p:b", .status = .ran };
    const failed: runner.Built = .{ .label = "root//p:c", .status = .failed, .message = "exit 1" };
    const skipped: runner.Built = .{ .label = "root//p:d", .status = .skipped };
    try t.expect((runner.Batch{ .targets = &.{} }).ok());
    try t.expect((runner.Batch{ .targets = &.{ hit, ran } }).ok());
    try t.expect(!(runner.Batch{ .targets = &.{ hit, failed } }).ok());
    try t.expect(!(runner.Batch{ .targets = &.{skipped} }).ok());
}

test "runner: a pattern's tests are ok only when its targets were built and every test passed or skipped (defect: a failed, timed-out or refused test counted as passed)" {
    const built: runner.Batch = .{ .targets = &.{.{ .label = "root//p:a", .status = .ran }} };
    const failed: runner.Batch = .{ .targets = &.{.{ .label = "root//p:a", .status = .failed }} };
    const pass: runner.TestResult = .{ .label = "root//p:t", .status = .pass };
    const skip: runner.TestResult = .{ .label = "root//p:u", .status = .skip };
    try t.expect((runner.Tested{ .batch = built, .tests = &.{ pass, skip } }).ok());
    try t.expect(!(runner.Tested{ .batch = failed, .tests = &.{pass} }).ok());
    for ([_]runner.TestStatus{ .fail, .timeout, .refused }) |s| {
        try t.expect(!(runner.Tested{ .batch = built, .tests = &.{ pass, .{ .label = "root//p:v", .status = s } } }).ok());
    }
}

test "runner: add sums two summaries field by field (defect: a field left out of the sum)" {
    const x: runner.Summary = .{ .jobs = 1, .cached = 2, .ran = 3, .failed = 4 };
    const y: runner.Summary = .{ .jobs = 10, .cached = 20, .ran = 30, .failed = 40 };
    try t.expectEqual(runner.Summary{ .jobs = 11, .cached = 22, .ran = 33, .failed = 44 }, runner.add(x, y));
}
