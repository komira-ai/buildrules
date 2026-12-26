//! What the farm runner's tests share: a fake of jobscheduler's HTTP gateway in memory, with the gateway's answers (a submit idempotent on
//! the job id and refused `job-id-conflict` for another spec, a result asked of a job not ended answered `not-finished`, a cancel), each
//! job ending as the test says after a number of asks and, when it builds, storing a target result record as `job-build` would; faults
//! a test queues for a route; an object store in memory behind a lock; a keyer that makes a key from the label and the dependencies'
//! keys; a graph of targets in memory; a clock that counts; a pause that counts and can set the cancel flag; and a server on the loopback
//! interface, port 0, that answers HTTP with the same fake.
const std = @import("std");
const Allocator = std.mem.Allocator;
const Sha256 = std.crypto.hash.sha2.Sha256;
const graph = @import("buck2_graph").graph;
const labels = @import("labels");
const query = @import("query");
const events = @import("events");
const engine_store = @import("store");
const target_job = @import("job").target_job;
const farm = @import("farm.zig");
const http = farm.http;

const records = engine_store.records;
const ac = engine_store.ac_record;
const tr = engine_store.tr_record;
const tstr = engine_store.tstr;

pub const Digest = farm.Digest;

// Everything the fakes keep is this arena's, freed when the process ends: a test's allocator then sees only the runner's. The arena
// packs the fakes' small allocations into pages, and the lock lets the fakes of two client threads share it.
var keep_arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
var keep_lock: std.heap.ThreadSafeAllocator = .{ .child_allocator = keep_arena.allocator() };
pub const keep = keep_lock.allocator();

pub fn sha(bytes: []const u8) Digest {
    var d: Digest = undefined;
    Sha256.hash(bytes, &d, .{});
    return d;
}

pub fn hex(d: Digest) [64]u8 {
    return std.fmt.bytesToHex(d, .lower);
}

// ---------------------------------------------------------------------------------------------------------------------------------
// The store.

