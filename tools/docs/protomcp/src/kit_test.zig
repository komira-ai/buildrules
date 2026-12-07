// SPDX-License-Identifier: Apache-2.0
//! What the server and session tests share: a catalog from a fixture, a fake runner that records each call and answers it as the
//! specification's example does, and a run of the stdio loop (cli.serve) over input lines held in memory. Its own tests hold the fake
//! to its two answers.

const std = @import("std");
const catalog = @import("catalog.zig");
const server = @import("server.zig");
const cli = @import("cli.zig");
const rpc = @import("rpc.zig");
const Allocator = std.mem.Allocator;
const Value = std.json.Value;
const t = std.testing;

pub const weather = @embedFile("testdata/weather.catalog.json");
pub const hostkeeper = @embedFile("testdata/hostkeeper.catalog.json");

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

    fn call(ptr: *anyopaque, a: Allocator, tool: *const catalog.Tool, arguments: Value) Allocator.Error!server.Reply {
        const self: *Fake = @ptrCast(@alignCast(ptr));
        self.calls += 1;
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

/// What the stdio loop writes for `input` (lines, each ended by a newline or by the end).
pub fn run(a: Allocator, srv: *server.Server, input: []const u8) !Ran {
    var in = std.Io.Reader.fixed(input);
    var out = std.Io.Writer.Allocating.init(a);
    var log = std.Io.Writer.Allocating.init(a);
    try cli.serve(a, srv, &in, &out.writer, &log.writer);
    return .{ .stdout = out.written(), .stderr = log.written() };
}

/// `line` handled by a copy of `srv` (its state as it is now) whose calls go to a fake of its own, the answer dropped: what a test runs
/// again under every allocation failure, leaving `srv` and the test's own fake as they were.
pub fn handleCopy(a: Allocator, srv: server.Server, line: []const u8) !void {
    var copy = srv;
    var fake: Fake = .{};
    copy.runner = fake.runner();
    _ = try copy.handle(a, line);
}

/// Each line of `input` handled in turn by a server of the catalog `bytes` (writes allowed), everything made with `a` itself (the stdio
/// loop would put an arena between), the answers dropped: run under every allocation failure.
pub fn handleEach(a: Allocator, bytes: []const u8, input: []const u8) !void {
    var fake: Fake = .{};
    var srv = try serverOf(a, bytes, true, &fake);
    var lines = std.mem.splitScalar(u8, input, '\n');
    while (lines.next()) |line| _ = try srv.handle(a, line);
}

/// The one reply line of `line`, which must be a request.
pub fn reply(a: Allocator, srv: *server.Server, line: []const u8) ![]const u8 {
    const got = try srv.handle(a, line);
    try t.expect(got.log == null);
    return got.reply.?;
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

test "kit: the fake answers get_weather with the example's text and any other tool with a structured reply, counting each call" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var fake: Fake = .{};
    const r = fake.runner();
    const cat = try load(a, hostkeeper);
    const w = try load(a, weather);
    const said = try r.call(a, w.find("get_weather").?, try rpc.parseValue(a, "{\"location\":\"Oslo\"}"));
    try t.expectEqualStrings("Current weather in Oslo:\nTemperature: 72°F\nConditions: Partly cloudy", said.text);
    try t.expect(said.structured == null and !said.is_error);
    const structured = try r.call(a, cat.find("releases_converge").?, try rpc.parseValue(a, "{}"));
    try t.expectEqualStrings("1.2", structured.structured.?.object.get("desired").?.string);
    try t.expectEqual(@as(usize, 2), fake.calls);
    try t.expectError(error.Refused, load(a, "{}"));
}
