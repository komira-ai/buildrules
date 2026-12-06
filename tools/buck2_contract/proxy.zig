//! proxy.zig: a TCP proxy on 127.0.0.1 in front of one upstream address, which can cut every connection that exists at a moment in one of two ways, the two
//! shapes of a broken path between a client and a remote-execution service (README.md).
//!
//! Every accepted connection is a pair of sockets, the client's and one this proxy opens to the upstream, with a thread that forwards both ways with `poll`,
//! on non-blocking calls, through one buffer for each direction. A half-close is passed on. A socket that fails, such as a peer that sent an RST, resets the
//! other one.
//!
//! `fault(mode)` is for every pair that exists when it is called, and returns once each has applied it:
//!   * `reset`: both sockets of the pair are closed with SO_LINGER on and a timeout of 0, so that each peer is sent an RST and reads `ECONNRESET`.
//!   * `blackhole`: the pair stops reading and writing, both sockets stay open: each peer's writes are taken by the kernel until its buffers are full, and
//!     nothing ever arrives, nor does any end of the connection. The sockets are closed by `stop`.
//! Before either, the pair first forwards what has already arrived on either socket (until nothing more can be moved), and waits until the client's kernel
//! has acknowledged it (`waitAcked`), so that an answer the upstream wrote before the fault was asked for, and that had arrived, is in the client's receive
//! queue before it is cut. An answer still on its way from the upstream is the upstream's to settle first (server.zig's `settle`). A later `fault` of a pair that was blackholed applies to it too (a reset then
//! cuts it). A connection accepted after `fault` returned is forwarded normally.
//!
//! Generations: the proxy counts its faults, and a pair has the count at the moment it was accepted (0 before any fault). The upstream does not see the
//! client's socket, only the proxy's other socket, so it asks `generationOf(port)` with the port of its peer, which is the local port of the pair's
//! upstream socket: the proxy keeps that port for each pair (a later pair with the same port, once the first is closed, wins). A pair is entered in the
//! table before its pump starts, so no byte that an upstream has seen was forwarded by a pair that is not in it. The lookup is at call time, by the one that
//! asks, not remembered at accept.
//!
//! Nothing here waits for a time, beyond `waitAcked` looking again every millisecond for an acknowledgement. A caller that wants to know a connection has been accepted by the proxy uses `waitForPairs`.

const std = @import("std");
const posix = std.posix;
const net = std.net;
const Allocator = std.mem.Allocator;

pub const FaultMode = enum { reset, blackhole };

/// The system calls the loops wait on, and the starting of a thread, so that a case can make any of them fail: what the system cannot be made to fail with.
pub const PollFn = *const fn ([]posix.pollfd, i32) posix.PollError!usize;
pub const AcceptFn = *const fn (posix.socket_t, ?*posix.sockaddr, ?*posix.socklen_t, u32) posix.AcceptError!posix.socket_t;

/// Starts a thread that runs `f(ctx)`.
pub const SpawnFn = *const fn (*const fn (*anyopaque) void, *anyopaque) std.Thread.SpawnError!std.Thread;

pub fn spawnThread(f: *const fn (*anyopaque) void, ctx: *anyopaque) std.Thread.SpawnError!std.Thread {
    return std.Thread.spawn(.{}, run, .{ f, ctx });
}

fn run(f: *const fn (*anyopaque) void, ctx: *anyopaque) void {
    f(ctx);
}

pub const Sys = struct {
    poll: PollFn = posix.poll,
    accept: AcceptFn = posix.accept,
    spawn: SpawnFn = spawnThread,
};

const Linger = extern struct { onoff: c_int, linger: c_int };

/// Closes with an RST: SO_LINGER on with a timeout of 0.
pub fn closeReset(fd: posix.fd_t) void {
    const linger: Linger = .{ .onoff = 1, .linger = 0 };
    // The result is not looked at: a descriptor that refuses the option is closed all the same, with an ordinary close.
    _ = std.os.linux.setsockopt(fd, posix.SOL.SOCKET, posix.SO.LINGER, std.mem.asBytes(&linger), @sizeOf(Linger));
    posix.close(fd);
}

/// Waits until the peer's kernel has acknowledged every byte written on `fd` (`SIOCOUTQ` is 0): what was written is then in the peer's receive queue, which
/// a later RST does not discard, while bytes still queued to be sent are dropped by a close with SO_LINGER 0. A socket that cannot say (closed, already
/// reset) has nothing to wait for. On loopback the acknowledgement comes as soon as the peer's kernel has the bytes, and the wait looks again every millisecond:
/// it waits for that event, it is not a time something must take.
pub fn waitAcked(fd: posix.fd_t) void {
    while (true) {
        var queued: c_int = 0;
        const rc = std.os.linux.ioctl(fd, std.os.linux.SIOCOUTQ, @intFromPtr(&queued));
        if (std.os.linux.E.init(rc) != .SUCCESS or queued <= 0) return;
        std.Thread.sleep(std.time.ns_per_ms);
    }
}

