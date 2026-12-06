//! What the cases that use real sockets share: blocking send and receive helpers, and a client that speaks HTTP/2 and gRPC by hand (prior knowledge, no TLS)
//! to a server of server.zig, so that a case sees the bytes a real client would see. Used by server_test.zig and driver_test.zig; part of no executable.

const std = @import("std");
const h2 = @import("h2.zig");
const hpack = @import("hpack.zig");
const posix = std.posix;
const net = std.net;
const t = std.testing;

pub fn loopback(port: u16) net.Address {
    return net.Address.initIp4(.{ 127, 0, 0, 1 }, port);
}

pub fn sendAll(fd: posix.fd_t, bytes: []const u8) !void {
    var sent: usize = 0;
    while (sent < bytes.len) sent += try posix.send(fd, bytes[sent..], posix.MSG.NOSIGNAL);
}

/// Reads exactly `n` bytes, or fails with `EndOfStream` when the connection ended first.
pub fn recvExact(a: std.mem.Allocator, fd: posix.fd_t, n: usize) ![]u8 {
    const out = try a.alloc(u8, n);
    var got: usize = 0;
    while (got < n) {
        const k = try posix.recv(fd, out[got..], 0);
        if (k == 0) return error.EndOfStream;
        got += k;
    }
    return out;
}

/// Reads until the connection ends, by an end of stream or by a reset; returns the bytes read.
pub fn readToEnd(a: std.mem.Allocator, fd: posix.fd_t) ![]u8 {
    var all: std.ArrayList(u8) = .empty;
    var buf: [1024]u8 = undefined;
    while (true) {
        const n = posix.recv(fd, &buf, 0) catch |e| switch (e) {
            error.ConnectionResetByPeer => return all.items,
            else => return e,
        };
        if (n == 0) return all.items;
        try all.appendSlice(a, buf[0..n]);
    }
}

pub fn frameBytes(a: std.mem.Allocator, kind: u8, flags: u8, stream: u32, payload: []const u8) ![]u8 {
    const head = h2.encodeHeader(.{ .length = @intCast(payload.len), .kind = kind, .flags = flags, .stream = stream });
    return std.mem.concat(a, u8, &.{ &head, payload });
}

/// What a finished call gave: the response headers, every message, and the trailers.
pub const Reply = struct {
    headers: []hpack.Field,
    messages: []const []const u8,
    trailers: []hpack.Field,

    pub fn field(fields: []const hpack.Field, name: []const u8) ?[]const u8 {
        for (fields) |f| {
            if (std.mem.eql(u8, f.name, name)) return f.value;
        }
        return null;
    }

    pub fn expectField(fields: []const hpack.Field, name: []const u8, value: []const u8) !void {
        const got = Reply.field(fields, name) orelse {
            std.debug.print("no field {s}\n", .{name});
            return error.TestMissingField;
        };
        try t.expectEqualStrings(value, got);
    }

    /// The call ended with this gRPC status.
    pub fn expectStatus(self: Reply, status: u32) !void {
        var buf: [16]u8 = undefined;
        try Reply.expectField(self.trailers, "grpc-status", try std.fmt.bufPrint(&buf, "{d}", .{status}));
    }
};

