//! The executor on `download_file` actions (executor.zig, "Downloads"): the fetcher the job hands in is asked on a miss and never on a hit,
//! its blob becomes the output with the download's mode, and its error is given unchanged with no record written. The fetcher here is a
//! fake that stores bytes it was given; the fetch module's tests run the real one.
const std = @import("std");
const Allocator = std.mem.Allocator;
const graph = @import("buck2_graph").graph;
const record = @import("actions").record;
const store = @import("store");
const ac = store.ac_record;
const records = store.records;
const executor = @import("executor.zig");
const kit = @import("kit_test.zig");
const t = std.testing;

/// A fetcher that stores `bytes` as the blob of any download, or fails with `fail`; `calls` counts the downloads it was asked for and
/// `url` is the URL of the last.
const FakeFetcher = struct {
    bytes: []const u8 = "",
    fail: ?anyerror = null,
    calls: usize = 0,
    url: []const u8 = "",

    fn fetcher(f: *FakeFetcher) executor.Fetcher {
        return .{ .ctx = f, .vtable = &vtable };
    }

    const vtable = executor.Fetcher.VTable{ .download = download };

    fn download(ctx: *anyopaque, _: Allocator, s: graph.ObjectStore, d: record.Download) anyerror!executor.Blob {
        const f: *FakeFetcher = @ptrCast(@alignCast(ctx));
        f.calls += 1;
        f.url = d.url;
        if (f.fail) |e| return e;
        return records.put_blob(s, f.bytes);
    }
};

/// A `download_file` of `url` pinned by the SHA-256 of "x", with the outputs `outputs`.
fn downloadAction(a: Allocator, url: []const u8, is_executable: bool, outputs: []const record.Output) !executor.Action {
    const pins = try a.dupe(record.Pin, &.{.{ .kind = .sha256, .digest = try a.dupe(u8, &kit.sha("x")) }});
    const payload: record.Payload = .{ .download_file = .{ .url = url, .pins = pins, .size = 1, .is_executable = is_executable } };
    return .{ .record = try kit.kindRecord(a, payload, 0, outputs), .inputs = &.{} };
}

fn run(a: Allocator, m: *kit.MemStore, act: executor.Action, f: *FakeFetcher, failure: *executor.Failure) !executor.Outcome {
    var sb: kit.Fake = .{ .behave = kit.echo };
    defer t.expectEqual(@as(usize, 0), sb.runs) catch @panic("a download ran a process");
    return executor.execute(a, act, m.store(), .shared, sb.sandbox(), .{ .fetcher = f.fetcher() }, failure);
}

test "executor: a download_file is fetched on a miss, its blob the output with the download's mode, and a hit the second time fetches nothing (defect: a download refused even with a fetcher, or fetched again on a hit)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: kit.MemStore = .{ .a = a };
    var f: FakeFetcher = .{ .bytes = "x" };
    var failure: executor.Failure = .{};

    for ([_]bool{ false, true }, [_]u16{ 0o644, 0o755 }) |exe, mode| {
        const act = try downloadAction(a, "https://mirror.example/x", exe, &.{kit.out("out/x", .file)});
        const calls = f.calls;
        const first = try run(a, &m, act, &f, &failure);
        try t.expect(first == .ran);
        try t.expectEqual(calls + 1, f.calls);
        try t.expectEqualStrings("https://mirror.example/x", f.url);
        try t.expectEqual(records.Put.written, first.ran.put);
        try t.expectEqual(@as(usize, 1), first.ran.outputs.len);
        try t.expectEqualStrings("out/x", first.ran.outputs[0].path);
        try t.expectEqual(mode, first.ran.outputs[0].what.file.mode);
        try t.expectEqual(kit.blobOf("x"), first.ran.outputs[0].what.file.blob);

        // The same action from another URL: the URL is not in the key, so the record answers and nothing is fetched.
        const mirror = try downloadAction(a, "https://other.example/x", exe, &.{kit.out("out/x", .file)});
        const second = try run(a, &m, mirror, &f, &failure);
        try t.expect(second == .hit);
        try t.expectEqual(calls + 1, f.calls);
        try t.expectEqual(first.ran.key, second.hit.key);
        try t.expectEqual(mode, second.hit.outputs[0].what.file.mode);
    }
}

test "executor: a fetcher's error is given unchanged, the failure names the URL, and no record is written (defect: a record of bytes that were refused)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: kit.MemStore = .{ .a = a };
    var f: FakeFetcher = .{ .fail = error.PinMismatch };
    var failure: executor.Failure = .{};

    const act = try downloadAction(a, "https://mirror.example/x", false, &.{kit.out("out/x", .file)});
    try t.expectError(error.PinMismatch, run(a, &m, act, &f, &failure));
    try t.expectEqualStrings("download_file", failure.action);
    try t.expectEqualStrings("https://mirror.example/x", failure.path);
    try t.expectEqual(@as(usize, 0), m.objects.count());
}

test "executor: a download_file with not one output, or with a directory output, is refused before anything is fetched or stored" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: kit.MemStore = .{ .a = a };
    var f: FakeFetcher = .{ .bytes = "x" };
    var failure: executor.Failure = .{};

    const two = try downloadAction(a, "https://mirror.example/x", false, &.{ kit.out("out/x", .file), kit.out("out/y", .file) });
    try t.expectError(error.OutputsMismatch, run(a, &m, two, &f, &failure));
    try t.expectEqual(@as(usize, 0), f.calls);

    const dir = try downloadAction(a, "https://mirror.example/x", false, &.{kit.out("out/x", .directory)});
    try t.expectError(error.OutputWrongKind, run(a, &m, dir, &f, &failure));
    try t.expectEqualStrings("out/x", failure.path);
    try t.expectEqual(@as(usize, 0), f.calls);
    try t.expectEqual(@as(usize, 0), m.objects.count());
}

/// A download fetched on a miss, over the allocator and store the sweep hands in.
const Sweep = struct {
    pub fn setup(_: Sweep, _: Allocator, _: graph.ObjectStore) !void {}

    pub fn run(_: Sweep, a: Allocator, s: graph.ObjectStore) !void {
        var f: FakeFetcher = .{ .bytes = "x" };
        var sb: kit.Fake = .{ .behave = kit.echo };
        var failure: executor.Failure = .{};
        const act = try downloadAction(a, "https://mirror.example/x", false, &.{kit.out("out/x", .file)});
        if (try executor.execute(a, act, s, .shared, sb.sandbox(), .{ .fetcher = f.fetcher() }, &failure) != .ran) return error.TestUnexpectedResult;
    }
};

test "executor: a download with every allocation failing in turn gives error.OutOfMemory and writes no record" {
    try kit.everyAllocationFails(Sweep{});
}