const chunk_len = 16 * 1024;

/// One direction of a pair: a buffer between the socket it reads and the one it writes.
pub const Flow = struct {
    buf: [chunk_len]u8 = undefined,
    start: usize = 0,
    end: usize = 0,
    /// The source gave an end of stream.
    eof: bool = false,
    /// The end of stream was passed on, as a shutdown of the sink's sending side.
    shut: bool = false,

    pub fn empty(self: *const Flow) bool {
        return self.start == self.end;
    }

    fn wantsRead(self: *const Flow) bool {
        return self.empty() and !self.eof;
    }

    /// Moves what can be moved from `src` to `dst` with no waiting; true if anything moved or ended. `Broken` when a socket failed.
    pub fn step(self: *Flow, src: posix.fd_t, dst: posix.fd_t) error{Broken}!bool {
        var moved = false;
        if (self.wantsRead()) {
            if (posix.recv(src, &self.buf, posix.MSG.DONTWAIT)) |n| {
                if (n == 0) {
                    self.eof = true;
                } else {
                    self.start = 0;
                    self.end = n;
                }
                moved = true;
            } else |e| switch (e) {
                error.WouldBlock => {},
                else => return error.Broken,
            }
        }
        if (!self.empty()) {
            if (posix.send(dst, self.buf[self.start..self.end], posix.MSG.NOSIGNAL | posix.MSG.DONTWAIT)) |n| {
                self.start += n;
                moved = true;
                if (self.empty()) {
                    self.start = 0;
                    self.end = 0;
                }
            } else |e| switch (e) {
                error.WouldBlock => {},
                else => return error.Broken,
            }
        }
        if (self.empty() and self.eof and !self.shut) {
            // The peer may have gone already: the end of stream has nowhere to go then, and that is not a failure.
            posix.shutdown(dst, .send) catch {};
            self.shut = true;
            moved = true;
        }
        return moved;
    }
};

