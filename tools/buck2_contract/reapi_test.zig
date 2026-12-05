//! reapi.zig through its call interface: every call the stand-in answers, byte for byte what it sends, and each scenario (healthy, and the fault modes with a
//! fault hook) with the order of its events. No socket is involved: a call is a recorder that keeps what was sent and how it was finished.

const std = @import("std");
const pb = @import("pb.zig");
const h2 = @import("h2.zig");
const reapi = @import("reapi.zig");
const t = std.testing;

// ---- a call that records ----------------------------------------------------------------------------------------------------------------

/// The other end of a call: the messages sent on it and its status.
pub const Sink = struct {
    a: std.mem.Allocator,
    port: u16,
    sent: std.ArrayList([]const u8) = .empty,
    status: ?u32 = null,
    message: []const u8 = "",
    /// When set, a `send` or a `finish` on this call fails with it (the connection went away).
    send_error: ?h2.Error = null,
    finish_error: ?h2.Error = null,

    pub fn call(self: *Sink) h2.Call {
        return .{ .ctx = self, .stream = 1, .peer_port = self.port, .send_fn = send, .finish_fn = finish };
    }

    fn send(ctx: *anyopaque, _: u32, msg: []const u8) h2.Error!void {
        const self: *Sink = @ptrCast(@alignCast(ctx));
        if (self.send_error) |e| return e;
        self.sent.append(self.a, self.a.dupe(u8, msg) catch return error.OutOfMemory) catch return error.OutOfMemory;
    }

    fn finish(ctx: *anyopaque, _: u32, status: u32, message: []const u8) h2.Error!void {
        const self: *Sink = @ptrCast(@alignCast(ctx));
        if (self.finish_error) |e| return e;
        if (self.status != null) return error.StreamClosed;
        self.status = status;
        self.message = self.a.dupe(u8, message) catch return error.OutOfMemory;
    }

    pub fn expectDone(self: *const Sink, status: u32, messages: usize) !void {
        try t.expectEqual(@as(?u32, status), self.status);
        try t.expectEqual(messages, self.sent.items.len);
    }
};

pub fn newSink(a: std.mem.Allocator, port: u16) !*Sink {
    const s = try a.create(Sink);
    s.* = .{ .a = a, .port = port };
    return s;
}

/// Calls the stand-in's handler with `request` on a fresh call from a connection with peer port `port`, and returns what it was answered.
pub fn invoke(svc: *reapi.Service, a: std.mem.Allocator, port: u16, path: []const u8, request: []const u8) !*Sink {
    return invokeOn(svc, try newSink(a, port), path, request);
}

/// `invoke` on a sink made by the caller.
pub fn invokeOn(svc: *reapi.Service, sink: *Sink, path: []const u8, request: []const u8) *Sink {
    var call = sink.call();
    const h = svc.handler();
    h.call(h.ctx, &call, path, request);
    return sink;
}

// ---- building requests and reading answers -----------------------------------------------------------------------------------------------

pub const Digest = struct { hash: []const u8, size: u64 };

pub fn digestOf(a: std.mem.Allocator, data: []const u8) !Digest {
    var d: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(data, &d, .{});
    return .{ .hash = try a.dupe(u8, &std.fmt.bytesToHex(d, .lower)), .size = data.len };
}

pub fn digestBytes(a: std.mem.Allocator, d: Digest) ![]const u8 {
    var w = pb.Writer.init(a);
    try w.bytes(1, d.hash);
    try w.varint(2, d.size);
    return w.slice();
}

pub fn field(a: std.mem.Allocator, number: u32, data: []const u8) ![]const u8 {
    var w = pb.Writer.init(a);
    try w.bytes(number, data);
    return w.slice();
}

pub fn concat(a: std.mem.Allocator, parts: []const []const u8) ![]const u8 {
    return std.mem.concat(a, u8, parts);
}

/// A BatchUpdateBlobsRequest of the blobs, each with the digest given (it may be wrong).
pub fn updateRequest(a: std.mem.Allocator, entries: []const struct { digest: Digest, data: []const u8 }) ![]const u8 {
    var all: std.ArrayList(u8) = .empty;
    try all.appendSlice(a, try field(a, 1, "instance"));
    for (entries) |e| {
        const one = try concat(a, &.{ try field(a, 1, try digestBytes(a, e.digest)), try field(a, 2, e.data) });
        try all.appendSlice(a, try field(a, 2, one));
    }
    return all.items;
}