/// Objects in memory behind a lock. With `fail` set, each call after the first `pass` fails with it.
pub const MemStore = struct {
    mutex: std.Thread.Mutex = .{},
    objects: std.StringArrayHashMapUnmanaged([]const u8) = .empty,
    fail: ?anyerror = null,
    /// With `fail`, the number of calls that pass before the calls fail.
    pass: usize = 0,

    pub fn store(m: *MemStore) graph.ObjectStore {
        return .{ .ctx = m, .vtable = &vtable };
    }

    const vtable = graph.ObjectStore.VTable{ .get = get, .get_range = getRange, .put_create_only = putCreateOnly, .put_replace = putReplace };

    fn of(ctx: *anyopaque) *MemStore {
        return @ptrCast(@alignCast(ctx));
    }

    fn get(ctx: *anyopaque, gpa: Allocator, key: []const u8) anyerror![]u8 {
        const m = of(ctx);
        m.mutex.lock();
        defer m.mutex.unlock();
        if (m.failing()) |e| return e;
        return gpa.dupe(u8, m.objects.get(key) orelse return error.NotFound);
    }

    fn getRange(ctx: *anyopaque, key: []const u8, offset: u64, buf: []u8) anyerror!void {
        const m = of(ctx);
        m.mutex.lock();
        defer m.mutex.unlock();
        if (m.failing()) |e| return e;
        const bytes = m.objects.get(key) orelse return error.NotFound;
        if (offset > bytes.len or buf.len > bytes.len - offset) return error.ShortRead;
        @memcpy(buf, bytes[@intCast(offset)..][0..buf.len]);
    }

    fn putCreateOnly(ctx: *anyopaque, key: []const u8, bytes: []const u8) anyerror!void {
        const m = of(ctx);
        m.mutex.lock();
        defer m.mutex.unlock();
        if (m.failing()) |e| return e;
        if (m.objects.contains(key)) return error.Exists;
        try m.objects.put(keep, try keep.dupe(u8, key), try keep.dupe(u8, bytes));
    }

    fn failing(m: *MemStore) ?anyerror {
        const e = m.fail orelse return null;
        if (m.pass > 0) {
            m.pass -= 1;
            return null;
        }
        return e;
    }

    fn putReplace(_: *anyopaque, _: []const u8, _: []const u8, _: graph.object_store.Tag) anyerror!void {
        return error.Unsupported;
    }

    pub fn has(m: *MemStore, key: []const u8) bool {
        m.mutex.lock();
        defer m.mutex.unlock();
        return m.objects.contains(key);
    }

    pub fn put(m: *MemStore, key: []const u8, bytes: []const u8) void {
        m.mutex.lock();
        defer m.mutex.unlock();
        m.objects.put(keep, keep.dupe(u8, key) catch unreachable, keep.dupe(u8, bytes) catch unreachable) catch unreachable;
    }

    /// Stores `bytes` as a blob, `cas/l/<sha256>`.
    pub fn blob(m: *MemStore, bytes: []const u8) void {
        _ = records.put_blob(m.store(), bytes) catch unreachable;
    }

    /// Stores the folder record of a directory of the files `names` (each holding its name), and their blobs: the tree T's root.
    pub fn tree(m: *MemStore, names: []const []const u8) Digest {
        var children: std.ArrayList(tstr.Child) = .empty;
        for (names) |n| {
            m.blob(n);
            children.append(keep, .{ .file = .{ .name = n, .mode = 0o644, .size = n.len, .sha256 = sha(n) } }) catch unreachable;
        }
        var fault: tstr.Fault = .{};
        const bytes = tstr.encode(keep, .{ .mode = tstr.dir_mode, .children = children.items }, &fault) catch unreachable;
        const d = tstr.digestOf(bytes);
        m.put(&tstr.keyOf(d), bytes);
        return d;
    }

    /// Stores the folder records and the blobs of the files `files` (each its path and its bytes), directories within directories: the
    /// tree T's root.
    pub fn repository(m: *MemStore, files: []const [2][]const u8) Digest {
        return m.folder(files, "");
    }

    /// The folder record of the files of `files` whose path begins with `at` (empty, or a directory's path and a `/`).
    fn folder(m: *MemStore, files: []const [2][]const u8, at: []const u8) Digest {
        var children: std.ArrayList(tstr.Child) = .empty;
        files: for (files) |f| {
            if (!std.mem.startsWith(u8, f[0], at)) continue;
            const rest = f[0][at.len..];
            const slash = std.mem.indexOfScalar(u8, rest, '/') orelse {
                m.blob(f[1]);
                children.append(keep, .{ .file = .{ .name = rest, .mode = 0o644, .size = f[1].len, .sha256 = sha(f[1]) } }) catch unreachable;
                continue;
            };
            const name = rest[0..slash];
            for (children.items) |c| if (std.mem.eql(u8, c.name(), name)) continue :files;
            const below = std.fmt.allocPrint(keep, "{s}{s}/", .{ at, name }) catch unreachable;
            children.append(keep, .{ .dir = .{ .name = name, .digest = m.folder(files, below) } }) catch unreachable;
        }
        std.mem.sort(tstr.Child, children.items, {}, struct {
            fn less(_: void, x: tstr.Child, y: tstr.Child) bool {
                return std.mem.order(u8, x.name(), y.name()) == .lt;
            }
        }.less);
        var fault: tstr.Fault = .{};
        const bytes = tstr.encode(keep, .{ .mode = tstr.dir_mode, .children = children.items }, &fault) catch unreachable;
        const d = tstr.digestOf(bytes);
        m.put(&tstr.keyOf(d), bytes);
        return d;
    }

    /// Stores a target result record under `key` in the shared namespace, as a job that built it would; the record's digest.
    pub fn record(m: *MemStore, key: Digest) Digest {
        return m.recordOf(key, .shared, &.{});
    }

    /// Stores a target result record under `key` in the namespace `ns`; the record's digest.
    pub fn recordIn(m: *MemStore, key: Digest, ns: records.Namespace) Digest {
        return m.recordOf(key, ns, &.{});
    }

    /// Stores a target result record with the outputs `outputs` (whose blobs the store holds) under `key` in `ns`; the record's digest.
    pub fn recordOf(m: *MemStore, key: Digest, ns: records.Namespace, outputs: []const ac.Output) Digest {
        const providers = records.put_blob(m.store(), "providers") catch unreachable;
        const r: tr.Record = .{
            .key = key,
            .providers = providers,
            .outputs = outputs,
            .actions = &.{},
            .tests = &.{},
            .validity = .{ .package = &.{}, .reads = &.{} },
            .engine = "engine 1",
        };
        // A record already there is the same build's; any other error is the fake's own fault, not one a test asked for.
        _ = records.put_target_result(keep, m.store(), ns, .{ .digest = key, .final = true }, r) catch |e| switch (e) {
            error.Exists => .existed,
            else => std.debug.panic("the fake store did not take a record: {s}", .{@errorName(e)}),
        };
        const bytes = tr.encode(keep, r) catch unreachable;
        return tr.digestOf(bytes);
    }
};