pub const Pair = struct {
    client: posix.fd_t,
    upstream: posix.fd_t,
    /// The local port of `upstream`: what the upstream sees as its peer.
    up_port: u16,
    generation: u32,
    /// A pipe that wakes the pump: a byte is written for a fault and for the stop.
    wake: [2]posix.fd_t,
    thread: ?std.Thread = null,
    poll: PollFn = posix.poll,

    mutex: std.Thread.Mutex = .{},
    cond: std.Thread.Condition = .{},
    /// A fault asked for and not yet applied.
    pending: ?FaultMode = null,
    stopping: bool = false,
    /// The pump has finished: its sockets are closed, and a fault has nothing to apply to.
    ended: bool = false,

    // What follows is the pump's alone.
    parked: bool = false,
    to_up: Flow = .{},
    to_client: Flow = .{},

    fn bothShut(self: *const Pair) bool {
        return self.to_up.shut and self.to_client.shut;
    }

    /// The events the pump waits for on the client's socket: it reads when the buffer toward the upstream is empty, and writes when the other has bytes.
    fn clientEvents(self: *const Pair) i16 {
        if (self.parked) return 0;
        var events: i16 = 0;
        if (self.to_up.wantsRead()) events |= posix.POLL.IN;
        if (!self.to_client.empty()) events |= posix.POLL.OUT;
        return events;
    }

    fn upstreamEvents(self: *const Pair) i16 {
        if (self.parked) return 0;
        var events: i16 = 0;
        if (self.to_client.wantsRead()) events |= posix.POLL.IN;
        if (!self.to_up.empty()) events |= posix.POLL.OUT;
        return events;
    }

    fn flow(self: *Pair) error{Broken}!bool {
        const a = try self.to_up.step(self.client, self.upstream);
        const b = try self.to_client.step(self.upstream, self.client);
        return a or b;
    }

    /// Forwards what is there to be forwarded, until nothing more can be moved.
    fn drain(self: *Pair) error{Broken}!void {
        while (try self.flow()) {}
    }

    fn resetSockets(self: *Pair) void {
        closeReset(self.client);
        closeReset(self.upstream);
        self.client = -1;
        self.upstream = -1;
    }

    /// The end of the pump, whichever way: closes what is still open, and tells whoever waits for a fault.
    fn finish(self: *Pair) void {
        if (self.client >= 0) posix.close(self.client);
        if (self.upstream >= 0) posix.close(self.upstream);
        self.client = -1;
        self.upstream = -1;
        self.mutex.lock();
        defer self.mutex.unlock();
        self.ended = true;
        self.pending = null;
        self.cond.broadcast();
    }

    fn acknowledge(self: *Pair) void {
        self.mutex.lock();
        defer self.mutex.unlock();
        self.pending = null;
        self.cond.broadcast();
    }

    /// Reads the wake pipe and acts on what it was written for. True when the pump is to end.
    pub fn control(self: *Pair) bool {
        var sink: [64]u8 = undefined;
        _ = posix.read(self.wake[0], &sink) catch 0;
        self.mutex.lock();
        const stopping = self.stopping;
        const pending = self.pending;
        self.mutex.unlock();
        if (stopping) return true;
        const mode = pending orelse return false;
        if (!self.parked) {
            self.drain() catch {
                self.resetSockets();
                return true;
            };
            // What was forwarded is on the client's side before the cut: a reset would drop what is still queued, and a parked pair never sends it.
            waitAcked(self.client);
        }
        switch (mode) {
            .reset => {
                self.resetSockets();
                return true;
            },
            .blackhole => {
                self.parked = true;
                self.acknowledge();
                return false;
            },
        }
    }

    fn main(ctx: *anyopaque) void {
        serve(@ptrCast(@alignCast(ctx)));
    }

    pub fn serve(self: *Pair) void {
        defer self.finish();
        while (!self.bothShut()) {
            var fds = [3]posix.pollfd{
                .{ .fd = self.wake[0], .events = posix.POLL.IN, .revents = 0 },
                .{ .fd = self.client, .events = self.clientEvents(), .revents = 0 },
                .{ .fd = self.upstream, .events = self.upstreamEvents(), .revents = 0 },
            };
            // A socket with nothing to wait for is left out: poll would report its hang-up again and again.
            if (fds[1].events == 0) fds[1].fd = -1;
            if (fds[2].events == 0) fds[2].fd = -1;
            _ = self.poll(&fds, -1) catch {
                self.resetSockets();
                return;
            };
            if (fds[0].revents != 0 and self.control()) return;
            if (self.parked) continue;
            _ = self.flow() catch {
                self.resetSockets();
                return;
            };
        }
    }

    /// Asks the pump for a fault, unless it has ended.
    pub fn trigger(self: *Pair, mode: FaultMode) void {
        self.mutex.lock();
        defer self.mutex.unlock();
        if (self.ended) return;
        self.pending = mode;
        _ = posix.write(self.wake[1], "f") catch 0;
    }

    /// Blocks until the fault asked for has been applied, or the pump ended.
    fn awaitApplied(self: *Pair) void {
        self.mutex.lock();
        defer self.mutex.unlock();
        while (self.pending != null and !self.ended) self.cond.wait(&self.mutex);
    }

    pub fn requestStop(self: *Pair) void {
        self.mutex.lock();
        defer self.mutex.unlock();
        self.stopping = true;
        _ = posix.write(self.wake[1], "s") catch 0;
    }
};