/// A client of one connection that speaks HTTP/2 by hand.
pub const Client = struct {
    fd: posix.fd_t,
    /// The client's own port, which the server sees as the peer's.
    port: u16,
    decoder: hpack.Decoder,
    preface_sent: bool = false,

    pub fn connect(server_port: u16) !Client {
        const stream = try net.tcpConnectToAddress(loopback(server_port));
        errdefer posix.close(stream.handle);
        var local: net.Address = undefined;
        var len: posix.socklen_t = @sizeOf(net.Address);
        try posix.getsockname(stream.handle, &local.any, &len);
        return .{ .fd = stream.handle, .port = local.getPort(), .decoder = hpack.Decoder.init(t.allocator, 4096) };
    }

    pub fn close(self: *Client) void {
        posix.close(self.fd);
        self.decoder.deinit();
    }

    /// Starts a call on stream `id`: the preface and an empty SETTINGS the first time, then HEADERS and one DATA with END_STREAM holding `msg` as a gRPC message.
    pub fn open(self: *Client, a: std.mem.Allocator, id: u32, path: []const u8, msg: []const u8) !Stream {
        var block: std.ArrayList(u8) = .empty;
        try hpack.encodeField(&block, a, ":method", "POST");
        try hpack.encodeField(&block, a, ":scheme", "http");
        try hpack.encodeField(&block, a, ":path", path);
        try hpack.encodeField(&block, a, "content-type", "application/grpc");
        try hpack.encodeField(&block, a, "te", "trailers");
        var prefix: [5]u8 = .{ 0, 0, 0, 0, 0 };
        std.mem.writeInt(u32, prefix[1..5], @intCast(msg.len), .big);
        const opening: []const u8 = if (self.preface_sent) "" else h2.preface ++ "\x00\x00\x00\x04\x00\x00\x00\x00\x00";
        self.preface_sent = true;
        const out = try std.mem.concat(a, u8, &.{
            opening,
            try frameBytes(a, h2.frame_headers, h2.flag_end_headers, id, block.items),
            try frameBytes(a, h2.frame_data, h2.flag_end_stream, id, try std.mem.concat(a, u8, &.{ &prefix, msg })),
        });
        try sendAll(self.fd, out);
        return .{ .client = self, .id = id };
    }

    /// A whole unary or server-streaming call: opens it and reads it to its trailers.
    pub fn call(self: *Client, a: std.mem.Allocator, id: u32, path: []const u8, msg: []const u8) !Reply {
        var s = try self.open(a, id, path, msg);
        var messages: std.ArrayList([]const u8) = .empty;
        while (try s.next(a)) |m| try messages.append(a, m);
        return .{ .headers = s.headers, .messages = messages.items, .trailers = s.trailers };
    }
};

/// One call of a client, read message by message.
pub const Stream = struct {
    client: *Client,
    id: u32,
    pending: std.ArrayList(u8) = .empty,
    headers: []hpack.Field = &.{},
    trailers: []hpack.Field = &.{},
    ended: bool = false,

    /// The next response message, or null once the trailers have been read. A reset of the connection is the error the socket gives.
    pub fn next(self: *Stream, a: std.mem.Allocator) !?[]const u8 {
        while (true) {
            if (self.pending.items.len >= 5) {
                const n = std.mem.readInt(u32, self.pending.items[1..5], .big);
                if (self.pending.items.len >= 5 + n) {
                    const msg = try a.dupe(u8, self.pending.items[5..][0..n]);
                    self.pending.replaceRange(a, 0, 5 + n, &.{}) catch unreachable;
                    return msg;
                }
            }
            if (self.ended) return null;
            try self.readFrame(a);
        }
    }

    fn readFrame(self: *Stream, a: std.mem.Allocator) !void {
        const fd = self.client.fd;
        const head = try recvExact(a, fd, 9);
        const h = h2.decodeHeader(head[0..9]);
        const payload = try recvExact(a, fd, h.length);
        switch (h.kind) {
            h2.frame_settings => if (h.flags & h2.flag_ack == 0) {
                try sendAll(fd, try frameBytes(a, h2.frame_settings, h2.flag_ack, 0, ""));
            },
            h2.frame_headers => {
                var fields: std.ArrayList(hpack.Field) = .empty;
                try self.client.decoder.decode(a, payload, &fields);
                if (h.stream != self.id) return;
                if (h.flags & h2.flag_end_stream != 0) {
                    self.trailers = fields.items;
                    self.ended = true;
                } else {
                    self.headers = fields.items;
                }
            },
            h2.frame_data => if (h.stream == self.id) try self.pending.appendSlice(a, payload),
            h2.frame_rst_stream => if (h.stream == self.id) return error.StreamReset,
            else => {},
        }
    }
};
