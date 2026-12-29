//! The isolation tests of macos.zig on macOS itself: the tests of isolation_test.zig, with the differences macOS makes, and two of its
//! own (another user's directory under /Users, a mach lookup). Each runs `escape_macos` (fixture/escape.zig built for macOS, at the absolute path
//! in SANDBOX_ESCAPE) inside the sandbox, has it try one thing an action must not be able to do, and holds what it printed to what the
//! sandbox must give. Each test works in a directory of its own below TMPDIR.
//!
//! Where they run. macOS lets no process under a Seatbelt profile apply another, and a farm Mac runs each job under one: there the
//! sandbox cannot run at all (the last test shows how it fails), so each test that runs it is skipped, saying why. They run on a Mac
//! whose test process is under no profile.
//!
//! The differences from isolation_test.zig, each for a reason of macOS's:
//! - The command names its inputs relative to its working directory, `<root>`: a sandbox path is a path of the machine there.
//! - A path the profile refuses is EPERM, where Linux has nothing at the path (ENOENT) or a read-only file system (EROFS).
//! - The root holds no /dev: the profile lets the command reach the machine's /dev/null, /dev/zero, /dev/random and /dev/urandom.
//! - HOME and TMPDIR are the machine's paths of `<dir>/out/.home` and `<dir>/out/.tmp`.
//! - No network test of the interfaces: the profile denies the network, and the interfaces are the machine's.
//! - No capability test: macOS has none; in its place the command cannot apply a profile of its own.
//! - The address-space limit is refused (`Unsupported`): macOS does not enforce RLIMIT_AS.
//!
//! What they do not show: these are the escapes a test can make. They lower the risk that an action reads or writes what it did not
//! declare; they do not prove there is no other way out.

const std = @import("std");
const sandbox = @import("macos.zig");
const spec = @import("spec.zig");
const sys = @import("os.zig");
const m = sys.mac;
const t = std.testing;
const os = sys.darwin;

/// SIGXFSZ on macOS.
const sigxfsz = 25;

fn sandboxed() bool {
    return m.sandboxed(os, @intCast(m.getpid(os))) == 1;
}

const Case = struct {
    arena: std.heap.ArenaAllocator,
    /// The test's own directory, its real path.
    dir: []const u8,
    /// The escape program.
    escape: []const u8,

    fn init(name: []const u8) !Case {
        if (sandboxed()) {
            std.debug.print("skipped: this test process runs under a Seatbelt profile already (a farm Mac's job does), and macOS lets " ++
                "no process under a profile apply another, which the sandbox does ", .{});
            return error.SkipZigTest;
        }
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        errdefer arena.deinit();
        const a = arena.allocator();
        const tmp = try std.process.getEnvVarOwned(a, "TMPDIR");
        const made = try std.fs.path.join(a, &.{ tmp, "macos_isolation", name });
        // A directory left by an earlier run of the tests is removed: the run's directory must not exist yet.
        try std.fs.cwd().deleteTree(made);
        try std.fs.cwd().makePath(made);
        const dir = try std.fs.cwd().realpathAlloc(a, made);
        const escape = try std.process.getEnvVarOwned(a, "SANDBOX_ESCAPE");
        return .{ .arena = arena, .dir = dir, .escape = escape };
    }

    fn deinit(c: *Case) void {
        c.arena.deinit();
    }

    fn path(c: *Case, name: []const u8) ![]const u8 {
        return std.fs.path.join(c.arena.allocator(), &.{ c.dir, name });
    }

    fn write(c: *Case, name: []const u8, data: []const u8) !void {
        try std.fs.cwd().writeFile(.{ .sub_path = try c.path(name), .data = data });
    }

    fn read(c: *Case, name: []const u8) ![]const u8 {
        return std.fs.cwd().readFileAlloc(c.arena.allocator(), try c.path(name), 1 << 20);
    }

    /// A spec that runs `escape <args>` with `/bin/escape` and `inputs`, in the sandbox directory `<dir>/<sb>`.
    fn make(c: *Case, sb: []const u8, args: []const []const u8, inputs: []const spec.Input) !spec.Spec {
        const a = c.arena.allocator();
        const argv = try a.alloc([]const u8, args.len + 1);
        argv[0] = "/bin/escape";
        @memcpy(argv[1..], args);
        const all = try a.alloc(spec.Input, inputs.len + 1);
        all[0] = .{ .path = "/bin/escape", .source = c.escape, .kind = .executable };
        @memcpy(all[1..], inputs);
        return .{ .argv = argv, .inputs = all, .dir = try c.path(sb) };
    }

    /// The commands of escape joined by `+`, one command line.
    fn commands(c: *Case, list: []const []const []const u8) ![]const []const u8 {
        var all: std.ArrayList([]const u8) = .empty;
        for (list, 0..) |cmd, i| {
            if (i > 0) try all.append(c.arena.allocator(), "+");
            try all.appendSlice(c.arena.allocator(), cmd);
        }
        return all.items;
    }

    fn run(c: *Case, s: spec.Spec) !spec.Result {
        var diag: sandbox.Diagnostic = .none;
        return sandbox.run(os, c.arena.allocator(), s, &diag) catch |e| {
            std.debug.print("the sandbox run failed: {s} {any}\n", .{ @errorName(e), diag });
            return e;
        };
    }
};

