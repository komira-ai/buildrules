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

/// One call, waiting or running: its request id and arguments as one JSON text of its own, `[id,arguments]`, so it outlives the line it
/// came on; the id's text is also what a cancel is matched by.
const Job = struct {
    text: []const u8,
    /// The length of the id's text, which starts the array.
    key_len: usize,
    tool: *const catalog.Tool,
    modern: bool,
    stop: server.Stop = .init(false),

    fn key(self: *const Job) []const u8 {
        return self.text[1..][0..self.key_len];
    }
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
    /// The call each thread runs, null while it waits for one.
    running: []?*Job,
    threads: []std.Thread,
    /// How many of `threads` were started.
    started: usize = 0,
    closing: bool = false,
    first_failure: ?Error = null,

    /// A pool of `max_concurrent` threads (at least one) running calls through `runner` and writing their replies to `out`. Held at a
    /// fixed address from here to `finish`: its threads point at it.
    pub fn start(self: *Pool, gpa: Allocator, runner: server.Runner, out: *std.Io.Writer, max_concurrent: u32) Error!void {
        const n = @max(max_concurrent, 1);
        const running = try gpa.alloc(?*Job, n);
        @memset(running, null);
        const threads = gpa.alloc(std.Thread, n) catch |e| {
            gpa.free(running);
            return e;
        };
        self.* = .{ .gpa = gpa, .runner = runner, .out = out, .running = running, .threads = threads };
        for (threads, running) |*th, *slot| {
            th.* = std.Thread.spawn(.{}, worker, .{ self, slot }) catch {
                // nothing is queued yet: the threads started end at once
                self.teardown();
                return error.SystemResources;
            };
            self.started += 1;
        }
    }

    /// Queues `call` (its id and arguments are copied).
    pub fn submit(self: *Pool, call: server.Call) Allocator.Error!void {
        const id = std.json.fmt(call.id, .{});
        const text = try std.fmt.allocPrint(self.gpa, "[{f},{f}]", .{ id, std.json.fmt(call.arguments, .{}) });
        errdefer self.gpa.free(text);
        const job = try self.gpa.create(Job);
        errdefer self.gpa.destroy(job);
        job.* = .{ .text = text, .key_len = std.fmt.count("{f}", .{id}), .tool = call.tool, .modern = call.modern };
        self.mutex.lock();
        defer self.mutex.unlock();
        try self.queue.append(self.gpa, job);
        self.work.signal();
    }

    /// Stops every call of request id `id`: off the queue if it waits, its stop flag set if it runs; no reply is written for it.
    pub fn cancel(self: *Pool, id: Value) Allocator.Error!void {
        const key = try std.json.Stringify.valueAlloc(self.gpa, id, .{});
        defer self.gpa.free(key);
        self.mutex.lock();
        defer self.mutex.unlock();
        var i: usize = 0;
        while (i < self.queue.items.len) {
            const job = self.queue.items[i];
            if (std.mem.eql(u8, job.key(), key)) {
                _ = self.queue.orderedRemove(i);
                self.free(job);
            } else i += 1;
        }
        for (self.running) |slot| {
            const job = slot orelse continue;
            if (std.mem.eql(u8, job.key(), key)) job.stop.store(true, .release);
        }
    }

    /// Cancels every call, waiting or running.
    pub fn stopAll(self: *Pool) void {
        self.mutex.lock();
        defer self.mutex.unlock();
        for (self.queue.items) |job| self.free(job);
        self.queue.clearRetainingCapacity();
        for (self.running) |slot| {
            const job = slot orelse continue;
            job.stop.store(true, .release);
        }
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
        self.teardown();
        if (self.first_failure) |e| return e;
    }

    /// Closes the run, waits for the threads started (each ends once the queue is empty), and frees what the pool holds.
    fn teardown(self: *Pool) void {
        self.mutex.lock();
        self.closing = true;
        self.work.broadcast();
        self.mutex.unlock();
        for (self.threads[0..self.started]) |th| th.join();
        self.gpa.free(self.threads);
        self.gpa.free(self.running);
        self.queue.deinit(self.gpa);
    }

    /// Keeps `e` when nothing failed before it; the lock is held.
    fn fail(self: *Pool, e: Error) void {
        if (self.first_failure == null) self.first_failure = e;
    }

    /// One thread: runs the oldest call waiting, with `slot` holding it while it runs, until the run closes and nothing waits.
    fn worker(self: *Pool, slot: *?*Job) void {
        while (self.next(slot)) |job| {
            var arena = std.heap.ArenaAllocator.init(self.gpa);
            defer arena.deinit();
            const line = self.answer(arena.allocator(), job);
            self.mutex.lock();
            slot.* = null;
            if (line) |l| {
                if (!job.stop.load(.acquire)) writeLine(self.out, l) catch |e| self.fail(e);
            } else |e| self.fail(e);
            self.mutex.unlock();
            self.free(job);
        }
    }

    /// The oldest call waiting, now in `slot`; null once the run is closing and nothing waits.
    fn next(self: *Pool, slot: *?*Job) ?*Job {
        self.mutex.lock();
        defer self.mutex.unlock();
        while (self.queue.items.len == 0 and !self.closing) self.work.wait(&self.mutex);
        if (self.queue.items.len == 0) return null;
        const job = self.queue.orderedRemove(0);
        slot.* = job;
        return job;
    }

    /// The result line of `job`, run, made in `a`.
    fn answer(self: *Pool, a: Allocator, job: *Job) Allocator.Error![]const u8 {
        // submit wrote the text from two values, so it parses: memory is all that can fail
        const both = rpc.parseValue(a, job.text) catch return error.OutOfMemory;
        const reply = try self.runner.call(a, job.tool, both.array.items[1], &job.stop);
        return server.callResult(a, both.array.items[0], job.modern, reply);
    }

    fn free(self: *Pool, job: *Job) void {
        self.gpa.free(job.text);
        self.gpa.destroy(job);
    }
};

fn writeLine(out: *std.Io.Writer, line: []const u8) error{WriteFailed}!void {
    try out.writeAll(line);
    try out.writeByte('\n');
    try out.flush();
}
