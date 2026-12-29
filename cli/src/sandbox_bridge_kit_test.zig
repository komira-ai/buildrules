//! What the tests of the sandbox bridge (sandbox_bridge_test.zig and sandbox_bridge_fail_test.zig) share: a bridge over a store in a
//! scratch directory of its own (`Case`), with a runner of the test's in place of the sandbox or the real sandbox where the host lets an
//! unprivileged process make a user namespace (`userNamespaces`), the trees a test stores, the outputs a fake run writes, and the checks
//! that print what a run gave and fail, never panic. The scratch directory of a case with the test's runner is outside the checkout
//! (outside_scratch, tools/testkit/README.md), as those tests lock directories in it: in a local run buck2's file watcher fails the next
//! command on a directory below the root that it may not list, or whose entries it may not stat. A case with the real sandbox keeps
//! `std.testing.tmpDir`, as the sandbox runs commands from its inputs there, and a farm job's system temp directory may not let it.
const std = @import("std");
const builtin = @import("builtin");
const t = std.testing;
const Allocator = std.mem.Allocator;
const sandbox_bridge = @import("sandbox_bridge.zig");
const testkit = @import("testkit.zig");
const outside_scratch = @import("outside_scratch");
const Bridge = sandbox_bridge.Bridge;
const job = @import("job");
const executor = job.executor;
const sb = @import("sandbox");
const store_mod = @import("store");
const tstr = store_mod.tstr;
const records = store_mod.records;
const graph = @import("buck2_graph").graph;
const ObjectStore = graph.ObjectStore;

pub const Out = std.meta.Child(@FieldType(executor.Request, "outputs"));
pub const Pair = std.meta.Child(@FieldType(executor.Request, "env"));

pub const root = "/project";

pub fn file(path: []const u8) Out {
    return .{ .path = path, .type = .file, .content_based = false };
}

pub fn dir(path: []const u8) Out {
    return .{ .path = path, .type = .directory, .content_based = false };
}

pub fn either(path: []const u8) Out {
    return .{ .path = path, .type = .file_or_directory, .content_based = false };
}

/// What a test's tree records are made of.
pub const Node = union(enum) {
    file: struct { name: []const u8, mode: tstr.Mode = 0o644, bytes: []const u8 },
    dir: struct { name: []const u8, digest: executor.Digest },
    link: struct { name: []const u8, target: []const u8 },

    pub fn name(n: Node) []const u8 {
        return switch (n) {
            inline else => |v| v.name,
        };
    }

    pub fn before(_: void, x: Node, y: Node) bool {
        return std.mem.order(u8, x.name(), y.name()) == .lt;
    }
};

/// Whether this host lets an unprivileged process make a user namespace and write its maps, which the sandbox needs (a farm job does).
/// Asked in a forked child that makes the namespace and exits. Only a Linux build calls this (`Case.real` skips the test elsewhere), so the
/// Linux calls are not analysed for another system.
pub fn userNamespaces() bool {
    const linux = std.os.linux;
    const pid = linux.fork();
    if (pid == 0) {
        if (linux.E.init(linux.unshare(linux.CLONE.NEWUSER)) != .SUCCESS) linux.exit_group(1);
        const fd = linux.open("/proc/self/setgroups", .{ .ACCMODE = .WRONLY }, 0);
        if (linux.E.init(fd) != .SUCCESS) linux.exit_group(2);
        const wfd = std.math.cast(i32, fd) orelse linux.exit_group(4);
        if (linux.write(wfd, "deny", 4) != 4) linux.exit_group(3);
        linux.exit_group(0);
    }
    if (linux.E.init(pid) != .SUCCESS) return false;
    const child = std.math.cast(i32, pid) orelse return false;
    var status: u32 = 0;
    _ = linux.waitpid(child, &status, 0);
    return linux.W.IFEXITED(status) and linux.W.EXITSTATUS(status) == 0;
}

/// Skips the test, saying why, when this system is not Linux: the tests that make a fifo or a user namespace use Linux's calls, which the
/// beta stage's macOS build of these tests must not analyse.
pub fn linuxOnly(what: []const u8) !void {
    if (comptime builtin.os.tag != .linux) {
        std.debug.print("skipped: {s} needs Linux (this system's sandbox and calls differ) ", .{what});
        return error.SkipZigTest;
    }
}

