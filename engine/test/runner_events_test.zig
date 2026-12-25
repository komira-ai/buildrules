//! The events the runner (runner.zig) writes to its stream (engine/events), read back as `buildrules log` reads them: a test that ran,
//! one found, one that failed or ran out of time with its log's digests, and no stream, no event.
const std = @import("std");
const Allocator = std.mem.Allocator;
const events = @import("events");
const runner = @import("runner.zig");
const kit = @import("kit_test.zig");
const t = std.testing;

const Kind = events.record.Kind;
const Event = events.record.Event;

/// A clock that is a counter: each read is one microsecond after the last.
const Counter = struct {
    us: u64 = 1_000,

    fn clock(c: *Counter) events.writer.Clock {
        return .{ .ctx = c, .now_us = now };
    }

    fn now(ctx: *anyopaque) u64 {
        const c: *Counter = @ptrCast(@alignCast(ctx));
        c.us += 1;
        return c.us;
    }
};

/// Runs the tests of `shorts` for a trusted request with a stream in the request `request`, and gives the events of the request's log.
fn runLogged(k: *kit.Kit, shorts: []const []const u8, request: []const u8, c: *Counter) ![]const Event {
    var in = k.inputs(kit.trusted);
    const w = try k.a.create(events.Writer);
    w.* = try events.Writer.init(k.m.store(), try events.writer.Id.init(request), try events.writer.Id.init("tests"), c.clock());
    in.events = w;
    _ = try kit.reportOf(try k.runWith(in, shorts));
    var f = events.Follower.init(k.a, k.m.store(), try events.writer.Id.init(request));
    const entries = try f.poll();
    const out = try k.a.alloc(Event, entries.len);
    for (entries, out) |e, *o| o.* = e.event;
    return out;
}

fn expectKinds(want: []const Kind, got: []const Event) !void {
    try t.expectEqual(want.len, got.len);
    for (want, got) |w, g| try t.expectEqual(w, @as(Kind, g.body));
}

test "runner events: a test that runs starts and ends as an action of category test, its identifier its label" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const k = try kit.Kit.init(ar.allocator(), &kit.files, null);
    var c: Counter = .{};
    const got = try runLogged(k, &.{"//t:t1"}, "r1", &c);
    try expectKinds(&.{ .action_start, .action_end }, got);
    try t.expectEqualStrings("test", got[0].body.action_start.category);
    try t.expectEqualStrings(k.label("//t:t1"), got[0].body.action_start.identifier);
    const end = got[1].body.action_end;
    try t.expectEqual(@as(u64, 40), end.duration_us);
    try t.expectEqual(events.record.Status{ .exited = 0 }, end.status);
}

test "runner events: a test found writes one hit with its test key" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const k = try kit.Kit.init(ar.allocator(), &kit.files, null);
    const rep = try k.report(kit.trusted, &.{"//t:t1"});
    var c: Counter = .{};
    const got = try runLogged(k, &.{"//t:t1"}, "r2", &c);
    try expectKinds(&.{.action_hit}, got);
    try t.expectEqualDeep((try kit.doneOf(rep.results[0])).key, got[0].body.action_hit.key);
}

test "runner events: a test that fails or runs out of time writes a failure with its log's digests (defect: a failed test's log found nowhere)" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const k = try kit.Kit.init(ar.allocator(), &kit.files, null);
    var c: Counter = .{};
    k.fake.behave = kit.fails;
    const failed = try runLogged(k, &.{"//t:t1"}, "r3", &c);
    try expectKinds(&.{ .action_start, .action_end, .failure }, failed);
    const f = failed[2].body.failure;
    try t.expectEqual(events.record.Status{ .exited = 1 }, f.status);
    try t.expectEqualDeep(kit.sha("case 1\n"), f.stdout.sha256);
    try t.expectEqualDeep(kit.sha("assertion failed\n"), f.stderr.sha256);
    k.fake.behave = kit.slow;
    const late = try runLogged(k, &.{"//t:t2"}, "r4", &c);
    try expectKinds(&.{ .action_start, .action_end, .failure }, late);
    try t.expectEqual(events.record.Status.timed_out, late[2].body.failure.status);
    k.fake.behave = kit.killed;
    const killed = try runLogged(k, &.{"//t:t3"}, "r5", &c);
    try t.expectEqual(events.record.Status{ .signaled = 9 }, killed[2].body.failure.status);
}

test "runner events: a skipped test writes no failure, and a run with no stream writes no event" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const k = try kit.Kit.init(ar.allocator(), &kit.files, null);
    var c: Counter = .{};
    k.fake.behave = kit.skips;
    try expectKinds(&.{ .action_start, .action_end }, try runLogged(k, &.{"//t:t1"}, "r6", &c));
    const before = k.m.count("requests/");
    _ = try k.report(kit.trusted, &.{"//t:t2"});
    try t.expectEqual(before, k.m.count("requests/"));
}
