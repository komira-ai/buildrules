//! h2.zig over byte buffers: the frame codec, a unary call from the preface to the trailers, every frame type the server reads (each with its refusals), the
//! assembly of header blocks and gRPC messages, flow control (a sender that waits for a window, driven by frames, not by time), and a connection whose
//! socket fails; h2_more_test.zig has the allocations and writes that fail at each point in turn. The sockets themselves are in server_test.zig.

const std = @import("std");
const h2 = @import("h2.zig");
const hpack = @import("hpack.zig");
const t = std.testing;

// ---- the socket and the handler of a case ------------------------------------------------------------------------------------------------

/// The bytes a client sends, read `chunk` at a time and then the end of the stream; and what the server wrote. A read or a write can be made to fail.
pub const Pipe = struct {
    a: std.mem.Allocator,
    input: []const u8,
    pos: usize = 0,
    chunk: usize = std.math.maxInt(usize),
    out: std.ArrayList(u8) = .empty,
    fail_read: bool = false,
    fail_write: bool = false,
    /// The writes that still succeed before every later one fails.
    writes_left: usize = std.math.maxInt(usize),

    pub fn io(self: *Pipe) h2.Io {
        return .{ .ctx = self, .read_fn = read, .write_fn = write };
    }

    fn read(ctx: *anyopaque, buf: []u8) anyerror!usize {
        const self: *Pipe = @ptrCast(@alignCast(ctx));
        if (self.fail_read) return error.ConnectionResetByPeer;
        const n = @min(@min(buf.len, self.input.len - self.pos), self.chunk);
        @memcpy(buf[0..n], self.input[self.pos..][0..n]);
        self.pos += n;
        return n;
    }

    fn write(ctx: *anyopaque, bytes: []const u8) anyerror!void {
        const self: *Pipe = @ptrCast(@alignCast(ctx));
        if (self.fail_write or self.writes_left == 0) return error.BrokenPipe;
        self.writes_left -|= 1;
        try self.out.appendSlice(self.a, bytes);
    }
};

/// What a handler does with a call.
pub const Mode = enum {
    /// Sends the request back as the one message and finishes with status 0 and `done`.
    echo,
    /// Keeps a copy of the call to answer later.
    hold,
    /// Sends the request back and keeps what the send said.
    send_only,
};

/// The handler: records every call it gets and answers by `mode`.
pub const Rec = struct {
    a: std.mem.Allocator,
    mode: Mode = .echo,
    paths: std.ArrayList([]const u8) = .empty,
    requests: std.ArrayList([]const u8) = .empty,
    ports: std.ArrayList(u16) = .empty,
    held: std.ArrayList(h2.Call) = .empty,
    send_error: ?h2.Error = null,

    pub fn handler(self: *Rec) h2.Handler {
        return .{ .ctx = self, .call = onCall };
    }

    fn onCall(ctx: *anyopaque, call: *h2.Call, path: []const u8, request: []const u8) void {
        const self: *Rec = @ptrCast(@alignCast(ctx));
        self.paths.append(self.a, self.a.dupe(u8, path) catch @panic("oom")) catch @panic("oom");
        self.requests.append(self.a, self.a.dupe(u8, request) catch @panic("oom")) catch @panic("oom");
        self.ports.append(self.a, call.peer_port) catch @panic("oom");
        switch (self.mode) {
            .echo => {
                call.send(request) catch {};
                call.finish(0, "done") catch {};
            },
            .hold => self.held.append(self.a, call.*) catch @panic("oom"),
            .send_only => call.send(request) catch |e| {
                self.send_error = e;
            },
        }
    }
};

/// A connection over a pipe.
pub const Run = struct {
    a: std.mem.Allocator,
    pipe: Pipe,
    conn: *h2.Conn,

    pub fn init(a: std.mem.Allocator, rec: *Rec, input: []const u8) !*Run {
        const r = try a.create(Run);
        r.* = .{ .a = a, .pipe = .{ .a = a, .input = input }, .conn = undefined };
        r.conn = try h2.Conn.create(t.allocator, r.pipe.io(), rec.handler(), 4242);
        return r;
    }

    pub fn deinit(self: *Run) void {
        self.conn.destroy();
    }

    pub fn frames(self: *Run) ![]Frame {
        return parseFrames(self.a, self.pipe.out.items);
    }
};

const Frame = struct { kind: u8, flags: u8, stream: u32, payload: []const u8 };

fn parseFrames(a: std.mem.Allocator, bytes: []const u8) ![]Frame {
    var list: std.ArrayList(Frame) = .empty;
    var pos: usize = 0;
    while (pos < bytes.len) {
        const h = h2.decodeHeader(bytes[pos..][0..9]);
        pos += 9;
        try list.append(a, .{ .kind = h.kind, .flags = h.flags, .stream = h.stream, .payload = bytes[pos..][0..h.length] });
        pos += h.length;
    }
    return list.items;
}

pub fn frame(a: std.mem.Allocator, kind: u8, flags: u8, stream: u32, payload: []const u8) ![]u8 {
    const head = h2.encodeHeader(.{ .length = @intCast(payload.len), .kind = kind, .flags = flags, .stream = stream });
    return std.mem.concat(a, u8, &.{ &head, payload });
}

pub fn concat(a: std.mem.Allocator, parts: []const []const u8) ![]u8 {
    return std.mem.concat(a, u8, parts);
}

/// The header block of a gRPC request for `path`.
pub fn requestBlock(a: std.mem.Allocator, path: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    try hpack.encodeField(&out, a, ":method", "POST");
    try hpack.encodeField(&out, a, ":scheme", "http");
    try hpack.encodeField(&out, a, ":path", path);
    try hpack.encodeField(&out, a, "content-type", "application/grpc");
    try hpack.encodeField(&out, a, "te", "trailers");
    return out.items;
}

/// A gRPC message as it travels: not compressed, its length, its octets.
pub fn message(a: std.mem.Allocator, msg: []const u8) ![]u8 {
    var head: [5]u8 = .{ 0, 0, 0, 0, 0 };
    std.mem.writeInt(u32, head[1..5], @intCast(msg.len), .big);
    return concat(a, &.{ &head, msg });
}

pub fn settings(a: std.mem.Allocator, payload: []const u8) ![]u8 {
    return frame(a, h2.frame_settings, 0, 0, payload);
}

/// A client that has said its preface and its (empty) settings.
fn hello(a: std.mem.Allocator) ![]u8 {
    return concat(a, &.{ h2.preface, try settings(a, "") });
}

fn headersFrame(a: std.mem.Allocator, flags: u8, stream: u32, path: []const u8) ![]u8 {
    return frame(a, h2.frame_headers, flags, stream, try requestBlock(a, path));
}

fn decodeBlock(a: std.mem.Allocator, block: []const u8) ![]hpack.Field {
    var d = hpack.Decoder.init(t.allocator, 4096);
    defer d.deinit();
    var out: std.ArrayList(hpack.Field) = .empty;
    try d.decode(a, block, &out);
    return out.items;
}

fn expectField(fields: []const hpack.Field, name: []const u8, value: []const u8) !void {
    for (fields) |f| {
        if (std.mem.eql(u8, f.name, name)) return t.expectEqualStrings(value, f.value);
    }
    std.debug.print("no field {s}\n", .{name});
    return error.TestMissingField;
}

