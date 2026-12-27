//! The events the target job (target_job.zig) writes to its stream (engine/events), read back as `buildrules log` reads them: the
//! sequence of a build, of a hit and of a build whose actions were all found in the cache; a failed command with its log's digests in the
//! build report; each status a failure carries; a refusal, a target whose dynamic steps run, and a dynamic step that cannot run; no
//! stream, no event; an error of the store while an
//! event is written, which is the store's; and the allocation and store sweeps over a job that writes events.
const std = @import("std");
const Allocator = std.mem.Allocator;
const graph = @import("buck2_graph").graph;
const events = @import("events");
const target_job = @import("target_job.zig");
const executor = @import("executor.zig");
const kit = @import("kit_test.zig");
const rk = @import("repo_kit_test.zig");
const tf = @import("target_job_failures_test.zig");
const sweep = @import("target_job_sweep_test.zig");
const t = std.testing;

const Kind = events.record.Kind;
const Event = events.record.Event;

fn arena() std.heap.ArenaAllocator {
    return std.heap.ArenaAllocator.init(t.allocator);
}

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

/// A writer of the stream of the job of key `key` in the request `request`, over `s`, made in `a`.
fn streamOf(a: Allocator, s: graph.ObjectStore, request: []const u8, key: rk.Digest, c: *Counter) !*events.Writer {
    const w = try a.create(events.Writer);
    const job = try a.dupe(u8, &rk.hex(key));
    w.* = try events.Writer.init(s, try events.writer.Id.init(request), try events.writer.Id.init(job), c.clock());
    return w;
}

/// A job's run with a stream, and what the request's log holds after it.
const Ran = struct {
    outcome: target_job.Outcome,
    follower: events.Follower,
    entries: []const events.log.Entry,

    fn kinds(x: *const Ran, a: Allocator) ![]const Kind {
        const out = try a.alloc(Kind, x.entries.len);
        for (x.entries, out) |e, *k| k.* = e.event.body;
        return out;
    }

    /// The `n`-th event of the log.
    fn at(x: *const Ran, n: usize) Event {
        return x.entries[n].event;
    }
};

/// Runs the job of `target` for `who` with the key `key` and `in`'s tweaks, writing to the request `request`, and reads the request's log.
fn runIn(r: *rk.Repo, in: target_job.Inputs, request: []const u8, c: *Counter) !Ran {
    var with = in;
    with.events = try streamOf(r.a, r.m.store(), request, in.expected, c);
    var failure: target_job.Failure = .{};
    const o = try target_job.run(r.a, with, &failure);
    var f = events.Follower.init(r.a, r.m.store(), try events.writer.Id.init(request));
    const entries = try f.poll();
    return .{ .outcome = o, .follower = f, .entries = entries };
}

fn runEvents(r: *rk.Repo, target: []const u8, who: target_job.Who, request: []const u8, c: *Counter) !Ran {
    return runIn(r, r.inputs(target, who, try r.keyOf(target, who)), request, c);
}

fn expectKinds(a: Allocator, x: *const Ran, want: []const Kind) !void {
    try t.expectEqualSlices(Kind, want, try x.kinds(a));
}

/// The report of the log `x` read, parsed.
fn reportOf(a: Allocator, r: *rk.Repo, x: *const Ran) !std.json.Value {
    const text = try events.report.render(a, r.m.store(), &x.follower);
    return std.json.parseFromSliceLeaky(std.json.Value, a, text, .{});
}

fn field(v: std.json.Value, name: []const u8) std.json.Value {
    return v.object.get(name).?;
}

