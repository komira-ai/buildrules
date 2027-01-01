// SPDX-License-Identifier: Apache-2.0
//! What the server and session tests share: a catalog from a fixture, a fake runner that records each call and answers it as the
//! specification's example does, the reply line of one line with its call (if any) run at once, and a run of the stdio loop (cli.serve)
//! over input lines held in memory, one line at a time so a call's reply comes before the next line's. For the tests that run commands:
//! the path of fake_child (fake_child.zig) and a pipe a fake child reports its progress on (`Marker`). Its own tests hold the fake to
//! its two answers and the marker to what it reads.
//!
//! The path of fake_child is the variable FAKE_CHILD of the test action: `zig_test` (rules/zig/zig.bzl) gives a built program only as
//! `exec_tools`. protomcp itself reads no setting from the environment.

const std = @import("std");
const catalog = @import("catalog.zig");
const server = @import("server.zig");
const cli = @import("cli.zig");
const rpc = @import("rpc.zig");
const Allocator = std.mem.Allocator;
const Value = std.json.Value;
const posix = std.posix;
const t = std.testing;

pub const weather = @embedFile("testdata/weather.catalog.json");
pub const hostkeeper = @embedFile("testdata/hostkeeper.catalog.json");
/// A catalog with top-level `instructions` (two lines, the second after a newline) and one read tool.
pub const guided = @embedFile("testdata/guided.catalog.json");
/// A catalog in the `call` form (`--cli-style call`): its one tool's argv is `call <package>.<Service>/<Method>`.
pub const jobs = @embedFile("testdata/jobs.catalog.json");

/// The absolute path of fake_child.
pub fn fakeChild(a: Allocator) ![]const u8 {
    return std.process.getEnvVarOwned(a, "FAKE_CHILD");
}

/// A pipe a fake child (`hang`, `stubborn`, `leave`) writes its progress to: the number of its write end is a word of the child's
/// command line, and that end is left open across exec, so every command started while the marker is open holds it.
pub const Marker = struct {
    read_end: posix.fd_t,
    write_end: ?posix.fd_t,

    pub fn open() !Marker {
        const ends = try posix.pipe2(.{ .CLOEXEC = true });
        _ = try posix.fcntl(ends[1], posix.F.SETFD, 0);
        return .{ .read_end = ends[0], .write_end = ends[1] };
    }

    /// The number of the write end, as a word.
    pub fn word(self: *const Marker, a: Allocator) ![]const u8 {
        return std.fmt.allocPrint(a, "{d}", .{self.write_end.?});
    }

    /// The next line written to it, without its newline: it waits for the child to write it.
    pub fn line(self: *Marker, a: Allocator) ![]const u8 {
        var got: std.ArrayList(u8) = .empty;
        var byte: [1]u8 = undefined;
        while (try posix.read(self.read_end, &byte) == 1) {
            if (byte[0] == '\n') return got.items;
            try got.append(a, byte[0]);
        }
        return error.EndOfStream;
    }

    /// Closes this process's write end and reads what is left to the end, which comes only once no process holds the write end: every
    /// command that was started while it was open has ended.
    pub fn rest(self: *Marker, a: Allocator) ![]const u8 {
        if (self.write_end) |fd| posix.close(fd);
        self.write_end = null;
        var got: std.ArrayList(u8) = .empty;
        var buf: [256]u8 = undefined;
        while (true) {
            const n = try posix.read(self.read_end, &buf);
            if (n == 0) return got.items;
            try got.appendSlice(a, buf[0..n]);
        }
    }

    pub fn close(self: *Marker) void {
        if (self.write_end) |fd| posix.close(fd);
        self.write_end = null;
        posix.close(self.read_end);
    }
};

/// The catalog `bytes` holds; an error when it is refused.
pub fn load(a: Allocator, bytes: []const u8) !catalog.Catalog {
    return switch (try catalog.load(a, bytes)) {
        .catalog => |c| c,
        .refused => error.Refused,
    };
}

