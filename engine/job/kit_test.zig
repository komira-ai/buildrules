//! What the tests of the job module share: an object store in memory that can fail its calls from one on and lose an object; a fake sandbox
//! that counts its runs and answers a request by a behaviour the test picks, with a clock that is a counter (no time is read); builders of
//! action records and inputs; a writer of folder records by hand; tarballs written by hand and a listing of a stored directory, for the
//! npm actions; and two sweeps, every allocation failing in turn and every store call failing in turn.
const std = @import("std");
const Allocator = std.mem.Allocator;
const Sha256 = std.crypto.hash.sha2.Sha256;
const graph = @import("buck2_graph").graph;
const record = @import("actions").record;
const engine_store = @import("store");
const ac = engine_store.ac_record;
const executor = @import("executor.zig");
const t = std.testing;

pub const Digest = executor.Digest;
pub const Blob = executor.Blob;

pub fn sha(bytes: []const u8) Digest {
    var d: Digest = undefined;
    Sha256.hash(bytes, &d, .{});
    return d;
}

pub fn blobOf(bytes: []const u8) Blob {
    return .{ .size = bytes.len, .sha256 = sha(bytes) };
}

pub fn hex(d: Digest) [64]u8 {
    return std.fmt.bytesToHex(d, .lower);
}

/// Objects in memory. `calls` counts every call; with `fail_at`, the call of that number (counted from 0) and every call after it fail with
/// `error.Transport` and change nothing.
pub const MemStore = struct {
    a: Allocator,
    objects: std.StringArrayHashMapUnmanaged([]const u8) = .empty,
    calls: usize = 0,
    fail_at: ?usize = null,
    /// From the call of this number on, `get` finds no object whose key starts with `lose_prefix` (`get_range` still does).
    lose_from: ?usize = null,
    lose_prefix: []const u8 = "",

    pub fn store(m: *MemStore) graph.ObjectStore {
        return .{ .ctx = m, .vtable = &vtable };
    }

    const vtable = graph.ObjectStore.VTable{ .get = get, .get_range = getRange, .put_create_only = putCreateOnly, .put_replace = putReplace };

    fn of(ctx: *anyopaque) *MemStore {
        return @ptrCast(@alignCast(ctx));
    }

    fn call(m: *MemStore) error{Transport}!void {
        defer m.calls += 1;
        if (m.fail_at) |n| if (m.calls >= n) return error.Transport;
    }

    fn get(ctx: *anyopaque, gpa: Allocator, key: []const u8) anyerror![]u8 {
        const m = of(ctx);
        const at = m.calls;
        try m.call();
        if (m.lose_from) |n| if (at >= n and std.mem.startsWith(u8, key, m.lose_prefix)) return error.NotFound;
        return gpa.dupe(u8, m.objects.get(key) orelse return error.NotFound);
    }

    fn getRange(ctx: *anyopaque, key: []const u8, offset: u64, buf: []u8) anyerror!void {
        const m = of(ctx);
        try m.call();
        const bytes = m.objects.get(key) orelse return error.NotFound;
        if (offset > bytes.len or buf.len > bytes.len - offset) return error.ShortRead;
        @memcpy(buf, bytes[@intCast(offset)..][0..buf.len]);
    }

    fn putCreateOnly(ctx: *anyopaque, key: []const u8, bytes: []const u8) anyerror!void {
        const m = of(ctx);
        try m.call();
        if (m.objects.contains(key)) return error.Exists;
        try m.objects.put(m.a, try m.a.dupe(u8, key), try m.a.dupe(u8, bytes));
    }

    fn putReplace(_: *anyopaque, _: []const u8, _: []const u8, _: graph.object_store.Tag) anyerror!void {
        return error.Unsupported;
    }

    /// Loses the object `key`, as a store that dropped it would.
    pub fn remove(m: *MemStore, key: []const u8) void {
        _ = m.objects.orderedRemove(key);
    }

    /// The keys held, sorted.
    pub fn keys(m: *MemStore) ![]const []const u8 {
        const sorted = try m.a.dupe([]const u8, m.objects.keys());
        std.mem.sort([]const u8, sorted, {}, struct {
            fn less(_: void, x: []const u8, y: []const u8) bool {
                return std.mem.order(u8, x, y) == .lt;
            }
        }.less);
        return sorted;
    }

    /// Whether any key held has `part` in it.
    pub fn holdsAny(m: *MemStore, part: []const u8) bool {
        for (m.objects.keys()) |k| if (std.mem.indexOf(u8, k, part) != null) return true;
        return false;
    }
};

