// SPDX-License-Identifier: Apache-2.0
//! calls.zig: the cap of calls running at once (a call over it waits in the queue and runs when one ends, never refused), a cancel of a
//! waiting call and of a running one (no reply for either), a cancel through the stdio loop that ends a real command (fake_child) and
//! writes nothing for its id, cancels that match nothing, every call stopped at once, and what fails in a thread (a reply that cannot be
//! written, memory). Each step waits on an explicit event (a call reaching the runner, a line on a marker), never on time.

const std = @import("std");
const calls = @import("calls.zig");
const cli = @import("cli.zig");
const exec = @import("exec.zig");
const server = @import("server.zig");
const catalog = @import("catalog.zig");
const rpc = @import("rpc.zig");
const K = @import("kit_test.zig");
const Allocator = std.mem.Allocator;
const Value = std.json.Value;
const t = std.testing;

/// A runner whose calls each wait until the gate opens or their stop flag is set, counting how many run at once; each answers with its
/// arguments' `n`.
const Gate = struct {
    mutex: std.Thread.Mutex = .{},
    changed: std.Thread.Condition = .{},
    open: bool = false,
    running: usize = 0,
    most: usize = 0,
    started: usize = 0,
    /// When set, every call fails with error.OutOfMemory at once.
    no_memory: bool = false,

    fn call(ptr: *anyopaque, a: Allocator, _: *const catalog.Tool, arguments: Value, stop: *const server.Stop) Allocator.Error!server.Reply {
        const self: *Gate = @ptrCast(@alignCast(ptr));
        if (self.no_memory) return error.OutOfMemory;
        self.mutex.lock();
        defer self.mutex.unlock();
        self.running += 1;
        self.started += 1;
        self.most = @max(self.most, self.running);
        self.changed.broadcast();
        while (!self.open and !stop.load(.acquire)) self.changed.wait(&self.mutex);
        self.running -= 1;
        return .{ .text = try a.dupe(u8, arguments.object.get("n").?.string) };
    }

    fn runner(self: *Gate) server.Runner {
        return .{ .ptr = self, .callFn = call };
    }

    /// Waits until `n` calls have reached the runner.
    fn waitStarted(self: *Gate, n: usize) void {
        self.mutex.lock();
        defer self.mutex.unlock();
        while (self.started < n) self.changed.wait(&self.mutex);
    }

    /// Wakes every waiting call, opening the gate when `open`; a call whose stop flag is set then returns.
    fn wake(self: *Gate, open: bool) void {
        self.mutex.lock();
        defer self.mutex.unlock();
        if (open) self.open = true;
        self.changed.broadcast();
    }
};

/// A call of the first tool of the hostkeeper catalog with request id `id` and arguments `{"n": "<id>"}`.
fn callOf(a: Allocator, cat: *const catalog.Catalog, id: i64) !server.Call {
    const n = try std.fmt.allocPrint(a, "{d}", .{id});
    return .{
        .id = .{ .integer = id },
        .tool = &cat.tools[0],
        .arguments = try rpc.parseValue(a, try std.fmt.allocPrint(a, "{{\"n\":\"{s}\"}}", .{n})),
        .modern = false,
    };
}

/// The ids of the result lines in `out`, sorted.
fn ids(a: Allocator, out: []const u8) ![]const i64 {
    var got: std.ArrayList(i64) = .empty;
    var lines = std.mem.splitScalar(u8, out, '\n');
    while (lines.next()) |line| {
        if (line.len == 0) continue;
        const o = (try rpc.parseValue(a, line)).object;
        try got.append(a, try std.fmt.parseInt(i64, o.get("id").?.number_string, 10));
    }
    std.mem.sort(i64, got.items, {}, std.sort.asc(i64));
    return got.items;
}

fn queued(pool: *calls.Pool) usize {
    pool.mutex.lock();
    defer pool.mutex.unlock();
    return pool.queue.items.len;
}

test "concurrency_cap_queues_or_refuses: a call over the cap is queued, not refused, and runs when a running one ends" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const cat = try K.load(a, K.hostkeeper);
    for ([_]u32{ 1, 2 }) |cap| {
        var gate: Gate = .{};
        var out = std.Io.Writer.Allocating.init(t.allocator);
        defer out.deinit();
        var pool: calls.Pool = undefined;
        try pool.start(t.allocator, gate.runner(), &out.writer, cap);
        for (1..6) |id| try pool.submit(try callOf(a, &cat, @intCast(id)));
        // `cap` calls reach the runner and wait there; the others wait in the queue, none of them answered or refused
        gate.waitStarted(cap);
        try t.expectEqual(5 - cap, queued(&pool));
        try t.expectEqualStrings("", out.written());
        gate.wake(true);
        try pool.finish();
        try t.expectEqual(@as(usize, cap), gate.most);
        try t.expectEqual(@as(usize, 5), gate.started);
        try t.expectEqualSlices(i64, &.{ 1, 2, 3, 4, 5 }, try ids(a, out.written()));
    }
}

