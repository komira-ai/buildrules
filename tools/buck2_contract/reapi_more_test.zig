//! reapi.zig through its call interface, continued: allocations that fail at each point of a call, a connection that goes away, requests that cannot
//! be read, and the summary. The recorder call and the request builders are those of reapi_test.zig.

const std = @import("std");
const pb = @import("pb.zig");
const h2 = @import("h2.zig");
const reapi = @import("reapi.zig");
const base = @import("reapi_test.zig");
const t = std.testing;
const Sink = base.Sink;
const Hook = base.Hook;
const Digest = base.Digest;
const newSink = base.newSink;
const invoke = base.invoke;
const invokeOn = base.invokeOn;
const digestOf = base.digestOf;
const digestBytes = base.digestBytes;
const field = base.field;
const concat = base.concat;
const updateRequest = base.updateRequest;
const executeRequest = base.executeRequest;
const waitRequest = base.waitRequest;

// ---- running out of memory, call by call --------------------------------------------------------------------------------------------------

/// Runs `scenario` once for each allocation it makes, failing that allocation and every one after it, until a run fails nothing. A failed in-place
/// growth falls back to an allocation, so every growth of a buffer is one of the points too. The scenario frees what it made, and nothing may be
/// left allocated whatever failed. The second allocator is the test's own, for requests.
fn sweepAllocations(comptime scenario: fn (std.mem.Allocator, std.mem.Allocator) anyerror!void) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var fail_index: usize = 0;
    while (true) : (fail_index += 1) {
        var failing = std.testing.FailingAllocator.init(t.allocator, .{ .fail_index = fail_index, .resize_fail_index = 0 });
        try scenario(failing.allocator(), arena.allocator());
        try t.expectEqual(failing.allocated_bytes, failing.freed_bytes);
        if (!failing.has_induced_failure) break;
    }
}

/// A BatchUpdateBlobs call that stores `data`, whatever its answer is; the digest of `data`.
fn store(svc: *reapi.Service, a: std.mem.Allocator, data: []const u8) !Digest {
    const d = try digestOf(a, data);
    _ = try invoke(svc, a, 0, reapi.path_batch_update, try updateRequest(a, &.{.{ .digest = d, .data = data }}));
    return d;
}

/// `uploadAction`, without expecting the uploads to be answered well.
fn storeAction(svc: *reapi.Service, a: std.mem.Allocator, paths: []const []const u8) !Digest {
    return storeActionOf(svc, a, &.{}, paths);
}

/// An action whose command has these `output_files` and `output_paths`, stored.
fn storeActionOf(svc: *reapi.Service, a: std.mem.Allocator, files: []const []const u8, paths: []const []const u8) !Digest {
    var cmd = pb.Writer.init(a);
    for (files) |f| try cmd.bytes(3, f);
    for (paths) |p| try cmd.bytes(7, p);
    const cmd_digest = try store(svc, a, cmd.slice());
    var action = pb.Writer.init(a);
    try action.bytes(1, try digestBytes(a, cmd_digest));
    return store(svc, a, action.slice());
}

const three_paths = [_][]const u8{ "out/first-output-file", "out/second-output-file", "out/third-output-file" };

/// Records calls of an unknown operation until the event log has `leave` free places before it must grow, so the next recorded event is the one
/// whose room is made (or, with `leave` 1, the one after it). A log that could not be made at all is left as it is.
fn padEvents(svc: *reapi.Service, a: std.mem.Allocator, leave: usize) !void {
    for (0..64) |_| {
        if (svc.events.items.len + leave >= svc.events.capacity) return;
        const sink = try invoke(svc, a, 0, reapi.path_wait_execution, try waitRequest(a, "operations/99"));
        if (sink.status != reapi.status_not_found) return;
    }
}

fn scenarioFindMissing(gpa: std.mem.Allocator, a: std.mem.Allocator) anyerror!void {
    var svc = reapi.Service.init(gpa, .healthy, 1);
    defer svc.deinit();
    const present = try store(&svc, a, "x" ** 300);
    const absent = try digestOf(a, "not stored");
    // A field the call does not read comes first, and a digest of the right hash and the wrong size is missing too.
    const wrong_size: Digest = .{ .hash = present.hash, .size = 5 };
    _ = try invoke(&svc, a, 0, reapi.path_find_missing, try concat(a, &.{
        try field(a, 1, "instance"),
        try field(a, 2, try digestBytes(a, present)),
        try field(a, 2, try digestBytes(a, absent)),
        try field(a, 2, try digestBytes(a, wrong_size)),
    }));
}

