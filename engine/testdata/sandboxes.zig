//! What the harness's two sandboxes share, and the fake one (`Fake`). Both are engine/job's `executor.Sandbox`: the executor hands one a
//! `run` action's command, environment, declared inputs (each by the digest of its bytes in the store) and declared outputs, and takes
//! back the exit status, stdout and stderr, and what is at each output.
//!
//! Both lay out the same file system and run the same program, toolbox.zig's launcher:
//!
//! - each declared input at `/i/<path>` (`layout` walks one out of the store: a file's bytes and mode, a directory's folder records, a
//!   link's text), and nothing else of the machine;
//! - the working directory `/project` (build.zig's `project_root`), the one writable directory, empty;
//! - the command `toolbox --input PATH... --link PATH TEXT... --dir DIR... -- COMMAND` (`launcherArgs`), which links each input into the
//!   working directory at its path, makes the directory of each output, and runs the command among the toolbox's programs.
//!
//! The fake one (`Fake`) does this in memory: its file system is `MemFs`, the launcher runs in-process, and no process, mount or kernel
//! call is made, so it runs on any machine. The Linux sandbox of tools/buck2_cases does it with engine/sandbox's `linux.run`, the toolbox
//! a static executable at `/toolbox`. A case of the harness runs its build in both, and must be what it expects in each.
//!
//! The environment is not read by any program of the toolbox: the fake keeps none, the Linux sandbox passes it as the action declares it.

const std = @import("std");
const Allocator = std.mem.Allocator;
const graph = @import("buck2_graph").graph;
const ObjectStore = graph.ObjectStore;
const job = @import("job");
const store = @import("store");
const toolbox = @import("toolbox.zig");
const build = @import("build.zig");
const executor = job.executor;
const tstr = store.tstr;

/// One thing of a declared input, as `layout` gives it: its path (the input's own, or below it), and what is there.
pub const Item = struct {
    path: []const u8,
    what: union(enum) {
        file: toolbox.File,
        directory: u12,
        symlink: []const u8,
    },
};

/// Gives each thing of the declared input `in` to `visit`, a directory before its entries, its entries by name; bytes and folder
/// records read from `s`. A blob or a folder record the store does not hold is `error.InputMissing`: the executor checked the inputs
/// in the store before it asked the sandbox. `visit` is given `ctx` back; one function for every visitor, so its every error arm is one
/// block, whichever sandbox reaches it.
pub fn layout(a: Allocator, s: ObjectStore, in: executor.Input, ctx: *anyopaque, visit: Visit) anyerror!void {
    switch (in.what) {
        .file => |b| try visit(ctx, .{ .path = in.path, .what = .{ .file = .{ .bytes = try blob(a, s, b), .mode = in.mode } } }),
        .symlink => |text| try visit(ctx, .{ .path = in.path, .what = .{ .symlink = text } }),
        .directory => |d| try folder(a, s, in.path, in.mode, d, ctx, visit),
    }
}

/// What `layout` gives each thing to.
pub const Visit = *const fn (ctx: *anyopaque, it: Item) anyerror!void;

fn folder(a: Allocator, s: ObjectStore, path: []const u8, mode: u12, d: tstr.Digest, ctx: *anyopaque, visit: Visit) anyerror!void {
    try visit(ctx, .{ .path = path, .what = .{ .directory = mode } });
    const key = tstr.keyOf(d);
    const bytes = s.get(a, &key) catch |e| return if (e == error.NotFound) error.InputMissing else e;
    const r = try tstr.parse(a, bytes);
    for (r.children) |c| {
        const at = try std.mem.concat(a, u8, &.{ path, "/", c.name() });
        switch (c) {
            .file => |f| try visit(ctx, .{ .path = at, .what = .{ .file = .{ .bytes = try blob(a, s, .{ .size = f.size, .sha256 = f.sha256 }), .mode = f.mode } } }),
            .symlink => |l| try visit(ctx, .{ .path = at, .what = .{ .symlink = l.target } }),
            .dir => |x| {
                const sub = s.get(a, &tstr.keyOf(x.digest)) catch |e| return if (e == error.NotFound) error.InputMissing else e;
                try folder(a, s, at, (try tstr.parse(a, sub)).mode, x.digest, ctx, visit);
            },
        }
    }
}

fn blob(a: Allocator, s: ObjectStore, b: store.ac_record.Blob) anyerror![]const u8 {
    return try store.records.get_blob(a, s, b) orelse error.InputMissing;
}

/// The launcher's command line for `req` (the file comment), without the launcher's own name.
pub fn launcherArgs(a: Allocator, req: executor.Request) Allocator.Error![]const []const u8 {
    var len: usize = 1 + req.argv.len;
    for (req.inputs) |in| len += if (in.what == .symlink) 3 else 2;
    for (req.outputs) |o| len += if (toolbox.dirOf(o.path) != null) 2 else 0;
    var out: std.ArrayList([]const u8) = try .initCapacity(a, len);
    for (req.inputs) |in| switch (in.what) {
        .symlink => |text| out.appendSliceAssumeCapacity(&.{ "--link", in.path, text }),
        else => out.appendSliceAssumeCapacity(&.{ "--input", in.path }),
    };
    for (req.outputs) |o| {
        if (toolbox.dirOf(o.path)) |d| out.appendSliceAssumeCapacity(&.{ "--dir", d });
    }
    out.appendAssumeCapacity("--");
    out.appendSliceAssumeCapacity(req.argv);
    return out.items;
}