/// Stores `data` through a BatchUpdateBlobs call and returns its digest.
fn upload(svc: *reapi.Service, a: std.mem.Allocator, data: []const u8) !Digest {
    const d = try digestOf(a, data);
    const sink = try invoke(svc, a, 0, reapi.path_batch_update, try updateRequest(a, &.{.{ .digest = d, .data = data }}));
    try sink.expectDone(0, 1);
    return d;
}

/// The Command of an action with these `output_files` and `output_paths`, and the Action naming it, both stored; the Action's digest.
fn uploadAction(svc: *reapi.Service, a: std.mem.Allocator, files: []const []const u8, paths: []const []const u8) !Digest {
    var cmd = pb.Writer.init(a);
    try cmd.bytes(1, "contract-action");
    for (files) |f| try cmd.bytes(3, f);
    for (paths) |p| try cmd.bytes(7, p);
    const cmd_digest = try upload(svc, a, cmd.slice());
    var action = pb.Writer.init(a);
    try action.bytes(1, try digestBytes(a, cmd_digest));
    try action.bytes(2, try digestBytes(a, try digestOf(a, "root")));
    return upload(svc, a, action.slice());
}

pub fn executeRequest(a: std.mem.Allocator, action: Digest) ![]const u8 {
    return concat(a, &.{ try field(a, 1, "instance"), try field(a, 6, try digestBytes(a, action)) });
}

pub fn waitRequest(a: std.mem.Allocator, name: []const u8) ![]const u8 {
    return field(a, 1, name);
}

const Output = struct { path: []const u8, digest: Digest };

const Operation = struct {
    name: []const u8 = "",
    stage: u64 = 0,
    action: Digest = .{ .hash = "", .size = 0 },
    done: bool = false,
    has_response: bool = false,
    metadata_url: []const u8 = "",
    response_url: []const u8 = "",
    outputs: []const Output = &.{},
    exit_code: u64 = 0,
    worker: []const u8 = "",
    has_status: bool = false,
};

fn readDigest(bytes: []const u8) !Digest {
    var d: Digest = .{ .hash = "", .size = 0 };
    var r = pb.Reader.init(bytes);
    while (try r.next()) |f| switch (f.number) {
        1 => d.hash = try f.bytes(),
        2 => d.size = try f.uint(),
        else => {},
    };
    return d;
}

pub fn parseOperation(a: std.mem.Allocator, bytes: []const u8) !Operation {
    var op: Operation = .{};
    var r = pb.Reader.init(bytes);
    while (try r.next()) |f| switch (f.number) {
        1 => op.name = try f.bytes(),
        2 => {
            var any = pb.Reader.init(try f.bytes());
            while (try any.next()) |g| switch (g.number) {
                1 => op.metadata_url = try g.bytes(),
                2 => {
                    var meta = pb.Reader.init(try g.bytes());
                    while (try meta.next()) |m| switch (m.number) {
                        1 => op.stage = try m.uint(),
                        2 => op.action = try readDigest(try m.bytes()),
                        else => {},
                    };
                },
                else => {},
            };
        },
        3 => op.done = (try f.uint()) == 1,
        5 => {
            op.has_response = true;
            var any = pb.Reader.init(try f.bytes());
            while (try any.next()) |g| switch (g.number) {
                1 => op.response_url = try g.bytes(),
                2 => {
                    var resp = pb.Reader.init(try g.bytes());
                    while (try resp.next()) |m| switch (m.number) {
                        1 => {
                            var outputs: std.ArrayList(Output) = .empty;
                            var result = pb.Reader.init(try m.bytes());
                            while (try result.next()) |x| switch (x.number) {
                                2 => {
                                    var o: Output = .{ .path = "", .digest = .{ .hash = "", .size = 0 } };
                                    var file = pb.Reader.init(try x.bytes());
                                    while (try file.next()) |y| switch (y.number) {
                                        1 => o.path = try y.bytes(),
                                        2 => o.digest = try readDigest(try y.bytes()),
                                        else => {},
                                    };
                                    try outputs.append(a, o);
                                },
                                4 => op.exit_code = try x.uint(),
                                9 => {
                                    var meta = pb.Reader.init(try x.bytes());
                                    while (try meta.next()) |y| {
                                        if (y.number == 1) op.worker = try y.bytes();
                                    }
                                },
                                else => {},
                            };
                            op.outputs = outputs.items;
                        },
                        3 => op.has_status = true,
                        else => {},
                    };
                },
                else => {},
            };
        },
        else => {},
    };
    return op;
}

