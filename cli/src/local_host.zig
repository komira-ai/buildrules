//! The machine the local runner (engine/client/local.zig) runs on, for the commands `build`, `test` and `run` and for `job-build`: the
//! store directory opened, the outputs written below the project's root, the child processes started, the sandbox `run` actions run in,
//! and the one thing the binary fetches from the network, the downloads a rule pins.
//!
//! The engine opens no file and starts no process itself (`//ci:engine_names_check`): this is the code that does, behind the runner's
//! `Host` and the job's `executor.Sandbox` and `executor.Fetcher`.
//!
//! **The store directory.** `--store DIR`, resolved against the working directory; without it `$HOME/.cache/buildrules`. `HOME` is set by
//! the platform and read here, once, when the store is opened; when it is not set, opening fails with `error.HomeNotSetGiveStore`. The
//! directory and the directories leading to it are made. The sandbox's scratch directory is `.run` in it, a name no store key reads.
//!
//! **The outputs.** A file is written to a sibling file and renamed into place, with mode 0o755 when executable and 0o644 otherwise; a
//! link is made at a sibling name and renamed into place; a directory is made with the directories leading to it. What is at the path is
//! replaced: a link by whatever comes, a directory by a file or a link, a file or a link by a directory.
//!
//! **The children.** A child runs in the project's root with its standard output and error kept. `wait` gives the one started first that
//! has not been waited for, once it ended and its output was read.

const std = @import("std");
const Allocator = std.mem.Allocator;
const build_cmd = @import("build_cmd");
const client = @import("client");
const events = @import("events");
const fetch = @import("fetch");
const job = @import("job");
const graph = @import("buck2_graph").graph;
const tree = @import("query").tree;
const sandbox_bridge = @import("sandbox_bridge.zig");
const local = client.local;
const Ctx = @import("ctx.zig").Ctx;

/// The value of the environment variable `name`, null when it is not set. Made in `a`.
pub fn envVar(a: Allocator, name: []const u8) Allocator.Error!?[]const u8 {
    return std.process.getEnvVarOwned(a, name) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return null,
    };
}

/// What gives the home directory: the platform's `HOME` here, a fixed answer in a test.
pub const HomeFn = *const fn (a: Allocator) Allocator.Error!?[]const u8;

/// The platform's `HOME`.
pub fn homeFromEnv(a: Allocator) Allocator.Error!?[]const u8 {
    return envVar(a, "HOME");
}