pub fn u32be(n: u32) [4]u8 {
    var b: [4]u8 = undefined;
    std.mem.writeInt(u32, &b, n, .big);
    return b;
}

fn expectKinds(got: []const Frame, kinds: []const u8) !void {
    var buf: [64]u8 = undefined;
    for (got, 0..) |f, i| buf[i] = f.kind;
    try t.expectEqualSlices(u8, kinds, buf[0..got.len]);
}

fn sentCode(f: Frame) u32 {
    return std.mem.readInt(u32, f.payload[f.payload.len - 4 ..][0..4], .big);
}

test {
    _ = @import("h2_more_test.zig");
}

// ---- the codec and small helpers ------------------------------------------------------------------------------------------------------------

test "a frame header is nine octets: a 24-bit length, the type, the flags and the 31-bit stream" {
    const b = h2.encodeHeader(.{ .length = 0x010203, .kind = 9, .flags = 0x24, .stream = 0x7fffffff });
    try t.expectEqualSlices(u8, "\x01\x02\x03\x09\x24\x7f\xff\xff\xff", &b);
    const h = h2.decodeHeader(&b);
    try t.expectEqual(@as(u32, 0x010203), h.length);
    try t.expectEqual(@as(u8, 9), h.kind);
    try t.expectEqual(@as(u8, 0x24), h.flags);
    try t.expectEqual(@as(u32, 0x7fffffff), h.stream);
    // The reserved bit is not part of the stream identifier, either way.
    const r = h2.decodeHeader("\x00\x00\x00\x00\x00\xff\xff\xff\xff");
    try t.expectEqual(@as(u32, 0x7fffffff), r.stream);
    try t.expectEqual(@as(u8, 0), h2.encodeHeader(.{ .length = 0, .kind = 0, .flags = 0, .stream = 0x80000001 })[5] >> 7);
}

test "the grpc-message trailer keeps printable ASCII and escapes the rest and the percent sign" {
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(t.allocator);
    try h2.percentEncode(&out, t.allocator, "ok 100% \x00\x1f~\x7f\xc3\xa9");
    try t.expectEqualStrings("ok 100%25 %00%1F~%7F%C3%A9", out.items);
}

test "each failure has the connection error code the peer is told, or none when the peer cannot be" {
    try t.expectEqual(@as(?h2.ErrorCode, .protocol_error), h2.goawayCode(error.Protocol));
    try t.expectEqual(@as(?h2.ErrorCode, .protocol_error), h2.goawayCode(error.BadPreface));
    try t.expectEqual(@as(?h2.ErrorCode, .frame_size_error), h2.goawayCode(error.FrameSize));
    try t.expectEqual(@as(?h2.ErrorCode, .compression_error), h2.goawayCode(error.Compression));
    try t.expectEqual(@as(?h2.ErrorCode, .flow_control_error), h2.goawayCode(error.FlowControl));
    try t.expectEqual(@as(?h2.ErrorCode, .enhance_your_calm), h2.goawayCode(error.HeaderListTooLarge));
    try t.expectEqual(@as(?h2.ErrorCode, .unexpected_error), h2.goawayCode(error.OutOfMemory));
    inline for (.{ error.ConnectionClosed, error.StreamClosed, error.WindowExhausted, error.UnexpectedEof, error.PeerGoaway }) |e| {
        try t.expectEqual(@as(?h2.ErrorCode, null), h2.goawayCode(e));
    }
}

// ---- a call from the preface to the trailers --------------------------------------------------------------------------------------------------

fn unaryInput(a: std.mem.Allocator) ![]u8 {
    return concat(a, &.{
        try hello(a),
        try headersFrame(a, h2.flag_end_headers, 1, "/pkg.Service/Method"),
        try frame(a, h2.frame_data, h2.flag_end_stream, 1, try message(a, "ping")),
    });
}

fn expectUnary(a: std.mem.Allocator, run: *Run) !void {
    const got = try run.frames();
    try expectKinds(got, &.{ h2.frame_settings, h2.frame_settings, h2.frame_window_update, h2.frame_window_update, h2.frame_headers, h2.frame_data, h2.frame_headers });
    // Ours: the stream limit and the initial window.
    try t.expectEqualSlices(u8, "\x00\x03\x00\x00\x04\x00\x00\x04\x00\x10\x00\x00", got[0].payload);
    try t.expectEqual(@as(u8, 0), got[0].flags);
    // The acknowledgement of the client's, empty.
    try t.expectEqual(h2.flag_ack, got[1].flags);
    try t.expectEqual(@as(usize, 0), got[1].payload.len);
    // The 9 octets of DATA are given back on the connection and on the stream.
    try t.expectEqualSlices(u8, &u32be(9), got[2].payload);
    try t.expectEqual(@as(u32, 0), got[2].stream);
    try t.expectEqualSlices(u8, &u32be(9), got[3].payload);
    try t.expectEqual(@as(u32, 1), got[3].stream);
    // The answer: headers, the message, trailers that end the stream.
    try t.expectEqual(h2.flag_end_headers, got[4].flags);
    const head = try decodeBlock(a, got[4].payload);
    try expectField(head, ":status", "200");
    try expectField(head, "content-type", "application/grpc");
    try t.expectEqualSlices(u8, "\x00\x00\x00\x00\x04ping", got[5].payload);
    try t.expectEqual(@as(u32, 1), got[5].stream);
    try t.expectEqual(h2.flag_end_headers | h2.flag_end_stream, got[6].flags);
    const trail = try decodeBlock(a, got[6].payload);
    try expectField(trail, "grpc-status", "0");
    try expectField(trail, "grpc-message", "done");
}

test "a unary call: preface, settings, request headers and message, then headers, message and trailers" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var rec: Rec = .{ .a = a };
    const run = try Run.init(a, &rec, try unaryInput(a));
    defer run.deinit();
    try run.conn.serve();
    try expectUnary(a, run);
    try t.expectEqual(@as(usize, 1), rec.paths.items.len);
    try t.expectEqualStrings("/pkg.Service/Method", rec.paths.items[0]);
    try t.expectEqualStrings("ping", rec.requests.items[0]);
    try t.expectEqual(@as(u16, 4242), rec.ports.items[0]);
    // The stream is gone once it is finished, and the connection is over with the stream of frames.
    try t.expectEqual(@as(u32, 0), run.conn.streams.count());
    try t.expect(run.conn.isDead());
}

test "the same call read one octet at a time" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var rec: Rec = .{ .a = a };
    const run = try Run.init(a, &rec, try unaryInput(a));
    defer run.deinit();
    run.pipe.chunk = 1;
    try run.conn.serve();
    try expectUnary(a, run);
}