test "a cancel takes a waiting call off the queue and stops a running one; neither is answered, and a cancel that matches no call changes nothing" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const cat = try K.load(a, K.hostkeeper);
    var gate: Gate = .{};
    var out = std.Io.Writer.Allocating.init(t.allocator);
    defer out.deinit();
    var pool: calls.Pool = undefined;
    try pool.start(t.allocator, gate.runner(), &out.writer, 1);
    // before any call: nothing waits and nothing runs
    try pool.cancel(.{ .integer = 1 });
    for (1..4) |id| try pool.submit(try callOf(a, &cat, @intCast(id)));
    gate.waitStarted(1);
    // the id as a string, and an id no call has, match nothing
    try pool.cancel(.{ .string = "2" });
    try pool.cancel(.{ .integer = 9 });
    try t.expectEqual(@as(usize, 2), queued(&pool));
    // 2 waits: off the queue, never run; 1 runs: its stop flag is set and it ends without a reply
    try pool.cancel(.{ .integer = 2 });
    try t.expectEqual(@as(usize, 1), queued(&pool));
    try pool.cancel(.{ .integer = 1 });
    gate.wake(false);
    gate.waitStarted(2);
    gate.wake(true);
    try pool.finish();
    try t.expectEqualSlices(i64, &.{3}, try ids(a, out.written()));
    try t.expectEqual(@as(usize, 2), gate.started);
}

test "stopAll drops every waiting call and stops every running one" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const cat = try K.load(a, K.hostkeeper);
    var gate: Gate = .{};
    var out = std.Io.Writer.Allocating.init(t.allocator);
    defer out.deinit();
    var pool: calls.Pool = undefined;
    try pool.start(t.allocator, gate.runner(), &out.writer, 2);
    // before any call, it stops nothing
    pool.stopAll();
    for (1..5) |id| try pool.submit(try callOf(a, &cat, @intCast(id)));
    gate.waitStarted(2);
    pool.stopAll();
    try t.expectEqual(@as(usize, 0), queued(&pool));
    gate.wake(false);
    try pool.finish();
    try t.expectEqualStrings("", out.written());
    try t.expectEqual(@as(usize, 2), gate.started);
}

fn failDrain(_: *std.Io.Writer, _: []const []const u8, _: usize) std.Io.Writer.Error!usize {
    return error.WriteFailed;
}

test "a reply a thread cannot write, and memory failing in a thread, are kept and returned by finish" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const cat = try K.load(a, K.hostkeeper);
    {
        var gate: Gate = .{ .open = true };
        var nothing: [0]u8 = undefined;
        var broken: std.Io.Writer = .{ .vtable = &.{ .drain = failDrain }, .buffer = &nothing };
        var pool: calls.Pool = undefined;
        try pool.start(t.allocator, gate.runner(), &broken, 1);
        try pool.submit(try callOf(a, &cat, 1));
        try pool.submit(try callOf(a, &cat, 2));
        gate.waitStarted(2);
        try t.expectError(error.WriteFailed, pool.finish());
    }
    {
        var gate: Gate = .{ .no_memory = true };
        var out = std.Io.Writer.Allocating.init(t.allocator);
        defer out.deinit();
        var pool: calls.Pool = undefined;
        try pool.start(t.allocator, gate.runner(), &out.writer, 1);
        try pool.submit(try callOf(a, &cat, 1));
        try pool.submit(try callOf(a, &cat, 2));
        try t.expectError(error.OutOfMemory, pool.finish());
        try t.expectEqualStrings("", out.written());
    }
}

/// Two pools of the kit's fake runner, each with a cancel that matches no call and then one call (the first a string id in the modern era,
/// the second a number id in the legacy one), with `a` behind a lock as their allocator: run under every allocation failure. Each pool has
/// one call and gets it last, so the test's thread makes every allocation of its own before the call's thread can take the call (submit
/// queues it under the pool's lock) and none after it (finish only frees): each allocation has the same place in the order in every run,
/// and the same allocation fails for each index, whatever the scheduling. Two calls in one pool would race: the second submit's
/// allocations against the first call's thread.
fn poolOnce(a: Allocator, cat: *const catalog.Catalog) !void {
    var safe: std.heap.ThreadSafeAllocator = .{ .child_allocator = a };
    const shared = safe.allocator();
    try poolOfOne(shared, cat, .{ .string = "a" }, true);
    try poolOfOne(shared, cat, .{ .integer = 2 }, false);
}