// ---------------------------------------------------------------------------------------------------------------------------------
// The farm.

/// How a job ends: its state, exit code, stdout (null: `job-build`'s line, `built` or `hit`, the record stored) and stderr.
pub const End = struct {
    state: []const u8 = "JOB_STATE_SUCCEEDED",
    exit: ?i32 = 0,
    stdout: ?[]const u8 = null,
    stderr: []const u8 = "",
    reason: []const u8 = "",
    input_failure: []const u8 = "",
    /// The result's body as it is, in place of the one made from the fields above.
    raw: ?[]const u8 = null,
};

/// A fault of one call: an error the call fails with, or an answer of the gateway's.
pub const Fault = struct {
    route: Route,
    /// The calls of the route answered as usual before this fault is.
    after: u32 = 0,
    err: ?anyerror = null,
    status: u16 = 0,
    body: []const u8 = "",
};

pub const Route = enum { submit, result, cancel };

pub const Job = struct {
    id: []const u8,
    spec: []const u8,
    target: []const u8,
    key: Digest,
    /// The namespace its record is stored in.
    ns: records.Namespace,
    /// The number of this target's job, from 1.
    attempt: u32,
    submits: u32 = 1,
    asks: u32 = 0,
    cancelled: bool = false,
    ended: ?[]const u8 = null,
};

pub const Call = struct { method: http.Method, path: []const u8, body: []const u8 };

