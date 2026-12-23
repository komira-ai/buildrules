//! The log of a request (log.zig): the streams found by their slots, each kept in its own order and merged by time, a poll giving only
//! what was written since the last, the line of every kind, when a request has ended, and the summary line's counts.
const std = @import("std");
const Allocator = std.mem.Allocator;
const record = @import("record.zig");
const writer = @import("writer.zig");
const log = @import("log.zig");
const kit = @import("kit_test.zig");
const t = std.testing;

fn arena() std.heap.ArenaAllocator {
    return std.heap.ArenaAllocator.init(t.allocator);
}

const k1: record.Digest = [_]u8{0x11} ** 32;
const k2: record.Digest = [_]u8{0x22} ** 32;

/// Writes `bodies` as the stream `job` of the request `r`, the clock giving `times` in turn.
fn stream(a: Allocator, m: *kit.MemStore, job: []const u8, times: []const u64, bodies: []const record.Body) !void {
    var clock: kit.Times = .{ .times = times };
    var w = try writer.Writer.init(m.store(), kit.id("r"), kit.id(job), clock.clock());
    for (bodies) |b| try w.emit(a, b);
}

fn start(target: []const u8, key: record.Digest, trusted: bool) record.Body {
    return .{ .job_start = .{ .target = target, .platform = "//cfg:linux", .key = key, .principal = if (trusted) "ci" else "alice", .trusted = trusted } };
}

fn finish(outcome: record.Outcome) record.Body {
    return .{ .finish = .{ .outcome = outcome, .label = "l" } };
}

/// The lines of `entries`.
fn lines(a: Allocator, f: *const log.Follower, entries: []const log.Entry) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (entries) |e| {
        try out.appendSlice(a, try f.line(a, e));
        try out.append(a, '\n');
    }
    return out.items;
}

test "events log: events from two jobs are ordered per job and merge by time in the log (defect: a job's events reordered by a clock that went back, or two jobs' events not interleaved)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var m: kit.MemStore = .{ .a = a };
    // Job a's clock goes back between its second and third events: its order is still the order it wrote them in.
    try stream(a, &m, "aa", &.{ 1_000_000, 1_250_000, 1_200_000, 3_500_000 }, &.{
        start("//p:a", k1, true),
        .{ .action_start = .{ .category = "cc", .identifier = "a" } },
        .{ .action_end = .{ .action = .{ .category = "cc", .identifier = "a" }, .key = k1, .duration_us = 300, .status = .{ .exited = 0 } } },
        .{ .finish = .{ .outcome = .built, .label = "root//p:a (cfg)", .result = k2, .ran = 1 } },
    });
    // Job b starts at the time of job a's second event: a tie goes to job a, whose slot is first.
    try stream(a, &m, "bb", &.{ 1_250_000, 2_000_000, 4_125_000 }, &.{
        start("//p:b", k2, false),
        .{ .action_hit = .{ .action = .{ .category = "ld" }, .key = k2 } },
        .{ .finish = .{ .outcome = .hit, .label = "//p:b", .result = k1 } },
    });
    var f = log.Follower.init(a, m.store(), kit.id("r"));
    const got = try f.poll();
    const want = try std.fmt.allocPrint(a,
        \\[0.000s] //p:a: job started for //cfg:linux (trusted job of ci), key {s}
        \\[0.250s] //p:a: action `cc a` started
        \\[0.200s] //p:a: action `cc a` exited 0 after 0.000300s
        \\[0.250s] //p:b: job started for //cfg:linux (untrusted job of alice), key {s}
        \\[1.000s] //p:b: action `ld` cached
        \\[2.500s] //p:a: finished: built root//p:a (cfg), 1 actions ran, result {s}
        \\[3.125s] //p:b: finished: cached, result {s}
        \\
    , .{ &kit.hex(k1), &kit.hex(k2), &kit.hex(k2), &kit.hex(k1) });
    try t.expectEqualStrings(want, try lines(a, &f, got));
    try t.expectEqualStrings("Jobs: 2 (cached: 1, ran: 1, failed: 0)", try f.summary().line(a));
    try t.expect(f.done());
}