fn poolOfOne(shared: Allocator, cat: *const catalog.Catalog, id: Value, modern: bool) !void {
    // what the stdio loop makes per line: the arguments
    var lines = std.heap.ArenaAllocator.init(shared);
    defer lines.deinit();
    var fake: K.Fake = .{};
    var out = std.Io.Writer.Allocating.init(t.allocator);
    defer out.deinit();
    var pool: calls.Pool = undefined;
    try pool.start(shared, fake.runner(), &out.writer, 2);
    const submitted = cancelThenSubmit(lines.allocator(), &pool, cat, id, modern);
    if (submitted) |_| {} else |_| pool.stopAll();
    const finished = pool.finish();
    try submitted;
    try finished;
}

fn cancelThenSubmit(a: Allocator, pool: *calls.Pool, cat: *const catalog.Catalog, id: Value, modern: bool) !void {
    try pool.cancel(.{ .integer = 3 });
    try pool.submit(.{ .id = id, .tool = &cat.tools[0], .arguments = rpc.emptyObject(a), .modern = modern });
}

test "memory failing at any allocation of a pool, a submit, a call or a cancel is error.OutOfMemory" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const cat = try K.load(arena.allocator(), K.hostkeeper);
    try K.everyAllocationFailsThreaded(poolOnce, .{&cat});
}

/// The exec runner, writing `ended` on a marker's write end when each call returns, so a test waiting for a line on the marker never
/// waits for ever (a command that cannot start still ends its call).
const Reporting = struct {
    inner: server.Runner,
    marker: std.posix.fd_t,

    fn call(ptr: *anyopaque, a: Allocator, tool: *const catalog.Tool, arguments: Value, stop: *const server.Stop) Allocator.Error!server.Reply {
        const self: *Reporting = @ptrCast(@alignCast(ptr));
        defer _ = std.posix.write(self.marker, "ended\n") catch {};
        return self.inner.call(a, tool, arguments, stop);
    }

    fn runner(self: *Reporting) server.Runner {
        return .{ .ptr = self, .callFn = call };
    }
};

const Serving = struct {
    srv: *server.Server,
    in: *std.Io.Reader,
    out: *std.Io.Writer,
    log: *std.Io.Writer,
    result: cli.Error!void = {},

    fn run(self: *Serving) void {
        self.result = cli.serve(t.allocator, self.srv, self.in, self.out, self.log, 8);
    }
};

test "cancel_ends_child_no_reply" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m = try K.Marker.open();
    defer m.close();
    var runner: exec.Exec = .{ .settings = .{ .exe = try K.fakeChild(a), .exe_args = &.{ "hang", try m.word(a) }, .home = null, .timeout_ms = 600_000, .max_output_bytes = 1000 } };
    var reporting: Reporting = .{ .inner = runner.runner(), .marker = m.write_end.? };
    var srv: server.Server = .{ .cat = try K.load(a, K.hostkeeper), .config = .{ .version = "1.0.0" }, .runner = reporting.runner() };
    // stdin is a pipe this test writes to, line by line; neither end reaches a command
    const ends = try std.posix.pipe2(.{ .CLOEXEC = true });
    var input: ?std.posix.fd_t = ends[1];
    defer if (input) |fd| std.posix.close(fd);
    const read_end: std.fs.File = .{ .handle = ends[0] };
    defer read_end.close();
    var buf: [4096]u8 = undefined;
    var reader = read_end.reader(&buf);
    var out = std.Io.Writer.Allocating.init(t.allocator);
    defer out.deinit();
    var log = std.Io.Writer.Allocating.init(t.allocator);
    defer log.deinit();
    var serving: Serving = .{ .srv = &srv, .in = &reader.interface, .out = &out.writer, .log = &log.writer };
    const thread = try std.Thread.spawn(.{}, Serving.run, .{&serving});
    const meta = "\"_meta\":{\"io.modelcontextprotocol/protocolVersion\":\"2026-07-28\",\"io.modelcontextprotocol/clientCapabilities\":{}}";
    _ = try std.posix.write(input.?, "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/call\",\"params\":{" ++ meta ++ ",\"name\":\"releases_converge\",\"arguments\":{}}}\n");
    // the command is running once it says so (a call that ends first says `ended`, and the test fails rather than waits)
    try t.expectEqualStrings("started", try m.line(a));
    _ = try std.posix.write(input.?, "{\"jsonrpc\":\"2.0\",\"method\":\"notifications/cancelled\",\"params\":{\"requestId\":1,\"reason\":\"User requested cancellation\"}}\n");
    _ = try std.posix.write(input.?, "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"ping\"}\n");
    std.posix.close(input.?);
    input = null;
    thread.join();
    try serving.result;
    // the ping is answered; the cancelled call is not, and its command has ended: no process holds the marker any more
    try t.expectEqualStrings("{\"jsonrpc\":\"2.0\",\"id\":2,\"result\":{}}\n", out.written());
    try t.expectEqualStrings("ended\n", try m.rest(a));
    try t.expectEqualStrings("", log.written());
}