test "a request split across HEADERS and CONTINUATION, padded, with priority fields, and a message split across DATA frames" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const block = try requestBlock(a, "/pkg.Service/Method");
    const msg = try message(a, "ping");
    // HEADERS: padded (2 octets), with the five priority octets; the block in two parts.
    const first = try concat(a, &.{ "\x02", "\x00\x00\x00\x00\x10", block[0..5], "\x00\x00" });
    const input = try concat(a, &.{
        try hello(a),
        try frame(a, h2.frame_headers, h2.flag_padded | h2.flag_priority, 1, first),
        try frame(a, h2.frame_continuation, h2.flag_end_headers, 1, block[5..]),
        try frame(a, h2.frame_priority, 0, 1, "\x00\x00\x00\x00\x10"),
        // DATA: padded (3 octets of padding), then the rest of the message.
        try frame(a, h2.frame_data, h2.flag_padded, 1, try concat(a, &.{ "\x03", msg[0..3], "\x00\x00\x00" })),
        try frame(a, h2.frame_data, h2.flag_end_stream, 1, msg[3..]),
    });
    var rec: Rec = .{ .a = a };
    const run = try Run.init(a, &rec, input);
    defer run.deinit();
    try run.conn.serve();
    try t.expectEqual(@as(usize, 1), rec.requests.items.len);
    try t.expectEqualStrings("ping", rec.requests.items[0]);
    // Every octet of each DATA frame, the padding too, is given back: 7 and 6 octets, each twice.
    const got = try run.frames();
    try expectKinds(got, &.{ h2.frame_settings, h2.frame_settings, h2.frame_window_update, h2.frame_window_update, h2.frame_window_update, h2.frame_window_update, h2.frame_headers, h2.frame_data, h2.frame_headers });
    try t.expectEqualSlices(u8, &u32be(7), got[2].payload);
    try t.expectEqualSlices(u8, &u32be(7), got[3].payload);
    try t.expectEqualSlices(u8, &u32be(6), got[4].payload);
    try t.expectEqualSlices(u8, &u32be(6), got[5].payload);
}

test "a request may end with trailers instead of DATA" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var trailers: std.ArrayList(u8) = .empty;
    try hpack.encodeField(&trailers, a, "x-trailer", "1");
    const input = try concat(a, &.{
        try hello(a),
        try headersFrame(a, h2.flag_end_headers, 1, "/p/M"),
        try frame(a, h2.frame_data, 0, 1, try message(a, "one")),
        try frame(a, h2.frame_headers, h2.flag_end_headers | h2.flag_end_stream, 1, trailers.items),
        // Stream 3 has its headers and some data, and no end.
        try headersFrame(a, h2.flag_end_headers, 3, "/p/N"),
        try frame(a, h2.frame_data, 0, 3, try message(a, "two")),
    });
    var rec: Rec = .{ .a = a, .mode = .echo };
    const run = try Run.init(a, &rec, input);
    defer run.deinit();
    try run.conn.serve();
    try t.expectEqual(@as(usize, 1), rec.requests.items.len);
    try t.expectEqualStrings("one", rec.requests.items[0]);
    // Stream 3 is still being received: it is in the table.
    try t.expectEqual(@as(u32, 1), run.conn.streams.count());
}

test "a call answered before the request ended tells the client to stop sending, and its late data is refused" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var rec: Rec = .{ .a = a, .mode = .hold };
    const run = try Run.init(a, &rec, "");
    defer run.deinit();
    try run.conn.onFrame(.{ .length = 0, .kind = h2.frame_settings, .flags = 0, .stream = 0 }, "");
    // The request's headers, and no end: nothing is handed to the handler. Answer it from here anyway.
    try run.conn.onFrame(.{ .length = 0, .kind = h2.frame_headers, .flags = h2.flag_end_headers, .stream = 1 }, try requestBlock(a, "/p/M"));
    try t.expectEqual(@as(usize, 0), rec.held.items.len);
    const call = run.conn.callFor(1);
    run.pipe.out.clearRetainingCapacity();
    try call.finish(5, "gone");
    const got = try run.frames();
    try expectKinds(got, &.{ h2.frame_headers, h2.frame_headers, h2.frame_rst_stream });
    try t.expectEqual(@as(u32, 0), sentCode(got[2]));
    try t.expectEqual(@as(u32, 0), run.conn.streams.count());
    // Data for it now: the connection's window is given back, and the stream is reset as closed.
    run.pipe.out.clearRetainingCapacity();
    try run.conn.onFrame(.{ .length = 3, .kind = h2.frame_data, .flags = 0, .stream = 1 }, "abc");
    const late = try run.frames();
    try expectKinds(late, &.{ h2.frame_window_update, h2.frame_rst_stream });
    try t.expectEqual(@as(u32, 5), sentCode(late[1]));
}

test "two messages in one request are two calls of the handler; the second finish finds the stream closed" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const input = try concat(a, &.{
        try hello(a),
        try headersFrame(a, h2.flag_end_headers, 1, "/p/M"),
        try frame(a, h2.frame_data, h2.flag_end_stream, 1, try concat(a, &.{ try message(a, "one"), try message(a, "two") })),
    });
    var rec: Rec = .{ .a = a, .mode = .echo };
    const run = try Run.init(a, &rec, input);
    defer run.deinit();
    try run.conn.serve();
    try t.expectEqual(@as(usize, 2), rec.requests.items.len);
    try t.expectEqualStrings("one", rec.requests.items[0]);
    try t.expectEqualStrings("two", rec.requests.items[1]);
}

/// The status and message a request body with the given DATA payload is finished with, and whether the handler was called.
fn finishedWith(a: std.mem.Allocator, body: []const u8, want_status: []const u8, want_message: []const u8, handler_calls: usize) !void {
    const input = try concat(a, &.{
        try hello(a),
        try headersFrame(a, h2.flag_end_headers, 1, "/p/M"),
        try frame(a, h2.frame_data, h2.flag_end_stream, 1, body),
    });
    var rec: Rec = .{ .a = a, .mode = .hold };
    const run = try Run.init(a, &rec, input);
    defer run.deinit();
    try run.conn.serve();
    try t.expectEqual(handler_calls, rec.requests.items.len);
    const got = try run.frames();
    const trailers = got[got.len - 1];
    try t.expectEqual(h2.frame_headers, trailers.kind);
    const fields = try decodeBlock(a, trailers.payload);
    try expectField(fields, "grpc-status", want_status);
    try expectField(fields, "grpc-message", want_message);
}

test "a request that is not well formed is answered with a status, and the handler is not called" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // No message at all.
    try finishedWith(a, "", "13", "the request holds no message", 0);
    // Four octets: not a whole prefix.
    try finishedWith(a, "\x00\x00\x00\x00", "13", "the request ends inside a message prefix", 0);
    // A compressed message (flag 1) is refused as unimplemented; any other flag is a malformed message.
    try finishedWith(a, "\x01\x00\x00\x00\x00", "12", "compressed messages are not supported", 0);
    try finishedWith(a, "\x02\x00\x00\x00\x00", "13", "the request holds a message with a bad compressed flag", 0);
    // A length longer than what follows.
    try finishedWith(a, "\x00\x00\x00\x00\x05abc", "13", "the request ends inside a message", 0);
    // The first message is good, the second is cut: the handler has seen the first (and holds its call, which the cut message's status then ends).
    try finishedWith(a, "\x00\x00\x00\x00\x01x\x00\x00", "13", "the request ends inside a message prefix", 1);
}