test "target job events: one failing action appears with its log digest in the report (defect: a failed action's log lost on the way to the report)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var r: rk.Repo = undefined;
    try r.init(a, &rk.files);
    r.fake.behave = kit.fails;
    var c: Counter = .{};
    const x = try runEvents(&r, "//p:a", rk.trusted, "r1", &c);
    try t.expect(x.outcome == .failed);
    try expectKinds(a, &x, &.{ .job_start, .action_start, .action_end, .failure, .finish });
    const fail = x.at(3).body.failure;
    try t.expectEqualStrings("cc", fail.action.category);
    try t.expectEqualStrings("a", fail.action.identifier);
    try t.expectEqual(events.record.Status{ .exited = 3 }, fail.status);
    try t.expectEqual(kit.blobOf("boom\n"), fail.stderr);
    try t.expectEqual(kit.blobOf("partial\n"), fail.stdout);
    try t.expectEqual(events.record.Outcome.failed, x.at(4).body.finish.outcome);
    try t.expectEqualStrings("Jobs: 1 (cached: 0, ran: 0, failed: 1)", try x.follower.summary().line(a));

    // The log's line of the failure names the digests of its stdout and stderr.
    const line = try x.follower.line(a, x.entries[3]);
    try rk.expectContains(line, "//p:a: action `cc a` failed (exited 3); its log: stdout ");
    try rk.expectContains(line, try std.fmt.allocPrint(a, "stderr {s} (5 bytes)", .{&rk.hex(kit.sha("boom\n"))}));

    const rep = try reportOf(a, &r, &x);
    try t.expect(!field(rep, "success").bool);
    const entry = field(field(rep, "results"), "//p:a");
    try t.expectEqualStrings("failed", field(entry, "status").string);
    try t.expectEqualStrings("FAIL", field(entry, "success").string);
    try t.expectEqualStrings("cc a", field(entry, "failing_action").string);
    const lg = field(entry, "log");
    try t.expectEqualStrings(&rk.hex(kit.sha("boom\n")), field(field(lg, "stderr"), "sha256").string);
    try t.expectEqual(@as(i64, 5), field(field(lg, "stderr"), "size").integer);
    try t.expectEqualStrings(&rk.hex(kit.sha("partial\n")), field(field(lg, "stdout"), "sha256").string);
    try t.expectEqual(@as(i64, 8), field(field(lg, "stdout"), "size").integer);
    try t.expectEqualStrings(&rk.hex(try r.keyOf("//p:a", rk.trusted)), field(entry, "key").string);
    try t.expect(field(entry, "result") == .null);

    const errors = field(entry, "errors").array.items;
    try t.expectEqual(@as(usize, 1), errors.len);
    const ae = field(errors[0], "action_error");
    try t.expectEqualStrings("cc", field(field(ae, "name"), "category").string);
    try t.expectEqualStrings("a", field(field(ae, "name"), "identifier").string);
    const strings = field(rep, "strings");
    try t.expectEqualStrings("boom\n", field(strings, field(ae, "stderr_content").string).string);
    try t.expectEqualStrings("partial\n", field(strings, field(ae, "stdout_content").string).string);
    try t.expectEqualStrings("action `cc a` exited 3", field(strings, field(errors[0], "message_content").string).string);
}

test "target job events: a failure carries how the command ended: killed by a signal, or out of time (defect: every failure an exit)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    const cases = [_]struct { behave: kit.Fake.Behave, status: events.record.Status }{
        .{ .behave = kit.killed, .status = .{ .signaled = 9 } },
        .{ .behave = kit.slow, .status = .timed_out },
    };
    for (cases) |x| {
        var r: rk.Repo = undefined;
        try r.init(a, &rk.files);
        r.fake.behave = x.behave;
        var c: Counter = .{};
        const got = try runEvents(&r, "//p:a", rk.trusted, "r1", &c);
        try expectKinds(a, &got, &.{ .job_start, .action_start, .action_end, .failure, .finish });
        try t.expectEqual(x.status, got.at(2).body.action_end.status);
        try t.expectEqual(x.status, got.at(3).body.failure.status);
    }
}

