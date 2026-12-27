//! The store of `buildrules job-build` (job_build.zig): a directory (`--store DIR`) or an S3 front over HTTP (`--endpoint URL --bucket
//! NAME`), exactly one of the two, opened here as one `ObjectStore`.
//!
//! **The key of a front.** Requests are signed (SigV4) with the access key of the file `--credentials-file` names, for the region
//! `--region` (default us-east-1), and go anonymous without the flag. The file is read in the two forms a front's own key file has, told
//! apart by its first byte that is not white space: `{` is a JSON object with `access_key_id` and `secret_access_key` (its other fields
//! are not read, so the file of a key limited to some prefixes serves too), anything else is two lines, the id and then the secret. A file
//! with one of the two, or neither, is refused: a run given a key never goes anonymous. No message holds a byte of the file.
//!
//! **An object that exists.** Every write is create-only. On a front, an object already under a name made of its bytes (`cas/l/<sha256>`,
//! `trees/<sha256>`) is read back and compared: the same bytes are the write done, others are `error.ExistsWithOtherBytes`, which ends the
//! run. A record (`ns/...`) already under its key is left and is the answer, as in a directory store: its name is not made of its bytes,
//! and two runs of one key write records that differ (an action record holds how long its action ran).

const std = @import("std");
const ctxm = @import("ctx.zig");
const graph = @import("buck2_graph").graph;
const Allocator = std.mem.Allocator;
const Ctx = ctxm.Ctx;
const ObjectStore = graph.ObjectStore;
const Credentials = graph.http_store.Credentials;

/// The exit code of an error of the store: a caller retries the job on this code alone.
pub const exit_store: u8 = 3;
/// The exit code of an error a retry does not mend: an object the store gave that is not one, a front that refuses the job, or a defect.
pub const exit_job: u8 = 4;

/// The flags that name the store, as given.
pub const Flags = struct {
    dir: ?[]const u8 = null,
    endpoint: ?[]const u8 = null,
    bucket: ?[]const u8 = null,
    region: ?[]const u8 = null,
    credentials_file: ?[]const u8 = null,

    /// Why the flags do not name one store, or null when they do.
    pub fn wrong(f: Flags) ?[]const u8 {
        if (f.dir != null) {
            if (f.endpoint != null or f.bucket != null or f.region != null or f.credentials_file != null)
                return "--store is a directory; --endpoint, --bucket, --region and --credentials-file are an S3 front's: give one store";
            return null;
        }
        if (f.endpoint == null and f.bucket == null) return "--store is required (or --endpoint and --bucket)";
        if (f.endpoint == null) return "--bucket needs --endpoint";
        if (f.bucket == null) return "--endpoint needs --bucket";
        if (f.region != null and f.credentials_file == null) return "--region needs --credentials-file: only a signed request names a region";
        return null;
    }
};

/// The longest key file read.
const max_key_file = 64 << 10;

/// The access key in the text of a key file (the file comment), made in `a`. `why` says what a refused file lacks, and nothing of its text.
pub fn keyOf(a: Allocator, text: []const u8, why: *[]const u8) error{ OutOfMemory, BadKeyFile }!Credentials {
    const Json = struct { access_key_id: []const u8 = "", secret_access_key: []const u8 = "" };
    const at = std.mem.indexOfNone(u8, text, " \t\r\n") orelse {
        why.* = "it is empty";
        return error.BadKeyFile;
    };
    var c: Credentials = .{ .access_key_id = "", .secret_access_key = "" };
    if (text[at] == '{') {
        const j = std.json.parseFromSliceLeaky(Json, a, text, .{ .ignore_unknown_fields = true }) catch |e| {
            if (e == error.OutOfMemory) return error.OutOfMemory;
            why.* = "it is not a JSON object with the strings access_key_id and secret_access_key";
            return error.BadKeyFile;
        };
        c.access_key_id = j.access_key_id;
        c.secret_access_key = j.secret_access_key;
    } else {
        var lines = std.mem.splitScalar(u8, text, '\n');
        c.access_key_id = std.mem.trimRight(u8, lines.first(), "\r");
        c.secret_access_key = std.mem.trimRight(u8, lines.next() orelse "", "\r");
        if (std.mem.indexOfNone(u8, lines.rest(), "\r\n") != null) {
            why.* = "it has more than two lines";
            return error.BadKeyFile;
        }
    }
    why.* = keyFault(c.access_key_id, "the access key id") orelse keyFault(c.secret_access_key, "the secret access key") orelse return c;
    return error.BadKeyFile;
}