/// The gateway. A job ends at the `asks`-th ask of its result once it was submitted `submits` times; then, by its target, as the `ends`
/// of its attempt say (success when they say nothing).
pub const Gateway = struct {
    mutex: std.Thread.Mutex = .{},
    store: *MemStore,
    jobs: std.StringArrayHashMapUnmanaged(Job) = .empty,
    calls: std.ArrayList(Call) = .empty,
    faults: std.ArrayList(Fault) = .empty,
    ends: std.StringHashMapUnmanaged([]const End) = .empty,
    /// The outputs of the record a target's job stores, by the target; none for a target it does not name.
    outputs: std.StringHashMapUnmanaged([]const ac.Output) = .empty,
    asks: u32 = 1,
    submits: u32 = 1,
    /// Jobs made: a second submit of an id makes none.
    executions: usize = 0,

    pub fn transport(g: *Gateway) http.Transport {
        return .{ .ctx = g, .call_fn = call };
    }

    pub fn fault(g: *Gateway, f: Fault) void {
        g.faults.append(keep, f) catch unreachable;
    }

    /// Puts a job under `id` for `target` and `key` with a spec of its own, as another client at another tree would.
    pub fn hold(g: *Gateway, id: []const u8, target: []const u8, key: Digest) !void {
        const body = try std.fmt.allocPrint(keep, "{{\"spec\":{{\"jobId\":\"{s}\",\"args\":[\"--target\",\"{s}\",\"--key\",\"{s}\"]}}}}", .{ id, target, &hex(key) });
        _ = try g.answer(.POST, "/v1/jobs", body);
    }

    pub fn end(g: *Gateway, target: []const u8, ends: []const End) void {
        g.ends.put(keep, target, ends) catch unreachable;
    }

    pub fn job(g: *Gateway, id: []const u8) ?Job {
        g.mutex.lock();
        defer g.mutex.unlock();
        return g.jobs.get(id);
    }

    /// The paths of the calls of `method`, in order, each as `METHOD path`.
    pub fn log(g: *Gateway, a: Allocator) ![]const []const u8 {
        g.mutex.lock();
        defer g.mutex.unlock();
        var out: std.ArrayList([]const u8) = .empty;
        for (g.calls.items) |c| try out.append(a, try std.fmt.allocPrint(a, "{s} {s}", .{ @tagName(c.method), c.path }));
        return out.items;
    }

    /// The bodies of the submits, in order.
    pub fn specs(g: *Gateway, a: Allocator) ![]const []const u8 {
        g.mutex.lock();
        defer g.mutex.unlock();
        var out: std.ArrayList([]const u8) = .empty;
        for (g.calls.items) |c| if (c.method == .POST and std.mem.eql(u8, c.path, "/v1/jobs")) try out.append(a, c.body);
        return out.items;
    }

    pub fn count(g: *Gateway, route: Route) usize {
        g.mutex.lock();
        defer g.mutex.unlock();
        var n: usize = 0;
        for (g.calls.items) |c| if (routeOf(c.method, c.path) == route) {
            n += 1;
        };
        return n;
    }

    fn call(ctx: *anyopaque, a: Allocator, method: http.Method, path: []const u8, body: ?[]const u8) anyerror!http.Response {
        const g: *Gateway = @ptrCast(@alignCast(ctx));
        const r = try g.answer(method, path, body orelse "");
        return .{ .status = r.status, .body = try a.dupe(u8, r.body) };
    }

    /// The gateway's answer to one call, made in `keep`.
    pub fn answer(g: *Gateway, method: http.Method, path: []const u8, body: []const u8) anyerror!http.Response {
        g.mutex.lock();
        defer g.mutex.unlock();
        g.calls.append(keep, .{ .method = method, .path = try keep.dupe(u8, path), .body = try keep.dupe(u8, body) }) catch unreachable;
        const route = routeOf(method, path);
        for (g.faults.items, 0..) |*f, i| if (f.route == route) {
            if (f.after > 0) {
                f.after -= 1;
                break;
            }
            const x = f.*;
            _ = g.faults.orderedRemove(i);
            if (x.err) |e| return e;
            return .{ .status = x.status, .body = x.body };
        };
        return switch (route) {
            .submit => g.submit(body),
            .result => g.result(path["/v1/jobs/".len .. path.len - "/result".len]),
            .cancel => g.cancel(path["/v1/jobs/".len .. path.len - ":cancel".len]),
        };
    }

    fn submit(g: *Gateway, body: []const u8) !http.Response {
        const v = try std.json.parseFromSliceLeaky(std.json.Value, keep, body, .{});
        const s = v.object.get("spec").?.object;
        const id = s.get("jobId").?.string;
        if (g.jobs.getPtr(id)) |j| {
            if (!std.mem.eql(u8, j.spec, body)) return .{ .status = 409, .body = "{\"error\":\"job-id-conflict\"}" };
            j.submits += 1;
            return .{ .status = 201, .body = try jobBody(id, "JOB_STATE_QUEUED") };
        }
        const args = s.get("args").?.array.items;
        var target: []const u8 = "";
        var key: Digest = undefined;
        var principal: []const u8 = "";
        var untrusted = false;
        for (args, 0..) |x, i| {
            if (std.mem.eql(u8, x.string, "--principal")) principal = args[i + 1].string;
            if (std.mem.eql(u8, x.string, "--class")) untrusted = std.mem.eql(u8, args[i + 1].string, "untrusted");
            if (std.mem.eql(u8, x.string, "--target")) target = args[i + 1].string;
            if (std.mem.eql(u8, x.string, "--key")) _ = try std.fmt.hexToBytes(&key, args[i + 1].string);
        }
        var attempt: u32 = 1;
        for (g.jobs.values()) |j| if (std.mem.eql(u8, j.target, target)) {
            attempt += 1;
        };
        try g.jobs.put(keep, try keep.dupe(u8, id), .{ .id = try keep.dupe(u8, id), .spec = try keep.dupe(u8, body), .target = target, .key = key, .ns = if (untrusted) .{ .private = .{ .name = principal } } else .shared, .attempt = attempt });
        g.executions += 1;
        return .{ .status = 201, .body = try jobBody(id, "JOB_STATE_QUEUED") };
    }

    fn result(g: *Gateway, id: []const u8) !http.Response {
        const j = g.jobs.getPtr(id) orelse return .{ .status = 404, .body = "{\"error\":\"unknown-job\"}" };
        if (j.ended) |b| return .{ .status = 200, .body = b };
        if (j.cancelled) {
            j.ended = "{\"result\":{\"state\":\"JOB_STATE_CANCELLED\",\"reason\":\"RESULT_REASON_CANCELLED\"}}";
            return .{ .status = 200, .body = j.ended.? };
        }
        j.asks += 1;
        if (j.asks < g.asks or j.submits < g.submits) return .{ .status = 409, .body = "{\"error\":\"not-finished\"}" };
        const ends = g.ends.get(j.target) orelse &.{};
        const e: End = if (j.attempt <= ends.len) ends[j.attempt - 1] else .{};
        if (e.raw) |raw| {
            j.ended = raw;
            return .{ .status = 200, .body = raw };
        }
        var stdout = e.stdout;
        if (stdout == null and e.exit != null and e.exit.? == 0) {
            const ns = switch (j.ns) {
                .shared => "shared",
                .private => |p| try std.fmt.allocPrint(keep, "private/{s}", .{p.name}),
            };
            const at = try std.fmt.allocPrint(keep, "ns/{s}/tr/{s}", .{ ns, &hex(j.key) });
            const there = g.store.has(at);
            const d = g.store.recordOf(j.key, j.ns, g.outputs.get(j.target) orelse &.{});
            stdout = if (there)
                try std.fmt.allocPrint(keep, "hit {s} {s}\n", .{ &hex(d), ns })
            else
                try std.fmt.allocPrint(keep, "built {s} {s} written ran 2\n", .{ &hex(d), ns });
        }
        var out: std.Io.Writer.Allocating = .init(keep);
        var s: std.json.Stringify = .{ .writer = &out.writer };
        try s.beginObject();
        try s.objectField("result");
        try s.beginObject();
        try s.objectField("state");
        try s.write(e.state);
        if (e.exit) |x| {
            try s.objectField("exitCode");
            try s.write(x);
        }
        if (e.reason.len > 0) {
            try s.objectField("reason");
            try s.write(e.reason);
        }
        if (e.input_failure.len > 0) {
            try s.objectField("inputFailure");
            try s.write(e.input_failure);
        }
        try s.objectField("stdoutTail");
        try s.write(try base64(stdout orelse ""));
        try s.objectField("stderrTail");
        try s.write(try base64(e.stderr));
        try s.endObject();
        try s.endObject();
        j.ended = out.written();
        return .{ .status = 200, .body = j.ended.? };
    }

    fn cancel(g: *Gateway, id: []const u8) !http.Response {
        const j = g.jobs.getPtr(id) orelse return .{ .status = 404, .body = "{\"error\":\"unknown-job\"}" };
        if (j.ended == null) j.cancelled = true;
        return .{ .status = 200, .body = try jobBody(id, "JOB_STATE_CANCELLED") };
    }
};