test "target job events: a hit is counted as cached and not ran (defect: hits counted as ran)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var r: rk.Repo = undefined;
    try r.init(a, &rk.files);
    var c: Counter = .{};
    const first = try runEvents(&r, "//p:a", rk.trusted, "r1", &c);
    try t.expect(first.outcome == .built);
    try t.expectEqualStrings("Jobs: 1 (cached: 0, ran: 1, failed: 0)", try first.follower.summary().line(a));

    r.fake.runs = 0;
    const again = try runEvents(&r, "//p:a", rk.trusted, "r2", &c);
    try t.expect(again.outcome == .hit);
    try t.expectEqual(@as(usize, 0), r.fake.runs);
    try expectKinds(a, &again, &.{ .job_start, .target_hit, .finish });
    const hit = again.at(1).body.target_hit;
    try t.expectEqualSlices(u8, &again.outcome.hit.digest, &hit.result);
    try t.expectEqualStrings("shared", hit.namespace);
    const fin = again.at(2).body.finish;
    try t.expectEqual(events.record.Outcome.hit, fin.outcome);
    try t.expectEqualStrings("//p:a", fin.label);
    try t.expectEqualSlices(u8, &again.outcome.hit.digest, &fin.result.?);
    try t.expectEqual(again.outcome.hit.record.outputs.len, fin.outputs.len);
    try t.expectEqualStrings("Jobs: 1 (cached: 1, ran: 0, failed: 0)", try again.follower.summary().line(a));
    const rep = try reportOf(a, &r, &again);
    try t.expect(field(rep, "success").bool);
    try t.expectEqualStrings("hit", field(field(field(rep, "results"), "//p:a"), "status").string);
    try t.expectEqual(@as(i64, 1), field(field(rep, "jobs"), "cached").integer);
    try t.expectEqual(@as(i64, 0), field(field(rep, "jobs"), "ran").integer);
}

test "target job events: a hit in a principal's namespace names it (defect: every hit said to be shared)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var r: rk.Repo = undefined;
    try r.init(a, &rk.files);
    _ = try r.build("//p:a", rk.alice);
    var c: Counter = .{};
    const x = try runEvents(&r, "//p:a", rk.alice, "r1", &c);
    try t.expect(x.outcome == .hit);
    try t.expectEqualStrings("private/alice", x.at(1).body.target_hit.namespace);
    const start = x.at(0).body.job_start;
    try t.expectEqualStrings("alice", start.principal);
    try t.expect(!start.trusted);
    try t.expectEqualStrings("//cfg:linux", start.platform);
}

test "target job events: a build whose actions were all in the action cache ran, and its actions are hits (defect: a target built from cached actions counted as cached)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var r: rk.Repo = undefined;
    try r.init(a, &rk.files);
    _ = try r.build("//p:a", rk.trusted);
    // The result record is lost; the action's record stays.
    tf.removeRecord(&r);
    r.fake.runs = 0;
    var c: Counter = .{};
    const x = try runEvents(&r, "//p:a", rk.trusted, "r1", &c);
    try t.expect(x.outcome == .built);
    try t.expectEqual(@as(usize, 0), r.fake.runs);
    try expectKinds(a, &x, &.{ .job_start, .action_hit, .finish });
    try t.expectEqualStrings("cc", x.at(1).body.action_hit.action.category);
    try t.expectEqualSlices(u8, &x.outcome.built.record.actions[0], &x.at(1).body.action_hit.key);
    try t.expectEqual(@as(u64, 0), x.at(2).body.finish.ran);
    try t.expectEqualStrings("Jobs: 1 (cached: 0, ran: 1, failed: 0)", try x.follower.summary().line(a));
}