/// What is wrong with one half of a key, or null. A key goes into a header (the id) and a bounded buffer, so it is 1 to
/// `max_credential_len` visible ASCII characters.
fn keyFault(value: []const u8, comptime what: []const u8) ?[]const u8 {
    if (value.len == 0) return what ++ " is missing";
    if (value.len > graph.http_store.max_credential_len) return std.fmt.comptimePrint("{s} is longer than {d} characters", .{ what, graph.http_store.max_credential_len });
    for (value) |b| if (!std.ascii.isPrint(b) or b == ' ') return what ++ " has a character that is not visible ASCII";
    return null;
}

/// An open store. `store()` borrows it, so it must not move after that.
pub const Opened = union(enum) {
    dir: struct { dir: std.fs.Dir, store: graph.DirStore },
    front: Front,

    const Front = struct { http: graph.HttpStore, checked: Checked, signed: bool };

    pub fn deinit(o: *Opened) void {
        switch (o.*) {
            .dir => |*d| d.dir.close(),
            .front => |*f| f.http.deinit(),
        }
    }

    pub fn store(o: *Opened) ObjectStore {
        switch (o.*) {
            .dir => |*d| return d.store.store(),
            .front => |*f| {
                f.checked.inner = f.http.store();
                return f.checked.store();
            },
        }
    }

    /// Prints why the call of the store that ended in `e` at the step `step` failed, and gives the exit code: `exit_store` for what a
    /// retry may mend, `exit_job` for a front that refused the request or holds other bytes under a name.
    pub fn failed(o: *const Opened, ctx: *Ctx, e: anyerror, step: []const u8) u8 {
        const f = switch (o.*) {
            .dir => return say(ctx, exit_store, "the store failed ({s}), at the step {s}", .{ @errorName(e), step }),
            .front => |*f| f,
        };
        const at = f.http.config.endpoint;
        if (e == error.ExistsWithOtherBytes)
            return say(ctx, exit_job, "the store {s} holds other bytes under {s} than the ones to write ({s}), at the step {s}", .{ at, f.checked.object(), @errorName(e), step });
        if (e != error.UnexpectedStatus) return say(ctx, exit_store, "the store {s} failed ({s}), at the step {s}", .{ at, @errorName(e), step });
        const status = f.http.unexpected_status.?;
        if (status == 401 or status == 403)
            return say(ctx, exit_job, "the store {s} refused {s} ({d}), at the step {s}", .{ at, if (f.signed) "the key of --credentials-file" else "a request with no key (give --credentials-file)", status, step });
        return say(ctx, if (mayPass(status)) exit_store else exit_job, "the store {s} answered {d}, at the step {s}", .{ at, status, step });
    }
};

/// Whether the same request may be answered otherwise later: a server's error, a timeout, a conflict with a write in progress, a limit.
fn mayPass(status: u16) bool {
    return status >= 500 or status == 408 or status == 409 or status == 425 or status == 429;
}

fn say(ctx: *Ctx, code: u8, comptime fmt: []const u8, args: anytype) u8 {
    ctx.err.print("buildrules: job-build: " ++ fmt ++ "\n", args) catch {};
    return code;
}

/// What opening the store gave: the store, or the exit code of a refusal already printed.
pub const Open = union(enum) { opened: Opened, exit: u8 };

