//! server.zig: a plaintext HTTP/2 (h2c, prior knowledge) listener on 127.0.0.1 that serves each connection with h2.zig and hands every gRPC call to one
//! handler (reapi.zig's). One thread accepts, one thread per connection reads. A connection's socket stays open after its thread ends (the peer is shut
//! down for both directions, so it sees the end) and is closed by `stop`, so the descriptor number cannot be taken by another socket while the entry
//! lives; `stop` shuts every socket down, which wakes each reader, joins the threads and frees everything.

const std = @import("std");
const h2 = @import("h2.zig");
const proxy = @import("proxy.zig");
const posix = std.posix;
const net = std.net;
const Allocator = std.mem.Allocator;

/// One accepted connection.
const Entry = struct {
    fd: posix.fd_t,
    conn: *h2.Conn,
    thread: ?std.Thread = null,
};

fn readFn(ctx: *anyopaque, buf: []u8) anyerror!usize {
    const e: *Entry = @ptrCast(@alignCast(ctx));
    return posix.recv(e.fd, buf, 0);
}

fn writeFn(ctx: *anyopaque, bytes: []const u8) anyerror!void {
    const e: *Entry = @ptrCast(@alignCast(ctx));
    var sent: usize = 0;
    while (sent < bytes.len) sent += try posix.send(e.fd, bytes[sent..], posix.MSG.NOSIGNAL);
}

fn connMain(e: *Entry) void {
    e.conn.serve() catch |err| std.debug.print("stand-in: a connection ended with {s}\n", .{@errorName(err)});
    // The peer is told of the end; the descriptor is closed by `stop`.
    posix.shutdown(e.fd, .both) catch {};
}

pub const Server = struct {
    gpa: Allocator,
    handler: h2.Handler,
    listener: posix.fd_t,
    listen_port: u16,
    wake: [2]posix.fd_t,
    accept_thread: std.Thread,
    /// Added to by the accept thread alone, under `mutex`, until `stop` has joined it.
    entries: std.ArrayList(*Entry) = .empty,
    mutex: std.Thread.Mutex = .{},

    /// Listens on 127.0.0.1 on a port the system chooses.
    pub fn start(gpa: Allocator, handler: h2.Handler) !*Server {
        const self = try gpa.create(Server);
        errdefer gpa.destroy(self);
        var listener = try net.Address.initIp4(.{ 127, 0, 0, 1 }, 0).listen(.{});
        errdefer listener.deinit();
        const wake = try posix.pipe2(.{ .NONBLOCK = true, .CLOEXEC = true });
        errdefer {
            posix.close(wake[0]);
            posix.close(wake[1]);
        }
        self.* = .{
            .gpa = gpa,
            .handler = handler,
            .listener = listener.stream.handle,
            .listen_port = listener.listen_address.getPort(),
            .wake = wake,
            .accept_thread = undefined,
        };
        self.accept_thread = try std.Thread.spawn(.{}, acceptLoop, .{self});
        return self;
    }

    pub fn port(self: *const Server) u16 {
        return self.listen_port;
    }

    /// Stops accepting, ends every connection, and frees the server.
    pub fn stop(self: *Server) void {
        _ = posix.write(self.wake[1], "s") catch 0;
        self.accept_thread.join();
        for (self.entries.items) |e| {
            posix.shutdown(e.fd, .both) catch {};
            e.conn.markDead();
        }
        for (self.entries.items) |e| {
            if (e.thread) |th| th.join();
            e.conn.destroy();
            posix.close(e.fd);
            self.gpa.destroy(e);
        }
        self.entries.deinit(self.gpa);
        posix.close(self.listener);
        posix.close(self.wake[0]);
        posix.close(self.wake[1]);
        self.gpa.destroy(self);
    }

    /// Returns once every byte written so far on every connection has been acknowledged by its peer (proxy.zig's `waitAcked`): a proxy in front then has
    /// all of it to forward. For the moment before a fault, from any thread.
    pub fn settle(self: *Server) void {
        self.mutex.lock();
        defer self.mutex.unlock();
        for (self.entries.items) |e| proxy.waitAcked(e.fd);
    }

    fn acceptLoop(self: *Server) void {
        while (true) {
            var fds = [2]posix.pollfd{
                .{ .fd = self.listener, .events = posix.POLL.IN, .revents = 0 },
                .{ .fd = self.wake[0], .events = posix.POLL.IN, .revents = 0 },
            };
            _ = posix.poll(&fds, -1) catch return;
            if (fds[1].revents != 0) return;
            const fd = posix.accept(self.listener, null, null, posix.SOCK.CLOEXEC) catch |e| switch (e) {
                error.ConnectionAborted, error.ConnectionResetByPeer => continue,
                else => return,
            };
            self.admit(fd) catch posix.close(fd);
        }
    }

    /// Makes a connection of the socket and starts its thread. An error is from before the entry was kept, and the caller still owns the socket.
    fn admit(self: *Server, fd: posix.fd_t) !void {
        var peer: net.Address = undefined;
        var len: posix.socklen_t = @sizeOf(net.Address);
        try posix.getpeername(fd, &peer.any, &len);
        const entry = try self.gpa.create(Entry);
        errdefer self.gpa.destroy(entry);
        entry.* = .{ .fd = fd, .conn = undefined };
        const io: h2.Io = .{ .ctx = entry, .read_fn = readFn, .write_fn = writeFn };
        entry.conn = try h2.Conn.create(self.gpa, io, self.handler, peer.getPort());
        errdefer entry.conn.destroy();
        {
            self.mutex.lock();
            defer self.mutex.unlock();
            try self.entries.append(self.gpa, entry);
        }
        // From here on the entry is kept: a thread that cannot start leaves a connection nothing reads, which `stop` frees.
        entry.thread = std.Thread.spawn(.{}, connMain, .{entry}) catch {
            posix.shutdown(fd, .both) catch {};
            return;
        };
    }
};
