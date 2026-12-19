//! The `fetch` module of the build engine: pinned downloads, checked against their pin before anything is stored (engine/README.md;
//! docs/design/npm-from-package-lock.md, section 6, "The download and its key").
//!
//! **A download is an ordinary action.** `fetch` runs a `download_file` action record (engine/actions/record.zig) through the action
//! executor (engine/job/executor.zig) with a `Fetch` as its fetcher. Its key is the action key of its record (engine/key/action_key.zig):
//! the kind, the digest and the size of its pins, its executable bit and its output, and not its URL, so a mirror finds the record a first
//! fetch wrote. The executor looks up the action record `ac/<key>`: when it is there and the store holds its blob, that is the result and no
//! request is made. On a miss the executor asks `Fetch.download`, which
//!
//! 1. sends one GET to the URL through `Http`, and reads at most the cap: the pin's size when it has one, else `max_download_bytes`
//!    (256 MiB by default); a longer body is refused (`error.TooLarge`), and one that announces a longer length is refused before a byte
//!    of it is read;
//! 2. refuses a body that ends before the length it announced (`error.Truncated`), or whose length is not the pin's size
//!    (`error.SizeMismatch`);
//! 3. hashes the bytes with the kind of each pin (SHA-1, SHA-256 or SHA-512; an npm `integrity` is a SHA-512 in SRI form, which
//!    engine/actions/download.zig reads into a pin) and refuses them unless every pin matches (`error.PinMismatch`);
//! 4. and only then stores them create-only as the blob `cas/l/<their SHA-256>` (engine/store/records.zig), the store's address for
//!    files, whatever the pins' kinds.
//!
//! The executor then writes the action record, which names that blob. A refusal at any step stores nothing: no blob, no record. The pin is
//! never changed and the bytes are never kept under any other name: there is no index from a pin to a blob, only the ordinary action record.
//! Two jobs that fetch one pin at once each store the same bytes under the same name, and create-only makes the second write a no-op; the
//! second record write finds the first and leaves it (`records.Put.existed`).
//!
//! `Fetch.why` says what was refused, in words: `the bytes at <url> have sha512 <got>; the pin says <want>. Nothing was stored`, and the
//! like for each error above (`download`).
//!
//! **The network.** `Http` is the one interface through which the module reaches a socket: the job hands one in, and the tests a server on
//! loopback. `Client` is the real one, over the standard library's HTTP client: TLS for an `https` URL with the system's trust anchors,
//! redirects followed up to `Client.max_redirects` (5) and then refused (`error.TooManyRedirects`), no compressed answer (it asks for and
//! takes only `identity`, so the bytes hashed are the bytes served), any final status but 200 refused (`error.HttpStatus`). It runs in the
//! job, outside any action's sandbox, and keeps no list of hosts: where a job may connect is the rule of the network it runs on, which
//! refuses a connection it does not allow, and the pin, not the host, is what makes the bytes the right ones.
//!
//! **Memory.** The object store takes an object's bytes whole (graphstore's `ObjectStore.put_create_only`), so a download's bytes are held
//! in memory until they are stored: at most the cap.

const std = @import("std");
const Allocator = std.mem.Allocator;
const graph = @import("buck2_graph").graph;
const ObjectStore = graph.ObjectStore;
const record = @import("actions").record;
const records = @import("store").records;
const executor = @import("job").executor;

pub const Blob = executor.Blob;

/// The cap of a download whose pin has no size (docs/design/npm-from-package-lock.md, section 6): 256 MiB.
pub const default_max_download_bytes: u64 = 256 << 20;

/// The errors this module names; any other is the network's or the store's, unchanged.
pub const Error = error{
    /// A download with no pin: its bytes could not be checked, so none are fetched.
    NoPin,
    /// The last answer, after the redirects, was not 200.
    HttpStatus,
    /// More redirects than `Client.max_redirects`.
    TooManyRedirects,
    /// The body is longer than the cap, or announced a length longer than it.
    TooLarge,
    /// The body ended before the length it announced.
    Truncated,
    /// The body's length is not the pin's size.
    SizeMismatch,
    /// The bytes do not have a pin's digest.
    PinMismatch,
    /// `fetch` was handed an action that is not a `download_file`.
    NotDownload,
};

/// Where a body's bytes go, in order.
pub const Sink = struct {
    ctx: *anyopaque,
    write_fn: *const fn (ctx: *anyopaque, bytes: []const u8) anyerror!void,

    pub fn write(s: Sink, bytes: []const u8) anyerror!void {
        return s.write_fn(s.ctx, bytes);
    }
};