fn routeOf(method: http.Method, path: []const u8) Route {
    if (method == .GET) return .result;
    if (std.mem.endsWith(u8, path, ":cancel")) return .cancel;
    return .submit;
}

fn jobBody(id: []const u8, state: []const u8) ![]const u8 {
    return std.fmt.allocPrint(keep, "{{\"job\":{{\"id\":\"{s}\",\"state\":\"{s}\"}}}}", .{ id, state });
}

pub fn base64(bytes: []const u8) ![]const u8 {
    const e = std.base64.standard.Encoder;
    const out = try keep.alloc(u8, e.calcSize(bytes.len));
    return e.encode(out, bytes);
}

/// An entry of a tree list that is not a directory: its path and the digest of its bytes.
pub const Listed = struct { path: []const u8, sha256: Digest };

/// The files of the tree list `bytes` (engine/store's tstree.zig says its layout), sorted by path.
pub fn listed(a: Allocator, bytes: []const u8) ![]const Listed {
    const at = struct {
        fn word(b: []const u8, i: usize) usize {
            return std.mem.readInt(u32, b[i..][0..4], .little);
        }
    }.word;
    const entries = at(bytes, 16);
    const count = at(bytes, 20);
    const digests = at(bytes, 24);
    const names = at(bytes, 48);
    const paths = try a.alloc([]const u8, count);
    paths[0] = "";
    var out: std.ArrayList(Listed) = .empty;
    for (1..count) |i| {
        const e = bytes[entries + 32 * i ..][0..32];
        const name = bytes[names + at(e, 4) ..][0..e[14]];
        const parent = paths[at(e, 0)];
        paths[i] = if (parent.len == 0) name else try std.fmt.allocPrint(a, "{s}/{s}", .{ parent, name });
        if (std.mem.readInt(u16, e[12..14], .little) >> 12 == 1) continue;
        try out.append(a, .{ .path = paths[i], .sha256 = bytes[digests + 32 * i ..][0..32].* });
    }
    std.mem.sort(Listed, out.items, {}, struct {
        fn less(_: void, x: Listed, y: Listed) bool {
            return std.mem.order(u8, x.path, y.path) == .lt;
        }
    }.less);
    return out.items;
}