fn content(a: std.mem.Allocator, path: []const u8) ![]const u8 {
    return std.fmt.allocPrint(a, "stand-in output of {s}\n", .{path});
}

// ---- the store and the capabilities ----------------------------------------------------------------------------------------------------------

test "GetCapabilities: SHA-256, no cache updates, batches of 4 MiB, execution, and versions 2.0 to 2.3" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var svc = reapi.Service.init(t.allocator, .healthy, 4);
    defer svc.deinit();
    const sink = try invoke(&svc, a, 0, reapi.path_capabilities, "");
    try sink.expectDone(0, 1);
    var r = pb.Reader.init(sink.sent.items[0]);
    var seen: [6]bool = .{false} ** 6;
    while (try r.next()) |f| {
        seen[f.number] = true;
        switch (f.number) {
            1 => {
                var c = pb.Reader.init(try f.bytes());
                var n: usize = 0;
                while (try c.next()) |g| : (n += 1) switch (g.number) {
                    1 => try t.expectEqualSlices(u8, "\x01", try g.bytes()),
                    2 => try t.expectEqual(@as(usize, 0), (try g.bytes()).len),
                    4 => try t.expectEqual(@as(u64, 4 * 1024 * 1024), try g.uint()),
                    5 => try t.expectEqual(@as(u64, 1), try g.uint()),
                    else => return error.TestUnexpectedField,
                };
                try t.expectEqual(@as(usize, 4), n);
            },
            2 => {
                var e = pb.Reader.init(try f.bytes());
                var n: usize = 0;
                while (try e.next()) |g| : (n += 1) switch (g.number) {
                    1 => try t.expectEqual(@as(u64, 1), try g.uint()),
                    2 => try t.expectEqual(@as(u64, 1), try g.uint()),
                    5 => try t.expectEqualSlices(u8, "\x01", try g.bytes()),
                    else => return error.TestUnexpectedField,
                };
                try t.expectEqual(@as(usize, 3), n);
            },
            4 => try t.expectEqualSlices(u8, "\x08\x02", try f.bytes()),
            5 => try t.expectEqualSlices(u8, "\x08\x02\x10\x03", try f.bytes()),
            else => return error.TestUnexpectedField,
        }
    }
    try t.expect(seen[1] and seen[2] and seen[4] and seen[5]);
}

test "an upload is stored by its hash, and a digest that does not match its data is refused with INVALID_ARGUMENT" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var svc = reapi.Service.init(t.allocator, .healthy, 4);
    defer svc.deinit();
    const good = try digestOf(a, "good bytes");
    const wrong_hash = try digestOf(a, "something else");
    const wrong_size: Digest = .{ .hash = good.hash, .size = 3 };
    const sink = try invoke(&svc, a, 0, reapi.path_batch_update, try updateRequest(a, &.{
        .{ .digest = good, .data = "good bytes" },
        .{ .digest = wrong_hash, .data = "good bytes" },
        .{ .digest = wrong_size, .data = "good bytes" },
    }));
    try sink.expectDone(0, 1);
    var r = pb.Reader.init(sink.sent.items[0]);
    var codes: [3]u64 = undefined;
    var n: usize = 0;
    while (try r.next()) |f| : (n += 1) {
        try t.expectEqual(@as(u32, 1), f.number);
        var resp = pb.Reader.init(try f.bytes());
        var digest_seen = false;
        codes[n] = 0;
        while (try resp.next()) |g| switch (g.number) {
            1 => digest_seen = true,
            2 => {
                var st = pb.Reader.init(try g.bytes());
                while (try st.next()) |h| {
                    if (h.number == 1) codes[n] = try h.uint();
                }
            },
            else => {},
        };
        try t.expect(digest_seen);
    }
    try t.expectEqual(@as(usize, 3), n);
    try t.expectEqualSlices(u64, &.{ 0, 3, 3 }, &codes);
    try t.expectEqualStrings("good bytes", svc.blob(good.hash).?);
    try t.expectEqual(@as(?[]const u8, null), svc.blob(wrong_hash.hash));
    // Stored twice, it is one blob.
    _ = try upload(&svc, a, "good bytes");
    try t.expectEqualStrings("good bytes", svc.blob(good.hash).?);
}

