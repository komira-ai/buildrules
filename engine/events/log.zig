//! The log of a request (docs/events.md): its streams read from the store, their events merged by time, rendered one line each, and the
//! summary line `Jobs: N (cached: N, ran: N, failed: N)`.
//!
//! **Reading.** A `Follower` reads the slots `requests/<request>/jobs/<n>` from where it stopped to the first missing one, then each
//! stream's events from where it stopped to the first missing one (writer.zig: both are dense). `poll` gives what it had not read before,
//! so a reader that follows a request polls again and gets the events written since. A slot naming a stream already read (a job that took
//! a second slot) adds nothing.
//!
//! **Order.** Each stream keeps the order of its events (their numbers), whatever their times say: one writer's clock does not run
//! backwards in its own log. Across streams, the events of one poll are merged by time: the earliest head first, two heads of one time
//! in the order of their streams' slots. So two jobs' events interleave by when they happened and neither job's order changes.
//!
//! **The summary** counts the target jobs of the request (every stream but the client's) by how each last finished: `cached` a hit,
//! `ran` built, `failed` failed, refused or pending. A job that has not finished (still running, or ended in an error that left no
//! finish) counts in `Jobs` and in none of the three.

const std = @import("std");
const Allocator = std.mem.Allocator;
const graph = @import("buck2_graph").graph;
const ObjectStore = graph.ObjectStore;
const record = @import("record.zig");
const writer = @import("writer.zig");

const Event = record.Event;
const Id = writer.Id;

/// One stream of the request, as read so far.
pub const Stream = struct {
    /// The job's id: the slot's bytes.
    job: []const u8,
    events: std.ArrayList(Event) = .empty,

    /// Whether this is the client's stream.
    pub fn isClient(s: *const Stream) bool {
        return std.mem.eql(u8, s.job, writer.client_job);
    }

    /// The target the stream's job started for, or its id before its `job_start` is read.
    pub fn target(s: *const Stream) []const u8 {
        for (s.events.items) |e| if (e.body == .job_start) return e.body.job_start.target;
        return s.job;
    }

    /// The last `finish` of the stream.
    pub fn finish(s: *const Stream) ?record.Finish {
        var i = s.events.items.len;
        while (i > 0) {
            i -= 1;
            if (s.events.items[i].body == .finish) return s.events.items[i].body.finish;
        }
        return null;
    }
};

/// One event of the log, and the stream it is of (an index into `Follower.streams`).
pub const Entry = struct { stream: usize, event: Event };

/// What the summary line says.
pub const Summary = struct {
    jobs: u64 = 0,
    cached: u64 = 0,
    ran: u64 = 0,
    failed: u64 = 0,

    /// `Jobs: N (cached: N, ran: N, failed: N)`, made in `a`.
    pub fn line(s: Summary, a: Allocator) Allocator.Error![]const u8 {
        return std.fmt.allocPrint(a, "Jobs: {d} (cached: {d}, ran: {d}, failed: {d})", .{ s.jobs, s.cached, s.ran, s.failed });
    }
};

/// The reader of a request's log. Everything it reads is made in `a`, an arena that outlives it.
pub const Follower = struct {
    a: Allocator,
    store: ObjectStore,
    request: Id,
    streams: std.ArrayList(Stream) = .empty,
    /// The next slot to read.
    slot: u64 = 0,
    /// The time the first line is measured from: that of the first event read.
    base: ?u64 = null,

    pub fn init(a: Allocator, s: ObjectStore, request: Id) Follower {
        return .{ .a = a, .store = s, .request = request };
    }

    /// The events written since the last poll, merged (the file comment). Bytes that are not an event are refused as record.zig's
    /// `decode` refuses them; an error of the store is the store's, unchanged.
    pub fn poll(f: *Follower) anyerror![]const Entry {
        const a = f.a;
        while (try f.read(try writer.slotKey(a, f.request, f.slot))) |job| : (f.slot += 1) {
            if (f.find(job) == null) try f.streams.append(a, .{ .job = job });
        }
        // The first new event of each stream.
        const from = try a.alloc(usize, f.streams.items.len);
        for (f.streams.items, from) |*s, *i| {
            i.* = s.events.items.len;
            while (try f.read(try writer.eventKey(a, f.request, s.job, s.events.items.len))) |bytes| {
                try s.events.append(a, try record.decode(a, bytes));
            }
        }
        const out = try merge(a, f.streams.items, from);
        if (f.base == null and out.len != 0) f.base = out[0].event.time_us;
        return out;
    }

    /// Whether the request has ended: the client's stream has its `request_end`, or, with no client stream, every job has finished (so a request
    /// with no stream at all has ended).
    pub fn done(f: *const Follower) bool {
        for (f.streams.items) |*s| if (s.isClient()) {
            for (s.events.items) |e| if (e.body == .request_end) return true;
            return false;
        };
        for (f.streams.items) |*s| if (s.finish() == null) return false;
        return true;
    }

    pub fn summary(f: *const Follower) Summary {
        var out: Summary = .{};
        for (f.streams.items) |*s| {
            if (s.isClient()) continue;
            out.jobs += 1;
            const fin = s.finish() orelse continue;
            switch (fin.outcome) {
                .hit => out.cached += 1,
                .built => out.ran += 1,
                .failed, .refused, .pending => out.failed += 1,
            }
        }
        return out;
    }

    /// The line of `e`, made in `a`: its time since the first event, the target of its stream, and what happened.
    pub fn line(f: *const Follower, a: Allocator, e: Entry) Allocator.Error![]const u8 {
        const base = f.base orelse e.event.time_us;
        const since = e.event.time_us -| base;
        const who = f.streams.items[e.stream].target();
        return std.fmt.allocPrint(a, "[{d}.{d:0>3}s] {s}: {s}", .{ since / 1_000_000, since / 1000 % 1000, who, try text(a, e.event.body) });
    }

    fn find(f: *const Follower, job: []const u8) ?usize {
        for (f.streams.items, 0..) |s, i| if (std.mem.eql(u8, s.job, job)) return i;
        return null;
    }

    /// The bytes of `object`, or null when the store does not hold it.
    fn read(f: *const Follower, object: []const u8) anyerror!?[]const u8 {
        return f.store.get(f.a, object) catch |e| return if (e == error.NotFound) null else e;
    }
};