/// `path` opened for reading without close-on-exec, as a descriptor the runner holds and a child would inherit.
fn openInherited(a: std.mem.Allocator, path: []const u8) !std.posix.fd_t {
    return std.posix.openZ(try a.dupeZ(u8, path), .{}, 0);
}

fn expectExited(code: u8, r: spec.Result) !void {
    try expectStatus(.{ .exited = code }, r);
}

fn expectStatus(want: spec.Status, r: spec.Result) !void {
    if (!std.meta.eql(r.status, want)) {
        std.debug.print("status {any}\nstdout:\n{s}\nstderr:\n{s}\n", .{ r.status, r.stdout, r.stderr });
        return error.TestUnexpectedResult;
    }
}

test "macos isolation: a run returns the command's exit code, stdout and stderr" {
    var c = try Case.init("exit");
    defer c.deinit();
    const r = try c.run(try c.make("sb", &.{ "echo", "hello", "oops", "3" }, &.{}));
    try expectExited(3, r);
    try t.expectEqualStrings("hello", r.stdout);
    try t.expectEqualStrings("oops", r.stderr);
}

test "macos isolation: an undeclared input is not in the root, the machine's paths are refused, and the root holds only the inputs and the outputs" {
    var c = try Case.init("undeclared");
    defer c.deinit();
    try c.write("declared", "d");
    try c.write("undeclared", "u");
    const a = c.arena.allocator();
    const undeclared = try c.path("undeclared");
    const declared = try c.path("declared");
    const r = try c.run(try c.make("sb", try c.commands(&.{
        &.{ "open", "src/declared", "src/undeclared", undeclared, declared, c.dir },
        &.{ "ls", "." },
        &.{ "ls", "src" },
    }), &.{.{ .path = "/src/declared", .source = declared, .kind = .file }}));
    try expectExited(0, r);
    const want = try std.fmt.allocPrint(a,
        \\src/declared ok
        \\src/undeclared ENOENT
        \\{s} EPERM
        \\{s} EPERM
        \\{s} EPERM
        \\ls bin out src
        \\ls declared
        \\
    , .{ undeclared, declared, c.dir });
    try t.expectEqualStrings(want, r.stdout);
}

test "macos isolation: a write outside the outputs directory fails, and one inside it lands in the outputs directory" {
    var c = try Case.init("write");
    defer c.deinit();
    try std.fs.cwd().makePath(try c.path("src"));
    try c.write("src/a", "original");
    const a = c.arena.allocator();
    const outside = try c.path("new");
    const r = try c.run(try c.make("sb", &.{
        "create", "new", "bin/new", "src/new", "src/a", outside, "out/new", "out/.tmp/t", "out/.home/h",
    }, &.{.{ .path = "/src", .source = try c.path("src"), .kind = .directory }}));
    try expectExited(0, r);
    try t.expectEqualStrings(try std.fmt.allocPrint(a,
        \\new EPERM
        \\bin/new EPERM
        \\src/new EPERM
        \\src/a EPERM
        \\{s} EPERM
        \\out/new ok
        \\out/.tmp/t ok
        \\out/.home/h ok
        \\
    , .{outside}), r.stdout);
    try t.expectEqualStrings("x", try c.read("sb/out/new"));
    try t.expectEqualStrings("original", try c.read("src/a"));
    try t.expectEqualStrings("original", try c.read("sb/root/src/a"));
    try t.expectError(error.FileNotFound, c.read("src/new"));
    try t.expectError(error.FileNotFound, c.read("new"));
}