fn scenarioBatchUpdate(gpa: std.mem.Allocator, a: std.mem.Allocator) anyerror!void {
    var svc = reapi.Service.init(gpa, .healthy, 1);
    defer svc.deinit();
    const good = try digestOf(a, "y" ** 300);
    const wrong: Digest = .{ .hash = good.hash, .size = 1 };
    _ = try invoke(&svc, a, 0, reapi.path_batch_update, try updateRequest(a, &.{
        .{ .digest = good, .data = "y" ** 300 },
        .{ .digest = wrong, .data = "y" ** 300 },
        // A short digest, so that the entry's answer is a message that grows when the refusal is added to it.
        .{ .digest = .{ .hash = "a" ** 24, .size = 1 }, .data = "q" },
    }));
}

fn scenarioBatchRead(gpa: std.mem.Allocator, a: std.mem.Allocator) anyerror!void {
    var svc = reapi.Service.init(gpa, .healthy, 1);
    defer svc.deinit();
    const present = try store(&svc, a, "z" ** 300);
    const absent = try digestOf(a, "not stored");
    try padEvents(&svc, a, 0);
    _ = try invoke(&svc, a, 0, reapi.path_batch_read, try concat(a, &.{
        try field(a, 1, "instance"),
        try field(a, 2, try digestBytes(a, present)),
        try field(a, 2, try digestBytes(a, absent)),
    }));
}

fn scenarioUnimplemented(gpa: std.mem.Allocator, a: std.mem.Allocator) anyerror!void {
    var svc = reapi.Service.init(gpa, .healthy, 1);
    defer svc.deinit();
    try padEvents(&svc, a, 0);
    _ = try invoke(&svc, a, 0, "/google.bytestream.ByteStream/Read", "");
}

fn scenarioHealthyExecute(gpa: std.mem.Allocator, a: std.mem.Allocator) anyerror!void {
    var svc = reapi.Service.init(gpa, .healthy, 1);
    defer svc.deinit();
    const action = try storeAction(&svc, a, &three_paths);
    try padEvents(&svc, a, 0);
    _ = try invoke(&svc, a, 0, reapi.path_execute, try executeRequest(a, action));
    try padEvents(&svc, a, 0);
    _ = try invoke(&svc, a, 0, reapi.path_wait_execution, try waitRequest(a, "operations/1"));
    // The operations and their events agree whatever failed: an Execute that was answered an error has no operation, and one that has has its event.
    const paths = try svc.outputPaths(t.allocator);
    defer {
        for (paths) |p| t.allocator.free(p);
        t.allocator.free(paths);
    }
    const log = try svc.eventLog(t.allocator);
    defer t.allocator.free(log);
    var operations: usize = 0;
    for (log) |e| {
        if (e.kind == .execute and e.op > 0) operations += 1;
    }
    try t.expectEqual(operations * three_paths.len, paths.len);
}

/// Output paths of the lengths at which one of the buffers of the answer is full to the byte, so that the next field written to it makes it grow.
fn scenarioOutputPathLengths(gpa: std.mem.Allocator, a: std.mem.Allocator) anyerror!void {
    var svc = reapi.Service.init(gpa, .healthy, 1);
    defer svc.deinit();
    for (33..37) |length| {
        const path = try a.alloc(u8, length);
        @memset(path, 'p');
        const action = try storeAction(&svc, a, &.{path});
        _ = try invoke(&svc, a, 0, reapi.path_execute, try executeRequest(a, action));
    }
}

fn scenarioOutputFiles(gpa: std.mem.Allocator, a: std.mem.Allocator) anyerror!void {
    var svc = reapi.Service.init(gpa, .healthy, 1);
    defer svc.deinit();
    const action = try storeActionOf(&svc, a, &three_paths, &.{});
    _ = try invoke(&svc, a, 0, reapi.path_execute, try executeRequest(a, action));
}

fn scenarioExecuteWithNoAction(gpa: std.mem.Allocator, a: std.mem.Allocator) anyerror!void {
    var svc = reapi.Service.init(gpa, .healthy, 1);
    defer svc.deinit();
    _ = try invoke(&svc, a, 0, reapi.path_execute, "");
    try padEvents(&svc, a, 0);
    _ = try invoke(&svc, a, 0, reapi.path_wait_execution, try waitRequest(a, "operations/9"));
}

