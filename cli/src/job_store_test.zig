//! job-store: the store `buildrules job-build` opens (job_store.zig), below the command (whose runs over a directory and an S3 front are
//! job_build_test.zig's and job_build_fetch_test.zig's): the access key read from both forms of a key file, and each file that is
//! not one refused with exactly what it lacks and nothing of its text; the check of an object that exists, over a store in memory (a name
//! made of the bytes is held to them, a record is left unread, every other call passes unchanged); and the exit code of each status a
//! front can answer.

const std = @import("std");
const kit = @import("testkit.zig");
const job_store = @import("job_store.zig");
const graph = @import("buck2_graph").graph;
const t = std.testing;

const max_len = graph.http_store.max_credential_len;

test "job-store: a key file is read as JSON or as two lines, and other fields of the JSON are not read" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    for ([_][]const u8{
        "{\"access_key_id\": \"id\", \"secret_access_key\": \"s/+=\"}",
        " \n{\"secret_access_key\": \"s/+=\", \"access_key_id\": \"id\", \"write_prefixes\": [\"cas/\"]}\n",
        "id\ns/+=",
        "id\ns/+=\n",
        "id\r\ns/+=\r\n\r\n",
    }) |text| {
        var why: []const u8 = "";
        const c = try job_store.keyOf(ar.allocator(), text, &why);
        try t.expectEqualStrings("id", c.access_key_id);
        try t.expectEqualStrings("s/+=", c.secret_access_key);
        try t.expectEqualStrings("us-east-1", c.region);
    }
    var why: []const u8 = "";
    const longest = try job_store.keyOf(ar.allocator(), "k" ** max_len ++ "\n" ++ "s" ** max_len, &why);
    try t.expectEqual(max_len, longest.secret_access_key.len);
}

test "job-store: a key file with one half of a key, neither, or anything that is not one is refused with what it lacks and nothing of its text" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const not_json = "it is not a JSON object with the strings access_key_id and secret_access_key";
    for ([_][2][]const u8{
        .{ "", "it is empty" },
        .{ " \r\n\t", "it is empty" },
        .{ "id", "the secret access key is missing" },
        .{ "id\n\n", "the secret access key is missing" },
        .{ "\nsecret", "the access key id is missing" },
        .{ "id\nsecret\nmore", "it has more than two lines" },
        .{ "{\"access_key_id\": \"id\"}", "the secret access key is missing" },
        .{ "{\"secret_access_key\": \"secret\"}", "the access key id is missing" },
        .{ "{}", "the access key id is missing" },
        .{ "{\"access_key_id\": \"id\", \"secret_access_key\": 7}", not_json },
        .{ "{\"access_key_id\": \"id\"", not_json },
        .{ "i d\nsecret", "the access key id has a character that is not visible ASCII" },
        .{ "id\nse\x01cret", "the secret access key has a character that is not visible ASCII" },
        .{ "{\"access_key_id\": \"id\\r\\nx: y\", \"secret_access_key\": \"s\"}", "the access key id has a character that is not visible ASCII" },
        .{ "k" ** (max_len + 1) ++ "\nsecret", "the access key id is longer than 128 characters" },
        .{ "id\n" ++ "s" ** (max_len + 1), "the secret access key is longer than 128 characters" },
    }) |c| {
        var why: []const u8 = "";
        try t.expectError(error.BadKeyFile, job_store.keyOf(ar.allocator(), c[0], &why));
        try t.expectEqualStrings(c[1], why);
    }
}

test "job-store: an allocation that fails while a key file is read is OutOfMemory, not a file that is no key" {
    const Read = struct {
        pub fn call(_: @This(), a: std.mem.Allocator) !bool {
            var ar = std.heap.ArenaAllocator.init(a);
            defer ar.deinit();
            var why: []const u8 = "";
            _ = try job_store.keyOf(ar.allocator(), "{\"access_key_id\": \"i\\u0064\", \"secret_access_key\": \"s\\u0065\"}", &why);
            return true;
        }
    };
    try kit.sweepOomPinned(Read{});
}

