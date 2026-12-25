//! The tests of the sandbox bridge (sandbox_bridge.zig). Those that run a command run it in the real sandbox, as the farm's jobs and the
//! public CI's runner give it (`userNamespaces`: where the host refuses a user namespace the test is skipped, saying so): the static
//! program `act` (fixture/act.zig, copied to BUILDRULES_TEST_WORK by the BUCK file's `data`) is an input of the action and does what its
//! command line says. The others run the bridge's own code against a runner of their own (`Case.bridge.runner`), which makes the outputs a
//! command would and says how it ended, so each state the sandbox reports, each refusal and each failure of the store is driven here.

const std = @import("std");
const builtin = @import("builtin");
const t = std.testing;
const Allocator = std.mem.Allocator;
const sandbox_bridge = @import("sandbox_bridge.zig");
const testkit = @import("testkit.zig");
const Bridge = sandbox_bridge.Bridge;
const job = @import("job");
const executor = job.executor;
const sb = @import("sandbox");
const store_mod = @import("store");
const tstr = store_mod.tstr;
const records = store_mod.records;
const graph = @import("buck2_graph").graph;
const ObjectStore = graph.ObjectStore;

const Out = std.meta.Child(@FieldType(executor.Request, "outputs"));
const Pair = std.meta.Child(@FieldType(executor.Request, "env"));

const root = "/project";

fn file(path: []const u8) Out {
    return .{ .path = path, .type = .file, .content_based = false };
}

fn dir(path: []const u8) Out {
    return .{ .path = path, .type = .directory, .content_based = false };
}

fn either(path: []const u8) Out {
    return .{ .path = path, .type = .file_or_directory, .content_based = false };
}

/// What a test's tree records are made of.
const Node = union(enum) {
    file: struct { name: []const u8, mode: tstr.Mode = 0o644, bytes: []const u8 },
    dir: struct { name: []const u8, digest: executor.Digest },
    link: struct { name: []const u8, target: []const u8 },

    fn name(n: Node) []const u8 {
        return switch (n) {
            inline else => |v| v.name,
        };
    }

    fn before(_: void, x: Node, y: Node) bool {
        return std.mem.order(u8, x.name(), y.name()) == .lt;
    }
};