/// A sandbox in memory. `runs` counts the runs; `clock` is what an action that writes the time reads, one more at each run. A run of number
/// `fail_run` (from 0) fails with `error.SandboxBroke`; every other is answered by `behave`. `name` and `text` are for the behaviours that
/// need them; `last` is the request of the last run.
pub const Fake = struct {
    behave: Behave,
    runs: usize = 0,
    clock: u64 = 0,
    fail_run: ?usize = null,
    name: []const u8 = "",
    text: []const u8 = "",
    last: ?executor.Request = null,

    pub const Behave = *const fn (f: *Fake, a: Allocator, req: executor.Request) anyerror!executor.Finished;

    pub fn sandbox(f: *Fake) executor.Sandbox {
        return .{ .ctx = f, .vtable = &vtable };
    }

    const vtable = executor.Sandbox.VTable{ .run = run };

    fn run(ctx: *anyopaque, a: Allocator, req: executor.Request) anyerror!executor.Finished {
        const f: *Fake = @ptrCast(@alignCast(ctx));
        defer {
            f.runs += 1;
            f.clock += 1;
        }
        f.last = req;
        if (f.fail_run) |n| if (f.runs == n) return error.SandboxBroke;
        return f.behave(f, a, req);
    }
};

/// What `echo` writes for an output: its path, the command, and each input's path and digest, so another command or another input is
/// other bytes.
pub fn echoText(a: Allocator, req: executor.Request, path: []const u8) ![]const u8 {
    var buf: std.ArrayList(u8) = .empty;
    try buf.appendSlice(a, path);
    for (req.argv) |arg| try buf.print(a, " {s}", .{arg});
    for (req.inputs) |in| {
        const d: Digest = switch (in.what) {
            .file => |b| b.sha256,
            .directory => |x| x,
            .symlink => |s| sha(s),
        };
        try buf.print(a, " {s}={s}", .{ in.path, &hex(d) });
    }
    return buf.items;
}

/// A command that writes the same bytes each time for the same request: each file output `echoText`; each directory output a file
/// `content` holding it and a link `link` to that file.
pub fn echo(_: *Fake, a: Allocator, req: executor.Request) anyerror!executor.Finished {
    const outs = try a.alloc(executor.Produced, req.outputs.len);
    for (req.outputs, outs) |o, *p| {
        const text = try echoText(a, req, o.path);
        p.* = if (o.type == .directory) .{ .directory = .{ .entries = try a.dupe(executor.Entry, &.{
            .{ .name = "content", .node = .{ .file = .{ .mode = 0o644, .bytes = text } } },
            .{ .name = "link", .node = .{ .symlink = "content" } },
        }) } } else .{ .file = .{ .mode = 0o644, .bytes = text } };
    }
    return .{ .status = .{ .exited = 0 }, .stdout = "echoed\n", .duration_us = 7, .outputs = outs };
}

/// `echo`, with a warning on stderr.
pub fn echoWarns(f: *Fake, a: Allocator, req: executor.Request) anyerror!executor.Finished {
    var done = try echo(f, a, req);
    done.stderr = "warn\n";
    return done;
}

/// A command that writes the time: each output a file holding the fake clock, except an output named `out/same.txt`, which holds the same
/// bytes every time.
pub fn stamp(f: *Fake, a: Allocator, req: executor.Request) anyerror!executor.Finished {
    const outs = try a.alloc(executor.Produced, req.outputs.len);
    for (req.outputs, outs) |o, *p| {
        const bytes = if (std.mem.eql(u8, o.path, "out/same.txt")) "same" else try std.fmt.allocPrint(a, "time {d}", .{f.clock});
        p.* = .{ .file = .{ .mode = 0o644, .bytes = bytes } };
    }
    return .{ .status = .{ .exited = 0 }, .outputs = outs };
}

/// A command that exits 3, having written to stdout and stderr and no output.
pub fn fails(_: *Fake, a: Allocator, req: executor.Request) anyerror!executor.Finished {
    const outs = try a.alloc(executor.Produced, req.outputs.len);
    @memset(outs, .missing);
    return .{ .status = .{ .exited = 3 }, .stdout = "partial\n", .stderr = "boom\n", .outputs = outs };
}