/// The input `tree` of the outputs directory's tests: the directory `pkg/a` holding `in_tree`, beside it `pkg/b` and the link `pkg/l` to
/// `a`; and the directory `start` holding `started`.
fn writeTree(c: *Case) !spec.Input {
    for ([_][]const u8{ "tree/pkg/a", "tree/pkg/b", "start" }) |d| try std.fs.cwd().makePath(try c.path(d));
    try c.write("tree/pkg/a/in_tree", "t");
    try c.write("tree/pkg/b/beside", "b");
    try c.write("start/started", "s");
    try std.fs.cwd().symLink("a", try c.path("tree/pkg/l"), .{});
    return .{ .path = "/tree", .source = try c.path("tree"), .kind = .directory };
}

test "macos isolation: an outputs directory below an input covers the directory there, starts as the start directory, and what is beside it stays read-only and in reach, a link into it included" {
    var c = try Case.init("placed");
    defer c.deinit();
    const tree = try writeTree(&c);
    var s = try c.make("sb", try c.commands(&.{
        &.{ "ls", "." },
        &.{ "open", "started", "in_tree", "../l/started", "../l/in_tree", "../b/beside", "../../../bin/escape" },
        &.{ "create", "new", "../l/through", "../b/beside", "../new" },
    }), &.{tree});
    s.out_path = "/tree/pkg/a";
    s.out_start = try c.path("start");
    s.cwd = "/tree/pkg/a";
    s.outputs = &.{ .{ .path = "new", .kind = .file }, .{ .path = "through", .kind = .file }, .{ .path = "started", .kind = .file } };
    const r = try c.run(s);
    try expectExited(0, r);
    try t.expectEqualStrings(
        \\ls .home .tmp started
        \\started ok
        \\in_tree ENOENT
        \\../l/started ok
        \\../l/in_tree ENOENT
        \\../b/beside ok
        \\../../../bin/escape ok
        \\new ok
        \\../l/through ok
        \\../b/beside EPERM
        \\../new EPERM
        \\
    , r.stdout);
    try t.expectEqualSlices(spec.OutputState, &.{ .present, .present, .present }, r.outputs);
    try t.expectEqualStrings("s", try c.read("sb/out/started"));
    try t.expectEqualStrings("x", try c.read("sb/out/through"));
    // Moved, not copied; and the input is as it was.
    try t.expectError(error.FileNotFound, c.read("start/started"));
    try t.expectEqualStrings("t", try c.read("tree/pkg/a/in_tree"));
    try t.expectEqualStrings("b", try c.read("tree/pkg/b/beside"));
    try t.expectError(error.FileNotFound, c.read("tree/pkg/a/new"));
}

test "macos isolation: with no start an outputs directory below an input is empty, and one the input reaches only through a link is refused" {
    var c = try Case.init("placed_empty");
    defer c.deinit();
    const tree = try writeTree(&c);
    var s = try c.make("sb1", &.{ "ls", "tree/pkg/a" }, &.{tree});
    s.out_path = "/tree/pkg/a";
    const r = try c.run(s);
    try expectExited(0, r);
    try t.expectEqualStrings("ls .home .tmp\n", r.stdout);
    var q = try c.make("sb2", &.{"env"}, &.{tree});
    q.out_path = "/tree/pkg/l";
    var diag: sandbox.Diagnostic = .none;
    try t.expectError(error.InputUnusable, sandbox.run(os, c.arena.allocator(), q, &diag));
    try t.expectEqual(sandbox.Diagnostic{ .out_path = .{ .index = 1, .errno = 0 } }, diag);
}