test "target job events: a build writes its start, each action's start and end, and its finish with the record (defect: events out of order or the result's digest not the record's)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var r: rk.Repo = undefined;
    try r.init(a, &rk.files);
    var c: Counter = .{};
    const x = try runEvents(&r, "//p:a", rk.trusted, "r1", &c);
    const b = x.outcome.built;
    try r.keep(b);
    try expectKinds(a, &x, &.{ .job_start, .action_start, .action_end, .finish });
    const start = x.at(0).body.job_start;
    try t.expectEqualStrings("//p:a", start.target);
    try t.expectEqualSlices(u8, &b.record.key, &start.key);
    try t.expect(start.trusted);
    try t.expectEqualStrings("ci", start.principal);
    try t.expectEqualStrings("cc", x.at(1).body.action_start.category);
    const end = x.at(2).body.action_end;
    try t.expectEqualStrings("a", end.action.identifier);
    // kit.echo says its command ran 7 microseconds.
    try t.expectEqual(@as(u64, 7), end.duration_us);
    try t.expectEqual(events.record.Status{ .exited = 0 }, end.status);
    try t.expectEqualSlices(u8, &b.record.actions[0], &end.key);
    const fin = x.at(3).body.finish;
    try t.expectEqual(events.record.Outcome.built, fin.outcome);
    try t.expectEqualStrings(b.label, fin.label);
    try t.expectEqualSlices(u8, &b.digest, &fin.result.?);
    try t.expectEqual(@as(u64, 1), fin.ran);
    try t.expectEqual(b.record.outputs.len, fin.outputs.len);
    for (b.record.outputs, fin.outputs) |want, got| try t.expectEqualStrings(want.path, got.path);
    // The counter clock: each event is later than the one before.
    for (x.entries[1..], x.entries[0 .. x.entries.len - 1]) |later, earlier| try t.expect(later.event.time_us > earlier.event.time_us);

    // The app: its write runs in-process (an end, no start, no duration), its link in the sandbox.
    _ = try r.build("//p:b", rk.trusted);
    const app = try runEvents(&r, "//p:app", rk.trusted, "r2", &c);
    try t.expect(app.outcome == .built);
    try expectKinds(a, &app, &.{ .job_start, .action_end, .action_start, .action_end, .finish });
    try t.expectEqualStrings("write", app.at(1).body.action_end.action.category);
    try t.expectEqual(@as(u64, 0), app.at(1).body.action_end.duration_us);
    try t.expectEqualStrings("ld", app.at(2).body.action_start.category);
    try t.expectEqualStrings("", app.at(2).body.action_start.identifier);
    try t.expectEqual(@as(u64, 7), app.at(3).body.action_end.duration_us);
    try t.expectEqual(@as(u64, 2), app.at(4).body.finish.ran);
}

/// `echo`, its first run said to take 100 microseconds and every later one 200.
fn echoTimed(f: *kit.Fake, a: Allocator, req: executor.Request) anyerror!executor.Finished {
    var done = try kit.echo(f, a, req);
    done.duration_us = if (f.runs == 0) 100 else 200;
    return done;
}

test "target job events: an action run twice to check it repeats starts once, and its duration is its first run's (defect: two starts for one action)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var r: rk.Repo = undefined;
    try r.init(a, &rk.files);
    r.fake.behave = echoTimed;
    var in = r.inputs("//p:a", rk.trusted, try r.keyOf("//p:a", rk.trusted));
    in.executor = .{ .verify_repeat = true };
    var c: Counter = .{};
    const x = try runIn(&r, in, "r1", &c);
    try t.expect(x.outcome == .built);
    try t.expectEqual(@as(usize, 2), r.fake.runs);
    try expectKinds(a, &x, &.{ .job_start, .action_start, .action_end, .finish });
    try t.expectEqual(@as(u64, 100), x.at(2).body.action_end.duration_us);
}

test "target job events: a refused job writes its start and a finish with the refusal (defect: a refused job's log ends with no reason)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var r: rk.Repo = undefined;
    try r.init(a, &rk.files);
    var c: Counter = .{};
    const x = try runIn(&r, r.inputs("//p:a", rk.trusted, kit.sha("a key no target has")), "r1", &c);
    try t.expect(x.outcome == .refused);
    try t.expectEqual(target_job.Refusal.key_mismatch, x.outcome.refused.kind);
    try expectKinds(a, &x, &.{ .job_start, .finish });
    const fin = x.at(1).body.finish;
    try t.expectEqual(events.record.Outcome.refused, fin.outcome);
    try t.expectEqualStrings(x.outcome.refused.message, fin.message);
    try rk.expectContains(fin.label, "root//p:a (");
    try t.expectEqual(@as(?events.record.Digest, null), fin.result);
    try t.expectEqualStrings("Jobs: 1 (cached: 0, ran: 0, failed: 1)", try x.follower.summary().line(a));
}