/// The events of `streams` from `from[i]` on in stream i, merged: the earliest head first, a tie to the stream listed first.
pub fn merge(a: Allocator, streams: []const Stream, from: []const usize) Allocator.Error![]const Entry {
    const at = try a.dupe(usize, from);
    var total: usize = 0;
    for (streams, from) |s, i| total += s.events.items.len - i;
    const out = try a.alloc(Entry, total);
    for (out) |*o| {
        var best: ?usize = null;
        for (streams, at, 0..) |s, i, n| {
            if (i == s.events.items.len) continue;
            if (best) |b| {
                if (s.events.items[i].time_us >= streams[b].events.items[at[b]].time_us) continue;
            }
            best = n;
        }
        const b = best.?;
        o.* = .{ .stream = b, .event = streams[b].events.items[at[b]] };
        at[b] += 1;
    }
    return out;
}

/// What happened, in words, made in `a`.
pub fn text(a: Allocator, b: record.Body) Allocator.Error![]const u8 {
    return switch (b) {
        .job_start => |x| std.fmt.allocPrint(a, "job started for {s} ({s} job of {s}), key {s}", .{
            x.platform, if (x.trusted) "trusted" else "untrusted", x.principal, &hex(x.key),
        }),
        .target_hit => |x| std.fmt.allocPrint(a, "cached: result {s} in {s}", .{ &hex(x.result), x.namespace }),
        .action_hit => |x| std.fmt.allocPrint(a, "action `{s}` cached", .{try record.actionName(a, x.action)}),
        .action_start => |x| std.fmt.allocPrint(a, "action `{s}` started", .{try record.actionName(a, x)}),
        .action_end => |x| std.fmt.allocPrint(a, "action `{s}` {s} after {d}.{d:0>6}s", .{
            try record.actionName(a, x.action), try statusText(a, x.status), x.duration_us / 1_000_000, x.duration_us % 1_000_000,
        }),
        .failure => |x| std.fmt.allocPrint(a, "action `{s}` failed ({s}); its log: stdout {s} ({d} bytes), stderr {s} ({d} bytes)", .{
            try record.actionName(a, x.action), try statusText(a, x.status), &hex(x.stdout.sha256), x.stdout.size, &hex(x.stderr.sha256), x.stderr.size,
        }),
        .dynamic_round => |x| std.fmt.allocPrint(a, "dynamic round {d}: {d} steps not run, {d} actions wait for them", .{ x.round, x.steps, x.deferred }),
        .finish => |x| finishText(a, x),
        .request_start => |x| std.fmt.allocPrint(a, "request started for {d} targets", .{x.targets}),
        .skip => |x| std.fmt.allocPrint(a, "{s} skipped: {s}", .{ x.target, x.reason }),
        .request_end => "request ended",
        .unknown => |x| std.fmt.allocPrint(a, "an event of kind {d}, which this reader does not know", .{x.kind}),
    };
}

fn finishText(a: Allocator, x: record.Finish) Allocator.Error![]const u8 {
    const result = if (x.result) |d| try std.fmt.allocPrint(a, ", result {s}", .{&hex(d)}) else "";
    return switch (x.outcome) {
        .hit => std.fmt.allocPrint(a, "finished: cached{s}", .{result}),
        .built => std.fmt.allocPrint(a, "finished: built {s}, {d} actions ran{s}", .{ x.label, x.ran, result }),
        .failed => std.fmt.allocPrint(a, "finished: failed", .{}),
        .refused => std.fmt.allocPrint(a, "finished: refused: {s}", .{x.message}),
        .pending => std.fmt.allocPrint(a, "finished: pending: {s}", .{x.message}),
    };
}

/// `exited N`, `killed by signal N` or `ran out of time`.
pub fn statusText(a: Allocator, s: record.Status) Allocator.Error![]const u8 {
    return switch (s) {
        .exited => |c| std.fmt.allocPrint(a, "exited {d}", .{c}),
        .signaled => |c| std.fmt.allocPrint(a, "killed by signal {d}", .{c}),
        .timed_out => "ran out of time",
    };
}

pub fn hex(d: record.Digest) [64]u8 {
    return std.fmt.bytesToHex(d, .lower);
}