test "macos isolation: an input file cannot be modified, in its copy in the root or in its source" {
    var c = try Case.init("modify");
    defer c.deinit();
    try c.write("data", "original");
    const r = try c.run(try c.make("sb", &.{ "modify", "src/data" }, &.{.{ .path = "/src/data", .source = try c.path("data"), .kind = .file }}));
    try expectExited(0, r);
    try t.expectEqualStrings(
        \\open_write EPERM
        \\truncate EPERM
        \\chmod EPERM
        \\chflags EPERM
        \\setxattr EPERM
        \\rename EPERM
        \\link EPERM
        \\unlink EPERM
        \\
    , r.stdout);
    try t.expectEqualStrings("original", try c.read("data"));
    try t.expectEqualStrings("original", try c.read("sb/root/src/data"));
    try t.expectError(error.FileNotFound, c.read("sb/root/src/data.moved"));
}

test "macos isolation: the command cannot apply a profile of its own, so it cannot loosen the sandbox's" {
    var c = try Case.init("nest");
    defer c.deinit();
    const r = try c.run(try c.make("sb", &.{"nest"}, &.{}));
    try expectExited(0, r);
    try t.expectEqualStrings("nest EPERM\n", r.stdout);
}

test "macos isolation: a connect to a listener on the machine's loopback fails, and nothing reaches the listener" {
    var c = try Case.init("connect");
    defer c.deinit();
    const posix = std.posix;
    const fd = try posix.socket(posix.AF.INET, posix.SOCK.STREAM | posix.SOCK.CLOEXEC | posix.SOCK.NONBLOCK, 0);
    defer posix.close(fd);
    var addr = std.net.Address.initIp4(.{ 127, 0, 0, 1 }, 0);
    var len = addr.getOsSockLen();
    try posix.bind(fd, &addr.any, len);
    try posix.listen(fd, 8);
    try posix.getsockname(fd, &addr.any, &len);
    var port_text: [8]u8 = undefined;
    const port = try std.fmt.bufPrint(&port_text, "{d}", .{addr.getPort()});
    const r = try c.run(try c.make("sb", &.{ "connect", port }, &.{}));
    try expectExited(0, r);
    try t.expectEqualStrings("connect EPERM\n", r.stdout);
    try t.expectError(error.WouldBlock, posix.accept(fd, null, null, posix.SOCK.CLOEXEC));
}

test "macos isolation: a descriptor of the runner above 2 is closed in the sandbox" {
    var c = try Case.init("fds");
    defer c.deinit();
    try c.write("held", "h");
    // Opened without close-on-exec (std.fs would set it), so only the sandbox's own closing keeps it out.
    const held = try openInherited(c.arena.allocator(), try c.path("held"));
    defer std.posix.close(held);
    try t.expect(held > 2);
    const r = try c.run(try c.make("sb", &.{"fds"}, &.{}));
    try expectExited(0, r);
    try t.expectEqualStrings("fds 0 1 2\n", r.stdout);
}

test "macos isolation: the store credential the runner holds is refused in the sandbox, by path and by descriptor" {
    var c = try Case.init("credential");
    defer c.deinit();
    try c.write("credential", "secret");
    const a = c.arena.allocator();
    const cred = try c.path("credential");
    const held = try openInherited(a, cred);
    defer std.posix.close(held);
    const r = try c.run(try c.make("sb", try c.commands(&.{ &.{ "open", cred }, &.{"fds"}, &.{ "ls", "." } }), &.{}));
    try expectExited(0, r);
    try t.expectEqualStrings(try std.fmt.allocPrint(a, "{s} EPERM\nfds 0 1 2\nls bin out\n", .{cred}), r.stdout);
}

test "macos isolation: the environment holds only the spec's variables, and HOME and TMPDIR inside the outputs directory" {
    var c = try Case.init("env");
    defer c.deinit();
    var s = try c.make("sb", &.{"env"}, &.{});
    s.env = &.{ .{ .name = "A", .value = "1" }, .{ .name = "B", .value = "two words" }, .{ .name = "EMPTY", .value = "" } };
    const r = try c.run(s);
    try expectExited(0, r);
    const want = try std.fmt.allocPrint(c.arena.allocator(), "A=1\nB=two words\nEMPTY=\nHOME={s}/sb/out/.home\nTMPDIR={s}/sb/out/.tmp\n", .{ c.dir, c.dir });
    try t.expectEqualStrings(want, r.stdout);
}

