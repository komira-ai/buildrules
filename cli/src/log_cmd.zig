//! `buildrules log`: the event log of a request (engine/events/docs/events.md) read from a store directory, a line for each event and
//! then the summary line `Jobs: N (cached: N, ran: N, failed: N)`; with `--follow`, read again until the request has ended; with
//! `--build-report FILE`, the build report written to FILE. The engine's `events` module reads, merges, renders and reports; this file
//! opens the store, prints, waits between reads and writes the report.

const std = @import("std");
const ctxm = @import("ctx.zig");
const events = @import("events");
const job = @import("job");
const graph = @import("buck2_graph").graph;
const Ctx = ctxm.Ctx;

/// The exit code of an error of the store: as `job-build`'s, the one a caller retries.
pub const exit_store: u8 = 3;
/// The exit code of an object the store gave that is not one: an event that is not an event, a blob whose bytes are not its digest's.
pub const exit_bad: u8 = 4;

pub const usage_text =
    \\usage: buildrules log REQUEST --store DIR [--follow] [--build-report FILE]
    \\
    \\Prints the events of the request REQUEST from the store DIR, one line each: its time since the request's first
    \\event, the target of its job, and what happened (a job's start, a result or an action found in the cache, an action
    \\started, ended or failed with its log's digests, a dynamic round, a job's finish, a target the client skipped).
    \\Each job's events are in the order it wrote them; the jobs' events are merged by time. Then the summary line
    \\  Jobs: N (cached: N, ran: N, failed: N)
    \\which counts the request's target jobs by how each finished: cached (its result was found), ran (built), failed
    \\(failed, refused or pending). A job that has not finished counts in N alone.
    \\
    \\  --store DIR          the store: a directory with the store's layout
    \\  --follow             read again about once a second and print what was written since, until the request has
    \\                       ended (its client wrote the request's end; with no client, every job has finished,
    \\                       which a request with no job yet has: follow a request once its client has started it)
    \\  --build-report FILE  write the build report to FILE: a JSON object with an entry per target (status hit, ran,
    \\                       failed or skipped, key, result, outputs, failing action and log digests), with the field
    \\                       names of Buck2's --build-report where a reader reads them
    \\
    \\Exit codes: 0 the log was printed (whatever the jobs did; the report's `success` says), 1 the report cannot be
    \\written, 2 usage, 3 the store cannot be opened or a call of it failed (retry), 4 an object the store gave that
    \\is not one.
;

/// What `--follow` does between two reads: calls `between` (by default nothing), then sleeps `ns`.
pub const Wait = struct {
    ns: u64 = std.time.ns_per_s,
    between: Between = .{ .ctx = undefined, .call = nothing },

    pub const Between = struct { ctx: *anyopaque, call: *const fn (ctx: *anyopaque) void };

    pub fn wait(w: Wait) void {
        w.between.call(w.between.ctx);
        std.Thread.sleep(w.ns);
    }
};

fn nothing(_: *anyopaque) void {}

pub fn run(ctx: *Ctx, argv: []const []const u8) u8 {
    return runWith(ctx, argv, .{});
}

/// `run` with `wait` between the reads of `--follow`, which the tests give.
pub fn runWith(ctx: *Ctx, argv: []const []const u8, wait: Wait) u8 {
    var ar = std.heap.ArenaAllocator.init(ctx.a);
    defer ar.deinit();
    const a = ar.allocator();
    var request: ?[]const u8 = null;
    var store_path: ?[]const u8 = null;
    var report_path: ?[]const u8 = null;
    var follow = false;
    var i: usize = 0;
    while (i < argv.len) : (i += 1) {
        const arg = argv[i];
        if (std.mem.eql(u8, arg, "--follow")) {
            follow = true;
            continue;
        }
        const slot: *?[]const u8 = if (std.mem.eql(u8, arg, "--store")) &store_path else if (std.mem.eql(u8, arg, "--build-report")) &report_path else {
            if (std.mem.startsWith(u8, arg, "-")) return usage(ctx, "unknown argument {s}", .{arg});
            if (request != null) return usage(ctx, "one request at a time: {s}", .{arg});
            request = arg;
            continue;
        };
        if (i + 1 == argv.len) return usage(ctx, "{s} needs a value", .{arg});
        if (slot.* != null) return usage(ctx, "{s} given twice", .{arg});
        i += 1;
        slot.* = argv[i];
    }
    const name = request orelse return usage(ctx, "REQUEST is required", .{});
    const id = events.writer.Id.init(name) catch return usage(ctx, "{s}: a request id is lowercase letters, digits, -, _ and ., not first .", .{name});
    const dir_path = store_path orelse return usage(ctx, "--store is required", .{});

    var store_dir = ctx.dir.openDir(dir_path, .{}) catch |e| {
        ctx.err.print("buildrules: log: cannot open the store {s}: {s}\n", .{ dir_path, @errorName(e) }) catch {};
        return exit_store;
    };
    defer store_dir.close();
    var ds = graph.DirStore.init(a, store_dir);
    var watch: job.store_watch.StoreWatch = .{ .inner = ds.store() };
    var f = events.Follower.init(a, watch.store(), id);
    while (true) {
        const got = f.poll() catch |e| return failed(ctx, &watch, e);
        for (got) |entry| ctx.say("{s}", .{f.line(a, entry) catch return outOfMemory(ctx)});
        if (!follow or f.done()) break;
        wait.wait();
    }
    ctx.say("{s}", .{f.summary().line(a) catch return outOfMemory(ctx)});
    const path = report_path orelse return ctxm.exit_ok;
    const text = events.report.render(a, watch.store(), &f) catch |e| return failed(ctx, &watch, e);
    ctx.write(path, text) catch |e| return ctx.fail("log: cannot write the build report {s}: {s}", .{ path, @errorName(e) });
    return ctxm.exit_ok;
}

/// The exit of an error met reading the store: the store's (exit 3), or an object that is not one (exit 4).
fn failed(ctx: *Ctx, watch: *const job.store_watch.StoreWatch, e: anyerror) u8 {
    if (e == error.OutOfMemory) return outOfMemory(ctx);
    if (watch.err != null) {
        ctx.err.print("buildrules: log: the store failed ({s})\n", .{@errorName(e)}) catch {};
        return exit_store;
    }
    ctx.err.print("buildrules: log: the store holds an object that is not one ({s})\n", .{@errorName(e)}) catch {};
    return exit_bad;
}

fn usage(ctx: *Ctx, comptime fmt: []const u8, args: anytype) u8 {
    ctx.err.print("buildrules: log: " ++ fmt ++ "\n{s}\n", args ++ .{usage_text}) catch {};
    return ctxm.exit_usage;
}

fn outOfMemory(ctx: *Ctx) u8 {
    return ctx.fail("log: out of memory", .{});
}