/// Whether this host lets an unprivileged process make a user namespace and write its maps, which the sandbox needs (a farm job does).
/// Asked in a forked child that makes the namespace and exits. Only a Linux build calls this (`Case.real` skips the test elsewhere), so the
/// Linux calls are not analysed for another system.
fn userNamespaces() bool {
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
fn linuxOnly(what: []const u8) !void {
    if (comptime builtin.os.tag != .linux) {
        std.debug.print("skipped: {s} needs Linux (this system's sandbox and calls differ) ", .{what});
        return error.SkipZigTest;
    }
}

/// A bridge over a store in a scratch directory of its own, and the runner a test replaces.
const Case = struct {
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

    fn create() !*Case {
        const c = try t.allocator.create(Case);
        errdefer t.allocator.destroy(c);
        c.* = .{ .arena = std.heap.ArenaAllocator.init(t.allocator), .tmp = t.tmpDir(.{}), .store_dir = undefined, .ds = undefined, .bridge = undefined, .scratch = undefined };
        errdefer c.tmp.cleanup();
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

    /// A case whose bridge runs the real sandbox, or the test is skipped.
    fn real() !*Case {
        try linuxOnly("running the real sandbox, whose test program is a static Linux binary");
        if (comptime builtin.os.tag == .linux) {
            if (!userNamespaces()) {
                std.debug.print("skipped: this host does not let an unprivileged process write the maps of a user namespace it makes, which " ++
                    "the sandbox needs (a farm job may) ", .{});
                return error.SkipZigTest;
            }
        }
        const c = try create();
        c.bridge.runner = sandbox_bridge.kernel;
        return c;
    }

    fn destroy(c: *Case) void {
        c.store_dir.close();
        c.tmp.cleanup();
        c.arena.deinit();
        t.allocator.destroy(c);
    }

    fn a(c: *Case) Allocator {
        return c.arena.allocator();
    }

    /// The runner of a test that does not run a sandbox: it makes the sandbox's directories, lets `make` write the outputs, and says how
    /// the command ended and what the sandbox found at each output (`states`, missing for those it does not list).
    fn fake(b: *Bridge, al: Allocator, spec: sb.Spec) anyerror!sb.Result {
        const c: *Case = @alignCast(@fieldParentPtr("bridge", b));
        c.calls += 1;
        c.spec = spec;
        if (c.err) |e| return e;
        try std.fs.cwd().makeDir(spec.dir);
        const out_path = try std.fs.path.join(al, &.{ spec.dir, "out" });
        try std.fs.cwd().makeDir(out_path);
        var out = try std.fs.cwd().openDir(out_path, .{});
        defer out.close();
        if (c.make) |m| try m(c, spec, out);
        const states = try al.alloc(sb.spec.OutputState, spec.outputs.len);
        for (states, 0..) |*s, i| s.* = if (i < c.states.len) c.states[i] else .missing;
        return .{ .status = c.status, .stdout = try al.dupe(u8, "out"), .stderr = try al.dupe(u8, "err"), .outputs = states };
    }

    fn blob(c: *Case, bytes: []const u8) !executor.Blob {
        return records.put_blob(c.ds.store(), bytes);
    }

    fn fileIn(c: *Case, path: []const u8, mode: tstr.Mode, bytes: []const u8) !executor.Input {
        return .{ .path = path, .mode = mode, .what = .{ .file = try c.blob(bytes) } };
    }

    fn dirIn(path: []const u8, digest: executor.Digest) executor.Input {
        return .{ .path = path, .mode = 0o755, .what = .{ .directory = digest } };
    }

    /// Stores the folder record of `nodes` (their blobs too) with the permissions `mode`, and gives its digest.
    fn tree(c: *Case, mode: tstr.Mode, nodes: []const Node) !executor.Digest {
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

    fn request(c: *Case, argv: []const []const u8, inputs: []const executor.Input, outputs: []const Out) executor.Request {
        _ = c;
        return .{ .argv = argv, .env = &.{}, .inputs = inputs, .tools = &.{}, .outputs = outputs, .timeout_seconds = null };
    }

    /// `act` as an input at `tools/act`: the bytes of BUILDRULES_TEST_WORK/act.
    fn actIn(c: *Case) !executor.Input {
        const work = try std.process.getEnvVarOwned(c.a(), "BUILDRULES_TEST_WORK");
        const bytes = try std.fs.cwd().readFileAlloc(c.a(), try std.fs.path.join(c.a(), &.{ work, "act" }), 1 << 26);
        return c.fileIn("tools/act", 0o755, bytes);
    }

    /// The command line `tools/act` with each of `list` a command of act, joined by `+`.
    fn commands(c: *Case, list: []const []const []const u8) ![]const []const u8 {
        var all: std.ArrayList([]const u8) = .empty;
        try all.append(c.a(), "tools/act");
        for (list, 0..) |cmd, i| {
            if (i > 0) try all.append(c.a(), "+");
            try all.appendSlice(c.a(), cmd);
        }
        return all.items;
    }

    /// Whether the scratch directory holds nothing: a run removed its own directory. A scratch directory that was never made holds nothing.
    fn expectScratchEmpty(c: *Case) !void {
        var d = std.fs.cwd().openDir(c.scratch, .{ .iterate = true }) catch |e| return if (e == error.FileNotFound) {} else e;
        defer d.close();
        var it = d.iterate();
        if (try it.next()) |left| {
            std.debug.print("the run left {s} in the scratch directory\n", .{left.name});
            return error.TestUnexpectedResult;
        }
    }

    /// The spec the fake runner was last given; the test fails, saying the runner was not called, when it never was.
    fn specOf(c: *Case) !sb.Spec {
        return c.spec orelse return fail("the sandbox runner was never called (calls: {d}, the bridge says `{s}`)", .{ c.calls, c.bridge.why() });
    }

    /// The only entry of the scratch directory, the run's directory a run left behind; the test fails when there is not exactly one.
    fn onlyRun(c: *Case) ![]const u8 {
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
    fn run(c: *Case, req: executor.Request) anyerror!executor.Finished {
        return c.bridge.sandbox().run(c.a(), req);
    }

    /// The run's error is `e` and says `message`; nothing was run, and nothing was written.
    fn expectRefused(c: *Case, e: anyerror, message: []const u8, req: executor.Request) !void {
        const calls = c.calls;
        try t.expectError(e, c.run(req));
        try t.expectEqualStrings(message, c.bridge.why());
        try t.expectEqual(calls, c.calls);
        try c.expectScratchEmpty();
        try t.expectError(error.FileNotFound, std.fs.cwd().access(c.scratch, .{}));
    }
};

/// Prints what a test found and fails it: a wrong result is a failed test, never a panic that ends the others.
fn fail(comptime fmt: []const u8, args: anytype) error{TestUnexpectedResult} {
    std.debug.print(fmt ++ "\n", args);
    return error.TestUnexpectedResult;
}

/// The entries of a produced directory; the test fails, saying what it was instead, when it is not one.
fn dirOf(got: executor.Produced) ![]const executor.Entry {
    return switch (got) {
        .directory => |d| d.entries,
        else => return fail("expected a produced directory, found {s}", .{@tagName(got)}),
    };
}

/// The text of a produced link; the test fails when it is not one.
fn linkOf(got: executor.Produced) ![]const u8 {
    return switch (got) {
        .symlink => |text| text,
        else => return fail("expected a produced link, found {s}", .{@tagName(got)}),
    };
}

fn entry(d: executor.Produced, name: []const u8) !executor.Produced {
    for (try dirOf(d)) |e| if (std.mem.eql(u8, e.name, name)) return e.node;
    return fail("no entry {s}", .{name});
}

fn expectMissing(got: executor.Produced) !void {
    if (got != .missing) return fail("expected a missing output, found {s}", .{@tagName(got)});
}

fn expectFile(want: []const u8, mode: tstr.Mode, got: executor.Produced) !void {
    switch (got) {
        .file => |f| {
            try t.expectEqualStrings(want, f.bytes);
            try t.expectEqual(mode, f.mode);
        },
        else => return fail("expected a produced file holding `{s}`, found {s}", .{ want, @tagName(got) }),
    }
}

/// The run gave `n` outputs, which a test indexes next; the test fails otherwise, with the status and the logs that say why.
fn expectOutputs(done: executor.Finished, n: usize) !void {
    if (done.outputs.len != n) return fail("expected {d} outputs, found {d} (status {any}, stdout `{s}`, stderr `{s}`)", .{ n, done.outputs.len, done.status, done.stdout, done.stderr });
}

/// The run ended as `want`; the test fails otherwise, printing the status and the logs of the command.
fn expectStatus(want: executor.Status, done: executor.Finished) !void {
    if (!std.meta.eql(want, done.status)) return fail("expected status {any}, found {any} (stdout `{s}`, stderr `{s}`)", .{ want, done.status, done.stdout, done.stderr });
}

// ---------------------------------------------------------------------------------------------------------------------------------
// The real sandbox.

test "sandbox bridge: a command reads a file, a directory and a link of its inputs and writes a file and a directory, which come back (defect: an input not laid out or an output not read)" {
    const c = try Case.real();
    defer c.destroy();
    const sub = try c.tree(0o755, &.{.{ .file = .{ .name = "c.txt", .bytes = "sea" } }});
    const data = try c.tree(0o755, &.{
        .{ .file = .{ .name = "b.txt", .bytes = "bee" } },
        .{ .link = .{ .name = "l", .target = "b.txt" } },
        .{ .dir = .{ .name = "sub", .digest = sub } },
    });
    const inputs = [_]executor.Input{ try c.actIn(), try c.fileIn("data/in.txt", 0o644, "hello\n"), Case.dirIn("data/dir", data) };
    const outputs = [_]Out{ file("out/dir/res.txt"), dir("out/dir/tree"), either("out/dir/either") };
    const argv = try c.commands(&.{
        &.{ "copy", "/project/data/in.txt", "/project/out/dir/res.txt" },
        &.{ "chmod", "/project/out/dir/res.txt", "600" },
        &.{ "mkdir", "/project/out/dir/tree" },
        &.{ "write", "/project/out/dir/tree/a.txt", "A" },
        &.{ "chmod", "/project/out/dir/tree/a.txt", "700" },
        &.{ "symlink", "a.txt", "/project/out/dir/tree/l" },
        &.{ "mkdir", "/project/out/dir/tree/sub" },
        &.{ "write", "/project/out/dir/tree/sub/b.txt", "B" },
        &.{ "copy", "/project/data/dir/l", "/project/out/dir/either" },
        &.{ "ls", "/project/data/dir" },
        &.{ "cat", "/project/data/dir/sub/c.txt" },
    });
    const done = try c.run(c.request(argv, &inputs, &outputs));
    try expectStatus(.{ .exited = 0 }, done);
    try t.expectEqualStrings("", done.stderr);
    try t.expectEqualStrings("b.txt\nl\nsub\nsea", done.stdout);
    try expectOutputs(done, 3);
    // The mode is the executable bit: a command's umask is not in the digest of what it wrote.
    try expectFile("hello\n", 0o644, done.outputs[0]);
    const tree = done.outputs[1];
    try t.expectEqual(@as(usize, 3), (try dirOf(tree)).len);
    try expectFile("A", 0o755, try entry(tree, "a.txt"));
    try t.expectEqualStrings("a.txt", try linkOf(try entry(tree, "l")));
    try expectFile("B", 0o644, try entry(try entry(tree, "sub"), "b.txt"));
    try expectFile("bee", 0o644, done.outputs[2]);
    try c.expectScratchEmpty();
}

test "sandbox bridge: a command that exits nonzero gives its status and logs and no output, and its run directory is removed (defect: outputs of a failed run kept, a run directory left behind)" {
    const c = try Case.real();
    defer c.destroy();
    const inputs = [_]executor.Input{try c.actIn()};
    const argv = try c.commands(&.{ &.{ "write", "/project/out/x", "X" }, &.{ "echo", "OUT", "ERR", "3" } });
    const done = try c.run(c.request(argv, &inputs, &.{file("out/x")}));
    try expectStatus(.{ .exited = 3 }, done);
    try t.expectEqualStrings("OUT", done.stdout);
    try t.expectEqualStrings("ERR", done.stderr);
    try expectOutputs(done, 1);
    try expectMissing(done.outputs[0]);
    try c.expectScratchEmpty();
}

test "sandbox bridge: a command ended by a signal gives the signal (defect: a signal read as an exit code)" {
    const c = try Case.real();
    defer c.destroy();
    const inputs = [_]executor.Input{try c.actIn()};
    const done = try c.run(c.request(try c.commands(&.{&.{"kill"}}), &inputs, &.{file("out/x")}));
    try expectStatus(.{ .signaled = 9 }, done);
    try c.expectScratchEmpty();
}

test "sandbox bridge: a run the sandbox ends as timed out gives that status, no output and the request's timeout as the spec's, in nanoseconds (defect: a timeout passed in seconds as nanoseconds, a timed out run read as an exit)" {
    const c = try Case.create();
    defer c.destroy();
    c.status = .timed_out;
    c.states = &.{.present};
    const tool = try c.fileIn("tools/act", 0o755, "bin");
    var req = c.request(&.{"tools/act"}, &.{tool}, &.{file("out/x")});
    const seconds: u32 = 7;
    req.timeout_seconds = seconds;
    const done = try c.run(req);
    try expectStatus(.timed_out, done);
    try expectOutputs(done, 1);
    try expectMissing(done.outputs[0]);
    const spec = try c.specOf();
    try t.expectEqual(@as(?u64, @as(u64, seconds) * std.time.ns_per_s), spec.timeout_ns);
    try c.expectScratchEmpty();
    // A timeout that is the largest the request can say does not overflow into a shorter one.
    req.timeout_seconds = std.math.maxInt(u32);
    _ = try c.run(req);
    try t.expectEqual(@as(?u64, @as(u64, std.math.maxInt(u32)) * std.time.ns_per_s), (try c.specOf()).timeout_ns);
}

test "sandbox bridge: HOME and TMPDIR of the request are dropped, the sandbox sets them, and the command starts in the project's root (defect: a request's HOME reaching the command)" {
    const c = try Case.real();
    defer c.destroy();
    const inputs = [_]executor.Input{try c.actIn()};
    var req = c.request(try c.commands(&.{ &.{"env"}, &.{"cwd"} }), &inputs, &.{file("out/dir/x")});
    req.env = &[_]Pair{ .{ .key = "HOME", .value = "/evil" }, .{ .key = "A", .value = "1" }, .{ .key = "TMPDIR", .value = "/evil" } };
    const done = try c.run(req);
    try expectStatus(.{ .exited = 0 }, done);
    try t.expectEqualStrings("A=1\nHOME=/project/out/dir/.home\nTMPDIR=/project/out/dir/.tmp\n/project\n", done.stdout);
}

test "sandbox bridge: an output declared either way that is a directory is read as a directory, and one declared a file or a directory that is the other is missing (defect: a directory output of no declared type refused)" {
    const c = try Case.real();
    defer c.destroy();
    const inputs = [_]executor.Input{try c.actIn()};
    const argv = try c.commands(&.{
        &.{ "mkdir", "/project/out/d" },
        &.{ "write", "/project/out/d/f", "F" },
        &.{ "mkdir", "/project/out/e" },
        &.{ "write", "/project/out/g", "G" },
        &.{ "symlink", "f", "/project/out/h" },
    });
    const outputs = [_]Out{ either("out/d"), file("out/e"), dir("out/g"), either("out/h") };
    const done = try c.run(c.request(argv, &inputs, &outputs));
    try expectStatus(.{ .exited = 0 }, done);
    try expectOutputs(done, 4);
    try expectFile("F", 0o644, try entry(done.outputs[0], "f"));
    try expectMissing(done.outputs[1]);
    try expectMissing(done.outputs[2]);
    // A link that stays in the outputs directory is the output of a declaration that allows one, its text.
    try t.expectEqualStrings("f", try linkOf(done.outputs[3]));
    try c.expectScratchEmpty();
}

// ---------------------------------------------------------------------------------------------------------------------------------
// The bridge's own code, over a runner of the test's.

fn inspectLayout(c: *Case, spec: sb.Spec, _: std.fs.Dir) anyerror!void {
    const cwd = std.fs.cwd();
    if (spec.inputs.len != 3) return fail("expected 3 inputs in the spec, found {d}", .{spec.inputs.len});
    // The executable bit, and the owner's read bit even of a file recorded unreadable.
    const exe = try cwd.statFile(spec.inputs[0].source);
    try t.expect(exe.mode & 0o100 != 0);
    try t.expectEqualStrings("bin", try cwd.readFileAlloc(c.a(), spec.inputs[0].source, 100));
    const plain = try cwd.statFile(spec.inputs[1].source);
    try t.expect(plain.mode & 0o111 == 0);
    try t.expect(plain.mode & 0o400 != 0);
    try t.expectEqualStrings("txt", try cwd.readFileAlloc(c.a(), spec.inputs[1].source, 100));
    // A directory is its record: files with their bytes, a link as a link, directories with the record's permissions and the owner's bits.
    const top = spec.inputs[2].source;
    try t.expectEqualStrings("x", try cwd.readFileAlloc(c.a(), try std.fs.path.join(c.a(), &.{ top, "x" }), 100));
    var buf: [64]u8 = undefined;
    try t.expectEqualStrings("x", try cwd.readLink(try std.fs.path.join(c.a(), &.{ top, "l" }), &buf));
    const nested = try cwd.statFile(try std.fs.path.join(c.a(), &.{ top, "n" }));
    try t.expectEqual(@as(std.fs.File.Mode, 0o755), nested.mode & 0o777);
    const top_stat = try cwd.statFile(top);
    try t.expectEqual(@as(std.fs.File.Mode, 0o700), top_stat.mode & 0o777);
    try t.expectEqualStrings("deep", try cwd.readFileAlloc(c.a(), try std.fs.path.join(c.a(), &.{ top, "n", "y" }), 100));
}

test "sandbox bridge: each input is laid out at its source with its bytes, links and permissions, and the spec names it below the project's root (defect: a file with no execute bit, a link made a copy, a read-only directory that cannot be removed)" {
    const c = try Case.create();
    defer c.destroy();
    const nested = try c.tree(0o555, &.{.{ .file = .{ .name = "y", .bytes = "deep" } }});
    const top = try c.tree(0o500, &.{
        .{ .file = .{ .name = "x", .bytes = "x" } },
        .{ .link = .{ .name = "l", .target = "x" } },
        .{ .dir = .{ .name = "n", .digest = nested } },
    });
    c.make = inspectLayout;
    const inputs = [_]executor.Input{
        try c.fileIn("tools/act", 0o755, "bin"),
        try c.fileIn("data/in.txt", 0o200, "txt"),
        Case.dirIn("data/dir", top),
    };
    const done = try c.run(c.request(&.{ "tools/act", "x" }, &inputs, &.{file("out/x")}));
    try expectStatus(.{ .exited = 0 }, done);
    try c.expectScratchEmpty();
    const spec = try c.specOf();
    try t.expectEqual(@as(usize, 3), spec.inputs.len);
    const run_dir = std.fs.path.dirname(spec.dir) orelse return fail("the sandbox directory `{s}` has no parent", .{spec.dir});
    try t.expectEqualStrings(c.scratch, std.fs.path.dirname(run_dir) orelse return fail("the run directory `{s}` has no parent", .{run_dir}));
    try t.expect(std.mem.startsWith(u8, std.fs.path.basename(run_dir), "run-"));
    try t.expectEqualStrings("sb", std.fs.path.basename(spec.dir));
    const want = [_]struct { []const u8, []const u8, sb.spec.InputKind }{
        .{ "/project/tools/act", "tools/act", .executable },
        .{ "/project/data/in.txt", "data/in.txt", .file },
        .{ "/project/data/dir", "data/dir", .directory },
    };
    for (want, spec.inputs) |w, in| {
        try t.expectEqualStrings(w[0], in.path);
        try t.expectEqualStrings(try std.fs.path.join(c.a(), &.{ run_dir, "in", w[1] }), in.source);
        try t.expectEqual(w[2], in.kind);
    }
}

test "sandbox bridge: the spec holds the command at an absolute path, the request's environment but HOME and TMPDIR, the outputs below the deepest common directory and the timeout (defect: a relative argv[0], a reserved variable passed on, outputs named from the project's root)" {
    const c = try Case.create();
    defer c.destroy();
    const tools = try c.tree(0o755, &.{});
    const inputs = [_]executor.Input{ try c.fileIn("tools/act", 0o755, "bin"), Case.dirIn("tools/dir", tools) };
    var req = c.request(&.{ "tools/dir/bin/cc", "-c", "x" }, &inputs, &.{ file("a/b/o1"), dir("a/b/c/o2") });
    req.env = &[_]Pair{ .{ .key = "A", .value = "1" }, .{ .key = "HOME", .value = "/h" }, .{ .key = "TMPDIR", .value = "/t" }, .{ .key = "B", .value = "" } };
    req.timeout_seconds = 5;
    _ = try c.run(req);
    const spec = try c.specOf();
    try t.expectEqual(@as(usize, 3), spec.argv.len);
    try t.expectEqualStrings("/project/tools/dir/bin/cc", spec.argv[0]);
    try t.expectEqualStrings("-c", spec.argv[1]);
    try t.expectEqualStrings("x", spec.argv[2]);
    try t.expectEqual(@as(usize, 2), spec.env.len);
    try t.expectEqualStrings("A", spec.env[0].name);
    try t.expectEqualStrings("1", spec.env[0].value);
    try t.expectEqualStrings("B", spec.env[1].name);
    try t.expectEqualStrings("", spec.env[1].value);
    try t.expectEqualStrings("/project/a/b", spec.out_path);
    try t.expectEqualStrings("/project", spec.cwd);
    try t.expectEqual(@as(?u64, 5 * std.time.ns_per_s), spec.timeout_ns);
    try t.expectEqual(@as(usize, 2), spec.outputs.len);
    try t.expectEqualStrings("o1", spec.outputs[0].path);
    try t.expectEqual(sb.spec.OutputKind.file, spec.outputs[0].kind);
    try t.expectEqualStrings("c/o2", spec.outputs[1].path);
    try t.expectEqual(sb.spec.OutputKind.directory, spec.outputs[1].kind);
    // With no timeout the sandbox has none, and an absolute command that is an input is accepted.
    req.timeout_seconds = null;
    req.argv = &.{"/project/tools/act"};
    _ = try c.run(req);
    const again = try c.specOf();
    try t.expectEqual(@as(?u64, null), again.timeout_ns);
    try t.expectEqual(@as(usize, 1), again.argv.len);
    try t.expectEqualStrings("/project/tools/act", again.argv[0]);
}

test "sandbox bridge: the output directory is the parent of one output and what the parents of several share (defect: an output directory above or below the outputs, which an input could then be in)" {
    const Probe = struct { paths: []const []const u8, want: []const u8 };
    const cases = [_]Probe{
        .{ .paths = &.{"a/b/o"}, .want = "a/b" },
        .{ .paths = &.{"o"}, .want = "" },
        .{ .paths = &.{ "a/b/x", "a/b/y" }, .want = "a/b" },
        .{ .paths = &.{ "a/b/x", "a/b/c/y" }, .want = "a/b" },
        .{ .paths = &.{ "a/b/c/y", "a/b/x" }, .want = "a/b" },
        .{ .paths = &.{ "a/bc/x", "a/b/y" }, .want = "a" },
        .{ .paths = &.{ "a/b/x", "z/y" }, .want = "" },
        .{ .paths = &.{ "x", "a/b/y" }, .want = "" },
    };
    for (cases) |k| {
        var outs: [4]Out = undefined;
        for (k.paths, 0..) |p, i| outs[i] = file(p);
        const req: executor.Request = .{ .argv = &.{}, .env = &.{}, .inputs = &.{}, .tools = &.{}, .outputs = outs[0..k.paths.len], .timeout_seconds = null };
        try t.expectEqualStrings(k.want, sandbox_bridge.outputDir(req));
    }
}

test "sandbox bridge: an input inside the outputs directory or holding it, or any input when an output is at the project's root, is refused naming it and the directory (defect: the sandbox's own refusal, which names neither, or an input hidden by the outputs directory)" {
    const c = try Case.create();
    defer c.destroy();
    const empty = try c.tree(0o755, &.{});
    const tool = try c.fileIn("tools/act", 0o755, "bin");
    const message = "the input `{s}` is inside the outputs directory `{s}` or holds it, and the sandbox mounts its inputs read-only apart from it: write the action's outputs to a directory of their own";
    const inside = [_]executor.Input{ tool, try c.fileIn("out/dir/in.txt", 0o644, "in") };
    try c.expectRefused(error.InputInOutputDir, try std.fmt.allocPrint(c.a(), message, .{ "out/dir/in.txt", "out/dir" }), c.request(&.{"tools/act"}, &inside, &.{file("out/dir/o")}));
    const holding = [_]executor.Input{ tool, Case.dirIn("out", empty) };
    try c.expectRefused(error.InputInOutputDir, try std.fmt.allocPrint(c.a(), message, .{ "out", "out/dir" }), c.request(&.{"tools/act"}, &holding, &.{file("out/dir/o")}));
    const same = [_]executor.Input{ tool, Case.dirIn("out/dir", empty) };
    try c.expectRefused(error.InputInOutputDir, try std.fmt.allocPrint(c.a(), message, .{ "out/dir", "out/dir" }), c.request(&.{"tools/act"}, &same, &.{file("out/dir/o")}));
    // An output at the project's root makes the root the outputs directory, which holds every input.
    try c.expectRefused(error.InputInOutputDir, try std.fmt.allocPrint(c.a(), message, .{ "tools/act", "." }), c.request(&.{"tools/act"}, &.{tool}, &.{file("o")}));
    // Beside it, and in a directory whose name only starts with its name, is not inside.
    c.states = &.{.missing};
    const beside = [_]executor.Input{ tool, try c.fileIn("out/dirs/in.txt", 0o644, "in"), try c.fileIn("out/dir.txt", 0o644, "in") };
    _ = try c.run(c.request(&.{"tools/act"}, &beside, &.{file("out/dir/o")}));
    try t.expectEqual(@as(usize, 1), c.calls);
}

test "sandbox bridge: an input that is a symbolic link is refused by name (defect: a link followed or mounted as if it were a file)" {
    const c = try Case.create();
    defer c.destroy();
    const link: executor.Input = .{ .path = "data/l", .mode = 0o777, .what = .{ .symlink = "x" } };
    try c.expectRefused(
        error.InputIsSymlink,
        "the input `data/l` is a symbolic link, and the sandbox mounts files and directories",
        c.request(&.{"tools/act"}, &.{ try c.fileIn("tools/act", 0o755, "bin"), link }, &.{file("out/o")}),
    );
}

test "sandbox bridge: a command that is not an input, nor below a directory input, is refused naming it (defect: a run that fails at exec in the sandbox with a status the person cannot read)" {
    const c = try Case.create();
    defer c.destroy();
    const tool = try c.fileIn("tools/act", 0o755, "bin");
    const inputs = [_]executor.Input{tool};
    const message = "the command `{s}` is not an input of the action, nor below a directory input";
    for ([_][]const u8{ "/bin/true", "/project/other", "tools/other", "/project", "/projects/tools/act", "tools/ac", "act" }) |argv0| {
        try c.expectRefused(error.ArgvNotInput, try std.fmt.allocPrint(c.a(), message, .{argv0}), c.request(&.{argv0}, &inputs, &.{file("out/o")}));
    }
    // A name too long for the message the bridge keeps is said so, and still refused.
    const long = try c.a().alloc(u8, 2000);
    @memset(long, 'x');
    try c.expectRefused(error.ArgvNotInput, "(the message is longer than the bridge keeps)", c.request(&.{long}, &inputs, &.{file("out/o")}));
}

test "sandbox bridge: an action with no command, no output or a path that is not below the project's root is refused (defect: an index past an empty list, a run with nowhere to write)" {
    const c = try Case.create();
    defer c.destroy();
    const tool = try c.fileIn("tools/act", 0o755, "bin");
    try c.expectRefused(error.NoCommand, "the action has no command", c.request(&.{}, &.{tool}, &.{file("out/o")}));
    try c.expectRefused(error.NoOutputs, "the action declares no output", c.request(&.{"tools/act"}, &.{tool}, &.{}));
    const up = try c.fileIn("../x", 0o644, "x");
    try c.expectRefused(error.InputPathBad, "the input `../x` is not a path below the project's root in its one spelling", c.request(&.{"tools/act"}, &.{ tool, up }, &.{file("out/o")}));
    const twice = try c.fileIn("a//b", 0o644, "x");
    try c.expectRefused(error.InputPathBad, "the input `a//b` is not a path below the project's root in its one spelling", c.request(&.{"tools/act"}, &.{ tool, twice }, &.{file("out/o")}));
}

test "sandbox bridge: a scratch directory or a project's root that is not absolute is refused (defect: run directories made below the working directory)" {
    const c = try Case.create();
    defer c.destroy();
    const tool = try c.fileIn("tools/act", 0o755, "bin");
    const req = c.request(&.{"tools/act"}, &.{tool}, &.{file("out/o")});
    c.bridge.scratch = "scratch";
    try t.expectError(error.ScratchNotAbsolute, c.run(req));
    try t.expectEqualStrings("the scratch directory `scratch` is not an absolute path", c.bridge.why());
    c.bridge.scratch = c.scratch;
    for ([_][]const u8{ "project", "/", "/project/", "/a/../b" }) |bad| {
        c.bridge.project_root = bad;
        try t.expectError(error.ProjectRootNotAbsolute, c.run(req));
        try t.expectEqualStrings(try std.fmt.allocPrint(c.a(), "the project's root `{s}` is not an absolute path in its one spelling", .{bad}), c.bridge.why());
    }
    try t.expectEqual(@as(usize, 0), c.calls);
}

test "sandbox bridge: what the sandbox's own check refuses is refused before anything is laid out, naming the input or the output (defect: a refusal after a toolchain was copied, or one that names nothing)" {
    const c = try Case.create();
    defer c.destroy();
    const tool = try c.fileIn("tools/act", 0o755, "bin");
    const empty = try c.tree(0o755, &.{});
    try c.expectRefused(
        error.SandboxRefused,
        "the sandbox refuses the action: input_overlaps_input (`data/x`)",
        c.request(&.{"tools/act"}, &.{ tool, Case.dirIn("data", empty), try c.fileIn("data/x", 0o644, "x") }, &.{file("out/o")}),
    );
    try c.expectRefused(
        error.SandboxRefused,
        "the sandbox refuses the action: output_path_reserved (`out/.home`)",
        c.request(&.{"tools/act"}, &.{tool}, &.{ file("out/o"), file("out/.home") }),
    );
}

test "sandbox bridge: a failure of the sandbox is given with what it says, and its run directory is removed (defect: a failure that names nothing, a directory left for the next run)" {
    const c = try Case.create();
    defer c.destroy();
    c.err = error.RunFailed;
    const tool = try c.fileIn("tools/act", 0o755, "bin");
    try t.expectError(error.RunFailed, c.run(c.request(&.{"tools/act"}, &.{tool}, &.{file("out/o")})));
    try t.expectEqual(@as(usize, 1), c.calls);
    try c.expectScratchEmpty();
    // The system's own sandbox names its call: a directory that exists is the first thing it refuses.
    const spec: sb.Spec = .{ .argv = &.{"/bin/x"}, .dir = c.scratch };
    try c.tmp.dir.makePath("scratch");
    try t.expectError(error.RunFailed, sandbox_bridge.kernel(&c.bridge, c.a(), spec));
    try t.expect(std.mem.startsWith(u8, c.bridge.why(), "the sandbox failed: RunFailed "));
}

fn writeOutputs(c: *Case, _: sb.Spec, out: std.fs.Dir) anyerror!void {
    _ = c;
    try out.writeFile(.{ .sub_path = "f", .data = "F" });
}

test "sandbox bridge: the outputs of a run are read for a state the sandbox calls present, and any other state is missing (defect: a link out of the outputs directory, a device or a missing file read as an output)" {
    const c = try Case.create();
    defer c.destroy();
    c.make = writeOutputs;
    const tool = try c.fileIn("tools/act", 0o755, "bin");
    const outputs = [_]Out{ file("out/f"), file("out/m"), file("out/w"), file("out/e"), file("out/s"), file("out/t") };
    c.states = &.{ .present, .missing, .wrong_kind, .escapes, .special, .too_deep };
    const done = try c.run(c.request(&.{"tools/act"}, &.{tool}, &outputs));
    try t.expectEqualStrings("out", done.stdout);
    try t.expectEqualStrings("err", done.stderr);
    try expectOutputs(done, 6);
    try expectFile("F", 0o644, done.outputs[0]);
    for (done.outputs[1..]) |o| try expectMissing(o);
    // A run that did not exit 0 reads none, whatever the states say, and its status is mapped as the sandbox's.
    c.states = &.{};
    c.status = .{ .signaled = 11 };
    try expectStatus(.{ .signaled = 11 }, try c.run(c.request(&.{"tools/act"}, &.{tool}, &outputs)));
    c.status = .timed_out;
    const late = try c.run(c.request(&.{"tools/act"}, &.{tool}, &outputs));
    try expectStatus(.timed_out, late);
    try expectOutputs(late, 6);
    for (late.outputs) |o| try expectMissing(o);
}

fn writeKinds(c: *Case, _: sb.Spec, out: std.fs.Dir) anyerror!void {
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

test "sandbox bridge: an output the sandbox judged for another kind is read by what it is, a link that leaves it, a fifo or a name too deep an entry that is missing (defect: a link out of an output followed or stored, a fifo opened and waited on)" {
    try linuxOnly("making a fifo for the output to hold");
    const c = try Case.create();
    defer c.destroy();
    c.make = writeKinds;
    const tool = try c.fileIn("tools/act", 0o755, "bin");
    const outputs = [_]Out{ either("out/d"), either("out/lnk"), either("out/esc"), either("out/plain") };
    c.states = &.{ .wrong_kind, .wrong_kind, .wrong_kind, .wrong_kind };
    const done = try c.run(c.request(&.{"tools/act"}, &.{tool}, &outputs));
    try expectOutputs(done, 4);
    const d = done.outputs[0];
    try t.expectEqual(@as(usize, 6), (try dirOf(d)).len);
    try expectFile("ok", 0o644, try entry(d, "ok"));
    try t.expectEqualStrings("ok", try linkOf(try entry(d, "stays")));
    try expectMissing(try entry(d, "leaves"));
    try expectMissing(try entry(d, "absolute"));
    try expectMissing(try entry(d, "fifo"));
    const sub = try entry(d, "sub");
    try t.expectEqualStrings("../ok", try linkOf(try entry(sub, "up")));
    try expectMissing(try entry(sub, "out"));
    // A link at the output's own path is its text when it stays in the outputs directory, and missing when it leaves.
    try t.expectEqualStrings("d/ok", try linkOf(done.outputs[1]));
    try expectMissing(done.outputs[2]);
    // A file the sandbox found wrong for a kind it was not told is read as it is.
    try expectFile("p", 0o644, done.outputs[3]);
    // Declared a file or a directory, the same state is not read.
    const exact = [_]Out{ file("out/d"), dir("out/plain") };
    c.states = &.{ .wrong_kind, .wrong_kind };
    const wrong = try c.run(c.request(&.{"tools/act"}, &.{tool}, &exact));
    try expectOutputs(wrong, 2);
    for (wrong.outputs) |o| try expectMissing(o);
}

fn writeDeep(c: *Case, _: sb.Spec, out: std.fs.Dir) anyerror!void {
    _ = c;
    var path: std.ArrayList(u8) = .empty;
    defer path.deinit(t.allocator);
    try path.appendSlice(t.allocator, "d");
    for (0..sb.outputs.max_depth + 3) |_| try path.appendSlice(t.allocator, "/d");
    try out.makePath(path.items);
}

test "sandbox bridge: a directory output nested deeper than the sandbox walks is cut where it is too deep, not followed to the bottom (defect: a stack of a recursion that no depth bounds)" {
    const c = try Case.create();
    defer c.destroy();
    c.make = writeDeep;
    const tool = try c.fileIn("tools/act", 0o755, "bin");
    c.states = &.{.wrong_kind};
    const done = try c.run(c.request(&.{"tools/act"}, &.{tool}, &.{either("out/d")}));
    try expectOutputs(done, 1);
    var levels: usize = 0;
    var at = done.outputs[0];
    while (at == .directory and at.directory.entries.len == 1) : (levels += 1) at = at.directory.entries[0].node;
    try t.expect(at == .missing);
    try t.expectEqual(sb.outputs.max_depth + 1, levels);
}

fn writeLocked(c: *Case, _: sb.Spec, out: std.fs.Dir) anyerror!void {
    _ = c;
    try out.makePath("ro/inner");
    try out.writeFile(.{ .sub_path = "ro/inner/f", .data = "f" });
    try out.makeDir("shut");
    try out.writeFile(.{ .sub_path = "shut/f", .data = "f" });
    try out.symLink("shut", "ro/link", .{});
    var inner = try out.openDir("ro/inner", .{ .iterate = true });
    defer inner.close();
    try inner.chmod(0o500);
    var ro = try out.openDir("ro", .{ .iterate = true });
    defer ro.close();
    try ro.chmod(0o500);
    var shut = try out.openDir("shut", .{ .iterate = true });
    defer shut.close();
    try shut.chmod(0o000);
}

test "sandbox bridge: a run directory is removed although the command left directories it cannot be removed from (defect: a read-only tree copied by a command left in the scratch directory for good)" {
    const c = try Case.create();
    defer c.destroy();
    c.make = writeLocked;
    const tool = try c.fileIn("tools/act", 0o755, "bin");
    _ = try c.run(c.request(&.{"tools/act"}, &.{tool}, &.{file("out/f")}));
    try c.expectScratchEmpty();
}

/// Skips the test, saying why, when the user is the superuser: the permission bits the test sets do not bind it.
fn notSuperuser() !void {
    if (std.posix.geteuid() == 0) {
        std.debug.print("skipped: the superuser is not held back by the permissions this test leaves on a directory ", .{});
        return error.SkipZigTest;
    }
}

fn chmodPath(path: []const u8, mode: std.posix.mode_t) !void {
    try std.posix.fchmodat(std.posix.AT.FDCWD, path, mode, 0);
}

test "sandbox bridge: removing a run whose sandbox directory has no out directory, or a path too long to name its out directory, still removes the run directory (defect: a run directory left behind when the unlock step cannot start)" {
    const c = try Case.create();
    defer c.destroy();
    try c.tmp.dir.makePath("scratch/run-a/sb");
    try c.tmp.dir.writeFile(.{ .sub_path = "scratch/run-a/f", .data = "f" });
    sandbox_bridge.removeRun(try std.fs.path.join(c.a(), &.{ c.scratch, "run-a" }), try std.fs.path.join(c.a(), &.{ c.scratch, "run-a", "sb" }), 4096);
    try c.expectScratchEmpty();
    try c.tmp.dir.makePath("scratch/run-b/sb/out");
    try c.tmp.dir.writeFile(.{ .sub_path = "scratch/run-b/sb/out/f", .data = "f" });
    const long = try c.a().alloc(u8, std.fs.max_path_bytes + 16);
    @memset(long, 'x');
    sandbox_bridge.removeRun(try std.fs.path.join(c.a(), &.{ c.scratch, "run-b" }), long, 4096);
    try c.expectScratchEmpty();
}

test "sandbox bridge: a directory the owner cannot make usable is left, and the run directory goes once it can be (defect: a failed permission change ending the removal of the other directories, or removing what it could not enter)" {
    try notSuperuser();
    const c = try Case.create();
    defer c.destroy();
    try c.tmp.dir.makePath("scratch/run-c/sb/out/c");
    try c.tmp.dir.writeFile(.{ .sub_path = "scratch/run-c/sb/out/c/f", .data = "f" });
    const run_dir = try std.fs.path.join(c.a(), &.{ c.scratch, "run-c" });
    const sandbox_dir = try std.fs.path.join(c.a(), &.{ run_dir, "sb" });
    const out_dir = try std.fs.path.join(c.a(), &.{ sandbox_dir, "out" });
    // The outputs directory can be read but not searched, so the permissions of the directory in it cannot be changed.
    try chmodPath(out_dir, 0o400);
    sandbox_bridge.removeRun(run_dir, sandbox_dir, 4096);
    try t.expectEqualStrings(run_dir, try c.onlyRun());
    try chmodPath(out_dir, 0o700);
    sandbox_bridge.removeRun(run_dir, sandbox_dir, 4096);
    try c.expectScratchEmpty();
}

fn writeNested(c: *Case, _: sb.Spec, out: std.fs.Dir) anyerror!void {
    _ = c;
    try out.makePath("a/b/c/locked");
    try out.writeFile(.{ .sub_path = "a/b/c/locked/f", .data = "f" });
    var locked = try out.openDir("a/b/c/locked", .{ .iterate = true });
    defer locked.close();
    try locked.chmod(0o500);
}

test "sandbox bridge: the removal of a run makes usable the directories down to its depth bound and no further (defect: a bound off by one level, a walk with no bound)" {
    try notSuperuser();
    const c = try Case.create();
    defer c.destroy();
    c.make = writeNested;
    const tool = try c.fileIn("tools/act", 0o755, "bin");
    const req = c.request(&.{"tools/act"}, &.{tool}, &.{file("out/f")});
    // The locked directory is an entry of the directory the walk reaches at depth 3 (out is 0, then a, b, c): bound 2 stops before it.
    c.bridge.max_unlock_depth = 2;
    _ = try c.run(req);
    const left = try c.onlyRun();
    try chmodPath(try std.fs.path.join(c.a(), &.{ left, "sb/out/a/b/c/locked" }), 0o700);
    try std.fs.cwd().deleteTree(left);
    try c.expectScratchEmpty();
    // Bound 3 reaches it.
    c.bridge.max_unlock_depth = 3;
    _ = try c.run(req);
    try c.expectScratchEmpty();
}

test "sandbox bridge: an input the store lacks, a folder record that is not the digest's and one nested too deep are refused naming the input, and the run directory is removed (defect: a half-laid-out input run, a record trusted over its digest)" {
    const c = try Case.create();
    defer c.destroy();
    const tool = try c.fileIn("tools/act", 0o755, "bin");
    const absent = executor.Blob{ .size = 3, .sha256 = tstr.digestOf("not stored") };
    const lacking: executor.Input = .{ .path = "data/x", .mode = 0o644, .what = .{ .file = absent } };
    var req = c.request(&.{"tools/act"}, &.{ tool, lacking }, &.{file("out/o")});
    try t.expectError(error.InputMissing, c.run(req));
    try t.expectEqualStrings("the store holds no object of the input `data/x`", c.bridge.why());
    try c.expectScratchEmpty();
    try t.expectEqual(@as(usize, 0), c.calls);

    const nowhere = Case.dirIn("data/dir", tstr.digestOf("not a record"));
    req = c.request(&.{"tools/act"}, &.{ tool, nowhere }, &.{file("out/o")});
    try t.expectError(error.InputMissing, c.run(req));
    try t.expectEqualStrings("the store holds no object of the input `data/dir`", c.bridge.why());

    // A record stored under the key of another's digest: the digest says what the bytes must be.
    const other = try c.tree(0o755, &.{.{ .file = .{ .name = "g", .bytes = "g" } }});
    const swapped = tstr.digestOf("swapped");
    const key = tstr.keyOf(swapped);
    const other_key = tstr.keyOf(other);
    const other_bytes = try c.ds.store().get(c.a(), &other_key);
    try c.ds.store().put_create_only(&key, other_bytes);
    req = c.request(&.{"tools/act"}, &.{ tool, Case.dirIn("data/dir", swapped) }, &.{file("out/o")});
    try t.expectError(error.TreeWrongDigest, c.run(req));
    try t.expectEqualStrings("the store's folder record of the input `data/dir` is not the one its digest names", c.bridge.why());

    // A chain of records one directory in the next, deeper than the bridge lays out.
    var digest = try c.tree(0o755, &.{});
    for (0..sandbox_bridge.max_input_depth + 2) |_| digest = try c.tree(0o755, &.{.{ .dir = .{ .name = "d", .digest = digest } }});
    req = c.request(&.{"tools/act"}, &.{ tool, Case.dirIn("data/deep", digest) }, &.{file("out/o")});
    try t.expectError(error.InputTooDeep, c.run(req));
    try t.expectEqualStrings("the input `data/deep` holds directories nested deeper than 128", c.bridge.why());
    try c.expectScratchEmpty();

    // A blob whose bytes are not its digest's is the store's error, given unchanged.
    const bad = try c.blob("bad bytes");
    const key_bad = std.fmt.bytesToHex(bad.sha256, .lower);
    const object = try std.fmt.allocPrint(c.a(), "cas/l/{s}", .{key_bad});
    try c.store_dir.writeFile(.{ .sub_path = object, .data = "other bytes" });
    const wrong: executor.Input = .{ .path = "data/bad", .mode = 0o644, .what = .{ .file = bad } };
    try t.expectError(error.BlobWrongDigest, c.run(c.request(&.{"tools/act"}, &.{ tool, wrong }, &.{file("out/o")})));
    try c.expectScratchEmpty();
}

/// A store that fails its `fail_at`th read, for the sweep of the reads of a run.
const Flaky = struct {
    inner: ObjectStore,
    fail_at: usize,
    reads: usize = 0,

    fn store(f: *Flaky) ObjectStore {
        return .{ .ctx = f, .vtable = &vtable };
    }

    const vtable = ObjectStore.VTable{ .get = get, .get_range = getRange, .put_create_only = putCreateOnly, .put_replace = putReplace };

    fn of(ctx: *anyopaque) *Flaky {
        return @ptrCast(@alignCast(ctx));
    }

    fn get(ctx: *anyopaque, gpa: Allocator, key: []const u8) anyerror![]u8 {
        const f = of(ctx);
        f.reads += 1;
        if (f.reads - 1 == f.fail_at) return error.StoreDown;
        return f.inner.get(gpa, key);
    }

    fn getRange(ctx: *anyopaque, key: []const u8, offset: u64, out: []u8) anyerror!void {
        return of(ctx).inner.get_range(key, offset, out);
    }

    fn putCreateOnly(ctx: *anyopaque, key: []const u8, bytes: []const u8) anyerror!void {
        return of(ctx).inner.put_create_only(key, bytes);
    }

    fn putReplace(ctx: *anyopaque, key: []const u8, bytes: []const u8, if_match: graph.object_store.Tag) anyerror!void {
        return of(ctx).inner.put_replace(key, bytes, if_match);
    }
};

/// A case whose request holds a file, a directory with a nested one, and an output: the reads and allocations a run makes.
fn sweepCase(c: *Case) !executor.Request {
    const nested = try c.tree(0o755, &.{.{ .file = .{ .name = "y", .bytes = "deep" } }});
    const top = try c.tree(0o755, &.{ .{ .file = .{ .name = "x", .bytes = "x" } }, .{ .link = .{ .name = "l", .target = "x" } }, .{ .dir = .{ .name = "n", .digest = nested } } });
    const inputs = try c.a().dupe(executor.Input, &.{ try c.fileIn("tools/act", 0o755, "bin"), Case.dirIn("data/dir", top) });
    c.make = writeKinds;
    c.states = &.{ .present, .wrong_kind };
    return c.request(&.{"tools/act"}, inputs, try c.a().dupe(Out, &.{ file("out/plain"), either("out/d") }));
}

test "sandbox bridge: a read of the store that fails fails the run with that error, whichever read it is, and leaves no run directory (defect: a half-laid-out input run, a directory left behind)" {
    const c = try Case.create();
    defer c.destroy();
    const req = try sweepCase(c);
    var flaky: Flaky = .{ .inner = c.ds.store(), .fail_at = 0 };
    c.bridge.store = flaky.store();
    var failed: usize = 0;
    while (true) : (flaky.fail_at += 1) {
        flaky.reads = 0;
        if (c.run(req)) |_| break else |e| try t.expectEqual(error.StoreDown, e);
        failed += 1;
        try c.expectScratchEmpty();
        testkit.saturateCounters();
    }
    // The reads of the run: the tool's blob, the top record, the nested record and the two files' blobs.
    try t.expectEqual(@as(usize, 5), failed);
    try c.expectScratchEmpty();
}

test "sandbox bridge: an allocation that fails fails the run with out of memory, whichever it is, and leaves no run directory (defect: a run that goes on with what it could not make, a directory left behind)" {
    const c = try Case.create();
    defer c.destroy();
    const req = try sweepCase(c);
    var k: usize = 0;
    while (true) : (k += 1) {
        var failing = t.FailingAllocator.init(t.allocator, .{ .fail_index = k });
        var arena = std.heap.ArenaAllocator.init(failing.allocator());
        defer arena.deinit();
        c.bridge.gpa = failing.allocator();
        if (c.bridge.sandbox().run(arena.allocator(), req)) |_| break else |e| try t.expectEqual(error.OutOfMemory, e);
        try c.expectScratchEmpty();
        testkit.saturateCounters();
    }
    try t.expect(k > 10);
    try c.expectScratchEmpty();
}

// ---------------------------------------------------------------------------------------------------------------------------------
// The failures of the file system, and the states a run is read in without the real sandbox.

fn lockPath(out: std.fs.Dir, name: []const u8, mode: std.posix.mode_t) !void {
    try std.posix.fchmodat(out.fd, name, mode, 0);
}

fn writeModes(c: *Case, _: sb.Spec, out: std.fs.Dir) anyerror!void {
    _ = c;
    try out.writeFile(.{ .sub_path = "x", .data = "run" });
    try lockPath(out, "x", 0o755);
    try out.writeFile(.{ .sub_path = "p", .data = "plain" });
    try lockPath(out, "p", 0o640);
    try out.makeDir("t");
    try out.writeFile(.{ .sub_path = "t/a", .data = "A" });
    try out.symLink("x", "ln", .{});
}

test "sandbox bridge: an output the sandbox found present is read as it is, the mode of a file reduced to its executable bit (defect: a mode left as the umask made it, a present directory or link not read)" {
    const c = try Case.create();
    defer c.destroy();
    c.make = writeModes;
    const tool = try c.fileIn("tools/act", 0o755, "bin");
    const outputs = [_]Out{ file("out/x"), file("out/p"), dir("out/t"), either("out/ln") };
    c.states = &.{ .present, .present, .present, .present };
    const done = try c.run(c.request(&.{"tools/act"}, &.{tool}, &outputs));
    try expectStatus(.{ .exited = 0 }, done);
    try expectOutputs(done, 4);
    try expectFile("run", 0o755, done.outputs[0]);
    try expectFile("plain", 0o644, done.outputs[1]);
    try t.expectEqual(@as(usize, 1), (try dirOf(done.outputs[2])).len);
    try expectFile("A", 0o644, try entry(done.outputs[2], "a"));
    try t.expectEqualStrings("x", try linkOf(done.outputs[3]));
    try c.expectScratchEmpty();
}

test "sandbox bridge: a command that exits nonzero gives its status and logs and no output although the sandbox found them present (defect: outputs of a failed run read)" {
    const c = try Case.create();
    defer c.destroy();
    c.make = writeOutputs;
    c.status = .{ .exited = 3 };
    c.states = &.{.present};
    const tool = try c.fileIn("tools/act", 0o755, "bin");
    const done = try c.run(c.request(&.{"tools/act"}, &.{tool}, &.{file("out/f")}));
    try expectStatus(.{ .exited = 3 }, done);
    try t.expectEqualStrings("out", done.stdout);
    try t.expectEqualStrings("err", done.stderr);
    try expectOutputs(done, 1);
    try expectMissing(done.outputs[0]);
    try c.expectScratchEmpty();
}

test "sandbox bridge: an action whose environment or command line the sandbox's check refuses is refused with the reason and no name (defect: a refusal that indexes an input or an output it is not about)" {
    const c = try Case.create();
    defer c.destroy();
    const tool = try c.fileIn("tools/act", 0o755, "bin");
    var req = c.request(&.{"tools/act"}, &.{tool}, &.{file("out/o")});
    req.env = &[_]Pair{ .{ .key = "A", .value = "1" }, .{ .key = "A", .value = "2" } };
    try c.expectRefused(error.SandboxRefused, "the sandbox refuses the action: env_repeated (``)", req);
    req.env = &.{};
    req.argv = &.{ "tools/act", "a\x00b" };
    try c.expectRefused(error.SandboxRefused, "the sandbox refuses the action: nul_in_argv (``)", req);
}

test "sandbox bridge: a scratch directory that cannot be made, or one a run directory cannot be made in, fails the run with the file system's error and runs nothing (defect: a run that goes on with no directory)" {
    const c = try Case.create();
    defer c.destroy();
    const tool = try c.fileIn("tools/act", 0o755, "bin");
    const req = c.request(&.{"tools/act"}, &.{tool}, &.{file("out/o")});
    try c.tmp.dir.writeFile(.{ .sub_path = "blocker", .data = "a file" });
    const parent = std.fs.path.dirname(c.scratch) orelse return fail("the scratch directory `{s}` has no parent", .{c.scratch});
    c.bridge.scratch = try std.fs.path.join(c.a(), &.{ parent, "blocker", "scratch" });
    try t.expectError(error.NotDir, c.run(req));
    try t.expectEqual(@as(usize, 0), c.calls);
    // A scratch directory the owner cannot write in: the run directory is the next thing made.
    try notSuperuser();
    c.bridge.scratch = c.scratch;
    try c.tmp.dir.makePath("scratch");
    try chmodPath(c.scratch, 0o500);
    defer chmodPath(c.scratch, 0o700) catch {};
    try t.expectError(error.AccessDenied, c.run(req));
    try t.expectEqual(@as(usize, 0), c.calls);
    try chmodPath(c.scratch, 0o700);
    try c.expectScratchEmpty();
}

test "sandbox bridge: a record in the store that is its digest's but is not a folder record is refused with the parser's error, and the run directory is removed (defect: a record trusted for being the digest's)" {
    const c = try Case.create();
    defer c.destroy();
    const tool = try c.fileIn("tools/act", 0o755, "bin");
    const garbage = "not a folder record at all";
    const digest = tstr.digestOf(garbage);
    const key = tstr.keyOf(digest);
    try c.ds.store().put_create_only(&key, garbage);
    const req = c.request(&.{"tools/act"}, &.{ tool, Case.dirIn("data/dir", digest) }, &.{file("out/o")});
    try t.expectError(error.BadMagic, c.run(req));
    try t.expectEqual(@as(usize, 0), c.calls);
    try c.expectScratchEmpty();
}

fn removeOutDir(c: *Case, spec: sb.Spec, _: std.fs.Dir) anyerror!void {
    try std.fs.cwd().deleteTree(try std.fs.path.join(c.a(), &.{ spec.dir, "out" }));
}

fn writeUnreadable(c: *Case, _: sb.Spec, out: std.fs.Dir) anyerror!void {
    _ = c;
    try out.writeFile(.{ .sub_path = "nofile", .data = "x" });
    try lockPath(out, "nofile", 0);
    try out.makeDir("nodir");
    try lockPath(out, "nodir", 0);
    try out.makeDir("half");
    try out.writeFile(.{ .sub_path = "half/bad", .data = "x" });
    try lockPath(out, "half/bad", 0);
}

test "sandbox bridge: an output that cannot be read fails the run with the file system's error, whichever part of it, and the run directory is removed (defect: an unreadable output given as an empty one, a directory left behind)" {
    try notSuperuser();
    const c = try Case.create();
    defer c.destroy();
    const tool = try c.fileIn("tools/act", 0o755, "bin");
    c.states = &.{.present};
    // The command exited 0 and the sandbox found the output present, but it is not there to look at.
    try t.expectError(error.FileNotFound, c.run(c.request(&.{"tools/act"}, &.{tool}, &.{file("out/absent")})));
    try c.expectScratchEmpty();
    // The outputs directory itself is gone.
    c.make = removeOutDir;
    try t.expectError(error.FileNotFound, c.run(c.request(&.{"tools/act"}, &.{tool}, &.{file("out/f")})));
    try c.expectScratchEmpty();
    // A file nobody can read, a directory nobody can open, and a directory holding such a file.
    c.make = writeUnreadable;
    const unreadable = [_]Out{ file("out/nofile"), dir("out/nodir"), dir("out/half") };
    for (unreadable) |o| {
        try t.expectError(error.AccessDenied, c.run(c.request(&.{"tools/act"}, &.{tool}, &.{o})));
        try c.expectScratchEmpty();
    }
}