/// Opens the store the flags name (`Flags.wrong` is null), a relative path under the context's directory. What it reads is made in `a`.
pub fn open(ctx: *Ctx, a: Allocator, f: Flags) Open {
    if (f.dir) |path| {
        const dir = ctx.dir.openDir(path, .{}) catch |e| return .{ .exit = say(ctx, exit_store, "cannot open the store {s}: {s}", .{ path, @errorName(e) }) };
        return .{ .opened = .{ .dir = .{ .dir = dir, .store = graph.DirStore.init(a, dir) } } };
    }
    var credentials: ?Credentials = null;
    if (f.credentials_file) |path| {
        const text = ctx.dir.readFileAlloc(a, path, max_key_file) catch |e| return .{ .exit = ctx.fail("job-build: cannot read --credentials-file {s}: {s}", .{ path, @errorName(e) }) };
        var why: []const u8 = "out of memory";
        credentials = keyOf(a, text, &why) catch return .{ .exit = ctx.fail("job-build: --credentials-file {s}: {s}", .{ path, why }) };
        if (f.region) |r| credentials.?.region = r;
    }
    const http = graph.HttpStore.init(ctx.a, .{ .endpoint = f.endpoint.?, .bucket = f.bucket.?, .credentials = credentials }) catch |e| return .{ .exit = switch (e) {
        error.BadEndpoint => ctx.usage("job-build: --endpoint {s} --bucket {s}: not http://HOST[:PORT] or https://HOST[:PORT], and the name of a bucket", .{ f.endpoint.?, f.bucket.? }),
        // The key itself was held to its bounds above.
        else => ctx.usage("job-build: --region {s}: not the name of a region", .{credentials.?.region}),
    } };
    return .{ .opened = .{ .front = .{ .http = http, .checked = .{ .gpa = ctx.a }, .signed = credentials != null } } };
}

/// A store that passes every call to `inner`, and holds an object that exists under a name made of its bytes to those bytes (the file
/// comment, "An object that exists").
pub const Checked = struct {
    gpa: Allocator,
    inner: ObjectStore = undefined,
    /// The object of the last `error.ExistsWithOtherBytes`.
    key_buf: [graph.object_store.max_key_len]u8 = undefined,
    key_len: usize = 0,

    pub fn store(c: *Checked) ObjectStore {
        return .{ .ctx = c, .vtable = &.{ .get = get, .get_range = getRange, .put_create_only = put, .put_replace = putReplace } };
    }

    /// The name of the object that held other bytes.
    pub fn object(c: *const Checked) []const u8 {
        return c.key_buf[0..c.key_len];
    }

    fn of(ctx: *anyopaque) *Checked {
        return @ptrCast(@alignCast(ctx));
    }

    fn get(ctx: *anyopaque, gpa: Allocator, key: []const u8) anyerror![]u8 {
        return of(ctx).inner.get(gpa, key);
    }

    fn getRange(ctx: *anyopaque, key: []const u8, offset: u64, out: []u8) anyerror!void {
        return of(ctx).inner.get_range(key, offset, out);
    }

    fn put(ctx: *anyopaque, key: []const u8, bytes: []const u8) anyerror!void {
        const c = of(ctx);
        c.inner.put_create_only(key, bytes) catch |e| {
            if (e != error.Exists or !namedByBytes(key)) return e;
            // Gone between the two calls is the store's failure, not a missing object: `NotFound` would read as an answer.
            const held = c.inner.get(c.gpa, key) catch |g| return if (g == error.NotFound) error.ExistsThenGone else g;
            defer c.gpa.free(held);
            if (std.mem.eql(u8, held, bytes)) return error.Exists;
            @memcpy(c.key_buf[0..key.len], key);
            c.key_len = key.len;
            return error.ExistsWithOtherBytes;
        };
    }

    fn putReplace(ctx: *anyopaque, key: []const u8, bytes: []const u8, if_match: graph.object_store.Tag) anyerror!void {
        return of(ctx).inner.put_replace(key, bytes, if_match);
    }
};

/// Whether the object `key` is named by the SHA-256 of its bytes (engine/store/docs/store-layout.md).
fn namedByBytes(key: []const u8) bool {
    return std.mem.startsWith(u8, key, "cas/l/") or std.mem.startsWith(u8, key, "trees/");
}
