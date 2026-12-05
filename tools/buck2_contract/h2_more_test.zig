//! h2.zig where an allocation, or a write to the socket, fails at each point in turn: every frame the server writes, every table it grows and every
//! header block it decodes. Each case is run again and again with the failure moved one step later until the whole case goes through; each failing run
//! must end in a named error (`OutOfMemory` for memory, `ConnectionClosed` for a write) and leave nothing allocated. It shares the in-memory socket and
//! the handler of h2_test.zig.

const std = @import("std");
const h2 = @import("h2.zig");
const hpack = @import("hpack.zig");
const base = @import("h2_test.zig");
const t = std.testing;

const Rec = base.Rec;
const Run = base.Run;

/// What fails: the allocator of the connection, or the writes to the in-memory socket.
const Target = enum { memory, socket };

/// A case being run: the connection is set up with a working allocator, then `arm` makes the chosen target start failing.
const Rig = struct {
    a: std.mem.Allocator,
    rec: *Rec,
    run: *Run,
    failing: *std.testing.FailingAllocator,
    target: Target,
    /// The allocation, or the write, that fails: counted from `arm`.
    step: usize,

    fn arm(self: *Rig) void {
        const conn = self.run.conn;
        // The write buffer starts empty, so the first frame written has to allocate.
        conn.wbuf.clearAndFree(conn.gpa);
        switch (self.target) {
            .memory => conn.gpa = self.failing.allocator(),
            .socket => self.run.pipe.writes_left = self.step,
        }
    }

    fn input(self: *Rig, h: h2.FrameHeader, payload: []const u8) !void {
        try self.run.conn.onFrame(h, payload);
    }

    fn headers(self: *Rig, flags: u8, stream: u32, block: []const u8) !void {
        try self.input(.{ .length = 0, .kind = h2.frame_headers, .flags = flags, .stream = stream }, block);
    }

    fn data(self: *Rig, flags: u8, stream: u32, payload: []const u8) !void {
        try self.input(.{ .length = 0, .kind = h2.frame_data, .flags = flags, .stream = stream }, payload);
    }

    fn windowUpdate(self: *Rig, stream: u32, increment: u32) !void {
        try self.input(.{ .length = 0, .kind = h2.frame_window_update, .flags = 0, .stream = stream }, &base.u32be(increment));
    }

    /// The client's SETTINGS (none set), as every connection starts.
    fn hello(self: *Rig) !void {
        try self.input(.{ .length = 0, .kind = h2.frame_settings, .flags = 0, .stream = 0 }, "");
    }

    /// Stream 1 opened and its request not ended.
    fn openStream(self: *Rig) !void {
        try self.hello();
        try self.headers(h2.flag_end_headers, 1, try base.requestBlock(self.a, "/p/M"));
    }

    /// Stream 1 opened and its request ended with one message: a handler in `hold` mode has the call.
    fn openRequest(self: *Rig) !void {
        try self.openStream();
        try self.data(h2.flag_end_stream, 1, try base.message(self.a, "request"));
    }
};

/// Runs `body` with the failure at step 0, 1, 2 ... until a run goes through. A run that fails must fail with `OutOfMemory` or `ConnectionClosed`,
/// and some run must fail.
fn sweep(target: Target, mode: base.Mode, comptime body: fn (*Rig) anyerror!void) !void {
    var step: usize = 0;
    var failed: usize = 0;
    while (true) : (step += 1) {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        var rec: Rec = .{ .a = a, .mode = mode };
        const run = try Run.init(a, &rec, "");
        defer run.deinit();
        var failing = std.testing.FailingAllocator.init(t.allocator, .{ .fail_index = step, .resize_fail_index = 0 });
        var rig: Rig = .{ .a = a, .rec = &rec, .run = run, .failing = &failing, .target = target, .step = step };
        body(&rig) catch |e| switch (e) {
            error.OutOfMemory, error.ConnectionClosed => {
                failed += 1;
                continue;
            },
            else => return e,
        };
        break;
    }
    try t.expect(failed > 0);
}

fn sweepBoth(mode: base.Mode, comptime body: fn (*Rig) anyerror!void) !void {
    try sweep(.memory, mode, body);
    try sweep(.socket, mode, body);
}

// ---- what a handler sends ---------------------------------------------------------------------------------------------------------------------

fn sendBig(g: *Rig) !void {
    try g.openRequest();
    g.arm();
    // Two DATA frames of the peer's size and a rest: the write buffer has to grow after the response's HEADERS.
    const big = try g.a.alloc(u8, 20000);
    @memset(big, 'z');
    try g.rec.held.items[0].send(big);
}

test "a send that cannot allocate or write at some point fails with a named error and frees what it had" {
    try sweepBoth(.hold, sendBig);
}

fn finishWithOpenRequest(g: *Rig) !void {
    try g.openStream();
    g.arm();
    // Longer than the 128 octets a list starts with, so that the escaped text and the trailers have to grow.
    const long = try g.a.alloc(u8, 300);
    @memset(long, 'x');
    long[7] = '%';
    long[200] = '\n';
    try g.run.conn.callFor(1).finish(3, long);
}

test "a finish that cannot allocate or write at some point fails with a named error, also when it has to reset a request still being sent" {
    try sweepBoth(.echo, finishWithOpenRequest);
}

// ---- what the reader answers ------------------------------------------------------------------------------------------------------------------

fn dataOfOpenStream(g: *Rig) !void {
    try g.openStream();
    g.arm();
    // More than the 128 octets a list starts with, so that the body has to grow.
    const body = try g.a.alloc(u8, 300);
    @memset(body, 'b');
    try g.data(0, 1, body);
    try g.data(h2.flag_end_stream, 1, try base.message(g.a, "request"));
}

