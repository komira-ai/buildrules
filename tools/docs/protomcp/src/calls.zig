// SPDX-License-Identifier: Apache-2.0
//! The calls of one `serve` run: each `tools/call` whose arguments fit is queued, and `max_concurrent` threads take them in the order
//! they came and run them through the runner, so at most that many run at once and the rest wait their turn (a call over the cap is
//! queued, never refused). Its time limit starts when its command starts, not while it waits.
//!
//! A call's reply is written to stdout when it ends, as one line, under the lock every reply line of the run is written under, so
//! lines never mix; replies may come in another order than their requests (JSON-RPC matches them by id).
//!
//! `cancel` (from `notifications/cancelled`) stops every call of that request id: a waiting one is taken off the queue, and a running
//! one gets its stop flag set, so the runner ends its command (exec.zig); no reply is written for either. A cancel of an id that has no
//! call (already answered, or never sent) changes nothing, as MCP allows. `finish` waits for every call, queued or running, to be
//! answered; `stopAll` cancels them all first.
//!
//! What fails in a thread (a reply that cannot be written, memory) is kept, the first of it, and returned by `finish`.

const std = @import("std");
const server = @import("server.zig");
const catalog = @import("catalog.zig");
const rpc = @import("rpc.zig");
const Allocator = std.mem.Allocator;
const Value = std.json.Value;

pub const Error = Allocator.Error || error{ WriteFailed, SystemResources };

/// One call: what it needs, copied into an arena of its own, so it outlives the line it came on.
const Job = struct {
    arena: std.heap.ArenaAllocator,
    /// The request id as JSON text, what a cancel is matched by.
    key: []const u8,
    id: Value,
    tool: *const catalog.Tool,
    arguments: Value,
    modern: bool,
    stop: server.Stop = .init(false),
};