test "an empty message is a message" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const input = try concat(a, &.{
        try hello(a),
        try headersFrame(a, h2.flag_end_headers, 1, "/p/M"),
        try frame(a, h2.frame_data, h2.flag_end_stream, 1, try message(a, "")),
    });
    var rec: Rec = .{ .a = a, .mode = .echo };
    const run = try Run.init(a, &rec, input);
    defer run.deinit();
    try run.conn.serve();
    try t.expectEqual(@as(usize, 1), rec.requests.items.len);
    try t.expectEqual(@as(usize, 0), rec.requests.items[0].len);
}

// ---- the frames the server reads ------------------------------------------------------------------------------------------------------------

/// Runs `serve` over `input` and returns its result with the frames written.
fn serveResult(a: std.mem.Allocator, rec: *Rec, input: []const u8) !struct { run: *Run, result: ?h2.Error } {
    const run = try Run.init(a, rec, input);
    run.conn.serve() catch |e| return .{ .run = run, .result = e };
    return .{ .run = run, .result = null };
}

fn expectServeError(a: std.mem.Allocator, input: []const u8, want: h2.Error, goaway: ?h2.ErrorCode) !void {
    var rec: Rec = .{ .a = a };
    const r = try serveResult(a, &rec, input);
    defer r.run.deinit();
    try t.expectEqual(@as(?h2.Error, want), r.result);
    const got = try r.run.frames();
    if (goaway) |code| {
        const last = got[got.len - 1];
        try t.expectEqual(h2.frame_goaway, last.kind);
        try t.expectEqual(@intFromEnum(code), sentCode(last));
    } else {
        for (got) |f| try t.expect(f.kind != h2.frame_goaway);
    }
}

test "the preface: wrong octets, and a stream that ends inside it or before it" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try expectServeError(a, "GET / HTTP/1.1\r\nHost: x\r\n\r\n", error.BadPreface, .protocol_error);
    try expectServeError(a, h2.preface[0..10], error.UnexpectedEof, null);
    try expectServeError(a, "", error.UnexpectedEof, null);
}

test "the first frame must be SETTINGS" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try expectServeError(a, try concat(a, &.{ h2.preface, try frame(a, h2.frame_ping, 0, 0, "12345678") }), error.Protocol, .protocol_error);
}

test "a stream that ends inside a frame header or inside a payload is an unexpected end, and a frame over 16384 octets is too large" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const ok = try hello(a);
    try expectServeError(a, try concat(a, &.{ ok, "\x00\x00\x08\x06" }), error.UnexpectedEof, null);
    try expectServeError(a, try concat(a, &.{ ok, "\x00\x00\x08\x06\x00\x00\x00\x00\x00ab" }), error.UnexpectedEof, null);
    try expectServeError(a, try concat(a, &.{ ok, &h2.encodeHeader(.{ .length = 16385, .kind = h2.frame_data, .flags = 0, .stream = 1 }) }), error.FrameSize, .frame_size_error);
}

/// Reads like a `Pipe` while it has input, and fails when it is used up.
fn readThenFail(ctx: *anyopaque, buf: []u8) anyerror!usize {
    const pipe: *Pipe = @ptrCast(@alignCast(ctx));
    if (pipe.pos == pipe.input.len) return error.ConnectionResetByPeer;
    return Pipe.read(ctx, buf);
}

test "a socket that fails to read ends the connection without a GOAWAY, wherever it fails" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var rec: Rec = .{ .a = a };
    // In the preface.
    const first = try Run.init(a, &rec, try hello(a));
    defer first.deinit();
    first.pipe.fail_read = true;
    try t.expectError(error.ConnectionClosed, first.conn.serve());
    // Between frames: the preface and the settings are read, the next read fails.
    const second = try Run.init(a, &rec, try hello(a));
    defer second.deinit();
    second.conn.io.read_fn = readThenFail;
    try t.expectError(error.ConnectionClosed, second.conn.serve());
    // Inside a frame: a header that promises 8 octets, then a failure.
    const third = try Run.init(a, &rec, try concat(a, &.{ try hello(a), "\x00\x00\x08\x06\x00\x00\x00\x00\x00" }));
    defer third.deinit();
    third.conn.io.read_fn = readThenFail;
    try t.expectError(error.ConnectionClosed, third.conn.serve());
    for (try third.frames()) |f| try t.expect(f.kind != h2.frame_goaway);
}

test "a socket that fails to write ends the connection, and every call of it is closed" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var rec: Rec = .{ .a = a };
    const run = try Run.init(a, &rec, try unaryInput(a));
    defer run.deinit();
    run.pipe.fail_write = true;
    // Our SETTINGS is the first write.
    try t.expectError(error.ConnectionClosed, run.conn.serve());
    try t.expect(run.conn.isDead());
    const call = run.conn.callFor(1);
    try t.expectError(error.ConnectionClosed, call.send("x"));
    try t.expectError(error.ConnectionClosed, call.finish(0, ""));
}

test "a call answered after its connection ended is closed" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var rec: Rec = .{ .a = a, .mode = .hold };
    const run = try Run.init(a, &rec, try unaryInput(a));
    defer run.deinit();
    try run.conn.serve();
    try t.expectEqual(@as(usize, 1), rec.held.items.len);
    // The connection ended with `serve`: its calls are closed for good.
    try t.expectError(error.ConnectionClosed, rec.held.items[0].send("late"));
    try t.expectError(error.ConnectionClosed, rec.held.items[0].finish(0, ""));
}

test "PING is answered with the same eight octets and the ACK flag; an acknowledgement is not" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var rec: Rec = .{ .a = a };
    const input = try concat(a, &.{
        try hello(a),
        try frame(a, h2.frame_ping, 0, 0, "abcdefgh"),
        try frame(a, h2.frame_ping, h2.flag_ack, 0, "ijklmnop"),
    });
    const run = try Run.init(a, &rec, input);
    defer run.deinit();
    try run.conn.serve();
    const got = try run.frames();
    try expectKinds(got, &.{ h2.frame_settings, h2.frame_settings, h2.frame_ping });
    try t.expectEqual(h2.flag_ack, got[2].flags);
    try t.expectEqualStrings("abcdefgh", got[2].payload);
}

test "PING on a stream, or of the wrong length, is refused" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try expectServeError(a, try concat(a, &.{ try hello(a), try frame(a, h2.frame_ping, 0, 1, "abcdefgh") }), error.Protocol, .protocol_error);
    try expectServeError(a, try concat(a, &.{ try hello(a), try frame(a, h2.frame_ping, 0, 0, "abc") }), error.FrameSize, .frame_size_error);
}

