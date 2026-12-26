//! The tests a pattern selects, run (engine/test's `runner.run`) over the targets the request built: the pattern is built first (request.zig),
//! then the test runner is given a view of every target built, each with its rule, its key, its providers, its dependencies, and the
//! outputs of its result record and of its dependencies' records, which a test's command may read.
//!
//! The test runner's events go to the client's stream: they are not a target job's, and the log of the request counts a job for each
//! other stream. A test that failed or ran out of time is told by the digests of its log; a refused one by the refusal.

const std = @import("std");
const Allocator = std.mem.Allocator;
const labels = @import("labels");
const test_mod = @import("test");
const test_runner = test_mod.runner;
const select = test_mod.selection;
const runner = @import("runner");
const local = @import("local.zig");
const plan_mod = @import("plan.zig");
const request = @import("request.zig");

/// The targets built, by their configured label: what `select.Graph` reads.
const View = struct {
    nodes: std.StringHashMapUnmanaged(select.Node) = .empty,

    fn graph(v: *View) select.Graph {
        return .{ .ctx = v, .get = get };
    }

    fn get(ctx: *anyopaque, label: []const u8) ?select.Node {
        const v: *View = @ptrCast(@alignCast(ctx));
        return v.nodes.get(label);
    }
};

/// Runs the tests the targets `named` of `pattern` select; `batch` is the build of the pattern.
pub fn run(r: *request.Req, a: Allocator, pattern: labels.Pattern, batch: runner.Batch, named: []const plan_mod.Named) anyerror!runner.Tested {
    const ra = r.arena.allocator();
    var asked: std.ArrayList([]const u8) = .empty;
    var roots: std.ArrayList(u32) = .empty;
    for (named) |n| {
        if (r.slots[n.entry] != .done) continue;
        try asked.append(ra, r.plan.entries[n.entry].label);
        try roots.append(ra, n.entry);
    }
    if (asked.items.len == 0) return .{ .batch = batch };
    var view: View = .{};
    for (try r.plan.closure(ra, roots.items)) |i| {
        // A target the request did not build is not shown to the runner: a test that reads its output is refused for that input.
        const d = switch (r.slots[i]) {
            .done => |d| d,
            else => continue,
        };
        const e = r.plan.entries[i];
        const deps = try ra.alloc([]const u8, e.deps.len);
        for (e.deps, deps) |j, *o| o.* = r.plan.entries[j].label;
        try view.nodes.put(ra, e.label, .{
            .label = e.label,
            .rule = e.rule,
            .key = d.key,
            .providers = d.providers,
            .deps = deps,
            .outputs = try r.recordsOf(ra, i),
        });
    }
    var failure: test_runner.Failure = .{};
    const outcome = test_runner.run(ra, .{
        .store = r.watch.store(),
        .who = local.who,
        .sandbox = r.opened.sandbox,
        .tree = r.config.tree,
        .resolver = r.plan.resolver,
        .graph = view.graph(),
        .rerun = r.rerun,
        .events = &r.client,
    }, asked.items, &failure) catch |e| switch (e) {
        error.SandboxFailed => return single(a, batch, r.targetOf(failure.test_label), .refused, "the sandbox could not run the test"),
        else => return e,
    };
    const report = switch (outcome) {
        .refused => |why| return single(a, batch, try pattern.text(a), .refused, why),
        .report => |x| x,
    };
    const results = try a.alloc(runner.TestResult, report.results.len);
    for (report.results, results) |x, *o| o.* = try resultOf(a, r.targetOf(x.label), x);
    return .{ .batch = batch, .tests = results };
}

/// A `Tested` of one result.
fn single(a: Allocator, batch: runner.Batch, label: []const u8, status: runner.TestStatus, message: []const u8) Allocator.Error!runner.Tested {
    const results = try a.alloc(runner.TestResult, 1);
    results[0] = .{ .label = try a.dupe(u8, label), .status = status, .message = try a.dupe(u8, message) };
    return .{ .batch = batch, .tests = results };
}

/// What the test runner's result `x` of the test `label` is to the caller.
fn resultOf(a: Allocator, label: []const u8, x: test_runner.Result) Allocator.Error!runner.TestResult {
    const l = try a.dupe(u8, label);
    switch (x.outcome) {
        .refused => |why| return .{ .label = l, .status = .refused, .message = try a.dupe(u8, why) },
        .done => |d| {
            const rec = d.record;
            const status: runner.TestStatus = switch (rec.status) {
                .pass => .pass,
                .fail => .fail,
                .timeout => .timeout,
                .skip => .skip,
            };
            if (status == .pass or status == .skip) return .{ .label = l, .status = status };
            return .{ .label = l, .status = status, .message = try std.fmt.allocPrint(a, "its log: stdout {s} ({d} bytes), stderr {s} ({d} bytes)", .{
                &std.fmt.bytesToHex(rec.stdout.sha256, .lower), rec.stdout.size, &std.fmt.bytesToHex(rec.stderr.sha256, .lower), rec.stderr.size,
            }) };
        },
    }
}