/// A store whose every object exists and holds `held`, or fails to be read with `read_error`; it counts its reads.
const Holds = struct {
    held: []const u8 = "",
    read_error: ?anyerror = null,
    put_error: ?anyerror = error.Exists,
    reads: usize = 0,

    fn store(s: *Holds) graph.ObjectStore {
        return .{ .ctx = s, .vtable = &.{ .get = get, .get_range = getRange, .put_create_only = put, .put_replace = replace } };
    }
    fn of(ctx: *anyopaque) *Holds {
        return @ptrCast(@alignCast(ctx));
    }
    fn get(ctx: *anyopaque, gpa: std.mem.Allocator, _: []const u8) anyerror![]u8 {
        of(ctx).reads += 1;
        return of(ctx).read_error orelse gpa.dupe(u8, of(ctx).held);
    }
    fn getRange(_: *anyopaque, _: []const u8, offset: u64, out: []u8) anyerror!void {
        if (offset != 3) return error.ShortRead;
        @memset(out, 'r');
    }
    fn put(ctx: *anyopaque, _: []const u8, _: []const u8) anyerror!void {
        if (of(ctx).put_error) |e| return e;
    }
    fn replace(_: *anyopaque, _: []const u8, _: []const u8, _: graph.object_store.Tag) anyerror!void {
        return error.Conflict;
    }
};

test "job-store: an object that exists under a name made of its bytes is held to those bytes; a record that exists is left unread" {
    var in: Holds = .{ .held = "same" };
    var c: job_store.Checked = .{ .gpa = t.allocator, .inner = in.store() };
    const s = c.store();
    const names = [_][]const u8{ "cas/l/" ++ "a" ** 64, "trees/" ++ "b" ** 64 };
    for (names) |k| {
        try t.expectError(error.Exists, s.put_create_only(k, "same"));
        try t.expectEqualStrings("", c.object());
    }
    for (names) |k| {
        try t.expectError(error.ExistsWithOtherBytes, s.put_create_only(k, "other"));
        try t.expectEqualStrings(k, c.object());
    }
    try t.expectEqual(@as(usize, 4), in.reads);
    // The first record of a key is the answer, whatever a later run would write.
    for ([_][]const u8{ "ns/shared/tr/k", "ns/private/ci/ac/k", "requests/r/jobs/0" }) |k| try t.expectError(error.Exists, s.put_create_only(k, "other"));
    try t.expectEqual(@as(usize, 4), in.reads);
    // Gone, or unreadable, when it is read back.
    in.read_error = error.NotFound;
    try t.expectError(error.ExistsThenGone, s.put_create_only(names[0], "same"));
    in.read_error = error.TruncatedBody;
    try t.expectError(error.TruncatedBody, s.put_create_only(names[0], "same"));
}

test "job-store: every other call passes to the store unchanged" {
    var in: Holds = .{ .held = "h", .put_error = null };
    var c: job_store.Checked = .{ .gpa = t.allocator, .inner = in.store() };
    const s = c.store();
    try s.put_create_only("cas/l/x", "new");
    in.put_error = error.UnexpectedStatus;
    try t.expectError(error.UnexpectedStatus, s.put_create_only("cas/l/x", "new"));
    try t.expectEqual(@as(usize, 0), in.reads);
    const got = try s.get(t.allocator, "k");
    defer t.allocator.free(got);
    try t.expectEqualStrings("h", got);
    var out: [2]u8 = undefined;
    try s.get_range("k", 3, &out);
    try t.expectEqualStrings("rr", &out);
    try t.expectError(error.ShortRead, s.get_range("k", 4, &out));
    try t.expectError(error.Conflict, s.put_replace("k", "x", graph.object_store.tagOf("y")));
}

test "job-store: a status that may pass is exit 3, one a retry does not mend is exit 4" {
    const h = try kit.Harness.create();
    defer h.destroy();
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    var o = job_store.open(&h.ctx, ar.allocator(), .{ .endpoint = "http://h", .bucket = "b" }).opened;
    defer o.deinit();
    for ([_]struct { u16, u8 }{
        .{ 301, 4 }, .{ 400, 4 }, .{ 401, 4 }, .{ 403, 4 }, .{ 404, 4 }, .{ 405, 4 },
        .{ 408, 3 }, .{ 409, 3 }, .{ 425, 3 }, .{ 429, 3 }, .{ 499, 4 }, .{ 500, 3 },
        .{ 503, 3 },
    }) |c| {
        o.front.http.unexpected_status = c[0];
        try t.expectEqual(c[1], o.failed(&h.ctx, error.UnexpectedStatus, "probe"));
    }
    try t.expectEqual(@as(u8, 3), o.failed(&h.ctx, error.ExistsThenGone, "probe"));
}