test "FindMissingBlobs names every digest that is not stored, with the size it was asked with" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var svc = reapi.Service.init(t.allocator, .healthy, 4);
    defer svc.deinit();
    const stored = try upload(&svc, a, "stored");
    const absent = try digestOf(a, "absent");
    const wrong_size: Digest = .{ .hash = stored.hash, .size = stored.size + 1 };
    const request = try concat(a, &.{
        try field(a, 1, "instance"),
        try field(a, 2, try digestBytes(a, stored)),
        try field(a, 2, try digestBytes(a, absent)),
        try field(a, 2, try digestBytes(a, wrong_size)),
    });
    const sink = try invoke(&svc, a, 0, reapi.path_find_missing, request);
    try sink.expectDone(0, 1);
    const want = try concat(a, &.{ try field(a, 2, try digestBytes(a, absent)), try field(a, 2, try digestBytes(a, wrong_size)) });
    try t.expectEqualSlices(u8, want, sink.sent.items[0]);
}

/// One response of BatchReadBlobs, by field number (a decoder takes the fields in any order): each at most once, and no other field.
const ReadResponse = struct { digest: ?[]const u8 = null, data: ?[]const u8 = null, status: ?[]const u8 = null };

fn readResponse(f: pb.Field) !ReadResponse {
    var out: ReadResponse = .{};
    var r = pb.Reader.init(try f.bytes());
    while (try r.next()) |g| {
        const slot = switch (g.number) {
            1 => &out.digest,
            2 => &out.data,
            3 => &out.status,
            else => return error.TestUnexpectedField,
        };
        if (slot.* != null) return error.TestFieldTwice;
        slot.* = try g.bytes();
    }
    return out;
}

test "BatchReadBlobs serves what is stored and says NOT_FOUND for the rest" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var svc = reapi.Service.init(t.allocator, .healthy, 4);
    defer svc.deinit();
    const stored = try upload(&svc, a, "served bytes");
    const absent = try digestOf(a, "absent");
    const request = try concat(a, &.{
        try field(a, 1, "instance"),
        try field(a, 2, try digestBytes(a, stored)),
        try field(a, 2, try digestBytes(a, absent)),
    });
    const sink = try invoke(&svc, a, 0, reapi.path_batch_read, request);
    try sink.expectDone(0, 1);
    var r = pb.Reader.init(sink.sent.items[0]);
    const first = try readResponse((try r.next()).?);
    try t.expectEqualSlices(u8, try digestBytes(a, stored), first.digest.?);
    try t.expectEqualStrings("served bytes", first.data.?);
    try t.expectEqual(@as(usize, 0), first.status.?.len);
    const second = try readResponse((try r.next()).?);
    try t.expectEqualSlices(u8, try digestBytes(a, absent), second.digest.?);
    try t.expectEqual(@as(?[]const u8, null), second.data);
    var st = pb.Reader.init(second.status.?);
    try t.expectEqual(@as(u64, 5), try (try st.next()).?.uint());
    try t.expect((try r.next()) == null);
    try t.expectEqual(@as(u32, 1), svc.stats().batch_reads);
}

test "the action cache has nothing to give, and refuses to store" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var svc = reapi.Service.init(t.allocator, .healthy, 4);
    defer svc.deinit();
    const get = try invoke(&svc, a, 0, reapi.path_get_action_result, "");
    try get.expectDone(5, 0);
    const update = try invoke(&svc, a, 0, reapi.path_update_action_result, "");
    try update.expectDone(12, 0);
    try t.expectEqual(@as(u32, 1), svc.stats().unimplemented);
}

test "ByteStream and any other call is UNIMPLEMENTED, and recorded by its path" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var svc = reapi.Service.init(t.allocator, .healthy, 4);
    defer svc.deinit();
    for ([_][]const u8{ "/google.bytestream.ByteStream/Read", "/google.bytestream.ByteStream/Write", "/nothing.Here/Method" }) |path| {
        const sink = try invoke(&svc, a, 0, path, "x");
        try sink.expectDone(12, 0);
    }
    try t.expectEqual(@as(u32, 3), svc.stats().unimplemented);
    var out = std.Io.Writer.Allocating.init(a);
    try svc.summary(&out.writer);
    try t.expectEqualStrings("stand-in: executes=0 wait_executions=0 batch_reads=0 unimplemented=3 faults=0 fault_generation=0 reattached=0\n" ++
        "stand-in: UNIMPLEMENTED /google.bytestream.ByteStream/Read\n" ++
        "stand-in: UNIMPLEMENTED /google.bytestream.ByteStream/Write\n" ++
        "stand-in: UNIMPLEMENTED /nothing.Here/Method\n", out.written());
}