test "SETTINGS: an acknowledgement carries nothing, a payload is whole settings, the values have their ranges, a stream has none" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const h = try hello(a);
    // An acknowledgement of ours is quietly taken.
    var rec: Rec = .{ .a = a };
    const ok = try serveResult(a, &rec, try concat(a, &.{ h, try frame(a, h2.frame_settings, h2.flag_ack, 0, "") }));
    defer ok.run.deinit();
    try t.expectEqual(@as(?h2.Error, null), ok.result);
    try expectServeError(a, try concat(a, &.{ h, try frame(a, h2.frame_settings, h2.flag_ack, 0, "123456") }), error.FrameSize, .frame_size_error);
    try expectServeError(a, try concat(a, &.{ h, try frame(a, h2.frame_settings, 0, 0, "12345") }), error.FrameSize, .frame_size_error);
    try expectServeError(a, try concat(a, &.{ h, try frame(a, h2.frame_settings, 0, 3, "") }), error.Protocol, .protocol_error);
    // ENABLE_PUSH is 0 or 1; the window is at most 2^31 - 1; the frame size is 16384 to 2^24 - 1.
    try expectServeError(a, try concat(a, &.{ h, try frame(a, h2.frame_settings, 0, 0, "\x00\x02\x00\x00\x00\x02") }), error.Protocol, .protocol_error);
    try expectServeError(a, try concat(a, &.{ h, try frame(a, h2.frame_settings, 0, 0, "\x00\x04\x80\x00\x00\x00") }), error.FlowControl, .flow_control_error);
    try expectServeError(a, try concat(a, &.{ h, try frame(a, h2.frame_settings, 0, 0, "\x00\x05\x00\x00\x3f\xff") }), error.Protocol, .protocol_error);
    try expectServeError(a, try concat(a, &.{ h, try frame(a, h2.frame_settings, 0, 0, "\x00\x05\x01\x00\x00\x00") }), error.Protocol, .protocol_error);
    // Valid ones, and one this end has no use for, are taken and acknowledged: push off, a table size, a frame size of 32768.
    var rec2: Rec = .{ .a = a };
    const run = try Run.init(a, &rec2, try concat(a, &.{ h, try frame(a, h2.frame_settings, 0, 0, "\x00\x02\x00\x00\x00\x00\x00\x01\x00\x00\x10\x00\x00\x05\x00\x00\x80\x00") }));
    defer run.deinit();
    try run.conn.serve();
    try t.expectEqual(@as(u32, 32768), run.conn.peer_max_frame);
    const got = try run.frames();
    try expectKinds(got, &.{ h2.frame_settings, h2.frame_settings, h2.frame_settings });
    try t.expectEqual(h2.flag_ack, got[2].flags);
}

test "WINDOW_UPDATE: the length, the increment, and the overflow of a window" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const h = try hello(a);
    try expectServeError(a, try concat(a, &.{ h, try frame(a, h2.frame_window_update, 0, 0, "abc") }), error.FrameSize, .frame_size_error);
    // An increment of 0 on the connection is an error; on a stream it resets the stream (and on an unknown stream it is nothing).
    try expectServeError(a, try concat(a, &.{ h, try frame(a, h2.frame_window_update, 0, 0, "\x00\x00\x00\x00") }), error.Protocol, .protocol_error);
    // The connection window is 65535: 2^31 - 1 more overflows it.
    try expectServeError(a, try concat(a, &.{ h, try frame(a, h2.frame_window_update, 0, 0, "\x7f\xff\xff\xff") }), error.FlowControl, .flow_control_error);
    var rec: Rec = .{ .a = a, .mode = .hold };
    const open = try concat(a, &.{ h, try headersFrame(a, h2.flag_end_headers, 1, "/p/M") });
    const input = try concat(a, &.{
        open,
        try frame(a, h2.frame_window_update, 0, 1, "\x00\x00\x00\x00"),
        try frame(a, h2.frame_window_update, 0, 9, "\x00\x00\x00\x00"),
        try frame(a, h2.frame_window_update, 0, 9, "\x00\x00\x00\x01"),
        try frame(a, h2.frame_window_update, 0, 0, "\x00\x00\x00\x01"),
        try frame(a, h2.frame_window_update, 0, 1, "\x00\x00\x10\x00"),
    });
    const run = try Run.init(a, &rec, input);
    defer run.deinit();
    try run.conn.serve();
    const got = try run.frames();
    // The stream was reset for its zero increment; the later update of it finds it gone and is ignored.
    try expectKinds(got, &.{ h2.frame_settings, h2.frame_settings, h2.frame_rst_stream });
    try t.expectEqual(@as(u32, 1), sentCode(got[2]));
    try t.expectEqual(@as(i64, 65536), run.conn.send_window);
}

test "a stream window that overflows resets the stream" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var rec: Rec = .{ .a = a, .mode = .hold };
    const input = try concat(a, &.{
        try hello(a),
        try headersFrame(a, h2.flag_end_headers, 1, "/p/M"),
        try frame(a, h2.frame_window_update, 0, 1, "\x7f\xff\xff\xff"),
    });
    const run = try Run.init(a, &rec, input);
    defer run.deinit();
    try run.conn.serve();
    const got = try run.frames();
    try expectKinds(got, &.{ h2.frame_settings, h2.frame_settings, h2.frame_rst_stream });
    try t.expectEqual(@as(u32, 3), sentCode(got[2]));
    try t.expectEqual(@as(u32, 0), run.conn.streams.count());
}

test "a new initial window moves the window of every open stream, and may not overflow it" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var rec: Rec = .{ .a = a, .mode = .hold };
    const open = try concat(a, &.{ try hello(a), try headersFrame(a, h2.flag_end_headers, 1, "/p/M") });
    // Down to 100: the stream's 65535 becomes 100.
    const down = try Run.init(a, &rec, try concat(a, &.{ open, try frame(a, h2.frame_settings, 0, 0, "\x00\x04\x00\x00\x00\x64") }));
    defer down.deinit();
    try down.conn.serve();
    try t.expectEqual(@as(i64, 100), down.conn.peer_initial_window);
    // The stream is still there (it is removed when it is finished): its window moved with the setting.
    var it = down.conn.streams.valueIterator();
    try t.expectEqual(@as(i64, 100), it.next().?.*.send_window);
    // A window of 2^31 - 1 for a stream that was given 16 more already would pass the largest window.
    const input = try concat(a, &.{
        open,
        try frame(a, h2.frame_window_update, 0, 1, "\x00\x00\x00\x10"),
        try frame(a, h2.frame_settings, 0, 0, "\x00\x04\x7f\xff\xff\xff"),
    });
    try expectServeError(a, input, error.FlowControl, .flow_control_error);
}

test "RST_STREAM removes the stream; its length and stream are checked" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const h = try hello(a);
    try expectServeError(a, try concat(a, &.{ h, try frame(a, h2.frame_rst_stream, 0, 0, "\x00\x00\x00\x08") }), error.Protocol, .protocol_error);
    try expectServeError(a, try concat(a, &.{ h, try frame(a, h2.frame_rst_stream, 0, 1, "\x00\x00\x08") }), error.FrameSize, .frame_size_error);
    var rec: Rec = .{ .a = a, .mode = .hold };
    const input = try concat(a, &.{
        h,
        try headersFrame(a, h2.flag_end_headers, 1, "/p/M"),
        try frame(a, h2.frame_data, h2.flag_end_stream, 1, try message(a, "x")),
        try frame(a, h2.frame_rst_stream, 0, 1, "\x00\x00\x00\x08"),
    });
    const run = try Run.init(a, &rec, input);
    defer run.deinit();
    try run.conn.serve();
    try t.expectEqual(@as(u32, 0), run.conn.streams.count());
    // The handler held its call, and the connection is over.
    try t.expectError(error.ConnectionClosed, rec.held.items[0].send("x"));
}