/// `echo` at the first run, `fails` after.
pub fn failsSecond(f: *Fake, a: Allocator, req: executor.Request) anyerror!executor.Finished {
    return if (f.runs == 0) echo(f, a, req) else fails(f, a, req);
}

/// A command killed by signal 9.
pub fn killed(_: *Fake, _: Allocator, _: executor.Request) anyerror!executor.Finished {
    return .{ .status = .{ .signaled = 9 }, .stderr = "killed\n", .outputs = &.{} };
}

/// A command that ran out of time.
pub fn slow(_: *Fake, _: Allocator, _: executor.Request) anyerror!executor.Finished {
    return .{ .status = .timed_out, .outputs = &.{} };
}

/// A command that writes `f.text` as its one output (whatever was declared) and exits 0.
pub fn gives(f: *Fake, a: Allocator, req: executor.Request) anyerror!executor.Finished {
    _ = req;
    return .{ .status = .{ .exited = 0 }, .outputs = try a.dupe(executor.Produced, &.{.{ .file = .{ .mode = 0o644, .bytes = f.text } }}) };
}

/// An output of the record: `path`, of `ty`.
pub fn out(path: []const u8, ty: record.OutputType) record.Output {
    return .{ .path = path, .type = ty, .content_based = false };
}

/// A source input of the record at `path`.
pub fn source(path: []const u8) record.Input {
    return .{ .base = .{ .source = .{ .cell = "root", .path = path } } };
}

/// A `run` record: category `category`, identifier `id`, command `argv` (all of it `arguments`), `n_inputs` source inputs and `outputs`.
pub fn runRecord(a: Allocator, category: []const u8, id: ?[]const u8, argv: []const []const u8, n_inputs: usize, outputs: []const record.Output) !record.Record {
    const inputs = try a.alloc(record.Input, n_inputs);
    for (inputs, 0..) |*in, i| in.* = source(try std.fmt.allocPrint(a, "src/{d}", .{i}));
    return .{
        .category = category,
        .identifier = id,
        .inputs = inputs,
        .outputs = try a.dupe(record.Output, outputs),
        .payload = .{ .run = .{ .arguments = argv } },
    };
}

/// A record of `payload` with `n_inputs` source inputs and `outputs`, category the payload's kind and no identifier.
pub fn kindRecord(a: Allocator, payload: record.Payload, n_inputs: usize, outputs: []const record.Output) !record.Record {
    const inputs = try a.alloc(record.Input, n_inputs);
    for (inputs, 0..) |*in, i| in.* = source(try std.fmt.allocPrint(a, "src/{d}", .{i}));
    return .{ .category = @tagName(payload), .identifier = null, .inputs = inputs, .outputs = try a.dupe(record.Output, outputs), .payload = payload };
}

/// A file input at `path` holding `bytes`, stored in `s`.
pub fn fileInput(s: graph.ObjectStore, path: []const u8, mode: executor.Mode, bytes: []const u8) !executor.Input {
    return .{ .path = path, .mode = mode, .what = .{ .file = try engine_store.records.put_blob(s, bytes) } };
}

/// The input a later action reads an output `o` of an earlier one as, at the same path.
pub fn inputOf(o: ac.Output) executor.Input {
    return switch (o.what) {
        .file => |f| .{ .path = o.path, .mode = f.mode, .what = .{ .file = f.blob } },
        .directory => |d| .{ .path = o.path, .mode = 0o755, .what = .{ .directory = d } },
        .symlink => |s| .{ .path = o.path, .mode = 0o777, .what = .{ .symlink = s } },
    };
}

/// A child of a folder record written by hand.
pub const Kid = union(enum) {
    file: struct { name: []const u8, mode: u16, bytes: []const u8 },
    dir: struct { name: []const u8, digest: Digest },
    symlink: struct { name: []const u8, target: []const u8 },
};