/// A bridge over a store in a scratch directory of its own, and the runner a test replaces.
pub const Case = struct {
    arena: std.heap.ArenaAllocator,
    tmp: t.TmpDir,
    store_dir: std.fs.Dir,
    ds: graph.DirStore,
    bridge: Bridge,
    /// Where the bridge makes its run directories: the directory of the tmp dir that does not exist until a run makes it.
    scratch: []const u8,

    // The fake runner's script, read by `fake`.
    status: sb.spec.Status = .{ .exited = 0 },
    states: []const sb.spec.OutputState = &.{},
    make: ?*const fn (c: *Case, spec: sb.Spec, out: std.fs.Dir) anyerror!void = null,
    err: ?anyerror = null,
    calls: usize = 0,
    spec: ?sb.Spec = null,

    /// A case with the test's runner, in a scratch directory outside the checkout.
    pub fn create() !*Case {
        return in(try outside_scratch.tmpDir());
    }

    /// A case in `tmp`, which it owns: on an error it is removed.
    fn in(tmp: t.TmpDir) !*Case {
        var scratch = tmp;
        errdefer scratch.cleanup();
        const c = try t.allocator.create(Case);
        errdefer t.allocator.destroy(c);
        c.* = .{ .arena = std.heap.ArenaAllocator.init(t.allocator), .tmp = scratch, .store_dir = undefined, .ds = undefined, .bridge = undefined, .scratch = undefined };
        errdefer c.arena.deinit();
        try c.tmp.dir.makePath("store");
        c.store_dir = try c.tmp.dir.openDir("store", .{});
        errdefer c.store_dir.close();
        c.ds = graph.DirStore.init(t.allocator, c.store_dir);
        c.scratch = try c.tmp.dir.realpathAlloc(c.arena.allocator(), ".");
        c.scratch = try std.fs.path.join(c.arena.allocator(), &.{ c.scratch, "scratch" });
        c.bridge = .{ .store = c.ds.store(), .scratch = c.scratch, .project_root = root, .runner = fake };
        return c;
    }

    /// A case whose bridge runs the real sandbox, in `std.testing.tmpDir`, or the test is skipped.
    pub fn real() !*Case {
        try linuxOnly("running the real sandbox, whose test program is a static Linux binary");
        if (comptime builtin.os.tag == .linux) {
            if (!userNamespaces()) {
                std.debug.print("skipped: this host does not let an unprivileged process write the maps of a user namespace it makes, which " ++
                    "the sandbox needs (a farm job may) ", .{});
                return error.SkipZigTest;
            }
        }
        const c = try in(t.tmpDir(.{}));
        c.bridge.runner = sandbox_bridge.kernel;
        return c;
    }

    pub fn destroy(c: *Case) void {
        c.store_dir.close();
        c.tmp.cleanup();
        c.arena.deinit();
        t.allocator.destroy(c);
    }

    pub fn a(c: *Case) Allocator {
        return c.arena.allocator();
    }

    /// The runner of a test that does not run a sandbox: it makes the sandbox's directories (the
    /// outputs directory from `out_start` when the spec has one), lets `make` write the outputs, and says how
    /// the command ended and what the sandbox found at each output (`states`, missing for those it does not list).
    pub fn fake(b: *Bridge, al: Allocator, spec: sb.Spec) anyerror!sb.Result {
        const c: *Case = @alignCast(@fieldParentPtr("bridge", b));
        c.calls += 1;
        c.spec = spec;
        if (c.err) |e| return e;
        try std.fs.cwd().makeDir(spec.dir);
        const out_path = try std.fs.path.join(al, &.{ spec.dir, "out" });
        if (spec.out_start) |start| try std.fs.cwd().rename(start, out_path) else try std.fs.cwd().makeDir(out_path);
        var out = try std.fs.cwd().openDir(out_path, .{});
        defer out.close();
        if (c.make) |m| try m(c, spec, out);
        const states = try al.alloc(sb.spec.OutputState, spec.outputs.len);
        for (states, 0..) |*s, i| s.* = if (i < c.states.len) c.states[i] else .missing;
        return .{ .status = c.status, .stdout = try al.dupe(u8, "out"), .stderr = try al.dupe(u8, "err"), .outputs = states };
    }

    pub fn blob(c: *Case, bytes: []const u8) !executor.Blob {
        return records.put_blob(c.ds.store(), bytes);
    }

    pub fn fileIn(c: *Case, path: []const u8, mode: tstr.Mode, bytes: []const u8) !executor.Input {
        return .{ .path = path, .mode = mode, .what = .{ .file = try c.blob(bytes) } };
    }

    pub fn dirIn(path: []const u8, digest: executor.Digest) executor.Input {
        return .{ .path = path, .mode = 0o755, .what = .{ .directory = digest } };
    }

    /// Stores the folder record of `nodes` (their blobs too) with the permissions `mode`, and gives its digest.
    pub fn tree(c: *Case, mode: tstr.Mode, nodes: []const Node) !executor.Digest {
        const sorted = try c.a().dupe(Node, nodes);
        std.mem.sort(Node, sorted, {}, Node.before);
        const children = try c.a().alloc(tstr.Child, sorted.len);
        for (sorted, children) |n, *child| child.* = switch (n) {
            .file => |f| .{ .file = .{ .name = f.name, .mode = f.mode, .size = f.bytes.len, .sha256 = (try c.blob(f.bytes)).sha256 } },
            .dir => |d| .{ .dir = .{ .name = d.name, .digest = d.digest } },
            .link => |l| .{ .symlink = .{ .name = l.name, .target = l.target } },
        };
        var fault: tstr.Fault = .{};
        const bytes = try tstr.encode(c.a(), .{ .mode = mode, .children = children }, &fault);
        const digest = tstr.digestOf(bytes);
        const key = tstr.keyOf(digest);
        c.ds.store().put_create_only(&key, bytes) catch |e| if (e != error.Exists) return e;
        return digest;
    }

    pub fn request(c: *Case, argv: []const []const u8, inputs: []const executor.Input, outputs: []const Out) executor.Request {
        _ = c;
        return .{ .argv = argv, .env = &.{}, .inputs = inputs, .tools = &.{}, .outputs = outputs, .timeout_seconds = null };
    }

    /// The bytes of the program `act`, BUILDRULES_TEST_WORK/act.
    pub fn actBytes(c: *Case) ![]const u8 {
        const work = try std.process.getEnvVarOwned(c.a(), "BUILDRULES_TEST_WORK");
        return std.fs.cwd().readFileAlloc(c.a(), try std.fs.path.join(c.a(), &.{ work, "act" }), 1 << 26);
    }

    /// `act` as an input at `tools/act`.
    pub fn actIn(c: *Case) !executor.Input {
        return c.fileIn("tools/act", 0o755, try c.actBytes());
    }

    /// The command line `tools/act` with each of `list` a command of act, joined by `+`.
    pub fn commands(c: *Case, list: []const []const []const u8) ![]const []const u8 {
        var all: std.ArrayList([]const u8) = .empty;
        try all.append(c.a(), "tools/act");
        for (list, 0..) |cmd, i| {
            if (i > 0) try all.append(c.a(), "+");
            try all.appendSlice(c.a(), cmd);
        }
        return all.items;
    }

    /// Whether the scratch directory holds nothing: a run removed its own directory. A scratch directory that was never made holds nothing.
    pub fn expectScratchEmpty(c: *Case) !void {
        var d = std.fs.cwd().openDir(c.scratch, .{ .iterate = true }) catch |e| return if (e == error.FileNotFound) {} else e;
        defer d.close();
        var it = d.iterate();
        if (try it.next()) |left| {
            std.debug.print("the run left {s} in the scratch directory\n", .{left.name});
            return error.TestUnexpectedResult;
        }
    }

    /// The spec the fake runner was last given; the test fails, saying the runner was not called, when it never was.
    pub fn specOf(c: *Case) !sb.Spec {
        return c.spec orelse return fail("the sandbox runner was never called (calls: {d}, the bridge says `{s}`)", .{ c.calls, c.bridge.why() });
    }

    /// The only entry of the scratch directory, the run's directory a run left behind; the test fails when there is not exactly one.
    pub fn onlyRun(c: *Case) ![]const u8 {
        var d = std.fs.cwd().openDir(c.scratch, .{ .iterate = true }) catch |e| return fail("the scratch directory cannot be read: {s}", .{@errorName(e)});
        defer d.close();
        var it = d.iterate();
        var found: ?[]const u8 = null;
        while (try it.next()) |e| {
            if (found) |prev| return fail("the scratch directory holds more than one entry: {s} and {s}", .{ prev, e.name });
            found = try std.fs.path.join(c.a(), &.{ c.scratch, e.name });
        }
        return found orelse return fail("the scratch directory holds no run directory", .{});
    }

    /// Runs `req` through the bridge as the target job does: its sandbox.
    pub fn run(c: *Case, req: executor.Request) anyerror!executor.Finished {
        return c.bridge.sandbox().run(c.a(), req);
    }

    /// The run's error is `e` and says `message`; nothing was run, and nothing was written.
    pub fn expectRefused(c: *Case, e: anyerror, message: []const u8, req: executor.Request) !void {
        const calls = c.calls;
        try t.expectError(e, c.run(req));
        try t.expectEqualStrings(message, c.bridge.why());
        try t.expectEqual(calls, c.calls);
        try c.expectScratchEmpty();
        try t.expectError(error.FileNotFound, std.fs.cwd().access(c.scratch, .{}));
    }
};