test "a call of a stream that is not there is closed while the connection lives" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var rec: Rec = .{ .a = a, .mode = .hold };
    const run = try Run.init(a, &rec, "");
    defer run.deinit();
    try run.conn.onFrame(.{ .length = 0, .kind = h2.frame_settings, .flags = 0, .stream = 0 }, "");
    try run.conn.onFrame(.{ .length = 0, .kind = h2.frame_rst_stream, .flags = 0, .stream = 1 }, "\x00\x00\x00\x08");
    const call = run.conn.callFor(1);
    try t.expectError(error.StreamClosed, call.send("x"));
    try t.expectError(error.StreamClosed, call.finish(0, ""));
}

test "GOAWAY from the peer ends the connection in order; PRIORITY is checked and ignored; PUSH_PROMISE and unknown types" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const h = try hello(a);
    var rec: Rec = .{ .a = a };
    const bye = try serveResult(a, &rec, try concat(a, &.{ h, try frame(a, h2.frame_goaway, 0, 0, "\x00\x00\x00\x00\x00\x00\x00\x00"), try frame(a, h2.frame_ping, 0, 0, "12345678") }));
    defer bye.run.deinit();
    try t.expectEqual(@as(?h2.Error, null), bye.result);
    // Nothing after the GOAWAY was read: no PING answer.
    try expectKinds(try bye.run.frames(), &.{ h2.frame_settings, h2.frame_settings });
    try expectServeError(a, try concat(a, &.{ h, try frame(a, h2.frame_priority, 0, 0, "\x00\x00\x00\x00\x10") }), error.Protocol, .protocol_error);
    try expectServeError(a, try concat(a, &.{ h, try frame(a, h2.frame_priority, 0, 1, "\x00\x00\x00\x00") }), error.FrameSize, .frame_size_error);
    try expectServeError(a, try concat(a, &.{ h, try frame(a, h2.frame_push_promise, 0, 1, "\x00\x00\x00\x02") }), error.Protocol, .protocol_error);
    // A type from the future is read and dropped.
    const fine = try serveResult(a, &rec, try concat(a, &.{ h, try frame(a, 0xee, 0, 0, "whatever"), try frame(a, h2.frame_priority, 0, 1, "\x00\x00\x00\x00\x10") }));
    defer fine.run.deinit();
    try t.expectEqual(@as(?h2.Error, null), fine.result);
}

// ---- header blocks and the order of frames ------------------------------------------------------------------------------------------------

test "a header block: on stream 0, an even stream, without a path, undecodable, or a late one for a finished stream" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const h = try hello(a);
    try expectServeError(a, try concat(a, &.{ h, try frame(a, h2.frame_headers, h2.flag_end_headers, 0, try requestBlock(a, "/p/M")) }), error.Protocol, .protocol_error);
    try expectServeError(a, try concat(a, &.{ h, try headersFrame(a, h2.flag_end_headers, 2, "/p/M") }), error.Protocol, .protocol_error);
    // Index 0 is not a header field.
    try expectServeError(a, try concat(a, &.{ h, try frame(a, h2.frame_headers, h2.flag_end_headers, 1, "\x80") }), error.Compression, .compression_error);
    // Padding that takes the whole payload, or a payload with no pad length, or with fewer than the five priority octets.
    try expectServeError(a, try concat(a, &.{ h, try frame(a, h2.frame_headers, h2.flag_end_headers | h2.flag_padded, 1, "\x05abc") }), error.Protocol, .protocol_error);
    try expectServeError(a, try concat(a, &.{ h, try frame(a, h2.frame_headers, h2.flag_end_headers | h2.flag_padded, 1, "") }), error.FrameSize, .frame_size_error);
    try expectServeError(a, try concat(a, &.{ h, try frame(a, h2.frame_headers, h2.flag_end_headers | h2.flag_priority, 1, "\x00\x00") }), error.FrameSize, .frame_size_error);
    // No `:path`: the stream is reset and never opened; the connection goes on.
    var no_path: std.ArrayList(u8) = .empty;
    try hpack.encodeField(&no_path, a, ":method", "POST");
    var rec: Rec = .{ .a = a };
    const r = try serveResult(a, &rec, try concat(a, &.{ h, try frame(a, h2.frame_headers, h2.flag_end_headers, 1, no_path.items) }));
    defer r.run.deinit();
    try t.expectEqual(@as(?h2.Error, null), r.result);
    const got = try r.run.frames();
    try expectKinds(got, &.{ h2.frame_settings, h2.frame_settings, h2.frame_rst_stream });
    try t.expectEqual(@as(u32, 1), sentCode(got[2]));
    // Stream 1 answered and gone, then a header block for it again: decoded, dropped, no error.
    var rec2: Rec = .{ .a = a };
    const again = try serveResult(a, &rec2, try concat(a, &.{
        h,
        try headersFrame(a, h2.flag_end_headers | h2.flag_end_stream, 1, "/p/M"),
        try headersFrame(a, h2.flag_end_headers, 1, "/p/M"),
    }));
    defer again.run.deinit();
    try t.expectEqual(@as(?h2.Error, null), again.result);
}

test "trailers of a request must end it" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try expectServeError(a, try concat(a, &.{
        try hello(a),
        try headersFrame(a, h2.flag_end_headers, 1, "/p/M"),
        try headersFrame(a, h2.flag_end_headers, 1, "/p/M"),
    }), error.Protocol, .protocol_error);
}

test "a header block continued: only by CONTINUATION of the same stream, and not forever" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const h = try hello(a);
    const block = try requestBlock(a, "/p/M");
    // CONTINUATION with nothing to continue.
    try expectServeError(a, try concat(a, &.{ h, try frame(a, h2.frame_continuation, h2.flag_end_headers, 1, block) }), error.Protocol, .protocol_error);
    // Another frame in the middle, and a CONTINUATION of another stream.
    try expectServeError(a, try concat(a, &.{ h, try frame(a, h2.frame_headers, 0, 1, block[0..3]), try frame(a, h2.frame_ping, 0, 0, "12345678") }), error.Protocol, .protocol_error);
    try expectServeError(a, try concat(a, &.{ h, try frame(a, h2.frame_headers, 0, 1, block[0..3]), try frame(a, h2.frame_continuation, h2.flag_end_headers, 3, block[3..]) }), error.Protocol, .protocol_error);
    // Three fragments, the middle one without END_HEADERS, ending the request on the first HEADERS's END_STREAM.
    var rec: Rec = .{ .a = a, .mode = .echo };
    const r = try serveResult(a, &rec, try concat(a, &.{
        h,
        try frame(a, h2.frame_headers, h2.flag_end_stream, 1, block[0..3]),
        try frame(a, h2.frame_continuation, 0, 1, block[3..6]),
        try frame(a, h2.frame_continuation, h2.flag_end_headers, 1, block[6..]),
    }));
    defer r.run.deinit();
    try t.expectEqual(@as(?h2.Error, null), r.result);
    // The request ended with no message: answered with a status.
    try t.expectEqual(@as(usize, 0), rec.requests.items.len);
}