/// The bytes of the folder record of a directory of `mode` with `kids`, handed sorted by name, written field by field as tstr.zig's
/// format says (not by tstr.zig).
pub fn folder(a: Allocator, mode: u16, kids: []const Kid) ![]u8 {
    var o: std.ArrayList(u8) = .empty;
    try o.appendSlice(a, "TSTR\x01");
    try o.appendSlice(a, &.{ @intCast(mode >> 8), @truncate(mode) });
    try o.append(a, @intCast(kids.len));
    for (kids) |k| switch (k) {
        .file => |f| {
            try o.append(a, 1);
            try o.append(a, @intCast(f.name.len));
            try o.appendSlice(a, f.name);
            try o.appendSlice(a, &.{ @intCast(f.mode >> 8), @truncate(f.mode) });
            try o.append(a, @intCast(f.bytes.len));
            try o.appendSlice(a, &sha(f.bytes));
        },
        .dir => |d| {
            try o.append(a, 2);
            try o.append(a, @intCast(d.name.len));
            try o.appendSlice(a, d.name);
            try o.appendSlice(a, &d.digest);
        },
        .symlink => |l| {
            try o.append(a, 3);
            try o.append(a, @intCast(l.name.len));
            try o.appendSlice(a, l.name);
            try o.append(a, @intCast(l.target.len));
            try o.appendSlice(a, l.target);
        },
    };
    return o.items;
}

// ---------------------------------------------------------------------------------------------------------------------------------
// The npm actions.

/// An entry of a tarball written by `tarGz`.
pub const TarEntry = struct {
    /// The whole name in the archive.
    path: []const u8,
    kind: Kind = .file,
    data: []const u8 = "",
    /// The header's mode (a directory's too).
    mode: u32 = 0o644,
    /// A link's target.
    link: []const u8 = "",

    pub const Kind = enum {
        file,
        dir,
        symlink,
        /// A hard link, which std.tar.Writer cannot write: its header is made by hand.
        hardlink,
        /// A file whose header says 1000 bytes and which has none: the archive ends in it.
        cut,
    };
};

/// A gzip tar of `entries`, its deflate stream stored blocks (a reader inflates it like any other, and a test needs no compressor). Its
/// writer fails only when an allocation does, and that is `error.OutOfMemory` again, as the allocation sweeps want it.
pub fn tarGz(a: Allocator, entries: []const TarEntry) ![]u8 {
    return tarGzWritten(a, entries) catch |e| switch (e) {
        error.WriteFailed => error.OutOfMemory,
        else => |x| x,
    };
}

fn tarGzWritten(a: Allocator, entries: []const TarEntry) ![]u8 {
    var buf = std.Io.Writer.Allocating.init(a);
    var w: std.tar.Writer = .{ .underlying_writer = &buf.writer };
    for (entries) |e| switch (e.kind) {
        .file => try w.writeFileBytes(e.path, e.data, .{ .mode = e.mode, .mtime = 1 }),
        .dir => try w.writeDir(e.path, .{ .mode = e.mode, .mtime = 1 }),
        .symlink => try w.writeLink(e.path, e.link, .{ .mode = e.mode, .mtime = 1 }),
        .hardlink, .cut => {
            var h: std.tar.Writer.Header = .init(if (e.kind == .hardlink) .symbolic_link else .regular);
            try h.setPath("", e.path);
            try h.setMtime(1);
            if (e.kind == .cut) try h.setSize(1000) else try h.setLinkname(e.link);
            // The writer has no name for a hard link's type.
            if (e.kind == .hardlink) std.mem.asBytes(&h)[156] = '1';
            try h.write(&buf.writer);
        },
    };
    return gzipStored(a, buf.written());
}

/// `data` as a gzip member of stored (uncompressed) deflate blocks.
pub fn gzipStored(a: Allocator, data: []const u8) ![]u8 {
    var buf: std.ArrayList(u8) = .empty;
    try buf.appendSlice(a, &.{ 0x1f, 0x8b, 8, 0, 0, 0, 0, 0, 0, 0xff });
    var rest = data;
    while (true) {
        const n: u16 = @intCast(@min(rest.len, 0xffff));
        const last = n == rest.len;
        try buf.append(a, if (last) 1 else 0);
        try buf.appendSlice(a, &std.mem.toBytes(std.mem.nativeToLittle(u16, n)));
        try buf.appendSlice(a, &std.mem.toBytes(std.mem.nativeToLittle(u16, ~n)));
        try buf.appendSlice(a, rest[0..n]);
        rest = rest[n..];
        if (last) break;
    }
    try buf.appendSlice(a, &std.mem.toBytes(std.mem.nativeToLittle(u32, std.hash.Crc32.hash(data))));
    try buf.appendSlice(a, &std.mem.toBytes(std.mem.nativeToLittle(u32, @as(u32, @truncate(data.len)))));
    return buf.items;
}