/// The host of a local runner: a `local.Host` over this machine.
pub const LocalHost = struct {
    /// What the children, the list of them and the store's objects are made in.
    gpa: Allocator,
    /// The project's root, open: outputs are written in it, a child runs in it and a relative store directory is resolved against it.
    dir: std.fs.Dir,
    /// The absolute path of `dir`, which the sandbox gives a command that names the project's root.
    root: []const u8,
    home: HomeFn = homeFromEnv,
    /// The most a child may write to each of its standard output and error.
    max_output: usize = 64 << 20,
    /// Where what `open` returns lives, until `deinit`.
    arena: std.heap.ArenaAllocator,
    store_dir: ?std.fs.Dir = null,
    live: std.ArrayList(Live) = .empty,
    next: u32 = 1,

    const Live = struct { id: u32, child: *std.process.Child };

    pub fn init(gpa: Allocator, dir: std.fs.Dir, root: []const u8) LocalHost {
        return .{ .gpa = gpa, .dir = dir, .root = root, .arena = std.heap.ArenaAllocator.init(gpa) };
    }

    /// Ends the children still running, closes the store directory and frees what `open` made.
    pub fn deinit(h: *LocalHost) void {
        for (h.live.items) |l| {
            _ = l.child.kill() catch {};
            h.gpa.destroy(l.child);
        }
        h.live.deinit(h.gpa);
        if (h.store_dir) |*d| d.close();
        h.arena.deinit();
    }

    pub fn host(h: *LocalHost) local.Host {
        return .{ .ctx = h, .vtable = &vtable };
    }

    const vtable = local.Host.VTable{ .open = open, .place = place, .start = start, .wait = wait };

    fn from(ctx: *anyopaque) *LocalHost {
        return @ptrCast(@alignCast(ctx));
    }

    /// `$HOME/.cache/buildrules`.
    fn defaultStore(h: *LocalHost, a: Allocator) anyerror![]const u8 {
        const home = (try h.home(a)) orelse return error.HomeNotSetGiveStore;
        if (home.len == 0) return error.HomeNotSetGiveStore;
        return std.fs.path.join(a, &.{ home, ".cache", "buildrules" });
    }

    fn open(ctx: *anyopaque, a: Allocator, dir: ?[]const u8) anyerror!local.Opened {
        const h = from(ctx);
        const given = dir orelse try h.defaultStore(a);
        try h.dir.makePath(given);
        var d = try h.dir.openDir(given, .{});
        errdefer d.close();
        const kept = h.arena.allocator();
        const path = try d.realpathAlloc(kept, ".");
        const ds = try kept.create(graph.DirStore);
        ds.* = graph.DirStore.init(kept, d);
        const bridge = try kept.create(sandbox_bridge.Bridge);
        bridge.* = .{ .store = ds.store(), .scratch = try std.fs.path.join(kept, &.{ path, scratch_name }), .project_root = h.root };
        if (h.store_dir) |*old| old.close();
        h.store_dir = d;
        return .{ .store = ds.store(), .path = path, .sandbox = bridge.sandbox(), .why = &bridge.message };
    }

    fn place(ctx: *anyopaque, a: Allocator, path: []const u8, what: local.Placed) anyerror!void {
        const h = from(ctx);
        const existing = kindAt(h.dir, path);
        switch (what) {
            .directory => {
                if (existing) |k| if (k != .directory) try h.dir.deleteFile(path);
                try h.dir.makePath(path);
            },
            .file => |f| {
                try h.prepare(path, existing);
                const tmp = try std.fmt.allocPrint(a, "{s}{s}", .{ path, tmp_suffix });
                errdefer h.dir.deleteFile(tmp) catch {};
                {
                    const file = try h.dir.createFile(tmp, .{});
                    defer file.close();
                    try file.writeAll(f.bytes);
                    try file.chmod(if (f.executable) 0o755 else 0o644);
                }
                try h.dir.rename(tmp, path);
            },
            .symlink => |text| {
                try h.prepare(path, existing);
                const tmp = try std.fmt.allocPrint(a, "{s}{s}", .{ path, tmp_suffix });
                // A link a failed run left at the temporary name is in the way of the new one.
                h.dir.deleteFile(tmp) catch {};
                errdefer h.dir.deleteFile(tmp) catch {};
                try h.dir.symLink(text, tmp, .{});
                try h.dir.rename(tmp, path);
            },
        }
    }

    /// Makes the directories leading to `path`, and takes a directory that is at `path` away (a file or a link replaces it).
    fn prepare(h: *LocalHost, path: []const u8, existing: ?std.fs.File.Kind) !void {
        if (existing == .directory) try h.dir.deleteTree(path);
        if (std.fs.path.dirname(path)) |parent| try h.dir.makePath(parent);
    }

    fn start(ctx: *anyopaque, _: Allocator, argv: []const []const u8) anyerror!u32 {
        const h = from(ctx);
        const child = try h.gpa.create(std.process.Child);
        errdefer h.gpa.destroy(child);
        child.* = std.process.Child.init(argv, h.gpa);
        child.cwd = h.root;
        child.stdin_behavior = .Ignore;
        child.stdout_behavior = .Pipe;
        child.stderr_behavior = .Pipe;
        try child.spawn();
        // A program that cannot be run is reported by the forked child, which then exits: its error is this call's, the child reaped
        // and its pipes closed (`Child.wait` closes them, and gives the error again, but does not reap a child that reported one).
        child.waitForSpawn() catch |e| {
            _ = std.posix.waitpid(child.id, 0);
            _ = child.wait() catch {};
            return e;
        };
        errdefer _ = child.kill() catch {};
        const id = h.next;
        try h.live.append(h.gpa, .{ .id = id, .child = child });
        h.next += 1;
        return id;
    }

    fn wait(ctx: *anyopaque, a: Allocator) anyerror!local.Ended {
        const h = from(ctx);
        if (h.live.items.len == 0) return error.NoChildStarted;
        const oldest = h.live.orderedRemove(0);
        defer h.gpa.destroy(oldest.child);
        var out: std.ArrayList(u8) = .empty;
        var err: std.ArrayList(u8) = .empty;
        oldest.child.collectOutput(a, &out, &err, h.max_output) catch |e| {
            _ = oldest.child.kill() catch {};
            return e;
        };
        const term = try oldest.child.wait();
        const code: ?u8 = switch (term) {
            .Exited => |c| c,
            else => null,
        };
        return .{ .id = oldest.id, .code = code, .stdout = try out.toOwnedSlice(a), .stderr = try err.toOwnedSlice(a) };
    }
};

