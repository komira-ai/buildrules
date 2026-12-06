//! reapi.zig: a stand-in remote-execution service, the one thing buck2 talks to in the re-attach contract (README.md). It speaks the calls buck2 makes of the
//! Remote Execution API v2 (capabilities, the content-addressable store's find, update and read, the action cache, `Execute` and `WaitExecution`) over
//! the gRPC calls of h2.zig, and runs no command: it answers each `Execute` with an ActionResult whose output files hold known bytes, `stand-in output of
//! <path>` and a newline, stored as blobs so a read of them is served.
//!
//! The mode says what an `Execute` is answered with. `healthy`: one operation, done, at once. `reset` and `blackhole`: one operation not done (stage
//! EXECUTING), the stream left open, and when the expected number of such operations have been sent the fault hook runs (the proxy's, which cuts or silences
//! every connection that exists); only after the hook returned is every operation marked done. A `WaitExecution` of a done operation is answered done at
//! once; of one not yet done, when it is; of a name that was never given, NOT_FOUND. The streams of the first `Execute`s are never answered again.
//!
//! State is under one mutex, with an event log: what was called, on which generation of connection (the proxy numbers its connections, and `generation_of`
//! tells the generation of a call's connection), and whether a wait was answered done. A condition variable lets a test wait for a count to be reached.

const std = @import("std");
const pb = @import("pb.zig");
const h2 = @import("h2.zig");
const Sha256 = std.crypto.hash.sha2.Sha256;
const Allocator = std.mem.Allocator;

pub const Mode = enum { healthy, reset, blackhole };

/// What the service does when the expected number of operations are in flight: cut the connections and say the generation new connections now have.
pub const Hook = struct {
    ctx: ?*anyopaque,
    run: *const fn (ctx: ?*anyopaque) u32,
};

/// The generation of the connection a call came in on, from the port of the peer's end.
pub const GenerationOf = struct {
    ctx: ?*anyopaque,
    get: *const fn (ctx: ?*anyopaque, peer_port: u16) u32,
};

pub const Kind = enum { execute, wait_execution, batch_read, unimplemented, fault };

pub const Event = struct {
    kind: Kind,
    /// The operation's number (`operations/<op>`), or 0 when there is none.
    op: u32,
    /// The generation of the connection the call came on; for a fault, the generation after it.
    generation: u32,
    /// For a wait: it was answered with a done operation.
    answered_done: bool,
};

pub const Stats = struct {
    executes: u32,
    wait_executions: u32,
    batch_reads: u32,
    unimplemented: u32,
    faults: u32,
    /// The generation connections have after the fault (0 until there was one).
    fault_generation: u32,
    /// Operations that a WaitExecution on a connection of the fault's generation or later answered done.
    reattached: u32,
};

pub const status_ok: u32 = 0;
pub const status_invalid_argument: u32 = 3;
pub const status_not_found: u32 = 5;
pub const status_failed_precondition: u32 = 9;
pub const status_unimplemented: u32 = 12;
pub const status_internal: u32 = 13;

const path_prefix = "/build.bazel.remote.execution.v2.";
pub const path_capabilities = path_prefix ++ "Capabilities/GetCapabilities";
pub const path_find_missing = path_prefix ++ "ContentAddressableStorage/FindMissingBlobs";
pub const path_batch_update = path_prefix ++ "ContentAddressableStorage/BatchUpdateBlobs";
pub const path_batch_read = path_prefix ++ "ContentAddressableStorage/BatchReadBlobs";
pub const path_get_action_result = path_prefix ++ "ActionCache/GetActionResult";
pub const path_update_action_result = path_prefix ++ "ActionCache/UpdateActionResult";
pub const path_execute = path_prefix ++ "Execution/Execute";
pub const path_wait_execution = path_prefix ++ "Execution/WaitExecution";

const url_metadata = "type.googleapis.com/build.bazel.remote.execution.v2.ExecuteOperationMetadata";
const url_response = "type.googleapis.com/build.bazel.remote.execution.v2.ExecuteResponse";