fn scenarioFault(gpa: std.mem.Allocator, a: std.mem.Allocator) anyerror!void {
    var svc = reapi.Service.init(gpa, .reset, 2);
    defer svc.deinit();
    const action = try storeAction(&svc, a, &.{"out/x"});
    try padEvents(&svc, a, 0);
    _ = try invoke(&svc, a, 0, reapi.path_execute, try executeRequest(a, action));
    // This wait is kept, and answered when the second Execute makes the fault.
    try padEvents(&svc, a, 0);
    _ = try invoke(&svc, a, 0, reapi.path_wait_execution, try waitRequest(a, "operations/1"));
    try padEvents(&svc, a, 1);
    _ = try invoke(&svc, a, 0, reapi.path_execute, try executeRequest(a, action));
}

fn scenarioReports(gpa: std.mem.Allocator, a: std.mem.Allocator) anyerror!void {
    // The service itself does not run out of memory here; the copies it hands out do.
    var svc = reapi.Service.init(t.allocator, .healthy, 1);
    defer svc.deinit();
    const action = try storeAction(&svc, a, &three_paths);
    _ = try invoke(&svc, a, 0, reapi.path_execute, try executeRequest(a, action));
    _ = try invoke(&svc, a, 0, reapi.path_execute, try executeRequest(a, action));
    if (svc.outputPaths(gpa)) |paths| {
        try t.expectEqual(@as(usize, 6), paths.len);
        for (paths) |p| gpa.free(p);
        gpa.free(paths);
    } else |e| try t.expectEqual(error.OutOfMemory, e);
    if (svc.eventLog(gpa)) |log| {
        try t.expectEqual(@as(usize, 2), log.len);
        gpa.free(log);
    } else |e| try t.expectEqual(error.OutOfMemory, e);
}

test "an allocation that fails inside FindMissingBlobs, BatchUpdateBlobs or BatchReadBlobs is answered INTERNAL and leaves nothing allocated" {
    try sweepAllocations(scenarioFindMissing);
    try sweepAllocations(scenarioBatchUpdate);
    try sweepAllocations(scenarioBatchRead);
}

test "an allocation that fails while recording an unimplemented call leaves nothing allocated" {
    try sweepAllocations(scenarioUnimplemented);
}

test "an allocation that fails inside Execute, WaitExecution or the fault leaves no operation half made, and nothing allocated" {
    try sweepAllocations(scenarioHealthyExecute);
    try sweepAllocations(scenarioOutputPathLengths);
    try sweepAllocations(scenarioOutputFiles);
    try sweepAllocations(scenarioExecuteWithNoAction);
    try sweepAllocations(scenarioFault);
}

test "the copies of the output paths and of the event log fail with OutOfMemory and free what they had made" {
    try sweepAllocations(scenarioReports);
}

// ---- a connection that goes away, and requests that cannot be read ------------------------------------------------------------------------

/// What each call is asked and what it has, for the cases where the connection fails.
const Gone = struct { path: []const u8, request: []const u8, messages: usize };

fn goneCases(svc: *reapi.Service, a: std.mem.Allocator) ![]const Gone {
    const stored = try store(svc, a, "stored");
    const action = try storeAction(svc, a, &.{"out/x"});
    const digest = try field(a, 2, try digestBytes(a, stored));
    return a.dupe(Gone, &.{
        .{ .path = reapi.path_capabilities, .request = "", .messages = 1 },
        .{ .path = reapi.path_find_missing, .request = digest, .messages = 1 },
        .{ .path = reapi.path_batch_update, .request = try updateRequest(a, &.{.{ .digest = stored, .data = "stored" }}), .messages = 1 },
        .{ .path = reapi.path_batch_read, .request = digest, .messages = 1 },
        .{ .path = reapi.path_execute, .request = try executeRequest(a, action), .messages = 1 },
        .{ .path = reapi.path_wait_execution, .request = try waitRequest(a, "operations/1"), .messages = 1 },
    });
}

test "a call whose answer cannot be sent is finished INVALID_ARGUMENT naming the error, with nothing sent" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var svc = reapi.Service.init(t.allocator, .healthy, 1);
    defer svc.deinit();
    // The wait in the last case needs the operation the Execute before it made.
    for (try goneCases(&svc, a)) |c| {
        const sink = try newSink(a, 0);
        sink.send_error = error.ConnectionClosed;
        _ = invokeOn(&svc, sink, c.path, c.request);
        try t.expectEqual(@as(?u32, reapi.status_invalid_argument), sink.status);
        try t.expectEqualStrings("ConnectionClosed", sink.message);
        try t.expectEqual(@as(usize, 0), sink.sent.items.len);
    }
}