/// How the module reaches the network (see the file comment).
pub const Http = struct {
    ctx: *anyopaque,
    vtable: *const VTable,

    pub const VTable = struct {
        get: *const fn (ctx: *anyopaque, url: []const u8, max: u64, sink: Sink, status: *u16) anyerror!void,
    };

    /// GET `url`, following redirects, and hand the body of the last answer to `sink`, in order and never more than `max` bytes of it.
    /// `status` is set to the status of the last answer once it is read. `error.HttpStatus` when it is not 200,
    /// `error.TooManyRedirects`, `error.TooLarge` when the body is longer than `max` (one that announces a longer length before any byte of
    /// it is read), `error.Truncated` when it ends before the length it announced.
    pub fn get(h: Http, url: []const u8, max: u64, sink: Sink, status: *u16) anyerror!void {
        return h.vtable.get(h.ctx, url, max, sink, status);
    }
};

/// The bytes of a body, held until they are checked: `max` at most.
const Held = struct {
    a: Allocator,
    max: u64,
    bytes: std.ArrayList(u8) = .empty,

    fn sink(h: *Held) Sink {
        return .{ .ctx = h, .write_fn = write };
    }

    fn write(ctx: *anyopaque, bytes: []const u8) anyerror!void {
        const h: *Held = @ptrCast(@alignCast(ctx));
        // An `Http` that hands on more than it was allowed is held to the cap here too.
        if (bytes.len > h.max - h.bytes.items.len) return error.TooLarge;
        try h.bytes.appendSlice(h.a, bytes);
    }
};

/// Sets `why` to the message `msg` and gives `e`; `error.OutOfMemory` when the message could not be made.
fn refuse(why: *[]const u8, e: anyerror, msg: Allocator.Error![]u8) anyerror {
    why.* = msg catch return error.OutOfMemory;
    return e;
}

/// The digest of `bytes` by the hash of `kind`, in `out`, which is long enough for any kind.
fn digestOf(kind: record.HashKind, bytes: []const u8, out: *[64]u8) []const u8 {
    switch (kind) {
        .sha1 => std.crypto.hash.Sha1.hash(bytes, out[0..20], .{}),
        .sha256 => std.crypto.hash.sha2.Sha256.hash(bytes, out[0..32], .{}),
        .sha512 => std.crypto.hash.sha2.Sha512.hash(bytes, out[0..64], .{}),
    }
    return out[0..kind.size()];
}

/// Fetches the bytes of `d` through `http`, checks them against its size and each of its pins, and stores them create-only as a blob of
/// `s`: see the file comment, steps 1 to 4. `max_download_bytes` is the cap of a download with no size. On an error nothing is stored and
/// `why` says what was refused (made in `a`; the network's and the store's own errors leave it as it was).
pub fn download(a: Allocator, s: ObjectStore, d: record.Download, http: Http, max_download_bytes: u64, why: *[]const u8) anyerror!Blob {
    if (d.pins.len == 0) return refuse(why, error.NoPin, std.fmt.allocPrint(a, "{s}: a download with no pin is refused; nothing was fetched", .{d.url}));
    const cap = d.size orelse max_download_bytes;
    var held: Held = .{ .a = a, .max = cap };
    var status: u16 = 0;
    http.get(d.url, cap, held.sink(), &status) catch |e| return switch (e) {
        error.HttpStatus => refuse(why, e, std.fmt.allocPrint(a, "{s} answered {d}; nothing was stored", .{ d.url, status })),
        error.TooManyRedirects => refuse(why, e, std.fmt.allocPrint(a, "{s} redirected too many times; nothing was stored", .{d.url})),
        error.TooLarge => refuse(why, e, std.fmt.allocPrint(a, "{s} sent more than {d} bytes ({s}); nothing was stored", .{
            d.url, cap, if (d.size != null) "the pin's size" else "max_download_bytes",
        })),
        error.Truncated => refuse(why, e, std.fmt.allocPrint(a, "{s} ended after {d} bytes, before the length it announced; nothing was stored", .{
            d.url, held.bytes.items.len,
        })),
        else => e,
    };
    const bytes = held.bytes.items;
    if (d.size) |n| if (bytes.len != n) {
        return refuse(why, error.SizeMismatch, std.fmt.allocPrint(a, "the bytes at {s} are {d} bytes; the pin says {d}. Nothing was stored", .{ d.url, bytes.len, n }));
    };
    var buf: [64]u8 = undefined;
    for (d.pins) |p| {
        const got = digestOf(p.kind, bytes, &buf);
        if (!std.mem.eql(u8, got, p.digest)) return refuse(why, error.PinMismatch, std.fmt.allocPrint(a, "the bytes at {s} have {s} {x}; the pin says {x}. Nothing was stored", .{
            d.url, @tagName(p.kind), got, p.digest,
        }));
    }
    return records.put_blob(s, bytes);
}

/// The fetcher the executor asks on a miss (executor.zig, `Fetcher`): `download` over `http`. One `Fetch` serves one thread at a time;
/// two threads that fetch at once each have their own, and may share one `Http`.
pub const Fetch = struct {
    http: Http,
    max_download_bytes: u64 = default_max_download_bytes,
    /// What the last download refused, made in its allocator: "" until one was.
    why: []const u8 = "",

    pub fn fetcher(f: *Fetch) executor.Fetcher {
        return .{ .ctx = f, .vtable = &vtable };
    }

    const vtable = executor.Fetcher.VTable{ .download = fetchFn };

    fn fetchFn(ctx: *anyopaque, a: Allocator, s: ObjectStore, d: record.Download) anyerror!Blob {
        const f: *Fetch = @ptrCast(@alignCast(ctx));
        return download(a, s, d, f.http, f.max_download_bytes, &f.why);
    }
};