test "target job events: a target whose dynamic step runs writes each action, the step's among them, and a built finish with its outputs (defect: a step's action left out of the log)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var r: rk.Repo = undefined;
    try r.init(a, try dynamicFiles(a));
    var c: Counter = .{};
    const x = try runEvents(&r, "//p:a", rk.trusted, "r1", &c);
    try t.expect(x.outcome == .built);
    // The write of `mid.txt`, the step's write of `out.txt` and the copy all run in-process: no process is started.
    try expectKinds(a, &x, &.{ .job_start, .action_end, .action_end, .action_end, .finish });
    const fin = x.at(4).body.finish;
    try t.expectEqual(events.record.Outcome.built, fin.outcome);
    try t.expectEqual(@as(u64, 3), fin.ran);
    try t.expectEqual(@as(usize, 3), fin.outputs.len);
    try t.expectEqual(x.outcome.built.digest, fin.result.?);
}

test "target job events: a dynamic step that cannot run writes its round and a pending finish (defect: a pending job reported as built)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var r: rk.Repo = undefined;
    try r.init(a, try dynamicFiles(a));
    var c: Counter = .{};
    // The job reads a store that has lost every blob, so the step never has the bytes of `mid.txt`; the log is in the store itself.
    var in = r.inputs("//p:a", rk.trusted, try r.keyOf("//p:a", rk.trusted));
    var lossy: tf.Lossy = .{ .m = r.m, .hide_get = true };
    in.store = lossy.store();
    const x = try runIn(&r, in, "r1", &c);
    try t.expect(x.outcome == .pending);
    // The write of `mid.txt` ran in-process; the step and the copy that waits for it did not.
    try expectKinds(a, &x, &.{ .job_start, .action_end, .dynamic_round, .finish });
    const round = x.at(2).body.dynamic_round;
    try t.expectEqual(@as(u64, 1), round.round);
    try t.expectEqual(@as(u64, 1), round.steps);
    try t.expectEqual(@as(u64, 1), round.deferred);
    const fin = x.at(3).body.finish;
    try t.expectEqual(events.record.Outcome.pending, fin.outcome);
    try t.expectEqual(@as(u64, 1), fin.ran);
    try t.expectEqualStrings("1 dynamic steps have not run; 1 actions wait for them", fin.message);
    try t.expectEqualStrings("Jobs: 1 (cached: 0, ran: 0, failed: 1)", try x.follower.summary().line(a));
}

test "target job events: a job with no stream writes no event (defect: events written where none was asked for)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var r: rk.Repo = undefined;
    try r.init(a, &rk.files);
    _ = try r.build("//p:a", rk.trusted);
    r.fake.behave = kit.fails;
    try t.expect(try r.run("//p:b", rk.trusted) == .failed);
    try t.expect(try r.run("//p:a", rk.trusted) == .hit);
    try t.expect(!r.m.holdsAny("requests/"));
}

/// A store that passes every call to `m` but fails the write of each object whose key `fail` says, with `error.Transport`.
const FailPut = struct {
    m: *kit.MemStore,
    fail: *const fn (key: []const u8) bool,

    fn store(f: *FailPut) graph.ObjectStore {
        return .{ .ctx = f, .vtable = &vtable };
    }

    const vtable = graph.ObjectStore.VTable{ .get = get, .get_range = getRange, .put_create_only = put, .put_replace = putReplace };

    fn of(ctx: *anyopaque) *FailPut {
        return @ptrCast(@alignCast(ctx));
    }

    fn get(ctx: *anyopaque, a: Allocator, k: []const u8) anyerror![]u8 {
        return of(ctx).m.store().get(a, k);
    }

    fn getRange(ctx: *anyopaque, k: []const u8, offset: u64, buf: []u8) anyerror!void {
        return of(ctx).m.store().get_range(k, offset, buf);
    }

    fn put(ctx: *anyopaque, k: []const u8, bytes: []const u8) anyerror!void {
        const f = of(ctx);
        if (f.fail(k)) return error.Transport;
        return f.m.store().put_create_only(k, bytes);
    }

    fn putReplace(ctx: *anyopaque, k: []const u8, bytes: []const u8, tag: graph.object_store.Tag) anyerror!void {
        return of(ctx).m.store().put_replace(k, bytes, tag);
    }
};