/// The package.json of `name` at `version`.
pub fn pkgJson(a: Allocator, name: []const u8, version: []const u8) ![]const u8 {
    return std.fmt.allocPrint(a, "{{\"name\":\"{s}\",\"version\":\"{s}\"}}", .{ name, version });
}

/// A gzip tar of the package `name` at `version`: `package/` and its package.json, then `extra` (whose paths are whole).
pub fn packageTar(a: Allocator, name: []const u8, version: []const u8, extra: []const TarEntry) ![]u8 {
    const head: []const TarEntry = &.{
        .{ .path = "package/", .kind = .dir, .mode = 0o755 },
        .{ .path = "package/package.json", .data = try pkgJson(a, name, version) },
    };
    return tarGz(a, try std.mem.concat(a, TarEntry, &.{ head, extra }));
}

/// What `execute` is asked in these tests: `act`, with no sandbox (the npm actions run none) and the options the module's tests use.
pub fn exec(a: Allocator, s: graph.ObjectStore, act: executor.Action, failure: *executor.Failure) anyerror!executor.Outcome {
    var f: Fake = .{ .behave = echo };
    return executor.execute(a, act, s, .shared, f.sandbox(), .{}, failure);
}

/// An `npm_unpack` of `name` at `version`, its one input the file `dl/<name>.tgz` of `tarball` (stored in `s`), its output the directory
/// `path`.
pub fn unpackAction(a: Allocator, s: graph.ObjectStore, name: []const u8, version: []const u8, tarball: []const u8, path: []const u8) !executor.Action {
    const input = try fileInput(s, try std.fmt.allocPrint(a, "dl/{s}.tgz", .{name}), 0o644, tarball);
    return .{
        .record = try kindRecord(a, .{ .npm_unpack = .{ .name = name, .version = version } }, 1, &.{out(path, .directory)}),
        .inputs = try a.dupe(executor.Input, &.{input}),
    };
}

/// The input an `npm_tree` reads the unpacked package `name` at `version` as, at `out/<name>`: the output of an `npm_unpack` run in `s`
/// of the tarball of `packageTar` with `extra`.
pub fn unpacked(a: Allocator, s: graph.ObjectStore, name: []const u8, version: []const u8, extra: []const TarEntry) !executor.Input {
    const tarball = try packageTar(a, name, version, extra);
    var failure: executor.Failure = .{};
    const path = try std.fmt.allocPrint(a, "out/{s}", .{name});
    const got = try exec(a, s, try unpackAction(a, s, name, version, tarball, path), &failure);
    return inputOf(got.ran.outputs[0]);
}

/// An `npm_tree` of `packages` over `inputs` (the record's inputs, in its order), its output the directory `out/tree`.
pub fn treeAction(a: Allocator, packages: []const record.NpmPackage, inputs: []const executor.Input) !executor.Action {
    return linkedTreeAction(a, packages, &.{}, inputs);
}

/// An `npm_tree` action of `packages` and the links `links` over `inputs`.
pub fn linkedTreeAction(a: Allocator, packages: []const record.NpmPackage, links: []const record.NpmLink, inputs: []const executor.Input) !executor.Action {
    return .{
        .record = try kindRecord(a, .{ .npm_tree = .{ .packages = packages, .links = links } }, inputs.len, &.{out("out/tree", .directory)}),
        .inputs = inputs,
    };
}

/// The directory output of a run that ran, its folder record's digest.
pub fn directoryOf(got: executor.Outcome) Digest {
    return got.ran.outputs[0].what.directory;
}

/// The tree of the directory `root` listed, one line each, depth first and by name: `<path>/ <mode>` for a directory, `<path> <mode>
/// <bytes>` for a file, `<path> -> <text>` for a link. The root itself is not listed.
pub fn dump(a: Allocator, s: graph.ObjectStore, root: Digest) ![]const u8 {
    var o: std.ArrayList(u8) = .empty;
    try dumpDir(a, s, root, "", &o);
    return o.items;
}

