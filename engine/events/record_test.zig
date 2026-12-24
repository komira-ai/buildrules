//! The event record (record.zig): every kind reads back as it was written, the bytes are the ones docs/events.md lays out (written here
//! field by field), every refusal of bytes that are not an event is named, and a kind or a field a reader does not know is stepped over.
const std = @import("std");
const Allocator = std.mem.Allocator;
const record = @import("record.zig");
const t = std.testing;

fn arena() std.heap.ArenaAllocator {
    return std.heap.ArenaAllocator.init(t.allocator);
}

const k1: record.Digest = [_]u8{0x11} ** 32;
const k2: record.Digest = [_]u8{0x22} ** 32;

/// One event of each kind, each status, an optional digest given and not, and a finish with outputs of each kind.
fn everyKind() []const record.Event {
    const S = struct {
        const outputs = [_]record.Output{
            .{ .path = "out/a.o", .what = .{ .file = .{ .mode = 0o644, .blob = .{ .size = 3, .sha256 = k1 } } } },
            .{ .path = "out/d", .what = .{ .directory = k2 } },
            .{ .path = "out/l", .what = .{ .symlink = "a.o" } },
        };
        const events = [_]record.Event{
            .{ .time_us = 1, .body = .{ .job_start = .{ .target = "//p:a", .platform = "//cfg:linux", .key = k1, .principal = "ci", .trusted = true } } },
            .{ .time_us = 2, .body = .{ .job_start = .{ .target = "//p:a", .platform = "//cfg:linux", .key = k1, .principal = "alice", .trusted = false } } },
            .{ .time_us = 3, .body = .{ .target_hit = .{ .result = k2, .namespace = "private/alice" } } },
            .{ .time_us = 4, .body = .{ .action_hit = .{ .action = .{ .category = "cc", .identifier = "a" }, .key = k1 } } },
            .{ .time_us = 5, .body = .{ .action_start = .{ .category = "cc" } } },
            .{ .time_us = 6, .body = .{ .action_end = .{ .action = .{ .category = "cc", .identifier = "a" }, .key = k1, .duration_us = 300, .status = .{ .exited = 0 } } } },
            .{ .time_us = 7, .body = .{ .failure = .{ .action = .{ .category = "ld" }, .status = .{ .signaled = 9 }, .stdout = .{ .size = 2, .sha256 = k1 }, .stderr = record.Blob.empty } } },
            .{ .time_us = 8, .body = .{ .failure = .{ .action = .{ .category = "ld" }, .status = .timed_out, .stdout = record.Blob.empty, .stderr = record.Blob.empty } } },
            .{ .time_us = 9, .body = .{ .dynamic_round = .{ .round = 1, .steps = 2, .deferred = 3 } } },
            .{ .time_us = 10, .body = .{ .finish = .{ .outcome = .built, .label = "root//p:a (root//cfg:linux#0)", .result = k2, .ran = 2, .outputs = &outputs } } },
            .{ .time_us = 11, .body = .{ .finish = .{ .outcome = .refused, .label = "//p:a", .message = "no" } } },
            .{ .time_us = 12, .body = .{ .request_start = .{ .targets = 4 } } },
            .{ .time_us = 13, .body = .{ .skip = .{ .target = "//p:b", .key = k1, .reason = "a dependency failed" } } },
            .{ .time_us = 14, .body = .{ .skip = .{ .target = "//p:c", .reason = "r" } } },
            .{ .time_us = 1 << 40, .body = .request_end },
        };
    };
    return &S.events;
}

test "events record: every kind reads back as it was written (defect: a field dropped or read in another order)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    for (everyKind()) |e| {
        const bytes = try record.encode(a, e);
        try t.expectEqualDeep(e, try record.decode(a, bytes));
    }
}

test "events record: a job's start is the bytes docs/events.md lays out (defect: the format changed without a new version)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    const e: record.Event = .{ .time_us = 300, .body = .{ .job_start = .{ .target = "//p:a", .platform = "//c:l", .key = k1, .principal = "ci", .trusted = true } } };
    var want: std.ArrayList(u8) = .empty;
    try want.appendSlice(a, "EVT\x01");
    // 300 as a uvarint: its low seven bits with the continuation bit, then 2.
    try want.appendSlice(a, &.{ 0xac, 0x02 });
    // The kind, then the body's length: 1 + 5, 1 + 5, 32, 1 + 2, 1.
    try want.appendSlice(a, &.{ 1, 48 });
    try want.appendSlice(a, "\x05//p:a\x05//c:l");
    try want.appendSlice(a, &k1);
    try want.appendSlice(a, "\x02ci\x01");
    try t.expectEqualSlices(u8, want.items, try record.encode(a, e));
}

/// The bytes of an event of `kind` whose body is `b`, written by hand.
fn raw(a: Allocator, kind: u8, b: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(a, "EVT\x01\x07");
    try out.append(a, kind);
    try out.append(a, @intCast(b.len));
    try out.appendSlice(a, b);
    return out.items;
}

test "events record: a kind this reader does not know is kept with its bytes and written back the same (defect: a newer writer's log refused)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    for ([_]u8{ 42, 0 }) |kind| {
        const bytes = try raw(a, kind, "abc");
        const e = try record.decode(a, bytes);
        try t.expectEqual(@as(u64, 7), e.time_us);
        try t.expectEqual(kind, e.body.unknown.kind);
        try t.expectEqualStrings("abc", e.body.unknown.bytes);
        try t.expectEqualSlices(u8, bytes, try record.encode(a, e));
    }
}