test "events log: a request with zero jobs prints Jobs: 0 (cached: 0, ran: 0, failed: 0) and has ended (defect: a follow of an empty request never ends)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var m: kit.MemStore = .{ .a = a };
    var f = log.Follower.init(a, m.store(), kit.id("r"));
    try t.expectEqual(@as(usize, 0), (try f.poll()).len);
    try t.expectEqualStrings("Jobs: 0 (cached: 0, ran: 0, failed: 0)", try f.summary().line(a));
    try t.expect(f.done());
}

test "events log: a second poll gives only what was written since, a new stream included (defect: a followed log printed twice)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var m: kit.MemStore = .{ .a = a };
    var aa: kit.Times = .{ .times = &.{ 2_000_000, 3_000_000, 2_500_000 } };
    var wa = try writer.Writer.init(m.store(), kit.id("r"), kit.id("aa"), aa.clock());
    try wa.emit(a, start("//p:a", k1, true));
    var f = log.Follower.init(a, m.store(), kit.id("r"));
    try t.expectEqual(@as(usize, 1), (try f.poll()).len);
    try t.expect(!f.done());

    try wa.emit(a, finish(.failed));
    // Job b's first event is from before the first event read: its line says 0.
    try stream(a, &m, "bb", &.{1_000_000}, &.{start("//p:b", k2, true)});
    // A slot that names a stream already read adds nothing.
    try m.put("requests/r/jobs/2", "aa");
    const second = try f.poll();
    try t.expectEqualStrings(try std.fmt.allocPrint(a,
        \\[0.000s] //p:b: job started for //cfg:linux (trusted job of ci), key {s}
        \\[1.000s] //p:a: finished: failed
        \\
    , .{&kit.hex(k2)}), try lines(a, &f, second));
    try t.expectEqual(@as(usize, 2), f.streams.items.len);
    try t.expectEqual(@as(usize, 0), (try f.poll()).len);
    try t.expect(!f.done());
}

test "events log: a request has ended when its client wrote its end, or, with no client, when every job finished (defect: a follow that stops while the client still sends jobs)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var m: kit.MemStore = .{ .a = a };
    var client: kit.Times = .{ .times = &.{0} };
    var wc = try writer.Writer.init(m.store(), kit.id("r"), kit.id(writer.client_job), client.clock());
    try wc.emit(a, .{ .request_start = .{ .targets = 1 } });
    try stream(a, &m, "aa", &.{0}, &.{ start("//p:a", k1, true), finish(.built) });
    var f = log.Follower.init(a, m.store(), kit.id("r"));
    _ = try f.poll();
    // Every job finished, but the client has not ended the request.
    try t.expect(!f.done());
    try wc.emit(a, .request_end);
    _ = try f.poll();
    try t.expect(f.done());
    // The client's stream is not a job.
    try t.expectEqualStrings("Jobs: 1 (cached: 0, ran: 1, failed: 0)", try f.summary().line(a));
}

test "events log: the summary counts each job by how it last finished, a hit as cached and not ran (defect: hits counted as ran)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var m: kit.MemStore = .{ .a = a };
    const z = &[_]u64{0};
    try stream(a, &m, "j1", z, &.{ start("//p:1", k1, true), finish(.hit) });
    try stream(a, &m, "j2", z, &.{ start("//p:2", k1, true), finish(.built) });
    try stream(a, &m, "j3", z, &.{ start("//p:3", k1, true), finish(.failed) });
    try stream(a, &m, "j4", z, &.{ start("//p:4", k1, true), finish(.refused) });
    try stream(a, &m, "j5", z, &.{ start("//p:5", k1, true), finish(.pending) });
    // Still running: counted as a job and nothing else.
    try stream(a, &m, "j6", z, &.{start("//p:6", k1, true)});
    // Failed, then run again and built: built.
    try stream(a, &m, "j7", z, &.{ start("//p:7", k1, true), finish(.failed), finish(.built) });
    var f = log.Follower.init(a, m.store(), kit.id("r"));
    _ = try f.poll();
    const s = f.summary();
    try t.expectEqual(log.Summary{ .jobs = 7, .cached = 1, .ran = 2, .failed = 3 }, s);
    try t.expectEqualStrings("Jobs: 7 (cached: 1, ran: 2, failed: 3)", try s.line(a));
    try t.expect(!f.done());
}