pub const Proxy = struct {
    gpa: Allocator,
    listener: posix.fd_t,
    listen_port: u16,
    /// Wakes the accept loop, for the stop.
    wake: [2]posix.fd_t,
    upstream: net.Address,
    sys: Sys,
    accept_thread: std.Thread,

    mutex: std.Thread.Mutex = .{},
    cond: std.Thread.Condition = .{},
    /// The number of faults so far.
    generation: u32 = 0,
    /// Every pair accepted, in order, until `stop`.
    pairs: std.ArrayList(*Pair) = .empty,

    /// Listens on 127.0.0.1 on a port the system chooses, and forwards to `upstream`.
    pub fn start(gpa: Allocator, upstream: net.Address) !*Proxy {
        return startWith(gpa, upstream, .{});
    }

    /// `start` with the calls the accept loop waits on given.
    pub fn startWith(gpa: Allocator, upstream: net.Address, sys: Sys) !*Proxy {
        const self = try gpa.create(Proxy);
        errdefer gpa.destroy(self);
        var server = try net.Address.initIp4(.{ 127, 0, 0, 1 }, 0).listen(.{});
        errdefer server.deinit();
        const wake = try posix.pipe2(.{ .NONBLOCK = true, .CLOEXEC = true });
        errdefer {
            posix.close(wake[0]);
            posix.close(wake[1]);
        }
        self.* = .{
            .gpa = gpa,
            .listener = server.stream.handle,
            .listen_port = server.listen_address.getPort(),
            .wake = wake,
            .upstream = upstream,
            .sys = sys,
            .accept_thread = undefined,
        };
        self.accept_thread = try sys.spawn(acceptMain, self);
        return self;
    }

    /// The port clients connect to.
    pub fn port(self: *const Proxy) u16 {
        return self.listen_port;
    }

    /// The number of faults so far: the generation a connection accepted now has.
    pub fn generationNow(self: *Proxy) u32 {
        self.mutex.lock();
        defer self.mutex.unlock();
        return self.generation;
    }

    /// Blocks until `n` connections have been accepted and entered in the table.
    pub fn waitForPairs(self: *Proxy, n: usize) void {
        self.mutex.lock();
        defer self.mutex.unlock();
        while (self.pairs.items.len < n) self.cond.wait(&self.mutex);
    }

    /// The generation of the pair whose upstream socket has this local port, or null for a port that is none's. For one caller at a time.
    pub fn generationOf(self: *Proxy, up_port: u16) ?u32 {
        self.mutex.lock();
        defer self.mutex.unlock();
        var i = self.pairs.items.len;
        while (i > 0) {
            i -= 1;
            if (self.pairs.items[i].up_port == up_port) return self.pairs.items[i].generation;
        }
        return null;
    }

    fn pairAt(self: *Proxy, i: usize) *Pair {
        self.mutex.lock();
        defer self.mutex.unlock();
        return self.pairs.items[i];
    }

    /// Applies the fault to every pair that exists now, returns once each has applied it, and says the generation that connections have from now on. Not to be
    /// called from two threads at once.
    pub fn fault(self: *Proxy, mode: FaultMode) u32 {
        self.mutex.lock();
        self.generation += 1;
        const gen = self.generation;
        const existing = self.pairs.items.len;
        self.mutex.unlock();
        for (0..existing) |i| self.pairAt(i).trigger(mode);
        for (0..existing) |i| self.pairAt(i).awaitApplied();
        return gen;
    }

    /// Stops accepting, closes every connection (with a plain close), and frees the proxy.
    pub fn stop(self: *Proxy) void {
        _ = posix.write(self.wake[1], "s") catch 0;
        self.accept_thread.join();
        for (self.pairs.items) |p| p.requestStop();
        for (self.pairs.items) |p| {
            if (p.thread) |t| t.join();
            posix.close(p.wake[0]);
            posix.close(p.wake[1]);
            self.gpa.destroy(p);
        }
        self.pairs.deinit(self.gpa);
        posix.close(self.listener);
        posix.close(self.wake[0]);
        posix.close(self.wake[1]);
        self.gpa.destroy(self);
    }

    fn acceptMain(ctx: *anyopaque) void {
        acceptLoop(@ptrCast(@alignCast(ctx)));
    }

    fn acceptLoop(self: *Proxy) void {
        while (true) {
            var fds = [2]posix.pollfd{
                .{ .fd = self.listener, .events = posix.POLL.IN, .revents = 0 },
                .{ .fd = self.wake[0], .events = posix.POLL.IN, .revents = 0 },
            };
            _ = self.sys.poll(&fds, -1) catch return;
            if (fds[1].revents != 0) return;
            const client = self.sys.accept(self.listener, null, null, posix.SOCK.CLOEXEC) catch |e| switch (e) {
                error.ConnectionAborted, error.ConnectionResetByPeer => continue,
                else => return,
            };
            self.admit(client);
        }
    }

    /// Opens the upstream side of a client that has connected; if that cannot be done the client is reset.
    fn admit(self: *Proxy, client: posix.fd_t) void {
        const up = net.tcpConnectToAddress(self.upstream) catch {
            closeReset(client);
            return;
        };
        self.register(client, up.handle) catch {
            closeReset(client);
            closeReset(up.handle);
        };
    }

    /// Enters the pair in the table, then starts its pump. An error is from before the pair was entered, and then the caller still owns both sockets.
    pub fn register(self: *Proxy, client: posix.fd_t, upstream: posix.fd_t) !void {
        var local: net.Address = undefined;
        var local_len: posix.socklen_t = @sizeOf(net.Address);
        try posix.getsockname(upstream, &local.any, &local_len);
        const wake = try posix.pipe2(.{ .NONBLOCK = true, .CLOEXEC = true });
        errdefer {
            posix.close(wake[0]);
            posix.close(wake[1]);
        }
        const pair = try self.gpa.create(Pair);
        errdefer self.gpa.destroy(pair);
        pair.* = .{ .client = client, .upstream = upstream, .up_port = local.getPort(), .generation = 0, .wake = wake, .poll = self.sys.poll };
        {
            self.mutex.lock();
            defer self.mutex.unlock();
            pair.generation = self.generation;
            try self.pairs.append(self.gpa, pair);
            self.cond.broadcast();
        }
        pair.thread = self.sys.spawn(Pair.main, pair) catch {
            // No pump: nothing will move. The pair stays in the table, ended.
            pair.resetSockets();
            pair.finish();
            return;
        };
    }
};