test "a call whose end cannot be sent has sent its answer, and nothing more is attempted" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var svc = reapi.Service.init(t.allocator, .healthy, 1);
    defer svc.deinit();
    for (try goneCases(&svc, a)) |c| {
        const sink = try newSink(a, 0);
        sink.finish_error = error.ConnectionClosed;
        _ = invokeOn(&svc, sink, c.path, c.request);
        try t.expectEqual(@as(?u32, null), sink.status);
        try t.expectEqual(c.messages, sink.sent.items.len);
    }
}

test "an Execute in a fault mode whose first answer cannot be sent is finished INVALID_ARGUMENT, and the fault does not run" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var svc = reapi.Service.init(t.allocator, .reset, 1);
    defer svc.deinit();
    const action = try storeAction(&svc, a, &.{"out/x"});
    const sink = try newSink(a, 0);
    sink.send_error = error.ConnectionClosed;
    _ = invokeOn(&svc, sink, reapi.path_execute, try executeRequest(a, action));
    try t.expectEqual(@as(?u32, reapi.status_invalid_argument), sink.status);
    try t.expectEqual(@as(u32, 0), svc.stats().faults);
}

test "a WaitExecution kept through the hook whose connection is gone does not stop the fault, and is counted answered" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var svc = reapi.Service.init(t.allocator, .reset, 1);
    defer svc.deinit();
    var hook: Hook = .{ .svc = &svc, .a = a, .wait_connection_gone = true };
    hook.wait_inside = try newSink(a, 0);
    svc.hook = .{ .ctx = &hook, .run = Hook.run };
    const action = try storeAction(&svc, a, &.{"out/x"});
    _ = try invoke(&svc, a, 0, reapi.path_execute, try executeRequest(a, action));
    try t.expectEqual(@as(u32, 1), svc.stats().faults);
    const waiting = hook.wait_inside.?;
    try t.expectEqual(@as(?u32, null), waiting.status);
    try t.expectEqual(@as(usize, 0), waiting.sent.items.len);
    const log = try svc.eventLog(a);
    try t.expectEqual(@as(usize, 3), log.len);
    try t.expect(log[1].answered_done);
}

/// A field `number` holding `data`, written by hand so that `data` need not be a message.
fn raw(a: std.mem.Allocator, number: u8, data: []const u8) ![]const u8 {
    return concat(a, &.{ &.{ number << 3 | 2, @intCast(data.len) }, data });
}

/// A message whose field 1 is a varint where bytes are expected: as a digest, its hash is the wrong type.
const wrong_type = "\x08\x01";
/// A field of a message that says it is 9 bytes long, and is not.
const truncated = "\x0a\x09";
/// A BatchUpdateBlobs entry whose digest is `wrong_type`: its hash is a varint.
const digest_wrong_type = "\x0a\x02\x08\x01";