fn dumpDir(a: Allocator, s: graph.ObjectStore, digest: Digest, path: []const u8, o: *std.ArrayList(u8)) anyerror!void {
    const rec = try folderAt(a, s, digest);
    if (path.len != 0) try o.print(a, "{s}/ {o}\n", .{ path, rec.mode });
    for (rec.children) |c| {
        const at = if (path.len == 0) c.name() else try std.fmt.allocPrint(a, "{s}/{s}", .{ path, c.name() });
        switch (c) {
            .file => |f| try o.print(a, "{s} {o} {s}\n", .{ at, f.mode, (try engine_store.records.get_blob(a, s, .{ .size = f.size, .sha256 = f.sha256 })).? }),
            .dir => |d| try dumpDir(a, s, d.digest, at, o),
            .symlink => |l| try o.print(a, "{s} -> {s}\n", .{ at, l.target }),
        }
    }
}

fn folderAt(a: Allocator, s: graph.ObjectStore, digest: Digest) !engine_store.tstr.Record {
    const key = engine_store.tstr.keyOf(digest);
    return engine_store.tstr.parse(a, try s.get(a, &key));
}

/// The digest of the directory at `path` below the directory `root`.
pub fn digestAt(a: Allocator, s: graph.ObjectStore, root: Digest, path: []const u8) !Digest {
    var at = root;
    var names = std.mem.splitScalar(u8, path, '/');
    while (names.next()) |n| at = (try folderAt(a, s, at)).child(n).?.dir.digest;
    return at;
}

/// Stores the folder record `bytes` and gives its digest.
pub fn putFolder(s: graph.ObjectStore, bytes: []const u8) !Digest {
    const key = engine_store.tstr.keyOf(sha(bytes));
    try s.put_create_only(&key, bytes);
    return sha(bytes);
}

/// A coverage build counts how often each block ran in one byte that wraps, so a block a sweep runs 256 times reads as one that did not
/// run. A counter that is not zero is set to one here, after each run of a sweep (as graphstore's testkit does). In a build without the
/// counters this does nothing.
pub fn saturateCounters() void {
    @disableInstrumentation();
    if (!@import("builtin").fuzz) return;
    const cs = @extern([*]u8, .{ .name = "__start___sancov_cntrs", .linkage = .weak }) orelse return;
    const ce = @extern([*]u8, .{ .name = "__stop___sancov_cntrs", .linkage = .weak }) orelse return;
    for (cs[0 .. ce - cs]) |*b| {
        if (b.* != 0) b.* = 1;
    }
}

/// Runs `ctx.run(allocator, store)` over a fresh store `ctx.setup` filled, with the allocator failing at its first allocation, then the
/// second, and so on until a run meets no failure: each run that meets one must give `error.OutOfMemory`, and the last must succeed (a
/// run that expects an error of the executor catches it and returns).
pub fn everyAllocationFails(ctx: anytype) !void {
    var index: usize = 0;
    while (true) : (index += 1) {
        defer saturateCounters();
        var backing = std.heap.ArenaAllocator.init(t.allocator);
        defer backing.deinit();
        var m: MemStore = .{ .a = backing.allocator() };
        try ctx.setup(backing.allocator(), m.store());
        var failing = t.FailingAllocator.init(backing.allocator(), .{ .fail_index = index });
        ctx.run(failing.allocator(), m.store()) catch |e| {
            try t.expectEqual(error.OutOfMemory, e);
            try t.expect(failing.has_induced_failure);
            continue;
        };
        try t.expect(!failing.has_induced_failure);
        return;
    }
}

/// Runs `ctx.run(allocator, store)` over a fresh store `ctx.setup` filled, with the store failing from its first call on, then from its
/// second, and so on until a run makes no call that fails: each run that meets one must give the store's error, unchanged, and the last
/// must succeed.
pub fn everyStoreCallFails(ctx: anytype) !void {
    var n: usize = 0;
    while (true) : (n += 1) {
        defer saturateCounters();
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        var m: MemStore = .{ .a = arena.allocator() };
        try ctx.setup(arena.allocator(), m.store());
        m.calls = 0;
        m.fail_at = n;
        ctx.run(arena.allocator(), m.store()) catch |e| {
            try t.expectEqual(error.Transport, e);
            continue;
        };
        try t.expect(m.calls < n + 1);
        return;
    }
}
