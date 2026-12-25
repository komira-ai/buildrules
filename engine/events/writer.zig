//! Where events are written (docs/events.md): each event of a stream as one object, create-only, under the request and the job,
//!
//!     requests/<request>/<job>/<seq>       an event (record.zig), seq 0, 1, 2, ... in decimal
//!     requests/<request>/jobs/<n>          the id of the n-th stream of the request, n 0, 1, 2, ... in decimal
//!
//! A stream is the events one writer writes: a target job's (its job id), or the client's (`client_job`). A store cannot list its objects,
//! so a reader finds the streams of a request by the slots `jobs/<n>`, which are taken in order: a writer takes the first free one before
//! its first event, unless its stream's event 0 is already there (a job run again, under the same id, continues its stream and takes no
//! second slot). Both are dense: nothing is written past the first free number, so a reader reads 0, 1, 2, ... up to the first missing
//! one. A writer that meets a number another writer took (create-only says so) looks for the next free one and writes there, so two
//! writers of one stream never lose an event; their events interleave in the order they were written.
//!
//! The first free number is found from the last one known taken by doubling the step until a number is free, then halving the gap, each
//! step one read of an object's first byte: a stream of n events, or a request of n streams, costs about 2 log2(n) reads to join, not n.
//!
//! The writer reads no clock of its own: it stamps each event with the time of the `Clock` it is given.

const std = @import("std");
const Allocator = std.mem.Allocator;
const graph = @import("buck2_graph").graph;
const ObjectStore = graph.ObjectStore;
const record = @import("record.zig");

/// The id of the client's stream.
pub const client_job = "client";
/// The folder of the slots; no job has this id.
pub const slots_folder = "jobs";

/// Microseconds since the Unix epoch: the caller's clock (a program's, or a test's counter).
pub const Clock = struct {
    ctx: *anyopaque,
    now_us: *const fn (ctx: *anyopaque) u64,

    pub fn now(c: Clock) u64 {
        return c.now_us(c.ctx);
    }
};

/// The id of a request or of a job: one segment of a store's key, 1 to `max_len` lowercase ASCII letters, digits, `-`, `_` and `.`, not
/// starting with `.` (as engine/store's `Principal`). Made by `init`, which refuses any other name.
pub const Id = struct {
    name: []const u8,

    pub const max_len = 128;

    pub fn init(name: []const u8) error{BadId}!Id {
        if (name.len == 0 or name.len > max_len or name[0] == '.') return error.BadId;
        for (name) |c| if (!(std.ascii.isLower(c) or std.ascii.isDigit(c) or c == '-' or c == '_' or c == '.')) return error.BadId;
        return .{ .name = name };
    }
};

/// The object of event `seq` of the stream `job` of `request`, made in `a`.
pub fn eventKey(a: Allocator, request: Id, job: []const u8, seq: u64) Allocator.Error![]const u8 {
    return std.fmt.allocPrint(a, "requests/{s}/{s}/{d}", .{ request.name, job, seq });
}

/// The object of slot `n` of `request`, made in `a`.
pub fn slotKey(a: Allocator, request: Id, n: u64) Allocator.Error![]const u8 {
    return std.fmt.allocPrint(a, "requests/{s}/{s}/{d}", .{ request.name, slots_folder, n });
}

/// Writes the events of one stream.
pub const Writer = struct {
    store: ObjectStore,
    request: Id,
    job: Id,
    clock: Clock,
    /// The number the next event is written at.
    seq: u64 = 0,
    joined: bool = false,

    /// A writer of the stream `job` of `request`. The id `jobs` is the slots' folder and is refused (`error.BadId`).
    pub fn init(s: ObjectStore, request: Id, job: Id, clock: Clock) error{BadId}!Writer {
        if (std.mem.eql(u8, job.name, slots_folder)) return error.BadId;
        return .{ .store = s, .request = request, .job = job, .clock = clock };
    }

    /// Writes `b`, stamped with the clock's time, as the stream's next event, made in `a`. On the first event the writer joins the
    /// request (the file comment). An error of the store is the store's, unchanged.
    pub fn emit(w: *Writer, a: Allocator, b: record.Body) anyerror!void {
        const bytes = try record.encode(a, .{ .time_us = w.clock.now(), .body = b });
        if (!w.joined) {
            if (try held(w.store, try eventKey(a, w.request, w.job.name, 0))) {
                w.seq = try firstFree(a, w.store, w.request, w.job.name, 1);
            } else try w.takeSlot(a);
            w.joined = true;
        }
        while (true) {
            w.store.put_create_only(try eventKey(a, w.request, w.job.name, w.seq), bytes) catch |e| {
                if (e != error.Exists) return e;
                w.seq = try firstFree(a, w.store, w.request, w.job.name, w.seq + 1);
                continue;
            };
            w.seq += 1;
            return;
        }
    }

    /// Writes the job's id in the first free slot of the request.
    fn takeSlot(w: *Writer, a: Allocator) anyerror!void {
        var n = try firstFree(a, w.store, w.request, slots_folder, 0);
        while (true) {
            w.store.put_create_only(try slotKey(a, w.request, n), w.job.name) catch |e| {
                if (e != error.Exists) return e;
                n = try firstFree(a, w.store, w.request, slots_folder, n + 1);
                continue;
            };
            return;
        }
    }
};

/// Whether the store holds `object`: one read of its first byte. Every object of this file has one.
fn held(s: ObjectStore, object: []const u8) anyerror!bool {
    var first: [1]u8 = undefined;
    s.get_range(object, 0, &first) catch |e| return if (e == error.NotFound) false else e;
    return true;
}

/// The first number at or after `from` that `requests/<request>/<folder>/` does not hold, every number before `from` held: the file
/// comment's search.
fn firstFree(a: Allocator, s: ObjectStore, request: Id, folder: []const u8, from: u64) anyerror!u64 {
    if (!try held(s, try eventKey(a, request, folder, from))) return from;
    // `lo` is held and `hi` is not.
    var lo = from;
    var step: u64 = 1;
    var hi = from + 1;
    while (try held(s, try eventKey(a, request, folder, hi))) {
        lo = hi;
        step *= 2;
        hi = lo + step;
    }
    while (hi - lo > 1) {
        const mid = lo + (hi - lo) / 2;
        if (try held(s, try eventKey(a, request, folder, mid))) lo = mid else hi = mid;
    }
    return hi;
}