/// The directory of the absolute path `p`: `/` for `/` and for a path just below it.
pub fn parentOf(p: []const u8) []const u8 {
    var i = p.len;
    while (i > 1 and p[i - 1] != '/') i -= 1;
    return if (i <= 1) "/" else p[0 .. i - 1];
}

/// A file system in memory: each absolute path that is there, and what it is. The parent of every path is a directory of the map; `/`
/// always is.
pub const MemFs = struct {
    a: Allocator,
    nodes: std.StringArrayHashMapUnmanaged(Node) = .empty,
    /// The working directory, absolute.
    cwd: []const u8 = build.project_root,

    pub const Node = union(enum) {
        file: toolbox.File,
        directory: u12,
        symlink: []const u8,
    };

    /// The most links a path resolution follows, as Linux's ELOOP.
    pub const max_links = 40;

    pub fn files(m: *MemFs) toolbox.Fs {
        return .{ .ctx = m, .vtable = &vtable };
    }

    const vtable = toolbox.Fs.VTable{ .read = readFn, .write = writeFn, .makePath = makePathFn, .symlink = symlinkFn, .unlink = unlinkFn };

    fn of(ctx: *anyopaque) *MemFs {
        return @ptrCast(@alignCast(ctx));
    }

    /// `p` absolute and normalized (`.` and `..` read, no link followed): relative paths are below the working directory.
    pub fn absolute(m: *const MemFs, a: Allocator, p: []const u8) Allocator.Error![]const u8 {
        const joined = if (std.mem.startsWith(u8, p, "/")) p else try std.mem.concat(a, u8, &.{ m.cwd, "/", p });
        var parts: std.ArrayList([]const u8) = .empty;
        var it = std.mem.tokenizeScalar(u8, joined, '/');
        while (it.next()) |part| {
            if (std.mem.eql(u8, part, ".")) continue;
            if (std.mem.eql(u8, part, "..")) {
                _ = parts.pop();
                continue;
            }
            try parts.append(a, part);
        }
        return std.mem.concat(a, u8, &.{ "/", try std.mem.join(a, "/", parts.items) });
    }

    /// The path `p` with every link on the way followed, and the last too when `last`. `error.NotFound` when a directory on the way is
    /// not there, `error.NotDir` when a file is on the way, `error.SymLinkLoop` past `max_links`.
    pub fn resolve(m: *const MemFs, a: Allocator, p: []const u8, last: bool) anyerror![]const u8 {
        var path = try m.absolute(a, p);
        var links: usize = 0;
        var done: usize = 1; // The bytes of `path` resolved so far: its leading `/`.
        while (done < path.len) {
            const end = std.mem.indexOfScalarPos(u8, path, done, '/') orelse path.len;
            const prefix = path[0..end];
            const node = m.nodes.get(prefix) orelse {
                if (end == path.len) return path;
                return error.NotFound;
            };
            switch (node) {
                .symlink => |text| if (end < path.len or last) {
                    links += 1;
                    if (links > max_links) return error.SymLinkLoop;
                    const dir = parentOf(prefix);
                    const target = if (std.mem.startsWith(u8, text, "/")) text else try std.mem.concat(a, u8, &.{ dir, "/", text });
                    path = try m.absolute(a, try std.mem.concat(a, u8, &.{ target, path[end..] }));
                    done = 1;
                    continue;
                },
                .file => if (end < path.len) return error.NotDir,
                .directory => {},
            }
            done = end + 1;
        }
        return path;
    }

    /// What is at `p`, links on the way followed and the last one not: null when nothing is.
    pub fn get(m: *const MemFs, a: Allocator, p: []const u8) anyerror!?Node {
        const at = m.resolve(a, p, false) catch |e| return if (e == error.NotFound) null else e;
        return m.nodes.get(at);
    }

    /// Puts `n` at `p`, whose directory must be there; a directory that is there stays. A directory is never put over a file or a link
    /// (`error.NotDir`, as `mkdir -p` through a file), nor a file or a link over a directory (`error.IsDir`).
    pub fn put(m: *MemFs, p: []const u8, n: Node) anyerror!void {
        // The resolution answers a directory missing on the way (error.NotFound) or a file there (error.NotDir), and follows a link
        // there: the directory of `at` is a directory.
        const at = try m.resolve(m.a, p, false);
        if (m.nodes.get(at)) |old| {
            if (old == .directory and n == .directory) return;
            if (old == .directory) return error.IsDir;
            if (n == .directory) return error.NotDir;
        }
        try m.nodes.put(m.a, at, n);
    }

    pub fn makePath(m: *MemFs, p: []const u8) anyerror!void {
        const at = try m.absolute(m.a, p);
        var end: usize = 1;
        while (end <= at.len) {
            const next = std.mem.indexOfScalarPos(u8, at, end, '/') orelse at.len;
            try m.put(at[0..next], .{ .directory = tstr.dir_mode });
            end = next + 1;
        }
    }

    fn readFn(ctx: *anyopaque, a: Allocator, p: []const u8) anyerror!toolbox.File {
        const m = of(ctx);
        const at = m.resolve(a, p, true) catch |e| return if (e == error.NotDir) error.NotFound else e;
        return switch (m.nodes.get(at) orelse return error.NotFound) {
            .file => |f| f,
            .directory => error.IsDir,
            // `resolve` followed the last link.
            .symlink => unreachable,
        };
    }

    fn writeFn(ctx: *anyopaque, p: []const u8, f: toolbox.File) anyerror!void {
        const m = of(ctx);
        const at = try m.resolve(m.a, p, true);
        try m.put(at, .{ .file = .{ .bytes = try m.a.dupe(u8, f.bytes), .mode = f.mode } });
    }

    fn makePathFn(ctx: *anyopaque, p: []const u8) anyerror!void {
        return of(ctx).makePath(p);
    }

    fn symlinkFn(ctx: *anyopaque, p: []const u8, text: []const u8) anyerror!void {
        const m = of(ctx);
        if (try m.get(m.a, p) != null) return error.PathAlreadyExists;
        try m.put(p, .{ .symlink = try m.a.dupe(u8, text) });
    }

    fn unlinkFn(ctx: *anyopaque, p: []const u8) anyerror!void {
        const m = of(ctx);
        const at = try m.resolve(m.a, p, false);
        const n = m.nodes.get(at) orelse return error.NotFound;
        if (n != .symlink) return error.NotLink;
        _ = m.nodes.orderedRemove(at);
    }

    /// What is at `p` as the executor takes an output: a link not followed, a directory with its entries by name.
    pub fn produced(m: *const MemFs, a: Allocator, p: []const u8) anyerror!executor.Produced {
        const at = m.resolve(a, p, false) catch |e| return if (e == error.NotFound or e == error.NotDir) .missing else e;
        return switch (m.nodes.get(at) orelse return .missing) {
            .file => |f| .{ .file = .{ .mode = f.mode, .bytes = f.bytes } },
            .symlink => |text| .{ .symlink = text },
            .directory => |mode| blk: {
                var entries: std.ArrayList(executor.Entry) = .empty;
                const prefix = try std.mem.concat(a, u8, &.{ at, "/" });
                for (m.nodes.keys()) |k| {
                    if (!std.mem.startsWith(u8, k, prefix) or std.mem.indexOfScalar(u8, k[prefix.len..], '/') != null) continue;
                    try entries.append(a, .{ .name = k[prefix.len..], .node = try m.produced(a, k) });
                }
                std.mem.sortUnstable(executor.Entry, entries.items, {}, byName);
                break :blk .{ .directory = .{ .mode = mode, .entries = entries.items } };
            },
        };
    }
};