test "events record: bytes after the fields a reader knows are left unread (defect: a field added at the end of a kind refused)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    const e: record.Event = .{ .time_us = 7, .body = .{ .request_start = .{ .targets = 5 } } };
    const longer = try raw(a, 9, "\x05later field");
    try t.expectEqualDeep(e, try record.decode(a, longer));
}

test "events record: bytes that are not an event are refused by name" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    const good = try record.encode(a, .{ .time_us = 1, .body = .request_end });
    const Case = struct { bytes: []const u8, err: anyerror };
    const unsorted = try record.encode(a, .{ .time_us = 1, .body = .{ .finish = .{ .outcome = .built, .label = "x", .outputs = &.{
        .{ .path = "b", .what = .{ .symlink = "x" } },
        .{ .path = "a", .what = .{ .symlink = "x" } },
    } } } });
    const bad_path = try record.encode(a, .{ .time_us = 1, .body = .{ .finish = .{ .outcome = .built, .label = "x", .outputs = &.{
        .{ .path = "/abs", .what = .{ .symlink = "x" } },
    } } } });
    const cases = [_]Case{
        .{ .bytes = "XYZ\x01\x00\x0b\x00", .err = error.BadMagic },
        .{ .bytes = "EVT\x02\x00\x0b\x00", .err = error.UnsupportedVersion },
        .{ .bytes = "EVT\x01", .err = error.Truncated },
        .{ .bytes = "EV", .err = error.Truncated },
        .{ .bytes = try std.mem.concat(a, u8, &.{ good, "x" }), .err = error.TrailingBytes },
        // A body shorter than its kind's fields.
        .{ .bytes = try raw(a, 1, "\x05//p"), .err = error.Truncated },
        // A status, an outcome, a bool and an optional digest out of their ranges.
        .{ .bytes = try raw(a, 5, try std.mem.concat(a, u8, &.{ "\x02cc\x00", &k1, "\x00\x09" })), .err = error.UnknownValue },
        .{ .bytes = try raw(a, 8, "\x09"), .err = error.UnknownValue },
        .{ .bytes = try raw(a, 1, try std.mem.concat(a, u8, &.{ "\x00\x00", &k1, "\x00\x02" })), .err = error.UnknownValue },
        .{ .bytes = try raw(a, 10, "\x00\x02"), .err = error.UnknownValue },
        .{ .bytes = unsorted, .err = error.Unsorted },
        .{ .bytes = bad_path, .err = error.BadPath },
    };
    for (cases) |c| try t.expectError(c.err, record.decode(a, c.bytes));
}

test "events record: an action is named by its category, and its identifier after a space when it has one" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    try t.expectEqualStrings("cc a.o", try record.actionName(a, .{ .category = "cc", .identifier = "a.o" }));
    try t.expectEqualStrings("cc", try record.actionName(a, .{ .category = "cc" }));
}

test "events record: an allocation refused while writing or reading is out of memory" {
    const outputs = [_]record.Output{.{ .path = "o", .what = .{ .symlink = "x" } }};
    const e: record.Event = .{ .time_us = 1, .body = .{ .finish = .{ .outcome = .built, .label = "x", .outputs = &outputs } } };
    var ar = arena();
    defer ar.deinit();
    const bytes = try record.encode(ar.allocator(), e);
    var none = t.FailingAllocator.init(t.allocator, .{ .fail_index = 0 });
    try t.expectError(error.OutOfMemory, record.encode(none.allocator(), e));
    try t.expectError(error.OutOfMemory, record.decode(none.allocator(), bytes));
}

/// The uvarint of `n`, as ac_record.zig writes one.
fn uvarint(a: Allocator, out: *std.ArrayList(u8), n: u64) !void {
    var x = n;
    while (x >= 0x80) : (x >>= 7) try out.append(a, @as(u8, @truncate(x)) | 0x80);
    try out.append(a, @truncate(x));
}

/// The uvarint at `at` of `bytes`, and where it ends.
fn readUvarint(bytes: []const u8, at: usize) struct { n: u64, end: usize } {
    var n: u64 = 0;
    var i = at;
    var shift: u6 = 0;
    while (true) : (shift += 7) {
        const b = bytes[i];
        i += 1;
        n |= @as(u64, b & 0x7f) << shift;
        if (b & 0x80 == 0) return .{ .n = n, .end = i };
    }
}

test "events record: every event cut short, anywhere, is refused as truncated (defect: a half-written event read as a whole one)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    for (everyKind()) |e| {
        const bytes = try record.encode(a, e);
        for (0..bytes.len) |n| try t.expectError(error.Truncated, record.decode(a, bytes[0..n]));
    }
}

test "events record: every body cut short inside a well-formed record is refused as truncated (defect: a missing field read as zero)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    for (everyKind()) |e| {
        // A request's end has no field to cut.
        if (e.body == .request_end) continue;
        const bytes = try record.encode(a, e);
        const time = readUvarint(bytes, 4);
        const kind = bytes[time.end];
        const len = readUvarint(bytes, time.end + 1);
        const body = bytes[len.end..];
        try t.expectEqual(len.n, body.len);
        for (0..body.len) |n| {
            var cut: std.ArrayList(u8) = .empty;
            try cut.appendSlice(a, "EVT\x01");
            try uvarint(a, &cut, e.time_us);
            try cut.append(a, kind);
            try uvarint(a, &cut, n);
            try cut.appendSlice(a, body[0..n]);
            try t.expectError(error.Truncated, record.decode(a, cut.items));
        }
    }
}