// ---------------------------------------------------------------------------------------------------------------------------------
// The keyer.

/// A key made from the label and each dependency's label and key; the configured label is the label and ` (cfg)`. A target in
/// `refused` is refused with its message, in `fails` fails with its error; `cores` gives a target's cores, `reads` what its job reads.
pub const Keyer = struct {
    mutex: std.Thread.Mutex = .{},
    refused: std.StringHashMapUnmanaged([]const u8) = .empty,
    fails: std.StringHashMapUnmanaged(anyerror) = .empty,
    cores: std.StringHashMapUnmanaged(u32) = .empty,
    /// What the job of a target reads; of the tree RULES.toml alone for a target it does not name.
    reads: std.StringHashMapUnmanaged(target_job.Reads) = .empty,
    /// The targets keyed, in order.
    asked: std.ArrayList([]const u8) = .empty,

    pub fn keyer(k: *Keyer) farm.Keyer {
        return .{ .ctx = k, .key_fn = keyOf };
    }

    fn keyOf(ctx: *anyopaque, a: Allocator, target: []const u8, deps: []const farm.DepKey) anyerror!farm.Keyed {
        const k: *Keyer = @ptrCast(@alignCast(ctx));
        k.mutex.lock();
        defer k.mutex.unlock();
        try k.asked.append(keep, try keep.dupe(u8, target));
        if (k.fails.get(target)) |e| return e;
        if (k.refused.get(target)) |m| return .{ .refused = try a.dupe(u8, m) };
        return .{ .key = .{ .label = try configured(a, target), .digest = fakeKey(target, deps), .cores = k.cores.get(target), .reads = k.reads.get(target) orelse .{} } };
    }
};

pub fn configured(a: Allocator, target: []const u8) ![]const u8 {
    return std.fmt.allocPrint(a, "{s} (cfg)", .{target});
}

/// The id of the first job of the key `d` in the shared namespace.
pub fn sharedId(d: Digest) [71]u8 {
    return hex(d) ++ "-shared".*;
}

/// The key the fake keyer makes for `target` with `deps`.
pub fn fakeKey(target: []const u8, deps: []const farm.DepKey) Digest {
    var h = Sha256.init(.{});
    h.update(target);
    for (deps) |d| {
        h.update("|");
        h.update(d.label);
        h.update(&d.key);
    }
    return h.finalResult();
}

/// The key the fake keyer makes for the last target of `chain`, each target of which depends on the one before it alone: for the tests
/// to name a job.
pub fn chainKey(a: Allocator, chain: []const []const u8) !Digest {
    var deps: std.ArrayList(farm.DepKey) = .empty;
    var last: Digest = undefined;
    for (chain) |t| {
        last = fakeKey(t, deps.items);
        deps.clearRetainingCapacity();
        try deps.append(a, .{ .label = try configured(a, t), .key = last });
    }
    return last;
}

// ---------------------------------------------------------------------------------------------------------------------------------
// The graph.

/// A target and the labels of its dependencies, `cell//package:name`.
pub const Spec = struct { label: []const u8, deps: []const []const u8 = &.{} };

pub fn label(text: []const u8) labels.Label {
    const slashes = std.mem.indexOf(u8, text, "//").?;
    const colon = std.mem.lastIndexOfScalar(u8, text, ':').?;
    return .{ .cell = text[0..slashes], .package = text[slashes + 2 .. colon], .name = text[colon + 1 ..] };
}

