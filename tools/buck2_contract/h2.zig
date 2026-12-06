//! h2.zig: the server side of HTTP/2 over cleartext with prior knowledge (h2c), as much of it as gRPC needs. One `Conn` serves one connection: it reads the
//! client's preface and frames on the thread that calls `serve` (the reader), answers SETTINGS, PING, WINDOW_UPDATE and RST_STREAM itself, decodes header
//! blocks with hpack.zig, assembles the length-prefixed gRPC messages of a request, and hands each to the `Handler` once the request has ended. A handler
//! answers with `Call.send` (one message) and `Call.finish` (the status), at once or later from any thread: every write to the connection is made under one
//! mutex, and a write that fails marks the connection dead for every later call without stopping anything else.
//!
//! The socket is behind `Io` (a read and a write function), so the state machine runs over byte buffers in the unit tests and over a socket in server.zig.
//!
//! What it does not do: it keeps no receive window of its own (it returns every octet of DATA it receives as a WINDOW_UPDATE at once, on the stream and on the
//! connection), it ignores stream priorities and the stream limit, and it never sends PUSH_PROMISE.

const std = @import("std");
const hpack = @import("hpack.zig");

/// What a client sends first.
pub const preface = "PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n";

pub const frame_data: u8 = 0;
pub const frame_headers: u8 = 1;
pub const frame_priority: u8 = 2;
pub const frame_rst_stream: u8 = 3;
pub const frame_settings: u8 = 4;
pub const frame_push_promise: u8 = 5;
pub const frame_ping: u8 = 6;
pub const frame_goaway: u8 = 7;
pub const frame_window_update: u8 = 8;
pub const frame_continuation: u8 = 9;

pub const flag_end_stream: u8 = 0x1;
pub const flag_ack: u8 = 0x1;
pub const flag_end_headers: u8 = 0x4;
pub const flag_padded: u8 = 0x8;
pub const flag_priority: u8 = 0x20;

/// The error codes of RFC 9113, section 7.
pub const ErrorCode = enum(u32) {
    no_error = 0,
    protocol_error = 1,
    /// INTERNAL_ERROR: an unexpected failure of this end, such as memory that ran out.
    unexpected_error = 2,
    flow_control_error = 3,
    stream_closed = 5,
    frame_size_error = 6,
    compression_error = 9,
    enhance_your_calm = 11,
};

/// The settings identifiers of RFC 9113, section 6.5.2.
pub const setting_header_table_size: u16 = 1;
pub const setting_enable_push: u16 = 2;
pub const setting_max_concurrent_streams: u16 = 3;
pub const setting_initial_window_size: u16 = 4;
pub const setting_max_frame_size: u16 = 5;

/// The largest window, and so the largest increment a window can take before it overflows.
pub const max_window: i64 = (1 << 31) - 1;
/// The default of SETTINGS_INITIAL_WINDOW_SIZE and the initial window of the connection.
pub const default_window: i64 = 65535;
/// The default of SETTINGS_MAX_FRAME_SIZE: the largest payload this end accepts, and the largest one it sends until the peer says more.
pub const default_frame_size: u32 = 16384;
/// The bounds a peer's SETTINGS_MAX_FRAME_SIZE must lie within.
pub const max_frame_size_limit: u32 = (1 << 24) - 1;
/// A header block (HEADERS and its CONTINUATION frames) over this is refused.
pub const max_header_block: usize = 256 * 1024;
/// A request's messages over this many octets are refused (`Conn.max_request`).
pub const default_max_request: usize = 64 * 1024 * 1024;
/// The window this end gives each stream (its SETTINGS_INITIAL_WINDOW_SIZE).
pub const our_stream_window: u32 = 1 << 20;
pub const our_max_streams: u32 = 1024;