/// The ExecutedActionMetadata of every result: the worker is `stand-in`, and each of the nine times (fields 2 to 10) is a Timestamp of one second.
const executed_metadata = blk: {
    var bytes: []const u8 = "\x0a\x08stand-in";
    for (2..11) |number| bytes = bytes ++ &[_]u8{ number << 3 | 2, 2 } ++ "\x08\x01";
    break :blk bytes;
};

const stage_executing: u64 = 3;
const stage_completed: u64 = 4;

/// The content of an output file the stand-in makes: its path is in it.
pub fn outputContent(gpa: Allocator, path: []const u8) Allocator.Error![]u8 {
    return std.fmt.allocPrint(gpa, "stand-in output of {s}\n", .{path});
}

/// The answer to GetCapabilities, which never changes: written out byte by byte, each line one field.
const capabilities_message = [_]u8{
    // cache_capabilities (1), 12 bytes:
    0x0a, 0x0c,
    // digest_functions (1), packed: SHA256 (1)
    0x0a, 0x01,
    0x01,
    // `action_cache_update_capabilities` (2), present and empty, with `update_enabled` false
    0x12,
    0x00,
    // max_batch_total_size_bytes (4): 4 MiB
    0x20,
    0x80, 0x80,
    0x80, 0x02,
    // symlink_absolute_path_strategy (5): 1
    0x28, 0x01,
    // execution_capabilities (2), 7 bytes:
    0x12, 0x07,
    // digest_function (1): SHA256
    0x08, 0x01,
    // exec_enabled (2): true
    0x10, 0x01,
    // digest_functions (5), packed: SHA256. Field 4 is supported_node_properties, strings.
    0x2a, 0x01,
    0x01,
    // low_api_version (4): 2.0
    0x22,
    0x02, 0x08,
    0x02,
    // high_api_version (5): 2.3
    0x2a,
    0x04, 0x08,
    0x02, 0x10,
    0x03,
};

/// The `code` field (1) of a google.rpc.Status: a varint, which is one byte for the codes used here.
fn statusCode(comptime code: u8) *const [2]u8 {
    return &[_]u8{ 0x08, code };
}

const mismatch_message = "the digest does not match the data";

/// The google.rpc.Status of an entry of a BatchUpdateBlobs answer whose digest does not match its data: INVALID_ARGUMENT, and the message (field 2).
const status_digest_mismatch = statusCode(status_invalid_argument) ++ "\x12" ++ &[_]u8{mismatch_message.len} ++ mismatch_message;

/// The google.rpc.Status of an entry of a BatchReadBlobs answer for a blob that is not stored: NOT_FOUND.
const status_blob_not_found = statusCode(status_not_found);

const Err = Allocator.Error || pb.Error || h2.Error || error{MissingBlob};

const Digest = struct {
    hash: []const u8,
    size: u64,
};

fn parseDigest(bytes: []const u8) pb.Error!Digest {
    var d: Digest = .{ .hash = "", .size = 0 };
    var r = pb.Reader.init(bytes);
    while (try r.next()) |f| switch (f.number) {
        1 => d.hash = try f.bytes(),
        2 => d.size = try f.uint(),
        else => {},
    };
    return d;
}

fn writeDigest(w: *pb.Writer, number: u32, hash: []const u8, size: u64) Allocator.Error!void {
    return w.message(number, &.{ .{ .number = 1, .bytes = hash }, .{ .number = 2, .varint = size } });
}

fn hexSha256(data: []const u8) [64]u8 {
    var d: [32]u8 = undefined;
    Sha256.hash(data, &d, .{});
    return std.fmt.bytesToHex(d, .lower);
}

const Waiter = struct {
    call: h2.Call,
    /// Its entry in the event log, set done when it is answered.
    event: usize,
};

const Operation = struct {
    action_hash: []u8,
    action_size: u64,
    /// The output paths of the action's command, copied.
    paths: [][]u8,
    done: bool,
    waiters: std.ArrayList(Waiter) = .empty,
};