/// A graph of `specs` in memory, one package for each package they name, in the order they first name it.
pub fn memory(a: Allocator, specs: []const Spec) !*query.Memory {
    var packages: std.ArrayList(query.memory.Package) = .empty;
    var nodes: std.ArrayList(std.ArrayList(query.graph.Node)) = .empty;
    for (specs) |s| {
        const l = label(s.label);
        const at = for (packages.items, 0..) |p, i| {
            if (std.mem.eql(u8, p.dir.cell, l.cell) and std.mem.eql(u8, p.dir.path, l.package)) break i;
        } else blk: {
            try packages.append(a, .{ .dir = .{ .cell = l.cell, .path = l.package } });
            try nodes.append(a, .empty);
            break :blk packages.items.len - 1;
        };
        const deps = try a.alloc(query.graph.Id, s.deps.len);
        for (s.deps, deps) |d, *x| x.* = .{ .label = label(d) };
        try nodes.items[at].append(a, .{ .label = l, .rule_type = "fake", .buildfile = "RULES", .deps = deps, .target_deps = deps });
    }
    for (packages.items, nodes.items) |*p, n| p.nodes = n.items;
    const m = try a.create(query.Memory);
    m.* = .{ .packages = packages.items };
    return m;
}

// ---------------------------------------------------------------------------------------------------------------------------------
// The clock and the pause.

pub const Clock = struct {
    now: u64 = 1000,

    pub fn clock(c: *Clock) events.writer.Clock {
        return .{ .ctx = c, .now_us = tick };
    }

    fn tick(ctx: *anyopaque) u64 {
        const c: *Clock = @ptrCast(@alignCast(ctx));
        c.now += 1;
        return c.now;
    }
};

/// Counts the pauses; at the `cancel_at`-th it sets the cancel flag. `yield` gives the thread up, for the tests of two clients at once.
pub const Pause = struct {
    waits: std.atomic.Value(u32) = .init(0),
    cancel: std.atomic.Value(bool) = .init(false),
    cancel_at: ?u32 = null,
    yield: bool = false,

    pub fn pause(p: *Pause) farm.Pause {
        return .{ .ctx = p, .wait_fn = wait };
    }

    fn wait(ctx: *anyopaque, _: u32) void {
        const p: *Pause = @ptrCast(@alignCast(ctx));
        const n = p.waits.fetchAdd(1, .monotonic) + 1;
        if (p.cancel_at) |at| if (n >= at) p.cancel.store(true, .release);
        if (p.yield) std.Thread.yield() catch {};
    }
};

// ---------------------------------------------------------------------------------------------------------------------------------
// A world: one farm, one store, one graph; and clients of it.

pub const World = struct {
    store: *MemStore,
    gateway: *Gateway,
    keyer: *Keyer,
    view: query.GraphView,
    tree: Digest,

    pub fn init(specs: []const Spec) !World {
        const store = try keep.create(MemStore);
        store.* = .{};
        const g = try keep.create(Gateway);
        g.* = .{ .store = store };
        const k = try keep.create(Keyer);
        k.* = .{};
        const m = try memory(keep, specs);
        return .{ .store = store, .gateway = g, .keyer = k, .view = m.view(), .tree = store.tree(&.{ "RULES.toml", "src" }) };
    }
};

/// The config of the tests: who is `ci`, trusted.
pub fn config() farm.Config {
    return .{
        .who = .{ .principal = .{ .name = "ci" }, .class = .trusted },
        .image = "registry/buildrules@sha256:" ++ "ab" ** 32,
        .program = "/usr/bin/buildrules",
        .provider = "tree",
        .store_path = "/store",
        .engine = "engine 1",
        .platform = "root//cfg:linux",
        .poll_ms = 1,
    };
}

/// A client of the world: its own clock and pause, the world's farm, store, keyer and graph (or `view`).
pub const Client = struct {
    clock: Clock = .{},
    pause: Pause = .{},
    farm: farm.Farm = undefined,

    pub fn init(c: *Client, w: World, cfg: farm.Config, transport: ?http.Transport) void {
        c.* = .{};
        c.farm = farm.Farm.init(cfg, .{
            .transport = transport orelse w.gateway.transport(),
            .store = w.store.store(),
            .view = w.view,
            .keyer = w.keyer.keyer(),
            .clock = c.clock.clock(),
            .pause = c.pause.pause(),
            .cancel = &c.pause.cancel,
        });
    }
};