/// The second event of a job's stream: the start of its first action that runs a process.
fn secondEvent(k: []const u8) bool {
    return std.mem.startsWith(u8, k, "requests/") and !std.mem.startsWith(u8, k, "requests/r1/jobs/") and std.mem.endsWith(u8, k, "/1");
}

test "target job events: a store that fails the event of an action's start is the store's error, and the action does not run (defect: told as the sandbox's failure)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var r: rk.Repo = undefined;
    try r.init(a, &rk.files);
    var fp: FailPut = .{ .m = r.m, .fail = secondEvent };
    var c: Counter = .{};
    var in = r.inputs("//p:a", rk.trusted, try r.keyOf("//p:a", rk.trusted));
    in.events = try streamOf(a, fp.store(), "r1", in.expected, &c);
    var failure: target_job.Failure = .{};
    try t.expectError(error.Transport, target_job.run(a, in, &failure));
    try t.expectEqual(@as(usize, 0), r.fake.runs);
    try t.expectEqualStrings("", failure.action);
    try t.expectEqual(@as(usize, 0), r.count("/ac/"));
    try t.expectEqual(@as(usize, 0), r.count("/tr/"));
}

/// A scenario of the sweeps: a job of `//p:a` with a stream, over the repository of `files` (rk.files when null) that `prep` readies,
/// run for `who` with its key (or a key no target has, with `wrong_key`).
const Scenario = struct {
    files: ?*const fn (a: Allocator) anyerror![]const [2][]const u8 = null,
    prep: ?*const fn (r: *rk.Repo) anyerror!void = null,
    behave: kit.Fake.Behave = kit.echo,
    who: target_job.Who = rk.trusted,
    wrong_key: bool = false,
    /// Whether the job reads the store through `Lossy`, which answers every blob as lost; its stream writes to the store itself.
    lossy: bool = false,
    want: std.meta.Tag(target_job.Outcome),
};

fn buildFirst(r: *rk.Repo) anyerror!void {
    _ = try r.build("//p:a", rk.trusted);
}

fn buildFirstForAlice(r: *rk.Repo) anyerror!void {
    _ = try r.build("//p:a", rk.alice);
}

/// Built once, then its result record lost: the next job finds every action in the cache.
fn buildFirstLoseRecord(r: *rk.Repo) anyerror!void {
    _ = try r.build("//p:a", rk.trusted);
    tf.removeRecord(r);
}

/// A repository whose `//p:a` has a dynamic step.
fn dynamicFiles(a: Allocator) anyerror![]const [2][]const u8 {
    return tf.filesWith(a, &.{}, &.{ .{ "p/defs.bzl", tf.dynamic_defs }, .{ "p/RULES", tf.bare_build } });
}

const scenarios = [_]Scenario{
    .{ .want = .built },
    .{ .prep = buildFirst, .want = .hit },
    .{ .prep = buildFirstForAlice, .who = rk.alice, .want = .hit },
    .{ .prep = buildFirstLoseRecord, .want = .built },
    .{ .behave = kit.fails, .want = .failed },
    .{ .wrong_key = true, .want = .refused },
    .{ .files = dynamicFiles, .want = .built },
    .{ .files = dynamicFiles, .lossy = true, .want = .pending },
};