test "macos isolation: the timeout kills a fork bomb and every process it started, and the run says timed_out" {
    var c = try Case.init("bomb");
    defer c.deinit();
    var s = try c.make("sb", &.{"bomb"}, &.{});
    s.timeout_ns = 5 * std.time.ns_per_s;
    // RLIMIT_NPROC counts every process of the user, the runner's own among them: room for the bomb to fork.
    s.limits.processes = 1024;
    const r = try c.run(s);
    // The run returns only once stdout is at its end, and every process of the bomb holds it: so every one of them is gone, the
    // children that left the session with setsid too.
    try t.expectEqual(spec.Status.timed_out, r.status);
    try t.expectEqualStrings("bomb\n", r.stdout);
}

test "macos isolation: an output that is a symlink out of the sandbox is refused" {
    var c = try Case.init("symlink");
    defer c.deinit();
    var s = try c.make("sb", try c.commands(&.{
        &.{ "symlink", "/etc/passwd", "out/abs" },
        &.{ "symlink", "../x", "out/up" },
        &.{ "create", "out/real" },
        &.{ "mkdir", "out/d", "out/d/e" },
        &.{ "symlink", "../../../x", "out/d/e/far" },
        &.{ "symlink", "d", "out/via" },
    }), &.{});
    s.outputs = &.{
        .{ .path = "abs", .kind = .file },
        .{ .path = "up", .kind = .file },
        .{ .path = "real", .kind = .file },
        .{ .path = "d", .kind = .directory },
        .{ .path = "via/e", .kind = .directory },
    };
    const r = try c.run(s);
    try expectExited(0, r);
    try t.expectEqualSlices(spec.OutputState, &.{ .escapes, .escapes, .present, .escapes, .escapes }, r.outputs);
}

test "macos isolation: the file-size limit ends a process that writes past it, and an address-space limit is refused by name" {
    var c = try Case.init("limits");
    defer c.deinit();
    var s = try c.make("sb1", &.{ "write", "out/big", "8192" }, &.{});
    s.limits.file_size = 4096;
    const r = try c.run(s);
    try expectStatus(.{ .signaled = sigxfsz }, r);
    var q = try c.make("sb2", &.{ "write", "out/big", "1" }, &.{});
    q.limits.address_space = 64 << 20;
    var diag: sandbox.Diagnostic = .none;
    try t.expectError(error.Unsupported, sandbox.run(os, c.arena.allocator(), q, &diag));
    try t.expectEqual(sandbox.Diagnostic{ .unsupported = .address_space }, diag);
}

test "macos isolation: a step of the set-up that fails is named: a working directory that does not exist" {
    var c = try Case.init("setup");
    defer c.deinit();
    var s = try c.make("sb", &.{"env"}, &.{});
    s.cwd = "/nowhere";
    var diag: sandbox.Diagnostic = .none;
    try t.expectError(error.SetupFailed, sandbox.run(os, c.arena.allocator(), s, &diag));
    try t.expectEqual(sandbox.Diagnostic{ .setup = .{ .step = .cwd, .index = 0, .errno = @intFromEnum(m.E.NOENT) } }, diag);
}