test "a request that is not protobuf is answered INVALID_ARGUMENT, naming why" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var svc = reapi.Service.init(t.allocator, .healthy, 4);
    defer svc.deinit();
    inline for (.{ reapi.path_find_missing, reapi.path_batch_update, reapi.path_batch_read, reapi.path_execute, reapi.path_wait_execution }) |path| {
        // A field of 5 octets with 2 following.
        const sink = try invoke(&svc, a, 0, path, "\x12\x05ab");
        try sink.expectDone(3, 0);
        try t.expectEqualStrings("Truncated", sink.message);
    }
    // A digest field of the wrong wire type.
    const sink = try invoke(&svc, a, 0, reapi.path_find_missing, "\x12\x02\x08\x01");
    try sink.expectDone(3, 0);
    try t.expectEqualStrings("WrongType", sink.message);
}

// ---- Execute, healthy ------------------------------------------------------------------------------------------------------------------------

test "healthy: Execute answers one done operation at once, whose result names each output path with its bytes" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var svc = reapi.Service.init(t.allocator, .healthy, 4);
    defer svc.deinit();
    const action = try uploadAction(&svc, a, &.{"old/a.txt"}, &.{ "buck-out/v2/gen/a/out.txt", "buck-out/v2/gen/b/out.txt" });
    const sink = try invoke(&svc, a, 0, reapi.path_execute, try executeRequest(a, action));
    try sink.expectDone(0, 1);
    const op = try parseOperation(a, sink.sent.items[0]);
    try t.expectEqualStrings("operations/1", op.name);
    try t.expectEqual(@as(u64, 4), op.stage);
    try t.expect(op.done and op.has_response and op.has_status);
    try t.expectEqualStrings("type.googleapis.com/build.bazel.remote.execution.v2.ExecuteOperationMetadata", op.metadata_url);
    try t.expectEqualStrings("type.googleapis.com/build.bazel.remote.execution.v2.ExecuteResponse", op.response_url);
    try t.expectEqualStrings(action.hash, op.action.hash);
    try t.expectEqual(action.size, op.action.size);
    try t.expectEqual(@as(u64, 0), op.exit_code);
    try t.expectEqualStrings("stand-in", op.worker);
    // The `output_paths` are used, not the `output_files`.
    try t.expectEqual(@as(usize, 2), op.outputs.len);
    for (op.outputs, [_][]const u8{ "buck-out/v2/gen/a/out.txt", "buck-out/v2/gen/b/out.txt" }) |o, path| {
        try t.expectEqualStrings(path, o.path);
        const want = try content(a, path);
        try t.expectEqual(@as(u64, want.len), o.digest.size);
        try t.expectEqualStrings((try digestOf(a, want)).hash, o.digest.hash);
        // The bytes are in the store.
        try t.expectEqualStrings(want, svc.blob(o.digest.hash).?);
    }
    const s = svc.stats();
    try t.expectEqual(@as(u32, 1), s.executes);
    try t.expectEqual(@as(u32, 0), s.faults);
}

test "healthy: output_files are used when there are no output_paths; each Execute is its own operation" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var svc = reapi.Service.init(t.allocator, .healthy, 4);
    defer svc.deinit();
    const first = try uploadAction(&svc, a, &.{"only/files.txt"}, &.{});
    const one = try invoke(&svc, a, 0, reapi.path_execute, try executeRequest(a, first));
    const two = try invoke(&svc, a, 0, reapi.path_execute, try executeRequest(a, first));
    const op1 = try parseOperation(a, one.sent.items[0]);
    const op2 = try parseOperation(a, two.sent.items[0]);
    try t.expectEqualStrings("operations/1", op1.name);
    try t.expectEqualStrings("operations/2", op2.name);
    try t.expectEqualStrings("only/files.txt", op1.outputs[0].path);
    const paths = try svc.outputPaths(t.allocator);
    defer {
        for (paths) |p| t.allocator.free(p);
        t.allocator.free(paths);
    }
    try t.expectEqual(@as(usize, 2), paths.len);
    try t.expectEqualStrings("only/files.txt", paths[1]);
}