test "events log: the line of each kind of event says what happened" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    const h1 = kit.hex(k1);
    const h2 = kit.hex(k2);
    const Case = struct { body: record.Body, says: []const u8 };
    const cases = [_]Case{
        .{ .body = start("//p:a", k1, true), .says = try std.fmt.allocPrint(a, "job started for //cfg:linux (trusted job of ci), key {s}", .{&h1}) },
        .{ .body = .{ .target_hit = .{ .result = k2, .namespace = "shared" } }, .says = try std.fmt.allocPrint(a, "cached: result {s} in shared", .{&h2}) },
        .{ .body = .{ .action_hit = .{ .action = .{ .category = "cc", .identifier = "a" }, .key = k1 } }, .says = "action `cc a` cached" },
        .{ .body = .{ .action_start = .{ .category = "cc" } }, .says = "action `cc` started" },
        .{ .body = .{ .action_end = .{ .action = .{ .category = "cc", .identifier = "a" }, .key = k1, .duration_us = 2_000_005, .status = .{ .exited = 1 } } }, .says = "action `cc a` exited 1 after 2.000005s" },
        .{ .body = .{ .failure = .{ .action = .{ .category = "ld" }, .status = .{ .signaled = 9 }, .stdout = .{ .size = 2, .sha256 = k1 }, .stderr = .{ .size = 0, .sha256 = k2 } } }, .says = try std.fmt.allocPrint(a, "action `ld` failed (killed by signal 9); its log: stdout {s} (2 bytes), stderr {s} (0 bytes)", .{ &h1, &h2 }) },
        .{ .body = .{ .failure = .{ .action = .{ .category = "ld" }, .status = .timed_out, .stdout = .{ .size = 1, .sha256 = k1 }, .stderr = .{ .size = 1, .sha256 = k1 } } }, .says = try std.fmt.allocPrint(a, "action `ld` failed (ran out of time); its log: stdout {s} (1 bytes), stderr {s} (1 bytes)", .{ &h1, &h1 }) },
        .{ .body = .{ .dynamic_round = .{ .round = 1, .steps = 2, .deferred = 3 } }, .says = "dynamic round 1: 2 steps not run, 3 actions wait for them" },
        .{ .body = .{ .finish = .{ .outcome = .hit, .label = "//p:a", .result = k1 } }, .says = try std.fmt.allocPrint(a, "finished: cached, result {s}", .{&h1}) },
        .{ .body = .{ .finish = .{ .outcome = .hit, .label = "//p:a" } }, .says = "finished: cached" },
        .{ .body = .{ .finish = .{ .outcome = .built, .label = "L", .ran = 2, .result = k2 } }, .says = try std.fmt.allocPrint(a, "finished: built L, 2 actions ran, result {s}", .{&h2}) },
        .{ .body = finish(.failed), .says = "finished: failed" },
        .{ .body = .{ .finish = .{ .outcome = .refused, .label = "L", .message = "no key" } }, .says = "finished: refused: no key" },
        .{ .body = .{ .finish = .{ .outcome = .pending, .label = "L", .message = "1 step" } }, .says = "finished: pending: 1 step" },
        .{ .body = .{ .request_start = .{ .targets = 4 } }, .says = "request started for 4 targets" },
        .{ .body = .{ .skip = .{ .target = "//p:b", .reason = "a dependency failed" } }, .says = "//p:b skipped: a dependency failed" },
        .{ .body = .request_end, .says = "request ended" },
        .{ .body = .{ .unknown = .{ .kind = 42, .bytes = "x" } }, .says = "an event of kind 42, which this reader does not know" },
    };
    for (cases) |c| try t.expectEqualStrings(c.says, try log.text(a, c.body));
}

test "events log: a line read before any poll is measured from its own event, and names the job by its id until its start is read" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var m: kit.MemStore = .{ .a = a };
    var f = log.Follower.init(a, m.store(), kit.id("r"));
    try f.streams.append(a, .{ .job = "abc" });
    try t.expectEqual(@as(?record.Finish, null), f.streams.items[0].finish());
    const e: log.Entry = .{ .stream = 0, .event = .{ .time_us = 5_000_000, .body = .request_end } };
    try t.expectEqualStrings("[0.000s] abc: request ended", try f.line(a, e));
}