/// Prints what a test found and fails it: a wrong result is a failed test, never a panic that ends the others.
pub fn fail(comptime fmt: []const u8, args: anytype) error{TestUnexpectedResult} {
    std.debug.print(fmt ++ "\n", args);
    return error.TestUnexpectedResult;
}

/// The entries of a produced directory; the test fails, saying what it was instead, when it is not one.
pub fn dirOf(got: executor.Produced) ![]const executor.Entry {
    return switch (got) {
        .directory => |d| d.entries,
        else => return fail("expected a produced directory, found {s}", .{@tagName(got)}),
    };
}

/// The text of a produced link; the test fails when it is not one.
pub fn linkOf(got: executor.Produced) ![]const u8 {
    return switch (got) {
        .symlink => |text| text,
        else => return fail("expected a produced link, found {s}", .{@tagName(got)}),
    };
}

pub fn entry(d: executor.Produced, name: []const u8) !executor.Produced {
    for (try dirOf(d)) |e| if (std.mem.eql(u8, e.name, name)) return e.node;
    return fail("no entry {s}", .{name});
}

pub fn expectMissing(got: executor.Produced) !void {
    if (got != .missing) return fail("expected a missing output, found {s}", .{@tagName(got)});
}

pub fn expectFile(want: []const u8, mode: tstr.Mode, got: executor.Produced) !void {
    switch (got) {
        .file => |f| {
            try t.expectEqualStrings(want, f.bytes);
            try t.expectEqual(mode, f.mode);
        },
        else => return fail("expected a produced file holding `{s}`, found {s}", .{ want, @tagName(got) }),
    }
}