pub const Service = struct {
    gpa: Allocator,
    mutex: std.Thread.Mutex = .{},
    cond: std.Thread.Condition = .{},
    mode: Mode,
    /// How many operations in flight make the fault (fault modes).
    expected: u32,
    hook: ?Hook = null,
    generation_of: ?GenerationOf = null,
    /// The blobs, by the hex hash of their content.
    blobs: std.StringHashMapUnmanaged([]u8) = .empty,
    ops: std.ArrayList(*Operation) = .empty,
    events: std.ArrayList(Event) = .empty,
    /// The paths of the calls answered UNIMPLEMENTED, in order.
    unimplemented_paths: std.ArrayList([]u8) = .empty,
    counts: [5]u32 = .{ 0, 0, 0, 0, 0 },
    /// Operations sent not done, in a fault mode, before the fault.
    announced: u32 = 0,
    faulted: bool = false,
    fault_generation: u32 = 0,

    pub fn init(gpa: Allocator, mode: Mode, expected: u32) Service {
        return .{ .gpa = gpa, .mode = mode, .expected = expected };
    }

    pub fn deinit(self: *Service) void {
        var it = self.blobs.iterator();
        while (it.next()) |e| {
            self.gpa.free(e.key_ptr.*);
            self.gpa.free(e.value_ptr.*);
        }
        self.blobs.deinit(self.gpa);
        for (self.ops.items) |op| {
            self.gpa.free(op.action_hash);
            for (op.paths) |p| self.gpa.free(p);
            self.gpa.free(op.paths);
            op.waiters.deinit(self.gpa);
            self.gpa.destroy(op);
        }
        self.ops.deinit(self.gpa);
        self.events.deinit(self.gpa);
        for (self.unimplemented_paths.items) |p| self.gpa.free(p);
        self.unimplemented_paths.deinit(self.gpa);
    }

    pub fn handler(self: *Service) h2.Handler {
        return .{ .ctx = self, .call = onCall };
    }

    fn onCall(ctx: *anyopaque, call: *h2.Call, path: []const u8, request: []const u8) void {
        const self: *Service = @ptrCast(@alignCast(ctx));
        self.dispatch(call, path, request) catch |e| {
            // A request that cannot be read, or memory that ran out: the caller is told, if it can still be.
            const status: u32 = if (e == error.OutOfMemory) status_internal else status_invalid_argument;
            call.finish(status, @errorName(e)) catch {};
        };
    }

    fn dispatch(self: *Service, call: *h2.Call, path: []const u8, request: []const u8) Err!void {
        if (std.mem.eql(u8, path, path_capabilities)) return self.getCapabilities(call);
        if (std.mem.eql(u8, path, path_find_missing)) return self.findMissing(call, request);
        if (std.mem.eql(u8, path, path_batch_update)) return self.batchUpdate(call, request);
        if (std.mem.eql(u8, path, path_batch_read)) return self.batchRead(call, request);
        if (std.mem.eql(u8, path, path_get_action_result)) return call.finish(status_not_found, "no cached result");
        if (std.mem.eql(u8, path, path_execute)) return self.execute(call, request);
        if (std.mem.eql(u8, path, path_wait_execution)) return self.waitExecution(call, request);
        // UpdateActionResult, ByteStream Read and Write, and anything else: recorded, and refused.
        {
            const copy = try self.gpa.dupe(u8, path);
            errdefer self.gpa.free(copy);
            self.mutex.lock();
            defer self.mutex.unlock();
            _ = try self.recordLocked(.unimplemented, 0, 0, false);
            try self.unimplemented_paths.append(self.gpa, copy);
        }
        return call.finish(status_unimplemented, "not implemented by the stand-in");
    }

    // ---- state ------------------------------------------------------------------------------------------------------------------------------

    /// Appends to the event log and counts it; wakes the waiters of `waitFor`. The mutex is held. Returns the event's index.
    fn recordLocked(self: *Service, kind: Kind, op: u32, generation: u32, answered_done: bool) Allocator.Error!usize {
        try self.events.ensureUnusedCapacity(self.gpa, 1);
        return self.recordReservedLocked(kind, op, generation, answered_done);
    }

    /// `recordLocked` for a caller that has already made room in the event log (`events.ensureUnusedCapacity`), so it cannot fail.
    fn recordReservedLocked(self: *Service, kind: Kind, op: u32, generation: u32, answered_done: bool) usize {
        self.events.appendAssumeCapacity(.{ .kind = kind, .op = op, .generation = generation, .answered_done = answered_done });
        self.counts[@intFromEnum(kind)] += 1;
        self.cond.broadcast();
        return self.events.items.len - 1;
    }

    fn generationOf(self: *Service, call: *const h2.Call) u32 {
        const g = self.generation_of orelse return 0;
        return g.get(g.ctx, call.peer_port);
    }

    /// Blocks until `n` events of `kind` have been recorded.
    pub fn waitFor(self: *Service, kind: Kind, n: u32) void {
        self.mutex.lock();
        defer self.mutex.unlock();
        while (self.counts[@intFromEnum(kind)] < n) self.cond.wait(&self.mutex);
    }

    pub fn stats(self: *Service) Stats {
        self.mutex.lock();
        defer self.mutex.unlock();
        var reattached: u32 = 0;
        for (self.ops.items, 1..) |_, n| {
            for (self.events.items) |e| {
                if (e.kind == .wait_execution and e.op == n and e.answered_done and self.fault_generation > 0 and e.generation >= self.fault_generation) {
                    reattached += 1;
                    break;
                }
            }
        }
        return .{
            .executes = self.counts[@intFromEnum(Kind.execute)],
            .wait_executions = self.counts[@intFromEnum(Kind.wait_execution)],
            .batch_reads = self.counts[@intFromEnum(Kind.batch_read)],
            .unimplemented = self.counts[@intFromEnum(Kind.unimplemented)],
            .faults = self.counts[@intFromEnum(Kind.fault)],
            .fault_generation = self.fault_generation,
            .reattached = reattached,
        };
    }

    /// A copy of the event log.
    pub fn eventLog(self: *Service, gpa: Allocator) Allocator.Error![]Event {
        self.mutex.lock();
        defer self.mutex.unlock();
        return gpa.dupe(Event, self.events.items);
    }

    /// The output paths of every operation, copied, in the order of the operations.
    pub fn outputPaths(self: *Service, gpa: Allocator) Allocator.Error![][]u8 {
        self.mutex.lock();
        defer self.mutex.unlock();
        var n: usize = 0;
        for (self.ops.items) |op| n += op.paths.len;
        const all = try gpa.alloc([]u8, n);
        var made: usize = 0;
        errdefer {
            for (all[0..made]) |p| gpa.free(p);
            gpa.free(all);
        }
        for (self.ops.items) |op| {
            for (op.paths) |p| {
                all[made] = try gpa.dupe(u8, p);
                made += 1;
            }
        }
        return all;
    }

    /// The content of the blob with this hex hash, or null.
    pub fn blob(self: *Service, hash: []const u8) ?[]const u8 {
        self.mutex.lock();
        defer self.mutex.unlock();
        return self.blobs.get(hash);
    }

    /// A line of counts, then a line for each wait and each UNIMPLEMENTED call.
    pub fn summary(self: *Service, w: *std.Io.Writer) !void {
        const s = self.stats();
        try w.print("stand-in: executes={d} wait_executions={d} batch_reads={d} unimplemented={d} faults={d} fault_generation={d} reattached={d}\n", .{
            s.executes, s.wait_executions, s.batch_reads, s.unimplemented, s.faults, s.fault_generation, s.reattached,
        });
        self.mutex.lock();
        defer self.mutex.unlock();
        for (self.events.items) |e| {
            if (e.kind == .wait_execution) {
                const word: []const u8 = if (e.answered_done) "answered done" else "not answered done";
                try w.print("stand-in: WaitExecution operations/{d} on connection generation {d}: {s}\n", .{ e.op, e.generation, word });
            }
        }
        for (self.unimplemented_paths.items) |p| try w.print("stand-in: UNIMPLEMENTED {s}\n", .{p});
    }

    fn putBlobLocked(self: *Service, data: []const u8) Allocator.Error!void {
        const hex = hexSha256(data);
        if (self.blobs.contains(&hex)) return;
        const key = try self.gpa.dupe(u8, &hex);
        errdefer self.gpa.free(key);
        const value = try self.gpa.dupe(u8, data);
        errdefer self.gpa.free(value);
        try self.blobs.put(self.gpa, key, value);
    }

    fn hasBlob(self: *Service, d: Digest) bool {
        self.mutex.lock();
        defer self.mutex.unlock();
        const v = self.blobs.get(d.hash) orelse return false;
        return v.len == d.size;
    }

    // ---- the calls --------------------------------------------------------------------------------------------------------------------------

    fn getCapabilities(_: *Service, call: *h2.Call) Err!void {
        try call.send(&capabilities_message);
        try call.finish(status_ok, "");
    }

    fn findMissing(self: *Service, call: *h2.Call, request: []const u8) Err!void {
        var w = pb.Writer.init(self.gpa);
        defer w.deinit();
        var r = pb.Reader.init(request);
        while (try r.next()) |f| {
            if (f.number != 2) continue;
            const raw = try f.bytes();
            if (!self.hasBlob(try parseDigest(raw))) try w.bytes(2, raw);
        }
        try call.send(w.slice());
        try call.finish(status_ok, "");
    }

    fn batchUpdate(self: *Service, call: *h2.Call, request: []const u8) Err!void {
        var w = pb.Writer.init(self.gpa);
        defer w.deinit();
        var r = pb.Reader.init(request);
        while (try r.next()) |f| {
            if (f.number != 2) continue;
            var digest_raw: []const u8 = "";
            var data: []const u8 = "";
            var rr = pb.Reader.init(try f.bytes());
            while (try rr.next()) |g| switch (g.number) {
                1 => digest_raw = try g.bytes(),
                2 => data = try g.bytes(),
                else => {},
            };
            const d = try parseDigest(digest_raw);
            const hex = hexSha256(data);
            const matches = d.size == data.len and std.mem.eql(u8, d.hash, &hex);
            if (matches) {
                self.mutex.lock();
                defer self.mutex.unlock();
                try self.putBlobLocked(data);
            }
            try w.message(1, &.{ .{ .number = 1, .bytes = digest_raw }, .{ .number = 2, .bytes = if (matches) "" else status_digest_mismatch } });
        }
        try call.send(w.slice());
        try call.finish(status_ok, "");
    }

    fn batchRead(self: *Service, call: *h2.Call, request: []const u8) Err!void {
        const gen = self.generationOf(call);
        {
            self.mutex.lock();
            defer self.mutex.unlock();
            _ = try self.recordLocked(.batch_read, 0, gen, false);
        }
        var w = pb.Writer.init(self.gpa);
        defer w.deinit();
        var r = pb.Reader.init(request);
        while (try r.next()) |f| {
            if (f.number != 2) continue;
            const raw = try f.bytes();
            const d = try parseDigest(raw);
            self.mutex.lock();
            const found = self.blobs.get(d.hash);
            self.mutex.unlock();
            // The digest, the data when it is stored, and the status.
            var parts: [3]pb.Writer.Part = .{
                .{ .number = 1, .bytes = raw },
                .{ .number = 3, .bytes = status_blob_not_found },
                .{ .number = 3, .bytes = "" },
            };
            var n: usize = 2;
            if (found) |data| {
                parts[1] = .{ .number = 2, .bytes = data };
                n = 3;
            }
            try w.message(1, parts[0..n]);
        }
        try call.send(w.slice());
        try call.finish(status_ok, "");
    }

    /// The content of a blob in the store, or null. Stored blobs are never removed, so the slice stays good.
    fn getBlob(self: *Service, hash: []const u8) ?[]const u8 {
        self.mutex.lock();
        defer self.mutex.unlock();
        return self.blobs.get(hash);
    }

    /// The output paths of the action: the `output_paths` of its command, else its `output_files`. The slices point into the store's blobs.
    fn outputsOf(self: *Service, a: Allocator, action: Digest) Err![]const []const u8 {
        const action_bytes = self.getBlob(action.hash) orelse return error.MissingBlob;
        var command_digest: ?Digest = null;
        var ar = pb.Reader.init(action_bytes);
        while (try ar.next()) |f| {
            if (f.number == 1) command_digest = try parseDigest(try f.bytes());
        }
        const cd = command_digest orelse return error.MissingBlob;
        const command = self.getBlob(cd.hash) orelse return error.MissingBlob;
        var files: std.ArrayList([]const u8) = .empty;
        var paths: std.ArrayList([]const u8) = .empty;
        var cr = pb.Reader.init(command);
        while (try cr.next()) |f| switch (f.number) {
            3 => try files.append(a, try f.bytes()),
            7 => try paths.append(a, try f.bytes()),
            else => {},
        };
        return if (paths.items.len > 0) paths.items else files.items;
    }

    /// The `Operation` message `operations/<n>`: executing, or completed with the ActionResult of its output files.
    fn operationBytes(self: *Service, n: usize, op: *const Operation, done: bool) Err![]u8 {
        const gpa = self.gpa;
        var meta = pb.Writer.init(gpa);
        defer meta.deinit();
        try meta.varint(1, if (done) stage_completed else stage_executing);
        try writeDigest(&meta, 2, op.action_hash, op.action_size);
        var meta_any = pb.Writer.init(gpa);
        defer meta_any.deinit();
        try meta_any.bytes(1, url_metadata);
        try meta_any.bytes(2, meta.slice());

        const name = try std.fmt.allocPrint(gpa, "operations/{d}", .{n});
        defer gpa.free(name);
        var w = pb.Writer.init(gpa);
        defer w.deinit();
        // `done` first when it is set: a decoder takes the fields in any order.
        if (done) try w.flag(3, true);
        try w.bytes(1, name);
        try w.bytes(2, meta_any.slice());
        if (done) {
            var result = pb.Writer.init(gpa);
            defer result.deinit();
            for (op.paths) |path| {
                const content = try outputContent(gpa, path);
                defer gpa.free(content);
                var file = pb.Writer.init(gpa);
                defer file.deinit();
                try file.bytes(1, path);
                try writeDigest(&file, 2, &hexSha256(content), content.len);
                try result.bytes(2, file.slice());
            }
            // The exit code is 0, and so not written; the metadata names the stand-in as the worker, with every time given.
            try result.bytes(9, executed_metadata);
            var resp = pb.Writer.init(gpa);
            defer resp.deinit();
            // The (empty, OK) status first, then the result: a decoder takes the fields in any order.
            try resp.bytes(3, "");
            try resp.bytes(1, result.slice());
            var resp_any = pb.Writer.init(gpa);
            defer resp_any.deinit();
            try resp_any.bytes(1, url_response);
            try resp_any.bytes(2, resp.slice());
            try w.bytes(5, resp_any.slice());
        }
        return w.toOwnedSlice();
    }

    fn execute(self: *Service, call: *h2.Call, request: []const u8) Err!void {
        const gen = self.generationOf(call);
        var action: ?Digest = null;
        var r = pb.Reader.init(request);
        while (try r.next()) |f| {
            if (f.number == 6) action = try parseDigest(try f.bytes());
        }
        var arena = std.heap.ArenaAllocator.init(self.gpa);
        defer arena.deinit();
        const outputs: ?[]const []const u8 = blk: {
            const ad = action orelse break :blk null;
            break :blk self.outputsOf(arena.allocator(), ad) catch |e| switch (e) {
                error.MissingBlob => break :blk null,
                else => return e,
            };
        };
        const paths = outputs orelse {
            {
                self.mutex.lock();
                defer self.mutex.unlock();
                _ = try self.recordLocked(.execute, 0, gen, false);
            }
            const why: []const u8 = if (action == null) "Execute without an action digest" else "the action or its command is not in the store";
            return call.finish(if (action == null) status_invalid_argument else status_failed_precondition, why);
        };
        const ad = action.?;

        const op = try self.gpa.create(Operation);
        var n: usize = 0;
        var immediate = false;
        {
            errdefer self.gpa.destroy(op);
            const hash = try self.gpa.dupe(u8, ad.hash);
            errdefer self.gpa.free(hash);
            const copies = try self.gpa.alloc([]u8, paths.len);
            errdefer self.gpa.free(copies);
            var made: usize = 0;
            errdefer for (copies[0..made]) |p| self.gpa.free(p);
            while (made < paths.len) : (made += 1) copies[made] = try self.gpa.dupe(u8, paths[made]);

            self.mutex.lock();
            defer self.mutex.unlock();
            // The outputs the result names are served from the store.
            for (paths) |p| {
                const content = try outputContent(self.gpa, p);
                defer self.gpa.free(content);
                try self.putBlobLocked(content);
            }
            // Room for the operation and its event first: once the operation is in the list, nothing after it may fail and free it.
            try self.ops.ensureUnusedCapacity(self.gpa, 1);
            try self.events.ensureUnusedCapacity(self.gpa, 1);
            immediate = self.mode == .healthy or self.faulted;
            op.* = .{ .action_hash = hash, .action_size = ad.size, .paths = copies, .done = immediate };
            self.ops.appendAssumeCapacity(op);
            n = self.ops.items.len;
            _ = self.recordReservedLocked(.execute, @intCast(n), gen, false);
        }

        const bytes = try self.operationBytes(n, op, immediate);
        defer self.gpa.free(bytes);
        try call.send(bytes);
        if (immediate) return call.finish(status_ok, "");

        // The stream stays open, never answered again. The fault comes once every expected operation has been sent, so each has reached the client with
        // its name before its connection is cut.
        var trigger = false;
        {
            self.mutex.lock();
            defer self.mutex.unlock();
            self.announced += 1;
            if (self.announced >= self.expected and !self.faulted) {
                self.faulted = true;
                trigger = true;
            }
        }
        if (trigger) try self.runFault();
    }

    /// The fault: the hook (outside the lock), then every operation done and every waiting WaitExecution answered.
    fn runFault(self: *Service) Err!void {
        const generation: u32 = if (self.hook) |h| h.run(h.ctx) else self.fault_generation +| 1;
        const Answer = struct { call: h2.Call, op: usize };
        var answers: std.ArrayList(Answer) = .empty;
        defer answers.deinit(self.gpa);
        {
            self.mutex.lock();
            defer self.mutex.unlock();
            self.fault_generation = generation;
            _ = try self.recordLocked(.fault, 0, generation, false);
            for (self.ops.items, 1..) |op, n| {
                op.done = true;
                for (op.waiters.items) |w| {
                    self.events.items[w.event].answered_done = true;
                    try answers.append(self.gpa, .{ .call = w.call, .op = n });
                }
                op.waiters.clearRetainingCapacity();
            }
        }
        for (answers.items) |a| self.answerDone(a.call, a.op) catch {};
    }

    /// One done operation and the end of the call, on a WaitExecution.
    fn answerDone(self: *Service, call: h2.Call, n: usize) Err!void {
        self.mutex.lock();
        const op = self.ops.items[n - 1];
        self.mutex.unlock();
        const bytes = try self.operationBytes(n, op, true);
        defer self.gpa.free(bytes);
        try call.send(bytes);
        try call.finish(status_ok, "");
    }

    fn waitExecution(self: *Service, call: *h2.Call, request: []const u8) Err!void {
        const gen = self.generationOf(call);
        var name: []const u8 = "";
        var r = pb.Reader.init(request);
        while (try r.next()) |f| {
            if (f.number == 1) name = try f.bytes();
        }
        const prefix = "operations/";
        const number: ?usize = blk: {
            if (!std.mem.startsWith(u8, name, prefix)) break :blk null;
            break :blk std.fmt.parseUnsigned(usize, name[prefix.len..], 10) catch null;
        };
        var known: ?usize = null;
        var done = false;
        {
            self.mutex.lock();
            defer self.mutex.unlock();
            if (number) |num| {
                if (num >= 1 and num <= self.ops.items.len) known = num;
            }
            if (known) |num| {
                const op = self.ops.items[num - 1];
                done = op.done;
                const event = try self.recordLocked(.wait_execution, @intCast(num), gen, done);
                // Not done yet: the call is kept, and answered when the fault is over.
                if (!done) try op.waiters.append(self.gpa, .{ .call = call.*, .event = event });
            } else {
                _ = try self.recordLocked(.wait_execution, 0, gen, false);
            }
        }
        const op_n = known orelse return call.finish(status_not_found, "no such operation");
        if (done) try self.answerDone(call.*, op_n);
    }
};