test "DATA whose window update, storage or hand-off to the handler fails ends in a named error" {
    try sweepBoth(.echo, dataOfOpenStream);
}

fn dataOfFinishedStream(g: *Rig) !void {
    try g.openRequest();
    try g.rec.held.items[0].finish(0, "");
    g.arm();
    try g.data(0, 1, "late");
}

test "DATA for a stream that is gone, whose answer cannot be written, ends in a named error" {
    try sweepBoth(.hold, dataOfFinishedStream);
}

fn dataAfterEnd(g: *Rig) !void {
    try g.openRequest();
    g.arm();
    try g.data(0, 1, "more");
}

test "DATA after the request ended, whose reset cannot be written, ends in a named error" {
    try sweepBoth(.hold, dataAfterEnd);
}

fn windowUpdateOfZero(g: *Rig) !void {
    try g.openStream();
    g.arm();
    try g.windowUpdate(1, 0);
}

test "a zero WINDOW_UPDATE on a stream, whose reset cannot be written, ends in a named error" {
    try sweepBoth(.echo, windowUpdateOfZero);
}

fn windowUpdateOverflow(g: *Rig) !void {
    try g.openStream();
    g.arm();
    try g.windowUpdate(1, 0x7fffffff);
}

test "a WINDOW_UPDATE that overflows a stream window, whose reset cannot be written, ends in a named error" {
    try sweepBoth(.echo, windowUpdateOverflow);
}

fn settingsFrame(g: *Rig) !void {
    try g.hello();
    g.arm();
    try g.input(.{ .length = 0, .kind = h2.frame_settings, .flags = 0, .stream = 0 }, &.{ 0, 4, 0, 0, 0, 100 });
}

test "SETTINGS whose acknowledgement cannot be written ends in a named error" {
    try sweepBoth(.echo, settingsFrame);
}

fn pingFrame(g: *Rig) !void {
    try g.hello();
    g.arm();
    try g.input(.{ .length = 0, .kind = h2.frame_ping, .flags = 0, .stream = 0 }, "12345678");
}

test "PING whose answer cannot be written ends in a named error" {
    try sweepBoth(.echo, pingFrame);
}

fn continuedBlock(g: *Rig) !void {
    try g.hello();
    g.arm();
    // A block of some 400 octets in three frames, so that the buffer that joins them has to grow.
    var block: std.ArrayList(u8) = .empty;
    try block.appendSlice(g.a, try base.requestBlock(g.a, "/p/M"));
    const pad = try g.a.alloc(u8, 300);
    @memset(pad, 'p');
    try hpack.encodeField(&block, g.a, "x-pad", pad);
    const whole = block.items;
    try g.headers(h2.flag_end_stream, 1, whole[0..100]);
    try g.input(.{ .length = 0, .kind = h2.frame_continuation, .flags = 0, .stream = 1 }, whole[100..200]);
    try g.input(.{ .length = 0, .kind = h2.frame_continuation, .flags = h2.flag_end_headers, .stream = 1 }, whole[200..]);
}

test "a header block in several frames that cannot be stored, decoded or opened as a stream ends in a named error" {
    // No frame is written in answer to a request that has no message, so only memory can fail.
    try sweep(.memory, .echo, continuedBlock);
}

fn trailersEndRequest(g: *Rig) !void {
    try g.openStream();
    try g.data(0, 1, "abc");
    g.arm();
    var block: std.ArrayList(u8) = .empty;
    try hpack.encodeField(&block, g.a, "x-trailer", "value");
    try g.headers(h2.flag_end_headers | h2.flag_end_stream, 1, block.items);
}

test "trailers that cannot be decoded or hand over the request body end in a named error" {
    // The status the handler side writes for the body is written by the connection itself, and a failed write there is not an error of the frame.
    try sweep(.memory, .echo, trailersEndRequest);
}

test "the response's header block is what the HPACK encoder writes for its two fields" {
    var block: std.ArrayList(u8) = .empty;
    defer block.deinit(t.allocator);
    try hpack.encodeField(&block, t.allocator, ":status", "200");
    try hpack.encodeField(&block, t.allocator, "content-type", "application/grpc");
    try t.expectEqualSlices(u8, block.items, h2.response_block);
}

fn headersWithoutPath(g: *Rig) !void {
    try g.hello();
    g.arm();
    var block: std.ArrayList(u8) = .empty;
    try hpack.encodeField(&block, g.a, ":method", "POST");
    try g.headers(h2.flag_end_headers, 1, block.items);
}

test "a request without a path, whose reset cannot be written, ends in a named error" {
    try sweepBoth(.echo, headersWithoutPath);
}

fn dataOverTheLimit(g: *Rig) !void {
    try g.openStream();
    g.run.conn.max_request = 10;
    g.arm();
    try g.data(0, 1, "more than ten octets");
}

test "a request over the limit, whose reset cannot be written, ends in a named error" {
    try sweepBoth(.echo, dataOverTheLimit);
}

fn encodeLongMessage(a: std.mem.Allocator) !void {
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(a);
    // Printable octets for a list to grow on, then escaped ones.
    try h2.percentEncode(&out, a, "x" ** 130 ++ "\n%" ++ "y" ** 130);
    try t.expectEqual(@as(usize, 266), out.items.len);
}

test "a grpc-message that cannot be stored for lack of memory fails with OutOfMemory and frees everything" {
    try t.checkAllAllocationFailures(t.allocator, encodeLongMessage, .{});
}