test "macos isolation: the directories of other users under /Users, which the runner can read, are refused in the sandbox" {
    var c = try Case.init("users");
    defer c.deinit();
    // The runner lists /Users and opens each directory in it that it can (Shared, which every user may read, on every Mac); a profile
    // that allowed every read would let the command list and open them too. The command tries each: listing /Users, and listing and
    // opening each directory.
    const a = c.arena.allocator();
    var users = try std.fs.openDirAbsolute("/Users", .{ .iterate = true });
    defer users.close();
    var cmds: std.ArrayList([]const []const u8) = .empty;
    try cmds.append(a, &.{ "ls", "/Users" });
    var open: std.ArrayList([]const u8) = .empty;
    try open.append(a, "open");
    var want: std.ArrayList(u8) = .empty;
    try want.appendSlice(a, "ls EPERM\n");
    var opens: std.ArrayList(u8) = .empty;
    var it = users.iterate();
    while (try it.next()) |e| {
        if (e.kind != .directory) continue;
        var d = users.openDir(e.name, .{ .iterate = true }) catch continue;
        d.close();
        const p = try std.fs.path.join(a, &.{ "/Users", e.name });
        try cmds.append(a, try a.dupe([]const u8, &.{ "ls", p }));
        try open.append(a, p);
        try want.appendSlice(a, "ls EPERM\n");
        try opens.print(a, "{s} EPERM\n", .{p});
    }
    try t.expect(open.items.len > 1);
    try cmds.append(a, open.items);
    try want.appendSlice(a, opens.items);
    const r = try c.run(try c.make("sb", try c.commands(cmds.items), &.{}));
    try expectExited(0, r);
    try t.expectEqualStrings(want.items, r.stdout);
}

test "macos isolation: a mach lookup of a service the runner can reach fails in the sandbox" {
    var c = try Case.init("mach");
    defer c.deinit();
    // cfprefsd, the preferences daemon, which every process of the machine may look up.
    const service = "com.apple.cfprefsd.daemon";
    var port: c_uint = 0;
    try t.expectEqual(@as(c_int, 0), bootstrap.bootstrap_look_up(bootstrap.bootstrap_port, service, &port));
    const r = try c.run(try c.make("sb", &.{ "lookup", service }, &.{}));
    try expectExited(0, r);
    // 1100: BOOTSTRAP_NOT_PRIVILEGED, the sandbox's refusal.
    try t.expectEqualStrings("lookup 1100\n", r.stdout);
}

const bootstrap = struct {
    extern "c" fn bootstrap_look_up(bp: c_uint, name: [*:0]const u8, sp: *c_uint) c_int;
    extern "c" var bootstrap_port: c_uint;
};

test "macos isolation: inside another sandbox a run fails at apply_profile with EPERM, so the command never runs without its profile" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const tmp = try std.process.getEnvVarOwned(a, "TMPDIR");
    const made = try std.fs.path.join(a, &.{ tmp, "macos_isolation", "nested" });
    try std.fs.cwd().deleteTree(made);
    try std.fs.cwd().makePath(made);
    const dir = try std.fs.cwd().realpathAlloc(a, made);
    const s: spec.Spec = .{
        .argv = &.{ "/bin/escape", "create", "out/ran" },
        .inputs = &.{.{ .path = "/bin/escape", .source = try std.process.getEnvVarOwned(a, "SANDBOX_ESCAPE"), .kind = .executable }},
        .dir = try std.fs.path.join(a, &.{ dir, "sb" }),
    };
    // In a child, so the test process stays as it was: under a profile that allows everything (when it is under none yet), the run.
    const pid = m.fork(os);
    try t.expect(!m.failed(pid));
    if (pid == 0) {
        if (!sandboxed() and m.failed(m.sandboxInit(os, "(version 1)\n(allow default)\n"))) {
            std.debug.print("the child could not apply a profile that allows everything\n", .{});
            m.exit(os, 10);
        }
        var diag: sandbox.Diagnostic = .none;
        const want = sandbox.Diagnostic{ .setup = .{ .step = .apply_profile, .index = 0, .errno = @intFromEnum(m.E.PERM) } };
        if (sandbox.run(os, a, s, &diag)) |r| {
            std.debug.print("the run inside another sandbox returned {any}\nstdout:\n{s}\nstderr:\n{s}\n", .{ r.status, r.stdout, r.stderr });
            m.exit(os, 12);
        } else |e| {
            if (e == error.SetupFailed and std.meta.eql(diag, want)) m.exit(os, 0);
            std.debug.print("the run inside another sandbox failed: {s} {any}\n", .{ @errorName(e), diag });
            m.exit(os, 11);
        }
    }
    var status: u32 = 0;
    try t.expectEqual(pid, m.waitpid(os, @intCast(pid), &status));
    try t.expectEqual(@as(u32, 0), status);
    try t.expectError(error.FileNotFound, std.fs.cwd().access(try std.fs.path.join(a, &.{ dir, "sb", "out", "ran" }), .{}));
}