test "a header block that grows past the limit is refused, at its first fragment and at a later one" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var rec: Rec = .{ .a = a };
    const run = try Run.init(a, &rec, "");
    defer run.deinit();
    try run.conn.onFrame(.{ .length = 0, .kind = h2.frame_settings, .flags = 0, .stream = 0 }, "");
    const big = try a.alloc(u8, h2.max_header_block + 1);
    @memset(big, 0);
    try t.expectError(error.HeaderListTooLarge, run.conn.onFrame(.{ .length = 0, .kind = h2.frame_headers, .flags = 0, .stream = 1 }, big));
    const half = big[0 .. h2.max_header_block / 2 + 1];
    try run.conn.onFrame(.{ .length = 0, .kind = h2.frame_headers, .flags = 0, .stream = 1 }, half);
    try t.expectError(error.HeaderListTooLarge, run.conn.onFrame(.{ .length = 0, .kind = h2.frame_continuation, .flags = 0, .stream = 1 }, half));
}

// ---- DATA ------------------------------------------------------------------------------------------------------------------------------------

test "DATA on stream 0, on a stream never opened, or with bad padding is an error" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const h = try hello(a);
    try expectServeError(a, try concat(a, &.{ h, try frame(a, h2.frame_data, 0, 0, "x") }), error.Protocol, .protocol_error);
    try expectServeError(a, try concat(a, &.{ h, try frame(a, h2.frame_data, 0, 1, "x") }), error.Protocol, .protocol_error);
    const open = try concat(a, &.{ h, try headersFrame(a, h2.flag_end_headers, 1, "/p/M") });
    try expectServeError(a, try concat(a, &.{ open, try frame(a, h2.frame_data, h2.flag_padded, 1, "\x09ab") }), error.Protocol, .protocol_error);
    try expectServeError(a, try concat(a, &.{ open, try frame(a, h2.frame_data, h2.flag_padded, 1, "") }), error.FrameSize, .frame_size_error);
}

test "DATA for a stream that is finished, or after the request ended, is given back and the stream reset as closed" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var rec: Rec = .{ .a = a, .mode = .hold };
    const input = try concat(a, &.{
        try hello(a),
        try headersFrame(a, h2.flag_end_headers, 1, "/p/M"),
        try frame(a, h2.frame_data, h2.flag_end_stream, 1, try message(a, "x")),
        try frame(a, h2.frame_data, 0, 1, "late"),
    });
    const run = try Run.init(a, &rec, input);
    defer run.deinit();
    try run.conn.serve();
    const got = try run.frames();
    // The settings, the first DATA's two updates, then the late DATA's connection update and the reset.
    try expectKinds(got, &.{ h2.frame_settings, h2.frame_settings, h2.frame_window_update, h2.frame_window_update, h2.frame_window_update, h2.frame_rst_stream });
    try t.expectEqual(@as(u32, 5), sentCode(got[5]));
    try t.expectEqual(@as(usize, 1), rec.requests.items.len);
}

test "a request over the limit is reset, and its stream is gone" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var rec: Rec = .{ .a = a, .mode = .hold };
    const input = try concat(a, &.{
        try hello(a),
        try headersFrame(a, h2.flag_end_headers, 1, "/p/M"),
        try frame(a, h2.frame_data, 0, 1, "0123456789"),
    });
    const run = try Run.init(a, &rec, input);
    defer run.deinit();
    run.conn.max_request = 5;
    try run.conn.serve();
    const got = try run.frames();
    try t.expectEqual(h2.frame_rst_stream, got[got.len - 1].kind);
    try t.expectEqual(@as(u32, 11), sentCode(got[got.len - 1]));
    try t.expectEqual(@as(u32, 0), run.conn.streams.count());
    try t.expectEqual(@as(usize, 0), rec.requests.items.len);
}

// ---- answering ------------------------------------------------------------------------------------------------------------------------------

/// A connection with one open request (stream 1, answered later), driven frame by frame by the test: the thread of the test is its reader.
pub fn openOne(a: std.mem.Allocator, rec: *Rec, peer_settings: []const u8) !*Run {
    const run = try Run.init(a, rec, "");
    try run.conn.onFrame(.{ .length = 0, .kind = h2.frame_settings, .flags = 0, .stream = 0 }, peer_settings);
    try run.conn.onFrame(.{ .length = 0, .kind = h2.frame_headers, .flags = h2.flag_end_headers, .stream = 1 }, try requestBlock(a, "/p/M"));
    try run.conn.onFrame(.{ .length = 0, .kind = h2.frame_data, .flags = h2.flag_end_stream, .stream = 1 }, try message(a, "request"));
    return run;
}

test "a call answered later, with several messages, then its status and a message with a percent sign" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var rec: Rec = .{ .a = a, .mode = .hold };
    const run = try openOne(a, &rec, "");
    defer run.deinit();
    const call = rec.held.items[0];
    run.pipe.out.clearRetainingCapacity();
    try call.send("first");
    try call.send("second");
    try call.finish(9, "100% sure\n");
    try t.expectError(error.StreamClosed, call.finish(0, ""));
    try t.expectError(error.StreamClosed, call.send("third"));
    const got = try run.frames();
    try expectKinds(got, &.{ h2.frame_headers, h2.frame_data, h2.frame_data, h2.frame_headers });
    try t.expectEqualSlices(u8, "\x00\x00\x00\x00\x06second", got[2].payload);
    const trail = try decodeBlock(a, got[3].payload);
    try expectField(trail, "grpc-status", "9");
    try expectField(trail, "grpc-message", "100%25 sure%0A");
}

test "a message larger than a frame goes out in frames of the peer's size" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var rec: Rec = .{ .a = a, .mode = .hold };
    const run = try openOne(a, &rec, "");
    defer run.deinit();
    const big = try a.alloc(u8, 40000);
    @memset(big, 'z');
    run.pipe.out.clearRetainingCapacity();
    try rec.held.items[0].send(big);
    const got = try run.frames();
    try expectKinds(got, &.{ h2.frame_headers, h2.frame_data, h2.frame_data, h2.frame_data });
    try t.expectEqual(@as(usize, 16384), got[1].payload.len);
    try t.expectEqual(@as(usize, 16384), got[2].payload.len);
    try t.expectEqual(@as(usize, 40005 - 2 * 16384), got[3].payload.len);
    try t.expectEqual(@as(i64, 65535 - 40005), run.conn.send_window);
}

test "a send that has no window on the reader's own thread fails instead of waiting for itself" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // The peer's initial window is 1 octet: the handler's send cannot finish, and it is called on the reader.
    const input = try concat(a, &.{
        h2.preface,
        try settings(a, "\x00\x04\x00\x00\x00\x01"),
        try headersFrame(a, h2.flag_end_headers, 1, "/p/M"),
        try frame(a, h2.frame_data, h2.flag_end_stream, 1, try message(a, "hello")),
    });
    var rec: Rec = .{ .a = a, .mode = .send_only };
    const run = try Run.init(a, &rec, input);
    defer run.deinit();
    try run.conn.serve();
    try t.expectEqual(@as(?h2.Error, error.WindowExhausted), rec.send_error);
}