/// The sandbox's scratch directory in the store.
pub const scratch_name = ".run";

/// The suffix of the sibling a file or a link is made at before it is renamed into place.
const tmp_suffix = ".buildrules-tmp";

/// What is at `path` of `dir`, not following a link; null when nothing is, or it cannot be told.
fn kindAt(dir: std.fs.Dir, path: []const u8) ?std.fs.File.Kind {
    const st = std.posix.fstatat(dir.fd, path, std.posix.AT.SYMLINK_NOFOLLOW) catch return null;
    if (std.posix.S.ISDIR(st.mode)) return .directory;
    if (std.posix.S.ISLNK(st.mode)) return .sym_link;
    return .file;
}

/// This machine's clock, in microseconds since the Unix epoch (0 before it).
pub fn systemClock() events.writer.Clock {
    return .{ .ctx = &clock_ctx, .now_us = now };
}

var clock_ctx: u8 = 0;

fn now(_: *anyopaque) u64 {
    return @intCast(@max(0, std.time.microTimestamp()));
}

/// The pinned downloads a target's actions ask for, over the network: the only network the binary makes. Made in place with `init`.
pub const Downloads = struct {
    http: fetch.Client,
    get: fetch.Fetch,

    pub fn init(d: *Downloads, gpa: Allocator) void {
        d.http = fetch.Client.init(gpa);
        d.get = .{ .http = d.http.interface() };
    }

    pub fn deinit(d: *Downloads) void {
        d.http.deinit();
    }

    pub fn fetcher(d: *Downloads) job.executor.Fetcher {
        return d.get.fetcher();
    }
};

/// The id of a request: `local-` and the time of the clock and four random bytes, in lowercase hexadecimal.
pub fn requestId(a: Allocator, clock: events.writer.Clock) anyerror!events.writer.Id {
    var random: [4]u8 = undefined;
    std.crypto.random.bytes(&random);
    const text = try std.fmt.allocPrint(a, "local-{x}-{s}", .{ clock.now(), &std.fmt.bytesToHex(random, .lower) });
    return events.writer.Id.init(text);
}

/// What a command line of `build`, `test` or `run` that no runner was given is run with: the working directory opened, the host, the
/// downloads and the local runner over them. Made in place with `open`; `close` when the command ends.
pub const Session = struct {
    dir: std.fs.Dir,
    files: tree.DirTree,
    host: LocalHost,
    downloads: Downloads,
    local: local.Local,

    pub fn open(s: *Session, ctx: *Ctx, version: []const u8) anyerror!void {
        s.dir = try ctx.dir.openDir(".", .{ .iterate = true });
        errdefer s.dir.close();
        const root = try s.dir.realpathAlloc(ctx.a, ".");
        const program = try std.fs.selfExePathAlloc(ctx.a);
        const clock = systemClock();
        const request = try requestId(ctx.a, clock);
        s.files = tree.DirTree.init(s.dir);
        // Nothing after this point fails, so the host needs no cleanup on an error of this call.
        s.host = LocalHost.init(ctx.a, s.dir, root);
        s.downloads.init(ctx.a);
        s.local = local.Local.init(.{
            .gpa = ctx.a,
            .tree = s.files.tree(),
            .project_root = root,
            .host = s.host.host(),
            .fetcher = s.downloads.fetcher(),
            .clock = clock,
            .engine = version,
            .program = program,
            .request = request,
        });
    }

    pub fn close(s: *Session) void {
        s.local.deinit();
        s.downloads.deinit();
        s.host.deinit();
        s.dir.close();
    }

    /// The runner `build_cmd` hands the targets to.
    pub fn runner(s: *Session) build_cmd.Runner {
        return s.local.runner();
    }
};