/// A runner that counts its calls and answers get_weather with the text of the tools pages' example, and any other tool with a
/// structured reply.
pub const Fake = struct {
    calls: usize = 0,

    fn call(ptr: *anyopaque, a: Allocator, tool: *const catalog.Tool, arguments: Value, _: *const server.Stop) Allocator.Error!server.Reply {
        const self: *Fake = @ptrCast(@alignCast(ptr));
        // calls run on the threads of calls.zig
        _ = @atomicRmw(usize, &self.calls, .Add, 1, .monotonic);
        if (std.mem.eql(u8, tool.name, "get_weather")) {
            const where = arguments.object.get("location").?.string;
            return .{ .text = try std.fmt.allocPrint(a, "Current weather in {s}:\nTemperature: 72°F\nConditions: Partly cloudy", .{where}) };
        }
        const text = "{\"desired\":\"1.2\"}";
        return .{ .text = text, .structured = rpc.parseValue(a, text) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            error.NotJson => unreachable,
        } };
    }

    pub fn runner(self: *Fake) server.Runner {
        return .{ .ptr = self, .callFn = call };
    }
};

/// A server of the catalog `bytes`, writes allowed or not, whose calls go to `fake`, with the version the examples' serverInfo has.
pub fn serverOf(a: Allocator, bytes: []const u8, allow_writes: bool, fake: *Fake) !server.Server {
    return .{ .cat = try load(a, bytes), .config = .{ .allow_writes = allow_writes, .version = "1.0.0" }, .runner = fake.runner() };
}

pub const Ran = struct { stdout: []const u8, stderr: []const u8 };

/// What the stdio loop writes for `input` (lines, each ended by a newline or by the end), given one line at a time, each run to its end
/// (its call answered) before the next.
pub fn run(a: Allocator, srv: *server.Server, input: []const u8) !Ran {
    var out = std.Io.Writer.Allocating.init(a);
    var log = std.Io.Writer.Allocating.init(a);
    var rest = input;
    while (rest.len > 0) {
        const n = if (std.mem.indexOfScalar(u8, rest, '\n')) |i| i + 1 else rest.len;
        var in = std.Io.Reader.fixed(rest[0..n]);
        rest = rest[n..];
        try cli.serve(t.allocator, srv, &in, &out.writer, &log.writer, 1);
    }
    return .{ .stdout = out.written(), .stderr = log.written() };
}

/// A stop flag that is never set.
pub var never: server.Stop = .init(false);

/// The reply line of `answer`: its reply, or the result of its call run at once through `srv`'s runner; null when it has neither.
pub fn line(a: Allocator, srv: *server.Server, answer: server.Answer) !?[]const u8 {
    if (answer.call) |c| return try server.callResult(a, c.id, c.modern, try srv.runner.call(a, c.tool, c.arguments, &never));
    return answer.reply;
}

/// `line` handled by a copy of `srv` (its state as it is now) whose calls go to a fake of its own, the answer dropped: what a test runs
/// again under every allocation failure, leaving `srv` and the test's own fake as they were.
pub fn handleCopy(a: Allocator, srv: server.Server, text: []const u8) !void {
    var copy = srv;
    var fake: Fake = .{};
    copy.runner = fake.runner();
    _ = try line(a, &copy, try copy.handle(a, text));
}

/// Each line of `input` handled in turn by a server of the catalog `bytes` (writes allowed), everything made with `a` itself (the stdio
/// loop would put an arena between), the answers dropped: run under every allocation failure.
pub fn handleEach(a: Allocator, bytes: []const u8, input: []const u8) !void {
    var fake: Fake = .{};
    var srv = try serverOf(a, bytes, true, &fake);
    var lines = std.mem.splitScalar(u8, input, '\n');
    while (lines.next()) |text| _ = try line(a, &srv, try srv.handle(a, text));
}

/// The one reply line of `text`, which must be a request, its call run at once.
pub fn reply(a: Allocator, srv: *server.Server, text: []const u8) ![]const u8 {
    const got = try srv.handle(a, text);
    try t.expect(got.log == null);
    return (try line(a, srv, got)).?;
}