/// The repository of `s` and the inputs of its job, its stream over the repository's store.
fn setup(s: Scenario, a: Allocator, r: *rk.Repo, c: *Counter) !target_job.Inputs {
    try r.init(a, if (s.files) |f| try f(a) else &rk.files);
    if (s.prep) |p| try p(r);
    r.fake.behave = s.behave;
    var in = r.inputs("//p:a", s.who, if (s.wrong_key) kit.sha("a key no target has") else try r.keyOf("//p:a", s.who));
    in.events = try streamOf(a, r.m.store(), "r1", in.expected, c);
    if (s.lossy) {
        const lossy = try a.create(tf.Lossy);
        lossy.* = .{ .m = r.m, .hide_get = true };
        in.store = lossy.store();
    }
    return in;
}

test "target job events: with a stream, every call of the store failing in turn gives the store's error unchanged (defect: a store error writing an event told as a refusal or the sandbox's)" {
    for (scenarios) |s| {
        var n: usize = 0;
        while (true) : (n += 1) {
            kit.saturateCounters();
            var ar = arena();
            defer ar.deinit();
            const a = ar.allocator();
            var r: rk.Repo = undefined;
            var c: Counter = .{};
            const in = try setup(s, a, &r, &c);
            r.m.calls = 0;
            r.m.fail_at = n;
            var failure: target_job.Failure = .{};
            const o = target_job.run(a, in, &failure) catch |e| {
                try t.expectEqual(error.Transport, e);
                try t.expect(n < 4000);
                continue;
            };
            try t.expectEqual(s.want, std.meta.activeTag(o));
            try t.expect(r.m.calls <= n);
            break;
        }
    }
}

/// Sweeps the allocations of the job over every second of `scenarios` from the `k`-th on: two cases share them, so that they run at once.
fn sweepShare(k: usize) !void {
    for (scenarios, 0..) |s, at| {
        if (at % 2 != k - 1) continue;
        var plan = arena();
        defer plan.deinit();
        var stacks: std.ArrayList(u64) = .empty;
        {
            kit.saturateCounters();
            var ar = arena();
            defer ar.deinit();
            var r: rk.Repo = undefined;
            var c: Counter = .{};
            const in = try setup(s, ar.allocator(), &r, &c);
            var refuser: sweep.Refuser = .{ .under = ar.allocator(), .stacks = &stacks, .stacks_a = plan.allocator() };
            var failure: target_job.Failure = .{};
            const o = try target_job.run(refuser.allocator(), in, &failure);
            if (refuser.failed) return error.OutOfMemory;
            try t.expectEqual(s.want, std.meta.activeTag(o));
        }
        var seen: std.AutoHashMapUnmanaged(u64, void) = .empty;
        for (stacks.items, 0..) |stack, i| {
            if ((try seen.getOrPut(plan.allocator(), stack)).found_existing) continue;
            kit.saturateCounters();
            var ar = arena();
            defer ar.deinit();
            var r: rk.Repo = undefined;
            var c: Counter = .{};
            const in = try setup(s, ar.allocator(), &r, &c);
            var refuser: sweep.Refuser = .{ .under = ar.allocator(), .refuse_from = i };
            var failure: target_job.Failure = .{};
            if (target_job.run(refuser.allocator(), in, &failure)) |o| {
                // The interpreter names an allocation it could not make as a refusal of the graph or of the analysis; a refusal the job
                // recovers from gives the scenario's outcome.
                try t.expect(std.meta.activeTag(o) == s.want or (o == .refused and (o.refused.kind == .graph or o.refused.kind == .analysis)));
            } else |e| try t.expectEqual(error.OutOfMemory, e);
            try t.expect(refuser.refused);
        }
    }
}

test "target job events: with a stream, each allocation refused in turn gives out of memory or a named refusal (scenarios 1 of 2) (defect: an allocation of an event left unchecked)" {
    try sweepShare(1);
}

test "target job events: with a stream, each allocation refused in turn gives out of memory or a named refusal (scenarios 2 of 2) (defect: an allocation of an event left unchecked)" {
    try sweepShare(2);
}