test "a request that is malformed at any field a call reads is answered INVALID_ARGUMENT, naming why" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var svc = reapi.Service.init(t.allocator, .healthy, 1);
    defer svc.deinit();
    _ = try store(&svc, a, "stored");
    const Case = struct { path: []const u8, request: []const u8, why: []const u8 };
    const requests = [_]Case{
        .{ .path = reapi.path_find_missing, .request = truncated, .why = "Truncated" },
        .{ .path = reapi.path_find_missing, .request = "\x10\x01", .why = "WrongType" },
        .{ .path = reapi.path_find_missing, .request = try field(a, 2, wrong_type), .why = "WrongType" },
        .{ .path = reapi.path_find_missing, .request = try field(a, 2, truncated), .why = "Truncated" },
        .{ .path = reapi.path_batch_update, .request = truncated, .why = "Truncated" },
        .{ .path = reapi.path_batch_update, .request = "\x10\x01", .why = "WrongType" },
        .{ .path = reapi.path_batch_update, .request = try field(a, 2, wrong_type), .why = "WrongType" },
        .{ .path = reapi.path_batch_update, .request = try field(a, 2, "\x10\x01"), .why = "WrongType" },
        .{ .path = reapi.path_batch_update, .request = try field(a, 2, truncated), .why = "Truncated" },
        .{ .path = reapi.path_batch_update, .request = try field(a, 2, digest_wrong_type), .why = "WrongType" },
        .{ .path = reapi.path_batch_read, .request = truncated, .why = "Truncated" },
        .{ .path = reapi.path_batch_read, .request = "\x10\x01", .why = "WrongType" },
        .{ .path = reapi.path_batch_read, .request = try field(a, 2, wrong_type), .why = "WrongType" },
        .{ .path = reapi.path_execute, .request = truncated, .why = "Truncated" },
        .{ .path = reapi.path_execute, .request = "\x30\x01", .why = "WrongType" },
        .{ .path = reapi.path_execute, .request = try field(a, 6, wrong_type), .why = "WrongType" },
        .{ .path = reapi.path_execute, .request = try field(a, 6, truncated), .why = "Truncated" },
        .{ .path = reapi.path_wait_execution, .request = truncated, .why = "Truncated" },
        .{ .path = reapi.path_wait_execution, .request = wrong_type, .why = "WrongType" },
    };
    for (requests) |c| {
        const sink = try invoke(&svc, a, 0, c.path, c.request);
        try t.expectEqual(@as(?u32, reapi.status_invalid_argument), sink.status);
        try t.expectEqualStrings(c.why, sink.message);
        try t.expectEqual(@as(usize, 0), sink.sent.items.len);
    }
}

test "an Execute whose stored action or command cannot be read is answered INVALID_ARGUMENT" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var svc = reapi.Service.init(t.allocator, .healthy, 1);
    defer svc.deinit();
    // Actions that are not an action, then commands that are not a command, each named by a good action; the error each is answered with.
    var actions: std.ArrayList(Digest) = .empty;
    for ([_][]const u8{ wrong_type, try raw(a, 1, wrong_type), truncated }) |bad| try actions.append(a, try store(&svc, a, bad));
    for ([_][]const u8{ "\x18\x01", "\x38\x01", truncated }) |bad| {
        const command = try store(&svc, a, bad);
        try actions.append(a, try store(&svc, a, try raw(a, 1, try digestBytes(a, command))));
    }
    const why = [_][]const u8{ "WrongType", "WrongType", "Truncated", "WrongType", "WrongType", "Truncated" };
    for (actions.items, why) |action, expected| {
        const sink = try invoke(&svc, a, 0, reapi.path_execute, try executeRequest(a, action));
        try t.expectEqual(@as(?u32, reapi.status_invalid_argument), sink.status);
        try t.expectEqualStrings(expected, sink.message);
        try t.expectEqual(@as(usize, 0), sink.sent.items.len);
    }
    try t.expectEqual(@as(u32, 0), svc.stats().executes);
}

// ---- the summary ----------------------------------------------------------------------------------------------------------------------

test "the summary says which waits were answered done and which were not, and every unimplemented path; a writer that fills fails with WriteFailed" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var svc = reapi.Service.init(t.allocator, .reset, 2);
    defer svc.deinit();
    const action = try storeAction(&svc, a, &.{"out/x"});
    _ = try invoke(&svc, a, 0, reapi.path_execute, try executeRequest(a, action));
    // Kept: the fault has not come.
    _ = try invoke(&svc, a, 0, reapi.path_wait_execution, try waitRequest(a, "operations/1"));
    _ = try invoke(&svc, a, 0, "/google.bytestream.ByteStream/Write", "");
    _ = try invoke(&svc, a, 0, "/build.bazel.remote.execution.v2.ActionCache/UpdateActionResult", "");
    const expected = "stand-in: executes=1 wait_executions=1 batch_reads=0 unimplemented=2 faults=0 fault_generation=0 reattached=0\n" ++
        "stand-in: WaitExecution operations/1 on connection generation 0: not answered done\n" ++
        "stand-in: UNIMPLEMENTED /google.bytestream.ByteStream/Write\n" ++
        "stand-in: UNIMPLEMENTED /build.bazel.remote.execution.v2.ActionCache/UpdateActionResult\n";
    var buf: [expected.len]u8 = undefined;
    var full = std.Io.Writer.fixed(&buf);
    try svc.summary(&full);
    try t.expectEqualStrings(expected, full.buffered());
    // Cut at the end of each line, or inside it: every shorter room fails.
    for (0..expected.len) |room| {
        var w = std.Io.Writer.fixed(buf[0..room]);
        try t.expectError(error.WriteFailed, svc.summary(&w));
    }
}