test "Execute with no action, or an action or command that is not stored, is refused and still counted" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var svc = reapi.Service.init(t.allocator, .healthy, 4);
    defer svc.deinit();
    // No action digest.
    const none = try invoke(&svc, a, 0, reapi.path_execute, try field(a, 1, "instance"));
    try none.expectDone(3, 0);
    // An action digest of nothing stored.
    const absent = try invoke(&svc, a, 0, reapi.path_execute, try executeRequest(a, try digestOf(a, "nothing")));
    try absent.expectDone(9, 0);
    // An action that names no command, and one whose command is not stored.
    const no_command = try upload(&svc, a, "");
    const empty_action = try invoke(&svc, a, 0, reapi.path_execute, try executeRequest(a, no_command));
    try empty_action.expectDone(9, 0);
    var action = pb.Writer.init(a);
    try action.bytes(1, try digestBytes(a, try digestOf(a, "no such command")));
    const lost = try upload(&svc, a, action.slice());
    const lost_command = try invoke(&svc, a, 0, reapi.path_execute, try executeRequest(a, lost));
    try lost_command.expectDone(9, 0);
    try t.expectEqual(@as(u32, 4), svc.stats().executes);
    try t.expectEqual(@as(usize, 0), (try svc.outputPaths(a)).len);
}

// ---- WaitExecution -----------------------------------------------------------------------------------------------------------------------------

test "WaitExecution of a done operation answers it done at once; of a name never given, NOT_FOUND" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var svc = reapi.Service.init(t.allocator, .healthy, 4);
    defer svc.deinit();
    const action = try uploadAction(&svc, a, &.{}, &.{"out/x"});
    _ = try invoke(&svc, a, 0, reapi.path_execute, try executeRequest(a, action));
    const done = try invoke(&svc, a, 0, reapi.path_wait_execution, try waitRequest(a, "operations/1"));
    try done.expectDone(0, 1);
    const op = try parseOperation(a, done.sent.items[0]);
    try t.expect(op.done);
    try t.expectEqualStrings("out/x", op.outputs[0].path);
    for ([_][]const u8{ "operations/2", "operations/0", "operations/x", "operations/", "other/1", "" }) |name| {
        const none = try invoke(&svc, a, 0, reapi.path_wait_execution, try waitRequest(a, name));
        try none.expectDone(5, 0);
    }
    // A request with no name at all.
    const nameless = try invoke(&svc, a, 0, reapi.path_wait_execution, "");
    try nameless.expectDone(5, 0);
    const s = svc.stats();
    try t.expectEqual(@as(u32, 8), s.wait_executions);
    // No fault was ever made: nothing counts as a re-attach.
    try t.expectEqual(@as(u32, 0), s.reattached);
}

// ---- Execute in the fault modes ------------------------------------------------------------------------------------------------------------

/// The fault hook of a case: counts its runs, notes what was true when it ran, and may call the service itself.
pub const Hook = struct {
    svc: *reapi.Service,
    a: std.mem.Allocator,
    runs: u32 = 0,
    /// The messages sent on the Execute calls (their sinks) when it ran, and whether every operation was done then.
    sent_at_run: usize = 0,
    done_at_run: bool = false,
    watched: []const *Sink = &.{},
    /// A WaitExecution made from inside the hook, and its sink.
    wait_inside: ?*Sink = null,
    /// The call made from the hook cannot be answered: its connection is gone.
    wait_connection_gone: bool = false,
    answered_at_run: bool = false,

    pub fn run(ctx: ?*anyopaque) u32 {
        const self: *Hook = @ptrCast(@alignCast(ctx.?));
        self.runs += 1;
        for (self.watched) |s| self.sent_at_run += s.sent.items.len;
        self.svc.mutex.lock();
        self.done_at_run = true;
        for (self.svc.ops.items) |op| {
            if (!op.done) self.done_at_run = false;
        }
        self.svc.mutex.unlock();
        if (self.wait_inside != null) {
            // Building a request in the test's arena cannot fail here.
            const sink = newSink(self.a, 0) catch unreachable;
            if (self.wait_connection_gone) sink.send_error = error.ConnectionClosed;
            self.wait_inside = invokeOn(self.svc, sink, reapi.path_wait_execution, waitRequest(self.a, "operations/1") catch unreachable);
            self.answered_at_run = self.wait_inside.?.status != null;
        }
        return 1;
    }
};

fn portAsGeneration(_: ?*anyopaque, port: u16) u32 {
    return port;
}