/// The sandbox `fetch` hands the executor: a download runs no process, so it refuses any run (`error.NoProcess`).
pub const no_sandbox: executor.Sandbox = .{ .ctx = undefined, .vtable = &.{ .run = noRun } };

fn noRun(_: *anyopaque, _: Allocator, _: executor.Request) anyerror!executor.Finished {
    return error.NoProcess;
}

/// Runs the `download_file` action `act` (see the file comment): its record found in the namespaces a lookup from `ns` reads, or its bytes
/// fetched through `f`, checked, stored, and its record written to `ns`. The outcome is the executor's: `hit` or `ran`, with the one output,
/// whose blob is the file. Made in `a`; `failure` names the action and, for an error of the download, its URL, and `f.why` says what was
/// refused. An action of any other kind is `error.NotDownload`, and nothing is looked up.
pub fn fetch(a: Allocator, act: executor.Action, s: ObjectStore, ns: records.Namespace, f: *Fetch, failure: *executor.Failure) anyerror!executor.Outcome {
    if (act.record.payload != .download_file) return error.NotDownload;
    return executor.execute(a, act, s, ns, no_sandbox, .{ .fetcher = f.fetcher() }, failure);
}

/// The real `Http` (see the file comment): the standard library's client, which one `Client` shares between the threads that use it.
pub const Client = struct {
    http: std.http.Client,
    /// The redirects followed before `error.TooManyRedirects`.
    max_redirects: u16 = 5,

    /// A client whose pool keeps no connection once its request is done: each GET has a connection of its own, so a connection a server
    /// left unusable (closed with no answer) is never handed to the next GET.
    pub fn init(gpa: Allocator) Client {
        return .{ .http = .{ .allocator = gpa, .connection_pool = .{ .free_size = 0 } } };
    }

    pub fn deinit(c: *Client) void {
        c.http.deinit();
    }

    pub fn interface(c: *Client) Http {
        return .{ .ctx = c, .vtable = &vtable };
    }

    const vtable = Http.VTable{ .get = get };

    fn get(ctx: *anyopaque, url: []const u8, max: u64, sink: Sink, status: *u16) anyerror!void {
        const c: *Client = @ptrCast(@alignCast(ctx));
        var req = try c.http.request(.GET, try std.Uri.parse(url), .{ .redirect_behavior = .init(c.max_redirects), .keep_alive = false });
        defer req.deinit();
        // Only the bytes as served: an answer in any other encoding is refused (`error.HttpContentEncodingUnsupported`).
        req.accept_encoding = @splat(false);
        req.accept_encoding[@intFromEnum(std.http.ContentEncoding.identity)] = true;
        try req.sendBodiless();
        var redirects: [8 * 1024]u8 = undefined;
        var response = req.receiveHead(&redirects) catch |e| return if (e == error.TooManyHttpRedirects) error.TooManyRedirects else e;
        status.* = @intFromEnum(response.head.status);
        if (response.head.status != .ok) return error.HttpStatus;
        const announced = response.head.content_length;
        if ((announced orelse 0) > max) return error.TooLarge;
        var transfer: [64]u8 = undefined;
        pump(response.reader(&transfer), announced, max, sink) catch |e| return bodyError(&response, e);
    }
};

/// The error `e` of reading the body of `response`: the body reader's own when it has one (it has one only after a failed read; a chunked
/// body cut in a chunk is `error.Truncated`), else `e`.
fn bodyError(response: *const std.http.Client.Response, e: anyerror) anyerror {
    const b = response.bodyErr() orelse return e;
    return if (b == error.HttpChunkTruncated) error.Truncated else b;
}

/// Moves a body from `body` to `sink`, at most `max` bytes of it. With an announced length (at most `max`) it asks for no byte past it,
/// since the standard library's body reader cannot answer once its body is done, and a body that ends before it is `error.Truncated`;
/// without one it asks for one byte past `max`, and a body that has it is `error.TooLarge`.
fn pump(body: *std.Io.Reader, announced: ?u64, max: u64, sink: Sink) anyerror!void {
    var buf: [64 * 1024]u8 = undefined;
    const limit = announced orelse max +| 1;
    var total: u64 = 0;
    while (total < limit) {
        const want: usize = @intCast(@min(buf.len, limit - total));
        const n = try body.readSliceShort(buf[0..want]);
        if (n > max - total) return error.TooLarge;
        try sink.write(buf[0..n]);
        total += n;
        if (n < want) break;
    }
    if (total != (announced orelse total)) return error.Truncated;
}

/// The module's name, as engine/modules.bzl and engine/README.md list it.
pub fn name() []const u8 {
    return "fetch";
}