test "events log: an event that is not one is refused with the record's reason, and an error of the store is given unchanged" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var m: kit.MemStore = .{ .a = a };
    try m.put("requests/r/jobs/0", "aa");
    try m.put("requests/r/aa/0", "garbage");
    var f = log.Follower.init(a, m.store(), kit.id("r"));
    try t.expectError(error.BadMagic, f.poll());

    var broken: kit.MemStore = .{ .a = a, .fail_at = 0 };
    var g = log.Follower.init(a, broken.store(), kit.id("r"));
    try t.expectError(error.Transport, g.poll());
}

test "events log: every allocation refused in turn while reading is out of memory" {
    const S = struct {
        pub fn setup(_: @This(), a: Allocator, m: *kit.MemStore) !void {
            try stream(a, m, "aa", &.{ 1, 2 }, &.{ start("//p:a", k1, true), finish(.built) });
            try stream(a, m, "bb", &.{3}, &.{start("//p:b", k1, true)});
        }

        pub fn run(_: @This(), a: Allocator, m: *kit.MemStore) !void {
            var f = log.Follower.init(a, m.store(), kit.id("r"));
            for (try f.poll()) |e| _ = try f.line(a, e);
            _ = try f.summary().line(a);
        }
    };
    try kit.everyAllocationFails(S{});
}

/// Two streams with an event of every kind between them: each status, a finish with a result and one without, and a kind this reader
/// does not know.
const EveryKind = struct {
    pub fn setup(_: @This(), a: Allocator, m: *kit.MemStore) !void {
        const blob: record.Blob = .{ .size = 1, .sha256 = k2 };
        const cc: record.Action = .{ .category = "cc", .identifier = "a" };
        try stream(a, m, "aa", &.{ 1, 2, 3, 4, 5, 6, 7, 8, 9, 10 }, &.{
            start("//p:a", k1, true),
            .{ .target_hit = .{ .result = k2, .namespace = "shared" } },
            .{ .action_hit = .{ .action = cc, .key = k1 } },
            .{ .action_start = cc },
            .{ .action_end = .{ .action = cc, .key = k1, .duration_us = 5, .status = .{ .exited = 0 } } },
            .{ .action_end = .{ .action = cc, .key = k1, .duration_us = 5, .status = .{ .signaled = 9 } } },
            .{ .action_end = .{ .action = cc, .key = k1, .duration_us = 5, .status = .timed_out } },
            .{ .failure = .{ .action = cc, .status = .{ .exited = 2 }, .stdout = blob, .stderr = blob } },
            .{ .failure = .{ .action = cc, .status = .{ .signaled = 6 }, .stdout = blob, .stderr = blob } },
            .{ .failure = .{ .action = cc, .status = .timed_out, .stdout = blob, .stderr = blob } },
        });
        try stream(a, m, "bb", &.{ 2, 4, 6, 8, 10, 12, 14, 16, 18 }, &.{
            start("//p:b", k2, false),
            .{ .dynamic_round = .{ .round = 1, .steps = 1, .deferred = 1 } },
            .{ .finish = .{ .outcome = .hit, .label = "L", .result = k1 } },
            .{ .finish = .{ .outcome = .built, .label = "L", .result = k1, .ran = 1 } },
            .{ .finish = .{ .outcome = .refused, .label = "L", .message = "m" } },
            .{ .finish = .{ .outcome = .pending, .label = "L", .message = "m" } },
            .{ .request_start = .{ .targets = 1 } },
            .{ .skip = .{ .target = "//p:c", .reason = "r" } },
            .{ .unknown = .{ .kind = 42, .bytes = "x" } },
        });
    }

    pub fn run(_: @This(), a: Allocator, m: *kit.MemStore) !void {
        var f = log.Follower.init(a, m.store(), kit.id("r"));
        for (try f.poll()) |e| _ = try f.line(a, e);
        _ = try f.summary().line(a);
    }
};

test "events log: every allocation refused in turn while reading and rendering every kind of event is out of memory" {
    try kit.everyAllocationFails(EveryKind{});
}

test "events log: every call of the store failing in turn while reading two streams gives the store's error, unchanged (defect: a failed read taken for the end of a stream)" {
    try kit.everyStoreCallFails(EveryKind{});
}
