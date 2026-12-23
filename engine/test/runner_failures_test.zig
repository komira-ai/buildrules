//! What the runner (runner.zig) refuses and the errors it gives: an input it cannot lay out, a command it cannot key, an input the store
//! lacks, a sandbox that breaks, a record under a test key that is not a test's, and a record another runner wrote first, whole or not.
const std = @import("std");
const runner = @import("runner.zig");
const tst = @import("test_record.zig");
const store = @import("store");
const records = store.records;
const ac = store.ac_record;
const kit = @import("kit_test.zig");
const t = std.testing;

fn arena() std.heap.ArenaAllocator {
    return std.heap.ArenaAllocator.init(t.allocator);
}

/// The object of the action cache record of `key` in the shared namespace.
fn sharedAc(a: std.mem.Allocator, key: kit.Digest) ![]const u8 {
    return std.fmt.allocPrint(a, "ns/shared/ac/{s}", .{&kit.hex(key)});
}

/// The test key of `//t:t1` for a trusted request, as a run in a kit of its own gives it.
fn keyOfT1() !kit.Digest {
    var ar = arena();
    defer ar.deinit();
    const k = try kit.Kit.init(ar.allocator(), &kit.files, null);
    const rep = try k.report(kit.trusted, &.{"//t:t1"});
    return (try kit.doneOf(rep.results[0])).key;
}

/// Writes under `key`, in the shared namespace of `k`'s store, an action cache record of the outputs `outputs` and the log `stdout`.
fn plant(k: *kit.Kit, key: kit.Digest, outputs: []const ac.Output, stdout: ac.Blob) !void {
    const bytes = try ac.encode(k.a, .{ .key = key, .outputs = outputs, .exit_code = 0, .stdout = stdout, .stderr = ac.Blob.empty, .duration_us = 1 });
    try k.m.set(try sharedAc(k.a, key), bytes);
}

/// The output `test.tst` holding the blob of `bytes`, stored.
fn resultOutput(k: *kit.Kit, bytes: []const u8) ![]const ac.Output {
    const b = try records.put_blob(k.m.store(), bytes);
    return k.a.dupe(ac.Output, &.{.{ .path = runner.result_path, .what = .{ .file = .{ .mode = 0o644, .blob = b } } }});
}

test "runner failures: an input the runner cannot lay out refuses the test, naming it" {
    var ar = arena();
    defer ar.deinit();
    const k = try kit.Kit.init(ar.allocator(), &kit.files, null);
    var n = k.node("//t:t1");
    n.label = "//t:blind";
    n.outputs = &.{};
    try k.put("//t:blind", n);
    const rep = try k.report(kit.trusted, &.{"//t:blind"});
    try t.expect(!rep.ok());
    const msg = rep.results[0].outcome.refused;
    try kit.expectContains(msg, "`//t:blind`: an input of its command: `");
    try kit.expectContains(msg, "is an output of neither this target nor its dependencies' results");
    try t.expectEqual(@as(usize, 0), k.fake.runs);
}

test "runner failures: a command the action key refuses refuses the test, naming why" {
    var ar = arena();
    defer ar.deinit();
    const k = try kit.Kit.init(ar.allocator(), &kit.files, null);
    var in = k.inputs(kit.trusted);
    in.platform_properties = &.{ .{ .key = "os", .value = "linux" }, .{ .key = "os", .value = "macos" } };
    const rep = try kit.reportOf(try k.runWith(in, &.{"//t:t1"}));
    try t.expectEqualStrings(
        try std.fmt.allocPrint(k.a, "`{s}`: its command cannot be keyed: PlatformNameTwice `os`", .{k.label("//t:t1")}),
        rep.results[0].outcome.refused,
    );
    try t.expectEqual(@as(usize, 0), k.fake.runs);
}

test "runner failures: an input whose bytes the store lacks refuses the test before it runs" {
    var ar = arena();
    defer ar.deinit();
    const k = try kit.Kit.init(ar.allocator(), &kit.files, null);
    k.m.remove(&ac.blobKey(kit.sha("#!/bin/sh\n")));
    const rep = try k.report(kit.trusted, &.{"//t:t1"});
    const msg = rep.results[0].outcome.refused;
    try kit.expectContains(msg, "the store lacks the input `");
    try kit.expectContains(msg, "tool.sh` of its command");
    try t.expectEqual(@as(usize, 0), k.fake.runs);
}