// ---------------------------------------------------------------------------------------------------------------------------------
// A server of the gateway on the loopback interface.

pub const Server = struct {
    server: std.net.Server,
    thread: std.Thread = undefined,
    stopping: std.atomic.Value(bool) = .init(false),
    port: u16,
    gateway: ?*Gateway,
    /// The headers of the last request.
    authorization: []const u8 = "",
    content_type: []const u8 = "",
    target: []const u8 = "",
    /// What the server does instead of answering: none, a body longer than its length says, a chunk cut, a whole body in chunks,
    /// `size` bytes, or nothing: the connection closed once the head is read.
    mode: Mode = .answer,

    pub const Mode = union(enum) { answer, short, chunk_cut, chunked, big: usize, drop };

    pub fn start(g: ?*Gateway) !*Server {
        const addr = try std.net.Address.parseIp4("127.0.0.1", 0);
        const s = try keep.create(Server);
        s.* = .{ .server = try addr.listen(.{ .reuse_address = true }), .port = 0, .gateway = g };
        s.port = s.server.listen_address.getPort();
        s.thread = try std.Thread.spawn(.{}, serve, .{s});
        return s;
    }

    pub fn stop(s: *Server) void {
        s.stopping.store(true, .release);
        if (std.net.tcpConnectToAddress(s.server.listen_address)) |c| c.close() else |_| {}
        s.thread.join();
        s.server.deinit();
    }

    pub fn endpoint(s: *Server, buf: []u8) ![]const u8 {
        return std.fmt.bufPrint(buf, "http://127.0.0.1:{d}", .{s.port});
    }

    fn serve(s: *Server) void {
        while (!s.stopping.load(.acquire)) {
            const conn = s.server.accept() catch continue;
            defer conn.stream.close();
            if (s.stopping.load(.acquire)) return;
            s.handle(conn) catch {};
        }
    }

    fn handle(s: *Server, conn: std.net.Server.Connection) !void {
        var rbuf: [8192]u8 = undefined;
        var wbuf: [1024]u8 = undefined;
        var reader = conn.stream.reader(&rbuf);
        var writer = conn.stream.writer(&wbuf);
        const w = &writer.interface;
        var srv = std.http.Server.init(reader.interface(), w);
        var req = try srv.receiveHead();
        if (s.mode == .drop) return;
        const method: http.Method = if (req.head.method == .POST) .POST else .GET;
        s.target = try keep.dupe(u8, req.head.target);
        var it = req.iterateHeaders();
        while (it.next()) |h| {
            if (std.ascii.eqlIgnoreCase(h.name, "authorization")) s.authorization = try keep.dupe(u8, h.value);
            if (std.ascii.eqlIgnoreCase(h.name, "content-type")) s.content_type = try keep.dupe(u8, h.value);
        }
        var body: []const u8 = "";
        if (req.head.content_length) |n| {
            var bbuf: [4096]u8 = undefined;
            body = try req.readerExpectNone(&bbuf).readAlloc(keep, @intCast(n));
        }
        switch (s.mode) {
            .answer => {},
            .short => {
                try w.writeAll("HTTP/1.1 200 OK\r\nContent-Length: 10\r\nConnection: close\r\n\r\nhalf");
                return w.flush();
            },
            .chunk_cut => {
                try w.writeAll("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\na\r\nhalf");
                return w.flush();
            },
            .drop => unreachable,
            .chunked => {
                try w.writeAll("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n4\r\nwhol\r\n1\r\ne\r\n0\r\n\r\n");
                return w.flush();
            },
            .big => |n| {
                try w.print("HTTP/1.1 200 OK\r\nContent-Length: {d}\r\nConnection: close\r\n\r\n", .{n});
                var i: usize = 0;
                while (i < n) : (i += 1) try w.writeByte('x');
                return w.flush();
            },
        }
        const answer: http.Response = if (s.gateway) |g|
            g.answer(method, s.target, body) catch .{ .status = 500, .body = "{\"error\":\"internal\"}" }
        else
            .{ .status = 200, .body = body };
        try w.print("HTTP/1.1 {d} X\r\nContent-Length: {d}\r\nConnection: close\r\n\r\n", .{ answer.status, answer.body.len });
        try w.writeAll(answer.body);
        try w.flush();
    }
};