pub const Error = error{
    OutOfMemory,
    /// The connection is gone: a read or a write failed, or `serve` has ended.
    ConnectionClosed,
    /// The stream is gone: finished, reset by the peer, or never there.
    StreamClosed,
    /// A send has to wait for the peer's window, and was called on the reader thread, which is the one that would read the update.
    WindowExhausted,
    /// The peer closed the connection inside a frame or inside its preface.
    UnexpectedEof,
    /// The first octets are not the preface.
    BadPreface,
    Protocol,
    FrameSize,
    Compression,
    FlowControl,
    HeaderListTooLarge,
    /// The peer sent GOAWAY: the connection is served no further.
    PeerGoaway,
};

/// The connection error code a failure is told to the peer with, or null when the peer is not told (the connection is already gone, or it ended in order).
pub fn goawayCode(e: Error) ?ErrorCode {
    return switch (e) {
        error.Protocol, error.BadPreface => .protocol_error,
        error.FrameSize => .frame_size_error,
        error.Compression => .compression_error,
        error.FlowControl => .flow_control_error,
        error.HeaderListTooLarge => .enhance_your_calm,
        error.OutOfMemory => .unexpected_error,
        error.ConnectionClosed, error.StreamClosed, error.WindowExhausted, error.UnexpectedEof, error.PeerGoaway => null,
    };
}

pub const FrameHeader = struct {
    length: u32,
    kind: u8,
    flags: u8,
    stream: u32,
};

pub fn encodeHeader(h: FrameHeader) [9]u8 {
    var b: [9]u8 = undefined;
    std.mem.writeInt(u24, b[0..3], @intCast(h.length), .big);
    b[3] = h.kind;
    b[4] = h.flags;
    std.mem.writeInt(u32, b[5..9], h.stream & 0x7fffffff, .big);
    return b;
}

/// The reserved bit of the stream identifier is dropped.
pub fn decodeHeader(b: *const [9]u8) FrameHeader {
    return .{
        .length = std.mem.readInt(u24, b[0..3], .big),
        .kind = b[3],
        .flags = b[4],
        .stream = std.mem.readInt(u32, b[5..9], .big) & 0x7fffffff,
    };
}

/// The socket as the connection sees it. `read` returns 0 at the end of the stream; either may fail with any error, which ends the connection.
pub const Io = struct {
    ctx: *anyopaque,
    read_fn: *const fn (ctx: *anyopaque, buf: []u8) anyerror!usize,
    write_fn: *const fn (ctx: *anyopaque, bytes: []const u8) anyerror!void,
};

/// One request being answered. A value: a handler that answers later keeps a copy. It is good until the call is finished or the connection ends, and not
/// after the connection's `destroy`.
pub const Call = struct {
    ctx: *anyopaque,
    stream: u32,
    /// The port of the peer's end of the connection (the proxy's upstream socket, for a connection through server.zig's proxy).
    peer_port: u16,
    send_fn: *const fn (ctx: *anyopaque, stream: u32, msg: []const u8) Error!void,
    finish_fn: *const fn (ctx: *anyopaque, stream: u32, status: u32, message: []const u8) Error!void,

    /// One response message, in a DATA frame (more than one if the peer's frame size or window is smaller than the message; it waits for the window).
    pub fn send(self: *const Call, msg: []const u8) Error!void {
        return self.send_fn(self.ctx, self.stream, msg);
    }

    /// The end of the call: the trailers with `grpc-status` and `grpc-message`. After it the call is closed, and a second `finish` is `StreamClosed`.
    pub fn finish(self: *const Call, status: u32, message: []const u8) Error!void {
        return self.finish_fn(self.ctx, self.stream, status, message);
    }
};

/// Called once per request message, on the reader thread, after the request ended. `call` and `request` are good until it returns: a handler that answers
/// later copies the call (`call.*`). `path` is the gRPC method (`/package.Service/Method`).
pub const Handler = struct {
    ctx: *anyopaque,
    call: *const fn (ctx: *anyopaque, call: *Call, path: []const u8, request: []const u8) void,
};