/// Runs `workload(alloc, extra...)` once whole, then again once for each allocation it made, with that allocation failing: each of
/// those runs must return error.OutOfMemory, so no allocation failure is swallowed or turned into another answer (a workload that
/// allocates nothing has nothing to fail). The backing of each run is an arena freed after it (the library frees nothing one by one).
pub fn everyAllocationFails(comptime workload: anytype, extra: anytype) !void {
    var needed: usize = 0;
    {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        var failing = t.FailingAllocator.init(arena.allocator(), .{});
        try @call(.auto, workload, .{failing.allocator()} ++ extra);
        needed = failing.alloc_index;
    }
    for (0..needed) |n| {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        var failing = t.FailingAllocator.init(arena.allocator(), .{ .fail_index = n });
        if (@call(.auto, workload, .{failing.allocator()} ++ extra)) |_| {
            std.debug.print("allocation {d} of {d} failed and the workload still succeeded\n", .{ n, needed });
            return error.TestUnexpectedResult;
        } else |err| try t.expectEqual(error.OutOfMemory, err);
    }
}

/// `everyAllocationFails` for a workload whose threads allocate at once: its failing allocator is over the testing allocator with no
/// arena between, so the count of allocations is the same whatever order the threads take (an arena's node grows in place only when it
/// was the arena's last allocation, which the order decides), and the workload must free all it allocates, failing or not. The count
/// is the same, but which allocation is the n-th is not, unless the workload's threads allocate in one order: a workload whose thread
/// allocates while another thread does fails a different allocation at the same index from run to run, and what its runs cover changes
/// with the scheduling. So each workload here makes every allocation of the thread that hands out the work before the work is handed out,
/// and none after (cli_test.zig `ping_cancel_call`, calls_test.zig `poolOnce`).
pub fn everyAllocationFailsThreaded(comptime workload: anytype, extra: anytype) !void {
    var counting = t.FailingAllocator.init(t.allocator, .{});
    try @call(.auto, workload, .{counting.allocator()} ++ extra);
    const needed = counting.alloc_index;
    for (0..needed) |n| {
        var failing = t.FailingAllocator.init(t.allocator, .{ .fail_index = n });
        if (@call(.auto, workload, .{failing.allocator()} ++ extra)) |_| {
            std.debug.print("allocation {d} of {d} failed and the workload still succeeded\n", .{ n, needed });
            return error.TestUnexpectedResult;
        } else |err| try t.expectEqual(error.OutOfMemory, err);
    }
}

test "kit: the fake answers get_weather with the example's text and any other tool with a structured reply, counting each call" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var fake: Fake = .{};
    const r = fake.runner();
    const cat = try load(a, hostkeeper);
    const w = try load(a, weather);
    const said = try r.call(a, w.find("get_weather").?, try rpc.parseValue(a, "{\"location\":\"Oslo\"}"), &never);
    try t.expectEqualStrings("Current weather in Oslo:\nTemperature: 72°F\nConditions: Partly cloudy", said.text);
    try t.expect(said.structured == null and !said.is_error);
    const structured = try r.call(a, cat.find("releases_converge").?, try rpc.parseValue(a, "{}"), &never);
    try t.expectEqualStrings("1.2", structured.structured.?.object.get("desired").?.string);
    try t.expectEqual(@as(usize, 2), fake.calls);
    try t.expectError(error.Refused, load(a, "{}"));
}

test "kit: a marker gives each line written to it, then the rest once no process holds its write end" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m = try Marker.open();
    defer m.close();
    const fd = try std.fmt.parseInt(posix.fd_t, try m.word(a), 10);
    _ = try posix.write(fd, "one\ntwo\nthree");
    try t.expectEqualStrings("one", try m.line(a));
    try t.expectEqualStrings("two", try m.line(a));
    try t.expectEqualStrings("three", try m.rest(a));
    try t.expectError(error.EndOfStream, m.line(a));
}