/// The run gave `n` outputs, which a test indexes next; the test fails otherwise, with the status and the logs that say why.
pub fn expectOutputs(done: executor.Finished, n: usize) !void {
    if (done.outputs.len != n) return fail("expected {d} outputs, found {d} (status {any}, stdout `{s}`, stderr `{s}`)", .{ n, done.outputs.len, done.status, done.stdout, done.stderr });
}

/// The run ended as `want`; the test fails otherwise, printing the status and the logs of the command.
pub fn expectStatus(want: executor.Status, done: executor.Finished) !void {
    if (!std.meta.eql(want, done.status)) return fail("expected status {any}, found {any} (stdout `{s}`, stderr `{s}`)", .{ want, done.status, done.stdout, done.stderr });
}

// ---------------------------------------------------------------------------------------------------------------------------------
// What a fake run writes, and what a test of permissions needs.

pub fn writeOutputs(c: *Case, _: sb.Spec, out: std.fs.Dir) anyerror!void {
    _ = c;
    try out.writeFile(.{ .sub_path = "f", .data = "F" });
}

pub fn writeKinds(c: *Case, _: sb.Spec, out: std.fs.Dir) anyerror!void {
    _ = c;
    // `d`: a directory the sandbox judged `wrong_kind` for lack of a declaration; its entries are read by the bridge in the sandbox's terms.
    try out.makeDir("d");
    var d = try out.openDir("d", .{});
    defer d.close();
    try d.writeFile(.{ .sub_path = "ok", .data = "ok" });
    try d.symLink("ok", "stays", .{});
    try d.symLink("../out", "leaves", .{});
    try d.symLink("/etc/passwd", "absolute", .{});
    try d.makeDir("sub");
    try d.symLink("../ok", "sub/up", .{});
    try d.symLink("../../x", "sub/out", .{});
    if (comptime builtin.os.tag == .linux) {
        const made = std.os.linux.mknodat(d.fd, "fifo", std.os.linux.S.IFIFO | 0o600, 0);
        if (std.os.linux.E.init(made) != .SUCCESS) return fail("the fifo could not be made: {any}", .{std.os.linux.E.init(made)});
    }
    try out.symLink("d/ok", "lnk", .{});
    try out.symLink("../x", "esc", .{});
    try out.writeFile(.{ .sub_path = "plain", .data = "p" });
}

/// Skips the test, saying why, when the user is the superuser: the permission bits the test sets do not bind it.
pub fn notSuperuser() !void {
    if (std.posix.geteuid() == 0) {
        std.debug.print("skipped: the superuser is not held back by the permissions this test leaves on a directory ", .{});
        return error.SkipZigTest;
    }
}

pub fn chmodPath(path: []const u8, mode: std.posix.mode_t) !void {
    try std.posix.fchmodat(std.posix.AT.FDCWD, path, mode, 0);
}