/// Appends `s` the way the `grpc-message` trailer carries it: octets outside 0x20 to 0x7e, and `%`, as `%XX`.
pub fn percentEncode(out: *std.ArrayList(u8), gpa: std.mem.Allocator, s: []const u8) std.mem.Allocator.Error!void {
    // The room for all of it first (three octets for an escaped one), then octets that need no more.
    var len: usize = 0;
    for (s) |c| len += if (plain(c)) 1 else 3;
    try out.ensureUnusedCapacity(gpa, len);
    const hex = "0123456789ABCDEF";
    for (s) |c| {
        if (plain(c)) {
            out.appendAssumeCapacity(c);
        } else {
            out.appendSliceAssumeCapacity(&.{ '%', hex[c >> 4], hex[c & 0xf] });
        }
    }
}

fn plain(c: u8) bool {
    return c >= 0x20 and c <= 0x7e and c != '%';
}

/// The octets after the pad length and before the padding of a PADDED frame's payload.
fn unpadded(payload: []const u8) Error![]const u8 {
    if (payload.len < 1) return error.FrameSize;
    const pad: usize = payload[0];
    if (pad >= payload.len) return error.Protocol;
    return payload[1 .. payload.len - pad];
}

const Stream = struct {
    id: u32,
    /// The `:path` of the request, until the request is handed to the handler.
    path: []u8,
    /// The octets of the request's DATA frames, until the request is handed to the handler.
    body: std.ArrayList(u8) = .empty,
    /// What the peer lets this end send on the stream.
    send_window: i64,
    /// The response's HEADERS have been written.
    headers_sent: bool = false,
    /// The request has ended (END_STREAM): it was handed to the handler.
    remote_ended: bool = false,
};

/// A request out of its stream, ready for the handler: the stream may be gone while the handler runs.
const Request = struct {
    id: u32,
    path: []u8,
    body: []u8,
};

/// The header block of every response's HEADERS, as `hpack.encodeField` writes `:status 200` (static entry 8) and `content-type: application/grpc` (literal
/// without indexing, the name by static entry 31, the value plain): it never changes, so it is written once, here.
pub const response_block = "\x88\x0f\x10\x10application/grpc";