test "runner failures: a sandbox that breaks is SandboxFailed, naming the test, and nothing is recorded" {
    var ar = arena();
    defer ar.deinit();
    const k = try kit.Kit.init(ar.allocator(), &kit.files, null);
    k.fake.fail_run = 1;
    const before = k.m.count("ns/shared/ac/");
    var failure: runner.Failure = .{};
    const labels = [_][]const u8{ k.label("//t:t1"), k.label("//t:t3") };
    try t.expectError(error.SandboxFailed, runner.run(k.a, k.inputs(kit.trusted), &labels, &failure));
    try t.expectEqualStrings(k.label("//t:t3"), failure.test_label);
    try t.expectEqual(before + 1, k.m.count("ns/shared/ac/"));
}

test "runner failures: a sandbox out of memory is out of memory, not SandboxFailed" {
    var ar = arena();
    defer ar.deinit();
    const k = try kit.Kit.init(ar.allocator(), &kit.files, null);
    k.fake.fail_run = 0;
    k.fake.fail_with = error.OutOfMemory;
    try t.expectError(error.OutOfMemory, k.runWith(k.inputs(kit.trusted), &.{"//t:t1"}));
}

test "runner failures: a record under a test key that is not a test's is NotATestRecord (defect: an action's record read as a pass)" {
    const key = try keyOfT1();
    const Shape = enum { two, path, link, lost, garbage, other_key };
    for (std.enums.values(Shape)) |shape| {
        var ar = arena();
        defer ar.deinit();
        const k = try kit.Kit.init(ar.allocator(), &kit.files, null);
        const good: tst.Record = .{ .key = key, .status = .pass, .end = .{ .exited = 0 }, .duration_us = 1, .stdout = ac.Blob.empty, .stderr = ac.Blob.empty };
        const outputs = try resultOutput(k, try tst.encode(k.a, good));
        switch (shape) {
            .two => try plant(k, key, &.{ outputs[0], .{ .path = "z", .what = .{ .symlink = "y" } } }, ac.Blob.empty),
            .path => try plant(k, key, &.{.{ .path = "other.tst", .what = outputs[0].what }}, ac.Blob.empty),
            .link => try plant(k, key, &.{.{ .path = runner.result_path, .what = .{ .symlink = "elsewhere" } }}, ac.Blob.empty),
            .lost => {
                try plant(k, key, outputs, ac.Blob.empty);
                k.m.lose = try k.a.dupe(u8, &ac.blobKey(outputs[0].what.file.blob.sha256));
            },
            .garbage => try plant(k, key, try resultOutput(k, "not a record"), ac.Blob.empty),
            .other_key => {
                var other = good;
                other.key = @splat(7);
                try plant(k, key, try resultOutput(k, try tst.encode(k.a, other)), ac.Blob.empty);
            },
        }
        try t.expectError(error.NotATestRecord, k.runWith(k.inputs(kit.trusted), &.{"//t:t1"}));
        try t.expectEqual(@as(usize, 0), k.fake.runs);
    }
}

test "runner failures: a record another runner wrote first is the result once whole; one still missing its log leaves this run's" {
    const key = try keyOfT1();
    {
        // The first runner's record names the log `ok\n`, which the store lacks until this run stores the same log.
        var ar = arena();
        defer ar.deinit();
        const k = try kit.Kit.init(ar.allocator(), &kit.files, null);
        const log: ac.Blob = .{ .size = 3, .sha256 = kit.sha("ok\n") };
        const first: tst.Record = .{ .key = key, .status = .pass, .end = .{ .exited = 0 }, .duration_us = 999, .stdout = log, .stderr = ac.Blob.empty };
        try plant(k, key, try resultOutput(k, try tst.encode(k.a, first)), log);
        const rep = try k.report(kit.trusted, &.{"//t:t1"});
        try t.expectEqual(@as(usize, 1), k.fake.runs);
        const d = try kit.doneOf(rep.results[0]);
        try t.expect(d.ran);
        try t.expectEqual(@as(u64, 999), d.record.duration_us);
    }
    {
        // The first runner's record names a log no run stores: this run's result is the answer of this request.
        var ar = arena();
        defer ar.deinit();
        const k = try kit.Kit.init(ar.allocator(), &kit.files, null);
        const log: ac.Blob = .{ .size = 4, .sha256 = kit.sha("gone") };
        const first: tst.Record = .{ .key = key, .status = .pass, .end = .{ .exited = 0 }, .duration_us = 999, .stdout = log, .stderr = ac.Blob.empty };
        try plant(k, key, try resultOutput(k, try tst.encode(k.a, first)), log);
        const rep = try k.report(kit.trusted, &.{"//t:t1"});
        const d = try kit.doneOf(rep.results[0]);
        try t.expect(d.ran);
        try t.expectEqual(@as(u64, 40), d.record.duration_us);
    }
}