fn byName(_: void, x: executor.Entry, y: executor.Entry) bool {
    return std.mem.order(u8, x.name, y.name) == .lt;
}

/// The fake sandbox (the file comment): the launcher run in-process over a `MemFs`. Each run is a fresh file system.
pub const Fake = struct {
    /// The store the executor stores the inputs in.
    store: ObjectStore,
    /// How many commands it ran.
    runs: usize = 0,

    pub fn sandbox(f: *Fake) executor.Sandbox {
        return .{ .ctx = f, .vtable = &.{ .run = run } };
    }

    fn run(ctx: *anyopaque, a: Allocator, req: executor.Request) anyerror!executor.Finished {
        const f: *Fake = @ptrCast(@alignCast(ctx));
        f.runs += 1;
        var m: MemFs = .{ .a = a };
        try m.makePath(build.project_root);
        try m.makePath(toolbox.inputs_dir);
        for (req.inputs) |in| {
            if (in.what == .symlink) continue;
            const at = try std.mem.concat(a, u8, &.{ toolbox.inputs_dir, "/", in.path });
            try m.makePath(parentOf(at));
            try layout(a, f.store, .{ .path = at, .mode = in.mode, .what = in.what }, &m, putItem);
        }
        const ran = try toolbox.entry(a, m.files(), try launcherArgs(a, req));
        const outputs = try a.alloc(executor.Produced, req.outputs.len);
        for (req.outputs, outputs) |o, *x| x.* = try m.produced(a, o.path);
        return .{ .status = .{ .exited = ran.code }, .stdout = ran.stdout, .stderr = ran.stderr, .outputs = outputs };
    }

    fn putItem(ctx: *anyopaque, it: Item) anyerror!void {
        const m: *MemFs = @ptrCast(@alignCast(ctx));
        try m.put(it.path, switch (it.what) {
            .file => |x| .{ .file = x },
            .directory => |mode| .{ .directory = mode },
            .symlink => |text| .{ .symlink = text },
        });
    }
};