pub const Pool = struct {
    gpa: Allocator,
    runner: server.Runner,
    out: *std.Io.Writer,
    mutex: std.Thread.Mutex = .{},
    /// Signalled when a call is queued and when the run closes.
    work: std.Thread.Condition = .{},
    /// The calls waiting, oldest first.
    queue: std.ArrayList(*Job) = .empty,
    /// The calls running, at most `threads.len`; its capacity is that, reserved at start.
    running: std.ArrayList(*Job) = .empty,
    threads: []std.Thread = &.{},
    closing: bool = false,
    first_failure: ?Error = null,

    /// A pool of `max_concurrent` threads (at least one) running calls through `runner` and writing their replies to `out`. Held at a
    /// fixed address from here to `finish`: its threads point at it.
    pub fn start(self: *Pool, gpa: Allocator, runner: server.Runner, out: *std.Io.Writer, max_concurrent: u32) Error!void {
        self.* = .{ .gpa = gpa, .runner = runner, .out = out };
        const n = @max(max_concurrent, 1);
        try self.running.ensureTotalCapacity(gpa, n);
        errdefer self.running.deinit(gpa);
        const threads = try gpa.alloc(std.Thread, n);
        errdefer gpa.free(threads);
        for (threads, 0..) |*th, i| {
            th.* = std.Thread.spawn(.{}, worker, .{self}) catch {
                self.close();
                for (threads[0..i]) |started| started.join();
                return error.SystemResources;
            };
        }
        self.threads = threads;
    }

    /// Queues `call` (its parts are copied).
    pub fn submit(self: *Pool, call: server.Call) Allocator.Error!void {
        const job = try self.gpa.create(Job);
        job.* = .{ .arena = .init(self.gpa), .key = "", .id = undefined, .tool = call.tool, .arguments = undefined, .modern = call.modern };
        errdefer free(self.gpa, job);
        const a = job.arena.allocator();
        job.key = try std.json.Stringify.valueAlloc(a, call.id, .{});
        job.id = try copy(a, job.key);
        job.arguments = try copy(a, try std.json.Stringify.valueAlloc(a, call.arguments, .{}));
        self.mutex.lock();
        defer self.mutex.unlock();
        try self.queue.append(self.gpa, job);
        self.work.signal();
    }

    /// Stops every call of request id `id`: off the queue if it waits, its stop flag set if it runs; no reply is written for it.
    pub fn cancel(self: *Pool, a: Allocator, id: Value) Allocator.Error!void {
        const key = try std.json.Stringify.valueAlloc(a, id, .{});
        self.mutex.lock();
        defer self.mutex.unlock();
        var i: usize = 0;
        while (i < self.queue.items.len) {
            const job = self.queue.items[i];
            if (std.mem.eql(u8, job.key, key)) {
                _ = self.queue.orderedRemove(i);
                free(self.gpa, job);
            } else i += 1;
        }
        for (self.running.items) |job| {
            if (std.mem.eql(u8, job.key, key)) job.stop.store(true, .release);
        }
    }

    /// Cancels every call, waiting or running.
    pub fn stopAll(self: *Pool) void {
        self.mutex.lock();
        defer self.mutex.unlock();
        for (self.queue.items) |job| free(self.gpa, job);
        self.queue.clearRetainingCapacity();
        for (self.running.items) |job| job.stop.store(true, .release);
    }

    /// Writes `line` and a newline to stdout and flushes it, under the lock of every reply line.
    pub fn write(self: *Pool, line: []const u8) error{WriteFailed}!void {
        self.mutex.lock();
        defer self.mutex.unlock();
        return writeLine(self.out, line);
    }

    /// Waits for every call to be answered (or cancelled), ends the threads, and frees what the pool holds; then what failed in a
    /// thread, if anything.
    pub fn finish(self: *Pool) Error!void {
        self.close();
        for (self.threads) |th| th.join();
        self.gpa.free(self.threads);
        self.queue.deinit(self.gpa);
        self.running.deinit(self.gpa);
        if (self.first_failure) |e| return e;
    }

    fn close(self: *Pool) void {
        self.mutex.lock();
        defer self.mutex.unlock();
        self.closing = true;
        self.work.broadcast();
    }

    /// Keeps `e` when nothing failed before it; the lock is held.
    fn fail(self: *Pool, e: Error) void {
        if (self.first_failure == null) self.first_failure = e;
    }

    fn worker(self: *Pool) void {
        while (self.next()) |job| {
            const line = self.answer(job);
            self.mutex.lock();
            for (self.running.items, 0..) |r, i| if (r == job) {
                _ = self.running.swapRemove(i);
                break;
            };
            if (line) |l| {
                if (!job.stop.load(.acquire)) writeLine(self.out, l) catch |e| self.fail(e);
            } else |e| self.fail(e);
            self.mutex.unlock();
            free(self.gpa, job);
        }
    }

    /// The oldest call waiting, now running; null once the run is closing and nothing waits.
    fn next(self: *Pool) ?*Job {
        self.mutex.lock();
        defer self.mutex.unlock();
        while (self.queue.items.len == 0 and !self.closing) self.work.wait(&self.mutex);
        if (self.queue.items.len == 0) return null;
        const job = self.queue.orderedRemove(0);
        self.running.appendAssumeCapacity(job);
        return job;
    }

    /// The result line of `job`, run.
    fn answer(self: *Pool, job: *Job) Allocator.Error![]const u8 {
        const a = job.arena.allocator();
        const reply = try self.runner.call(a, job.tool, job.arguments, &job.stop);
        return server.callResult(a, job.id, job.modern, reply);
    }
};

fn writeLine(out: *std.Io.Writer, line: []const u8) error{WriteFailed}!void {
    try out.writeAll(line);
    try out.writeByte('\n');
    try out.flush();
}

/// The value JSON text `text` (which this file wrote) holds, made in `a`.
fn copy(a: Allocator, text: []const u8) Allocator.Error!Value {
    return rpc.parseValue(a, text) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        // the text was written from a value a moment ago
        error.NotJson => unreachable,
    };
}

fn free(gpa: Allocator, job: *Job) void {
    job.arena.deinit();
    gpa.destroy(job);
}