test "a fault mode: each Execute is one operation not done, the stream stays open, and the hook runs after the last is sent" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    inline for (.{ reapi.Mode.reset, reapi.Mode.blackhole }) |mode| {
        var svc = reapi.Service.init(t.allocator, mode, 2);
        defer svc.deinit();
        var hook: Hook = .{ .svc = &svc, .a = a };
        svc.hook = .{ .ctx = &hook, .run = Hook.run };
        svc.generation_of = .{ .ctx = null, .get = portAsGeneration };
        const action = try uploadAction(&svc, a, &.{}, &.{"out/x"});
        const first = try newSink(a, 0);
        const second = try newSink(a, 0);
        var watched = [_]*Sink{ first, second };
        hook.watched = &watched;
        var call = first.call();
        const h = svc.handler();
        h.call(h.ctx, &call, reapi.path_execute, try executeRequest(a, action));
        // One in flight: no fault yet, and the operation is not done, its stream open.
        try t.expectEqual(@as(u32, 0), hook.runs);
        try t.expectEqual(@as(?u32, null), first.status);
        const op1 = try parseOperation(a, first.sent.items[0]);
        try t.expect(!op1.done and !op1.has_response);
        try t.expectEqual(@as(u64, 3), op1.stage);
        try t.expectEqualStrings("operations/1", op1.name);
        var call2 = second.call();
        h.call(h.ctx, &call2, reapi.path_execute, try executeRequest(a, action));
        // Two in flight: the hook ran once, when both operations had been sent and none was done.
        try t.expectEqual(@as(u32, 1), hook.runs);
        try t.expectEqual(@as(usize, 2), hook.sent_at_run);
        try t.expect(!hook.done_at_run);
        // Nothing more was ever said on the two Execute streams.
        try t.expectEqual(@as(?u32, null), first.status);
        try t.expectEqual(@as(?u32, null), second.status);
        try t.expectEqual(@as(usize, 1), first.sent.items.len);
        try t.expectEqual(@as(usize, 1), second.sent.items.len);
        // The fault is on the record, and every operation is done now.
        var s = svc.stats();
        try t.expectEqual(@as(u32, 2), s.executes);
        try t.expectEqual(@as(u32, 1), s.faults);
        try t.expectEqual(@as(u32, 1), s.fault_generation);
        try t.expectEqual(@as(u32, 0), s.reattached);

        // A WaitExecution on a connection of generation 1 (the port stands for it) is answered done at once, and counts as a re-attach.
        const wait1 = try invoke(&svc, a, 1, reapi.path_wait_execution, try waitRequest(a, "operations/1"));
        try wait1.expectDone(0, 1);
        const done1 = try parseOperation(a, wait1.sent.items[0]);
        try t.expect(done1.done and done1.has_response);
        try t.expectEqualStrings("out/x", done1.outputs[0].path);
        // A wait on the old generation is answered too, and does not count.
        const wait_old = try invoke(&svc, a, 0, reapi.path_wait_execution, try waitRequest(a, "operations/2"));
        try wait_old.expectDone(0, 1);
        s = svc.stats();
        try t.expectEqual(@as(u32, 1), s.reattached);
        const wait2 = try invoke(&svc, a, 1, reapi.path_wait_execution, try waitRequest(a, "operations/2"));
        try wait2.expectDone(0, 1);
        s = svc.stats();
        try t.expectEqual(@as(u32, 2), s.reattached);
        try t.expectEqual(@as(u32, 3), s.wait_executions);
        // An Execute after the fault is answered like a healthy one.
        const late = try invoke(&svc, a, 1, reapi.path_execute, try executeRequest(a, action));
        try late.expectDone(0, 1);
        try t.expect((try parseOperation(a, late.sent.items[0])).done);
    }
}

test "a WaitExecution that arrives while the hook runs is kept, and answered when the operations are done" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var svc = reapi.Service.init(t.allocator, .reset, 1);
    defer svc.deinit();
    var hook: Hook = .{ .svc = &svc, .a = a };
    // Any sink stands for "a wait is to be made from the hook".
    hook.wait_inside = try newSink(a, 0);
    svc.hook = .{ .ctx = &hook, .run = Hook.run };
    svc.generation_of = .{ .ctx = null, .get = portAsGeneration };
    const action = try uploadAction(&svc, a, &.{}, &.{"out/x"});
    const exec = try invoke(&svc, a, 0, reapi.path_execute, try executeRequest(a, action));
    try t.expectEqual(@as(u32, 1), hook.runs);
    // Inside the hook the operation was not done: the wait got no answer then.
    try t.expect(!hook.answered_at_run);
    // After it, the kept wait was answered: the operation done, the call finished.
    const waiting = hook.wait_inside.?;
    try waiting.expectDone(0, 1);
    try t.expect((try parseOperation(a, waiting.sent.items[0])).done);
    try t.expectEqual(@as(?u32, null), exec.status);
    var out = std.Io.Writer.Allocating.init(a);
    try svc.summary(&out.writer);
    try t.expectEqualStrings("stand-in: executes=1 wait_executions=1 batch_reads=0 unimplemented=0 faults=1 fault_generation=1 reattached=0\n" ++
        "stand-in: WaitExecution operations/1 on connection generation 0: answered done\n", out.written());
}