pub const Conn = struct {
    gpa: std.mem.Allocator,
    io: Io,
    handler: Handler,
    peer_port: u16,

    /// Held for every write to the socket and for everything the senders and the reader share: `streams`, the send windows, `peer_*`, `dead`.
    mutex: std.Thread.Mutex = .{},
    /// Signalled when a window grows, a stream goes away or the connection dies: what a waiting sender sleeps on.
    cond: std.Thread.Condition = .{},
    /// Senders waiting for a window, for a test to see that one is.
    blocked: u32 = 0,
    dead: bool = false,
    streams: std.AutoHashMapUnmanaged(u32, *Stream) = .empty,
    /// What the peer lets this end send on the connection, and on a new stream; the largest frame it takes.
    send_window: i64 = default_window,
    peer_initial_window: i64 = default_window,
    peer_max_frame: u32 = default_frame_size,
    wbuf: std.ArrayList(u8) = .empty,
    /// The most octets of DATA one request may send before it is reset.
    max_request: usize = default_max_request,

    /// The thread that runs `serve`: a send that has to wait for a window cannot, on it.
    reader_id: ?std.Thread.Id = null,
    decoder: hpack.Decoder,
    rbuf: []u8,
    got_settings: bool = false,
    last_stream: u32 = 0,
    /// A header block continued by CONTINUATION frames: its stream (0 for none), END_STREAM from its HEADERS, and the fragments so far.
    cont_stream: u32 = 0,
    cont_end_stream: bool = false,
    cont_buf: std.ArrayList(u8) = .empty,

    pub fn create(gpa: std.mem.Allocator, io: Io, handler: Handler, peer_port: u16) std.mem.Allocator.Error!*Conn {
        const self = try gpa.create(Conn);
        errdefer gpa.destroy(self);
        const rbuf = try gpa.alloc(u8, default_frame_size);
        self.* = .{
            .gpa = gpa,
            .io = io,
            .handler = handler,
            .peer_port = peer_port,
            .decoder = hpack.Decoder.init(gpa, hpack.default_table_size),
            .rbuf = rbuf,
        };
        return self;
    }

    /// Frees the connection. Nothing may use it, or a call of it, afterwards, and `serve` has returned.
    pub fn destroy(self: *Conn) void {
        var it = self.streams.valueIterator();
        while (it.next()) |s| self.freeStream(s.*);
        self.streams.deinit(self.gpa);
        self.decoder.deinit();
        self.cont_buf.deinit(self.gpa);
        self.wbuf.deinit(self.gpa);
        self.gpa.free(self.rbuf);
        self.gpa.destroy(self);
    }

    fn freeStream(self: *Conn, s: *Stream) void {
        self.gpa.free(s.path);
        s.body.deinit(self.gpa);
        self.gpa.destroy(s);
    }

    pub fn isDead(self: *Conn) bool {
        self.mutex.lock();
        defer self.mutex.unlock();
        return self.dead;
    }

    /// Marks the connection dead and wakes every sender waiting on a window.
    pub fn markDead(self: *Conn) void {
        self.mutex.lock();
        defer self.mutex.unlock();
        self.dead = true;
        self.cond.broadcast();
    }

    // ---- writing ------------------------------------------------------------------------------------------------------------------------

    /// One frame to the socket. The mutex is held. A failed write marks the connection dead.
    fn writeFrame(self: *Conn, kind: u8, flags: u8, stream: u32, payload: []const u8) Error!void {
        if (self.dead) return error.ConnectionClosed;
        self.wbuf.clearRetainingCapacity();
        // A payload is never longer than the largest frame size (16 MiB less one): the callers hold it to the peer's frame size, or to a few octets.
        try self.wbuf.ensureTotalCapacity(self.gpa, 9 + payload.len);
        self.wbuf.appendSliceAssumeCapacity(&encodeHeader(.{ .length = @truncate(payload.len), .kind = kind, .flags = flags, .stream = stream }));
        self.wbuf.appendSliceAssumeCapacity(payload);
        self.io.write_fn(self.io.ctx, self.wbuf.items) catch {
            self.dead = true;
            self.cond.broadcast();
            return error.ConnectionClosed;
        };
    }

    fn writeSettings(self: *Conn) Error!void {
        var p: [12]u8 = undefined;
        std.mem.writeInt(u16, p[0..2], setting_max_concurrent_streams, .big);
        std.mem.writeInt(u32, p[2..6], our_max_streams, .big);
        std.mem.writeInt(u16, p[6..8], setting_initial_window_size, .big);
        std.mem.writeInt(u32, p[8..12], our_stream_window, .big);
        try self.writeFrame(frame_settings, 0, 0, &p);
    }

    fn writeWindowUpdate(self: *Conn, stream: u32, increment: usize) Error!void {
        var p: [4]u8 = undefined;
        std.mem.writeInt(u32, &p, @intCast(increment), .big);
        try self.writeFrame(frame_window_update, 0, stream, &p);
    }

    fn writeRst(self: *Conn, stream: u32, code: ErrorCode) Error!void {
        var p: [4]u8 = undefined;
        std.mem.writeInt(u32, &p, @intFromEnum(code), .big);
        try self.writeFrame(frame_rst_stream, 0, stream, &p);
    }

    /// GOAWAY with the code, best effort: the connection is ending anyway.
    fn sendGoaway(self: *Conn, code: ErrorCode) void {
        self.mutex.lock();
        defer self.mutex.unlock();
        var p: [8]u8 = undefined;
        std.mem.writeInt(u32, p[0..4], self.last_stream, .big);
        std.mem.writeInt(u32, p[4..8], @intFromEnum(code), .big);
        self.writeFrame(frame_goaway, 0, 0, &p) catch {};
    }

    /// The response's HEADERS (`:status 200`, `content-type: application/grpc`), once. The mutex is held.
    fn ensureHeaders(self: *Conn, s: *Stream) Error!void {
        if (s.headers_sent) return;
        try self.writeFrame(frame_headers, flag_end_headers, s.id, response_block);
        s.headers_sent = true;
    }

    /// The live stream `id`, or why there is none. The mutex is held.
    fn liveStream(self: *Conn, id: u32) Error!*Stream {
        if (self.dead) return error.ConnectionClosed;
        return self.streams.get(id) orelse error.StreamClosed;
    }

    fn sendMessage(self: *Conn, id: u32, msg: []const u8) Error!void {
        self.mutex.lock();
        defer self.mutex.unlock();
        var s = try self.liveStream(id);
        try self.ensureHeaders(s);
        // The message with its gRPC prefix: not compressed, and its length.
        const framed = try self.gpa.alloc(u8, 5 + msg.len);
        defer self.gpa.free(framed);
        framed[0] = 0;
        std.mem.writeInt(u32, framed[1..5], @intCast(msg.len), .big);
        @memcpy(framed[5..], msg);
        var off: usize = 0;
        while (off < framed.len) {
            const room = @min(s.send_window, self.send_window);
            if (room <= 0) {
                if (self.reader_id) |r| {
                    if (r == std.Thread.getCurrentId()) return error.WindowExhausted;
                }
                self.blocked += 1;
                self.cond.wait(&self.mutex);
                self.blocked -= 1;
                // The stream, or the connection, may have gone while the mutex was free; the stream's address may have changed hands.
                s = try self.liveStream(id);
                continue;
            }
            const n: usize = @intCast(@min(@as(i64, @intCast(framed.len - off)), @min(room, @as(i64, self.peer_max_frame))));
            try self.writeFrame(frame_data, 0, id, framed[off .. off + n]);
            s.send_window -= @intCast(n);
            self.send_window -= @intCast(n);
            off += n;
        }
    }

    fn finishCall(self: *Conn, id: u32, status: u32, message: []const u8) Error!void {
        self.mutex.lock();
        defer self.mutex.unlock();
        const s = try self.liveStream(id);
        try self.ensureHeaders(s);
        var block: std.ArrayList(u8) = .empty;
        defer block.deinit(self.gpa);
        var digits: [10]u8 = undefined;
        const code = digits[0..std.fmt.printInt(&digits, status, 10, .lower, .{})];
        try hpack.encodeField(&block, self.gpa, "grpc-status", code);
        var encoded: std.ArrayList(u8) = .empty;
        defer encoded.deinit(self.gpa);
        try percentEncode(&encoded, self.gpa, message);
        try hpack.encodeField(&block, self.gpa, "grpc-message", encoded.items);
        try self.writeFrame(frame_headers, flag_end_headers | flag_end_stream, id, block.items);
        // The answer is complete. A request still being sent is told to stop (RFC 9113, 8.1): the stream is over for both.
        if (!s.remote_ended) try self.writeRst(id, .no_error);
        self.removeStream(id);
    }

    /// Takes the stream out of the table and frees it. The mutex is held. Senders waiting on a window look the stream up again when they wake.
    fn removeStream(self: *Conn, id: u32) void {
        if (self.streams.fetchRemove(id)) |kv| self.freeStream(kv.value);
        self.cond.broadcast();
    }

    fn sendFn(ctx: *anyopaque, stream: u32, msg: []const u8) Error!void {
        const self: *Conn = @ptrCast(@alignCast(ctx));
        return self.sendMessage(stream, msg);
    }

    fn finishFn(ctx: *anyopaque, stream: u32, status: u32, message: []const u8) Error!void {
        const self: *Conn = @ptrCast(@alignCast(ctx));
        return self.finishCall(stream, status, message);
    }

    /// A handle on `stream` of this connection: what the handler is given, and what a test builds for a stream it opened by hand.
    pub fn callFor(self: *Conn, stream: u32) Call {
        return .{ .ctx = self, .stream = stream, .peer_port = self.peer_port, .send_fn = sendFn, .finish_fn = finishFn };
    }

    // ---- reading ------------------------------------------------------------------------------------------------------------------------

    fn readExact(self: *Conn, buf: []u8) Error!void {
        var got: usize = 0;
        while (got < buf.len) {
            const n = self.io.read_fn(self.io.ctx, buf[got..]) catch return error.ConnectionClosed;
            if (n == 0) return error.UnexpectedEof;
            got += n;
        }
    }

    /// The next frame header; false at the end of the stream between two frames.
    fn readHeader(self: *Conn, buf: *[9]u8) Error!bool {
        const n = self.io.read_fn(self.io.ctx, buf) catch return error.ConnectionClosed;
        if (n == 0) return false;
        try self.readExact(buf[n..]);
        return true;
    }

    /// Serves the connection until the peer closes it, says GOAWAY, or breaks the protocol (then it says GOAWAY itself with the error's code and returns
    /// the error). Run on one thread per connection.
    pub fn serve(self: *Conn) Error!void {
        self.reader_id = std.Thread.getCurrentId();
        defer self.markDead();
        self.run() catch |e| {
            if (goawayCode(e)) |code| self.sendGoaway(code);
            if (e == error.PeerGoaway) return;
            return e;
        };
    }

    fn run(self: *Conn) Error!void {
        var pre: [preface.len]u8 = undefined;
        try self.readExact(&pre);
        if (!std.mem.eql(u8, &pre, preface)) return error.BadPreface;
        {
            self.mutex.lock();
            defer self.mutex.unlock();
            try self.writeSettings();
        }
        while (true) {
            var hb: [9]u8 = undefined;
            if (!try self.readHeader(&hb)) return;
            const h = decodeHeader(&hb);
            if (h.length > default_frame_size) return error.FrameSize;
            const payload = self.rbuf[0..h.length];
            try self.readExact(payload);
            try self.onFrame(h, payload);
        }
    }

    /// One frame from the peer: what `serve` does for each, callable on its own with a frame built by hand.
    pub fn onFrame(self: *Conn, h: FrameHeader, payload: []const u8) Error!void {
        if (self.cont_stream != 0 and (h.kind != frame_continuation or h.stream != self.cont_stream)) return error.Protocol;
        if (!self.got_settings and h.kind != frame_settings) return error.Protocol;
        switch (h.kind) {
            frame_data => try self.onData(h, payload),
            frame_headers => try self.onHeaders(h, payload),
            frame_priority => {
                if (h.stream == 0) return error.Protocol;
                if (payload.len != 5) return error.FrameSize;
            },
            frame_rst_stream => {
                if (h.stream == 0) return error.Protocol;
                if (payload.len != 4) return error.FrameSize;
                self.mutex.lock();
                defer self.mutex.unlock();
                self.removeStream(h.stream);
            },
            frame_settings => try self.onSettings(h, payload),
            frame_push_promise => return error.Protocol,
            frame_ping => try self.onPing(h, payload),
            frame_goaway => return error.PeerGoaway,
            frame_window_update => try self.onWindowUpdate(h, payload),
            frame_continuation => try self.onContinuation(h, payload),
            // A frame of a type this end does not know is ignored (RFC 9113, 4.1).
            else => {},
        }
    }

    fn onSettings(self: *Conn, h: FrameHeader, payload: []const u8) Error!void {
        if (h.stream != 0) return error.Protocol;
        self.got_settings = true;
        if (h.flags & flag_ack != 0) {
            if (payload.len != 0) return error.FrameSize;
            return;
        }
        if (payload.len % 6 != 0) return error.FrameSize;
        self.mutex.lock();
        defer self.mutex.unlock();
        var i: usize = 0;
        while (i < payload.len) : (i += 6) {
            const id = std.mem.readInt(u16, payload[i..][0..2], .big);
            const value = std.mem.readInt(u32, payload[i + 2 ..][0..4], .big);
            switch (id) {
                setting_enable_push => if (value > 1) return error.Protocol,
                setting_initial_window_size => {
                    if (value > max_window) return error.FlowControl;
                    const delta = @as(i64, value) - self.peer_initial_window;
                    var it = self.streams.valueIterator();
                    while (it.next()) |s| {
                        if (s.*.send_window + delta > max_window) return error.FlowControl;
                        s.*.send_window += delta;
                    }
                    self.peer_initial_window = value;
                    self.cond.broadcast();
                },
                setting_max_frame_size => {
                    if (value < default_frame_size or value > max_frame_size_limit) return error.Protocol;
                    self.peer_max_frame = value;
                },
                // The table size (this end indexes nothing), the stream limit, and settings of no meaning here.
                else => {},
            }
        }
        try self.writeFrame(frame_settings, flag_ack, 0, "");
    }

    fn onPing(self: *Conn, h: FrameHeader, payload: []const u8) Error!void {
        if (h.stream != 0) return error.Protocol;
        if (payload.len != 8) return error.FrameSize;
        if (h.flags & flag_ack != 0) return;
        self.mutex.lock();
        defer self.mutex.unlock();
        try self.writeFrame(frame_ping, flag_ack, 0, payload);
    }

    fn onWindowUpdate(self: *Conn, h: FrameHeader, payload: []const u8) Error!void {
        if (payload.len != 4) return error.FrameSize;
        const increment: i64 = std.mem.readInt(u32, payload[0..4], .big) & 0x7fffffff;
        self.mutex.lock();
        defer self.mutex.unlock();
        if (increment == 0) {
            if (h.stream == 0) return error.Protocol;
            if (self.streams.contains(h.stream)) {
                try self.writeRst(h.stream, .protocol_error);
                self.removeStream(h.stream);
            }
            return;
        }
        if (h.stream == 0) {
            if (self.send_window + increment > max_window) return error.FlowControl;
            self.send_window += increment;
        } else if (self.streams.get(h.stream)) |s| {
            if (s.send_window + increment > max_window) {
                try self.writeRst(h.stream, .flow_control_error);
                self.removeStream(h.stream);
                return;
            }
            s.send_window += increment;
        }
        self.cond.broadcast();
    }

    fn onHeaders(self: *Conn, h: FrameHeader, payload: []const u8) Error!void {
        if (h.stream == 0) return error.Protocol;
        var fragment = payload;
        if (h.flags & flag_padded != 0) fragment = try unpadded(fragment);
        if (h.flags & flag_priority != 0) {
            if (fragment.len < 5) return error.FrameSize;
            fragment = fragment[5..];
        }
        const end_stream = h.flags & flag_end_stream != 0;
        if (h.flags & flag_end_headers == 0) {
            if (fragment.len > max_header_block) return error.HeaderListTooLarge;
            self.cont_buf.clearRetainingCapacity();
            try self.cont_buf.appendSlice(self.gpa, fragment);
            self.cont_stream = h.stream;
            self.cont_end_stream = end_stream;
            return;
        }
        try self.headerBlock(h.stream, end_stream, fragment);
    }

    fn onContinuation(self: *Conn, h: FrameHeader, payload: []const u8) Error!void {
        // `onFrame` has checked that a block being continued is on this stream.
        if (self.cont_stream == 0) return error.Protocol;
        if (self.cont_buf.items.len + payload.len > max_header_block) return error.HeaderListTooLarge;
        try self.cont_buf.appendSlice(self.gpa, payload);
        if (h.flags & flag_end_headers == 0) return;
        const stream = self.cont_stream;
        self.cont_stream = 0;
        try self.headerBlock(stream, self.cont_end_stream, self.cont_buf.items);
    }

    /// A complete header block of `id`: the request's HEADERS, or its trailers.
    fn headerBlock(self: *Conn, id: u32, end_stream: bool, block: []const u8) Error!void {
        var arena = std.heap.ArenaAllocator.init(self.gpa);
        defer arena.deinit();
        var fields: std.ArrayList(hpack.Field) = .empty;
        self.decoder.decode(arena.allocator(), block, &fields) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return error.Compression,
        };
        var request: ?Request = null;
        {
            self.mutex.lock();
            defer self.mutex.unlock();
            if (self.streams.get(id)) |s| {
                // Trailers of a request still being received: they end it.
                if (!end_stream) return error.Protocol;
                request = try self.takeRequest(s);
            } else if (id <= self.last_stream) {
                // A stream already finished and forgotten: its late header block is decoded (above) and dropped.
            } else {
                if (id % 2 == 0) return error.Protocol;
                self.last_stream = id;
                var path: ?[]const u8 = null;
                for (fields.items) |f| {
                    if (std.mem.eql(u8, f.name, ":path")) path = f.value;
                }
                if (path == null) {
                    try self.writeRst(id, .protocol_error);
                    return;
                }
                const s = try self.gpa.create(Stream);
                errdefer self.gpa.destroy(s);
                s.* = .{ .id = id, .path = try self.gpa.dupe(u8, path.?), .send_window = self.peer_initial_window };
                errdefer self.gpa.free(s.path);
                try self.streams.put(self.gpa, id, s);
                // A stream that ends with its HEADERS has no body to take.
                if (end_stream) request = endRequest(s, s.body.items);
            }
        }
        if (request) |r| self.dispatch(r);
    }

    /// Marks the request as ended and moves its path and body out of the stream. The mutex is held.
    fn takeRequest(self: *Conn, s: *Stream) Error!Request {
        return endRequest(s, try s.body.toOwnedSlice(self.gpa));
    }

    /// The request of `s` with `body` as it was received; the stream keeps neither its path nor a body. The mutex is held.
    fn endRequest(s: *Stream, body: []u8) Request {
        const path = s.path;
        s.path = s.path[0..0];
        s.remote_ended = true;
        return .{ .id = s.id, .path = path, .body = body };
    }

    fn onData(self: *Conn, h: FrameHeader, payload: []const u8) Error!void {
        if (h.stream == 0) return error.Protocol;
        const end_stream = h.flags & flag_end_stream != 0;
        var data = payload;
        if (h.flags & flag_padded != 0) data = try unpadded(payload);
        var request: ?Request = null;
        {
            self.mutex.lock();
            defer self.mutex.unlock();
            // Every octet received, padding included, is given back to the peer at once.
            if (payload.len > 0) try self.writeWindowUpdate(0, payload.len);
            const s = self.streams.get(h.stream) orelse {
                // A stream that is gone (finished here, or reset): its data is dropped. One that was never opened is the peer's mistake.
                if (h.stream > self.last_stream) return error.Protocol;
                try self.writeRst(h.stream, .stream_closed);
                return;
            };
            if (s.remote_ended) {
                try self.writeRst(h.stream, .stream_closed);
                return;
            }
            if (payload.len > 0) try self.writeWindowUpdate(h.stream, payload.len);
            if (s.body.items.len + data.len > self.max_request) {
                try self.writeRst(h.stream, .enhance_your_calm);
                self.removeStream(h.stream);
                return;
            }
            try s.body.appendSlice(self.gpa, data);
            if (end_stream) request = try self.takeRequest(s);
        }
        if (request) |r| self.dispatch(r);
    }

    /// Hands each message of the request to the handler, or finishes the call when the messages are not well formed. Owns the request.
    fn dispatch(self: *Conn, r: Request) void {
        defer self.gpa.free(r.path);
        defer self.gpa.free(r.body);
        var call = self.callFor(r.id);
        var pos: usize = 0;
        var count: usize = 0;
        while (pos < r.body.len) {
            if (r.body.len - pos < 5) return failCall(&call, 13, "the request ends inside a message prefix");
            if (r.body[pos] == 1) return failCall(&call, 12, "compressed messages are not supported");
            if (r.body[pos] != 0) return failCall(&call, 13, "the request holds a message with a bad compressed flag");
            const n = std.mem.readInt(u32, r.body[pos + 1 ..][0..4], .big);
            if (n > r.body.len - pos - 5) return failCall(&call, 13, "the request ends inside a message");
            self.handler.call(self.handler.ctx, &call, r.path, r.body[pos + 5 ..][0..n]);
            pos += 5 + n;
            count += 1;
        }
        if (count == 0) failCall(&call, 13, "the request holds no message");
    }
};

/// Ends a call with a status the handler is not told of: the request was not well formed.
fn failCall(call: *const Call, status: u32, message: []const u8) void {
    call.finish(status, message) catch {};
}