const Sender = struct {
    call: h2.Call,
    msg: []const u8,
    err: ?h2.Error = null,

    fn run(self: *Sender) void {
        self.call.send(self.msg) catch |e| {
            self.err = e;
        };
    }
};

/// Returns once `n` senders wait for a window of `conn`.
fn waitBlocked(conn: *h2.Conn, n: u32) void {
    while (true) {
        conn.mutex.lock();
        const b = conn.blocked;
        conn.mutex.unlock();
        if (b == n) return;
        std.Thread.yield() catch {};
    }
}

fn dataBytes(a: std.mem.Allocator, run: *Run) ![]u8 {
    var all: std.ArrayList(u8) = .empty;
    for (try run.frames()) |f| {
        if (f.kind == h2.frame_data) try all.appendSlice(a, f.payload);
    }
    return all.items;
}

test "a sender waits for the stream's window and goes on when a WINDOW_UPDATE gives it" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var rec: Rec = .{ .a = a, .mode = .hold };
    // The peer's initial window is 10 octets.
    const run = try openOne(a, &rec, "\x00\x04\x00\x00\x00\x0a");
    defer run.deinit();
    run.pipe.out.clearRetainingCapacity();
    // Another thread than the sender is the reader: the sender may wait.
    run.conn.reader_id = std.math.maxInt(std.Thread.Id);
    var sender: Sender = .{ .call = rec.held.items[0], .msg = "0123456789012345678901234567" };
    const th = try std.Thread.spawn(.{}, Sender.run, .{&sender});
    waitBlocked(run.conn, 1);
    try run.conn.onFrame(.{ .length = 0, .kind = h2.frame_window_update, .flags = 0, .stream = 1 }, "\x00\x00\x00\x64");
    th.join();
    try t.expectEqual(@as(?h2.Error, null), sender.err);
    const got = try run.frames();
    try expectKinds(got, &.{ h2.frame_headers, h2.frame_data, h2.frame_data });
    try t.expectEqual(@as(usize, 10), got[1].payload.len);
    try t.expectEqualSlices(u8, "\x00\x00\x00\x00\x1c0123456789012345678901234567", try dataBytes(a, run));
}

test "a sender waits for the connection's window, which a WINDOW_UPDATE on stream 0 gives" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var rec: Rec = .{ .a = a, .mode = .hold };
    // The streams may take 1 MiB; the connection 65535 octets.
    const run = try openOne(a, &rec, "\x00\x04\x00\x10\x00\x00");
    defer run.deinit();
    run.pipe.out.clearRetainingCapacity();
    const big = try a.alloc(u8, 70000);
    @memset(big, 'q');
    var sender: Sender = .{ .call = rec.held.items[0], .msg = big };
    const th = try std.Thread.spawn(.{}, Sender.run, .{&sender});
    waitBlocked(run.conn, 1);
    try run.conn.onFrame(.{ .length = 0, .kind = h2.frame_window_update, .flags = 0, .stream = 0 }, "\x00\x00\x13\x88");
    th.join();
    try t.expectEqual(@as(?h2.Error, null), sender.err);
    const sent = try dataBytes(a, run);
    try t.expectEqual(@as(usize, 70005), sent.len);
    try t.expectEqualSlices(u8, big, sent[5..]);
}

test "a sender that waits is told when its stream is reset, and when the connection dies" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var rec: Rec = .{ .a = a, .mode = .hold };
    const run = try openOne(a, &rec, "\x00\x04\x00\x00\x00\x01");
    defer run.deinit();
    var reset: Sender = .{ .call = rec.held.items[0], .msg = "abc" };
    const th = try std.Thread.spawn(.{}, Sender.run, .{&reset});
    waitBlocked(run.conn, 1);
    try run.conn.onFrame(.{ .length = 0, .kind = h2.frame_rst_stream, .flags = 0, .stream = 1 }, "\x00\x00\x00\x08");
    th.join();
    try t.expectEqual(@as(?h2.Error, error.StreamClosed), reset.err);

    // A second request, and the connection dies under its sender.
    try run.conn.onFrame(.{ .length = 0, .kind = h2.frame_headers, .flags = h2.flag_end_headers, .stream = 3 }, try requestBlock(a, "/p/M"));
    try run.conn.onFrame(.{ .length = 0, .kind = h2.frame_data, .flags = h2.flag_end_stream, .stream = 3 }, try message(a, "request"));
    var dying: Sender = .{ .call = rec.held.items[1], .msg = "abc" };
    // The window of a new stream is the setting's 1 octet: the sender waits.
    const th2 = try std.Thread.spawn(.{}, Sender.run, .{&dying});
    waitBlocked(run.conn, 1);
    run.conn.markDead();
    th2.join();
    try t.expectEqual(@as(?h2.Error, error.ConnectionClosed), dying.err);
}

test "a connection with calls unanswered is freed without a leak" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var rec: Rec = .{ .a = a, .mode = .hold };
    const run = try openOne(a, &rec, "");
    defer run.deinit();
    try t.expectEqual(@as(u32, 1), run.conn.streams.count());
    // And a request that has not ended, with its path and body still in the stream.
    try run.conn.onFrame(.{ .length = 0, .kind = h2.frame_headers, .flags = h2.flag_end_headers, .stream = 3 }, try requestBlock(a, "/p/N"));
    try run.conn.onFrame(.{ .length = 0, .kind = h2.frame_data, .flags = 0, .stream = 3 }, "partial");
    try t.expectEqual(@as(u32, 2), run.conn.streams.count());
}

test "a finish whose write fails reports the connection closed" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var rec: Rec = .{ .a = a, .mode = .hold };
    const run = try openOne(a, &rec, "");
    defer run.deinit();
    run.pipe.fail_write = true;
    try t.expectError(error.ConnectionClosed, rec.held.items[0].finish(0, ""));
    try t.expect(run.conn.isDead());
}

// ---- running out of memory -------------------------------------------------------------------------------------------------------------------

test "a connection that runs out of memory wherever it is frees what it had and says so" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const input = try concat(a, &.{
        try hello(a),
        try frame(a, h2.frame_headers, h2.flag_end_stream, 1, (try requestBlock(a, "/p/M"))[0..2]),
        try frame(a, h2.frame_continuation, h2.flag_end_headers, 1, (try requestBlock(a, "/p/M"))[2..]),
        try headersFrame(a, h2.flag_end_headers, 3, "/p/N"),
        try frame(a, h2.frame_data, h2.flag_end_stream, 3, try message(a, "ping")),
    });
    var fail_index: usize = 0;
    var finished = false;
    while (!finished) : (fail_index += 1) {
        var failing = std.testing.FailingAllocator.init(t.allocator, .{ .fail_index = fail_index });
        var rec: Rec = .{ .a = a, .mode = .echo };
        var pipe: Pipe = .{ .a = a, .input = input };
        const conn = h2.Conn.create(failing.allocator(), pipe.io(), rec.handler(), 1) catch |e| {
            try t.expect(e == error.OutOfMemory);
            continue;
        };
        defer conn.destroy();
        conn.serve() catch |e| {
            try t.expect(e == error.OutOfMemory);
            continue;
        };
        finished = true;
    }
    try t.expect(fail_index > 5);
}