test "without a hook the fault generation is 1, and the event log keeps the order of the calls" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var svc = reapi.Service.init(t.allocator, .blackhole, 1);
    defer svc.deinit();
    const action = try uploadAction(&svc, a, &.{}, &.{"out/x"});
    _ = try invoke(&svc, a, 0, reapi.path_execute, try executeRequest(a, action));
    _ = try invoke(&svc, a, 0, reapi.path_wait_execution, try waitRequest(a, "operations/1"));
    const log = try svc.eventLog(a);
    try t.expectEqual(@as(usize, 3), log.len);
    try t.expectEqual(reapi.Kind.execute, log[0].kind);
    try t.expectEqual(@as(u32, 1), log[0].op);
    try t.expectEqual(reapi.Kind.fault, log[1].kind);
    try t.expectEqual(@as(u32, 1), log[1].generation);
    try t.expectEqual(reapi.Kind.wait_execution, log[2].kind);
    try t.expect(log[2].answered_done);
    // The wait was on generation 0 (no `generation_of`), the fault's is 1: it is not a re-attach.
    try t.expectEqual(@as(u32, 0), svc.stats().reattached);
}

test "waitFor returns once the events it waits for have been recorded" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var svc = reapi.Service.init(t.allocator, .healthy, 4);
    defer svc.deinit();
    const action = try uploadAction(&svc, a, &.{}, &.{"out/x"});
    const Waiter = struct {
        fn run(s: *reapi.Service) void {
            s.waitFor(.execute, 2);
        }
    };
    const th = try std.Thread.spawn(.{}, Waiter.run, .{&svc});
    _ = try invoke(&svc, a, 0, reapi.path_execute, try executeRequest(a, action));
    _ = try invoke(&svc, a, 0, reapi.path_execute, try executeRequest(a, action));
    th.join();
    try t.expectEqual(@as(u32, 2), svc.stats().executes);
}

// ---- running out of memory ---------------------------------------------------------------------------------------------------------------------

test "a service that runs out of memory answers INTERNAL or leaks nothing, wherever it happens" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var fail_index: usize = 0;
    while (true) : (fail_index += 1) {
        var failing = std.testing.FailingAllocator.init(t.allocator, .{ .fail_index = fail_index });
        var svc = reapi.Service.init(failing.allocator(), .reset, 1);
        defer svc.deinit();
        svc.generation_of = .{ .ctx = null, .get = portAsGeneration };
        // Each call is made on its own, so a failure in one does not hide the others.
        const data = "blob";
        const d = try digestOf(a, data);
        _ = try invoke(&svc, a, 0, reapi.path_batch_update, try updateRequest(a, &.{.{ .digest = d, .data = data }}));
        _ = try invoke(&svc, a, 0, reapi.path_find_missing, try field(a, 2, try digestBytes(a, d)));
        _ = try invoke(&svc, a, 0, reapi.path_batch_read, try field(a, 2, try digestBytes(a, d)));
        _ = try invoke(&svc, a, 0, reapi.path_capabilities, "");
        _ = try invoke(&svc, a, 0, "/other/Call", "");
        // An action stored directly, so that the Execute below can be made whatever happened above.
        var cmd = pb.Writer.init(a);
        try cmd.bytes(7, "out/x");
        const cmd_digest = try digestOf(a, cmd.slice());
        var action = pb.Writer.init(a);
        try action.bytes(1, try digestBytes(a, cmd_digest));
        const action_digest = try digestOf(a, action.slice());
        _ = try invoke(&svc, a, 0, reapi.path_batch_update, try updateRequest(a, &.{
            .{ .digest = cmd_digest, .data = cmd.slice() },
            .{ .digest = action_digest, .data = action.slice() },
        }));
        _ = try invoke(&svc, a, 0, reapi.path_execute, try executeRequest(a, action_digest));
        _ = try invoke(&svc, a, 1, reapi.path_wait_execution, try waitRequest(a, "operations/1"));
        if (svc.outputPaths(failing.allocator())) |paths| {
            for (paths) |p| failing.allocator().free(p);
            failing.allocator().free(paths);
        } else |_| {}
        if (svc.eventLog(failing.allocator())) |log| failing.allocator().free(log) else |_| {}
        if (!failing.has_induced_failure) break;
    }
    try t.expect(fail_index > 10);
}

test {
    _ = @import("reapi_more_test.zig");
}
