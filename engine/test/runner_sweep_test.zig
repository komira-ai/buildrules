//! The runner (runner.zig) with every allocation failing in turn, and with the store failing from each of its calls on: each run that meets
//! a failure gives `error.OutOfMemory`, or the store's error unchanged, and the last run, which meets none, gives what a run with no
//! failure gives. Each scenario runs over the store as the repository's builds left it (`MemStore.snapshot`), with what it plants first.
const std = @import("std");
const Allocator = std.mem.Allocator;
const events = @import("events");
const runner = @import("runner.zig");
const tst = @import("test_record.zig");
const store = @import("store");
const records = store.records;
const ac = store.ac_record;
const kit = @import("kit_test.zig");
const t = std.testing;

const Scenario = enum {
    /// t1, then the suite `all` (t1 again, and t2), run and recorded, and junit refused, with a stream.
    runs,
    /// Every test of `outer` found.
    found,
    /// t1 fails, with a stream.
    fails,
    /// A refused selection.
    refused_selection,
    /// The tests' refusals: an input it cannot lay out, a key refused.
    refusals,
    /// An input the store lacks.
    missing,
    /// A record another runner wrote first, missing a log this run stores.
    existed,
};

const Setup = struct {
    k: *kit.Kit,
    snap: std.StringArrayHashMapUnmanaged([]const u8),
    key_t1: kit.Digest,
};

fn setup(a: Allocator) !Setup {
    const k = try kit.Kit.init(a, &kit.files, null);
    var blind = k.node("//t:t1");
    blind.label = "//t:blind";
    blind.outputs = &.{};
    try k.put("//t:blind", blind);
    const snap = try k.m.snapshot();
    // t1's test key, from a run the snapshot does not keep.
    const rep = try k.report(kit.trusted, &.{"//t:t1"});
    const key = (try kit.doneOf(rep.results[0])).key;
    try k.m.restore(snap);
    k.fake.* = .{};
    return .{ .k = k, .snap = snap, .key_t1 = key };
}

/// Readies the store and the sandbox of `s` for `sc`, then runs it with the allocator `a`.
fn run(s: Setup, sc: Scenario, a: Allocator, fail_at: ?usize) anyerror!runner.Outcome {
    const k = s.k;
    try k.m.restore(s.snap);
    k.fake.* = .{};
    var in = k.inputs(kit.trusted);
    var shorts: []const []const u8 = &.{"//t:t1"};
    switch (sc) {
        .runs => shorts = &.{ "//t:t1", "//t:all", "//t:junit" },
        .found => {
            _ = try k.report(kit.trusted, &.{"//t:outer"});
            shorts = &.{"//t:outer"};
        },
        .fails => k.fake.behave = kit.fails,
        .refused_selection => shorts = &.{ "//t:t1", "//t:gone" },
        .missing => k.m.remove(&ac.blobKey(kit.sha("#!/bin/sh\n"))),
        .refusals => {
            shorts = &.{ "//t:blind", "//t:t2" };
            in.platform_properties = &.{ .{ .key = "os", .value = "a" }, .{ .key = "os", .value = "b" } };
        },
        .existed => {
            const log: ac.Blob = .{ .size = 3, .sha256 = kit.sha("ok\n") };
            const first: tst.Record = .{ .key = s.key_t1, .status = .pass, .end = .{ .exited = 0 }, .duration_us = 999, .stdout = log, .stderr = ac.Blob.empty };
            const b = try records.put_blob(k.m.store(), try tst.encode(k.a, first));
            const outs = [_]ac.Output{.{ .path = runner.result_path, .what = .{ .file = .{ .mode = 0o644, .blob = b } } }};
            const bytes = try ac.encode(k.a, .{ .key = s.key_t1, .outputs = &outs, .exit_code = 0, .stdout = log, .stderr = ac.Blob.empty, .duration_us = 1 });
            try k.m.set(try std.fmt.allocPrint(k.a, "ns/shared/ac/{s}", .{&kit.hex(s.key_t1)}), bytes);
        },
    }
    if (sc != .refused_selection) {
        const w = try a.create(events.Writer);
        w.* = try events.Writer.init(k.m.store(), try events.writer.Id.init("sweep"), try events.writer.Id.init("tests"), .{ .ctx = k, .now_us = zero });
        in.events = w;
    }
    k.m.calls = 0;
    k.m.fail_at = fail_at;
    const labels = try a.alloc([]const u8, shorts.len);
    for (shorts, labels) |x, *l| l.* = if (k.find(x)) |n| n.label else x;
    var failure: runner.Failure = .{};
    return runner.run(a, in, labels, &failure);
}

fn zero(_: *anyopaque) u64 {
    return 0;
}

test "runner sweep: every allocation failing in turn is out of memory, and the run that meets none gives the result" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const s = try setup(ar.allocator());
    for (std.enums.values(Scenario)) |sc| {
        const want = try run(s, sc, s.k.a, null);
        var index: usize = 0;
        while (true) : (index += 1) {
            defer kit.saturateCounters();
            var backing = std.heap.ArenaAllocator.init(t.allocator);
            defer backing.deinit();
            var failing = t.FailingAllocator.init(backing.allocator(), .{ .fail_index = index });
            const got = run(s, sc, failing.allocator(), null) catch |e| {
                try t.expectEqual(error.OutOfMemory, e);
                try t.expect(failing.has_induced_failure);
                continue;
            };
            try t.expect(!failing.has_induced_failure);
            try t.expectEqual(@as(std.meta.Tag(runner.Outcome), want), @as(std.meta.Tag(runner.Outcome), got));
            if (got == .report) try t.expectEqual(want.report.ok(), got.report.ok());
            break;
        }
    }
}

test "runner sweep: the store failing from each of its calls on is the store's error, unchanged, and the run that meets none gives the result" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const s = try setup(ar.allocator());
    for (std.enums.values(Scenario)) |sc| {
        var n: usize = 0;
        while (true) : (n += 1) {
            defer kit.saturateCounters();
            const got = run(s, sc, s.k.a, n) catch |e| {
                try t.expectEqual(error.Transport, e);
                continue;
            };
            try t.expect(s.k.m.calls <= n);
            if (got == .report) try t.expectEqual(sc == .found or sc == .existed, got.report.ok());
            break;
        }
    }
}
