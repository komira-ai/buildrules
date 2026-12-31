//! The isolation tests: linux.zig on the kernel, run where the module's tests run (a build action on the farm's linux x86_64 nodes, where
//! the public CI builds too, or a machine in local mode). Each runs `escape` (fixture/escape.zig, copied to BUILDRULES_TEST_WORK by the BUCK file's `data`) inside the
//! sandbox, has it try one thing an action must not be able to do, and holds what it printed to what the sandbox must give. Each test
//! works in a directory of its own below BUILDRULES_TEST_WORK.
//!
//! They need what the sandbox needs from the host: an unprivileged process may make a user namespace and write its maps there. A farm
//! job may. A host that refuses it (an Ubuntu host whose AppArmor restricts unprivileged user namespaces, as GitHub's hosted runner
//! does: the write is EACCES) cannot run the sandbox at all, so there each test is skipped, saying why. `userNamespaces` asks the
//! host in a child of its own and without the sandbox's code, so a fault of the sandbox still fails the tests where the host allows it.
//!
//! What they do not show: these are the escapes a test can make. They lower the risk that an action reads or writes what it did not
//! declare; they do not prove there is no other way out (a kernel bug, a device the runner's /dev gives).

const std = @import("std");
const linux = std.os.linux;
const sandbox = @import("linux.zig");
const spec = @import("spec.zig");
const sys = @import("os.zig");
const t = std.testing;
const Allocator = std.mem.Allocator;

/// Whether this host lets an unprivileged process make a user namespace and write "deny" to its setgroups, the first thing the
/// sandbox's init does. Asked in a forked child, which makes the namespace and exits; the test process is left as it was.
fn userNamespaces() bool {
    const pid = linux.fork();
    if (pid == 0) {
        if (sys.failed(linux.unshare(linux.CLONE.NEWUSER))) linux.exit_group(1);
        const fd = linux.open("/proc/self/setgroups", .{ .ACCMODE = .WRONLY }, 0);
        if (sys.failed(fd)) linux.exit_group(2);
        if (linux.write(@intCast(fd), "deny", 4) != 4) linux.exit_group(3);
        linux.exit_group(0);
    }
    if (sys.failed(pid)) return false;
    var status: u32 = 0;
    _ = linux.waitpid(@intCast(pid), &status, 0);
    return linux.W.IFEXITED(status) and linux.W.EXITSTATUS(status) == 0;
}

const Case = struct {
    arena: std.heap.ArenaAllocator,
    /// The test's own directory, absolute.
    dir: []const u8,
    /// The escape program.
    escape: []const u8,

    fn init(name: []const u8) !Case {
        if (!userNamespaces()) {
            std.debug.print("skipped: this host does not let an unprivileged process write the maps of a user namespace it makes, which " ++
                "the sandbox needs (a farm job may) ", .{});
            return error.SkipZigTest;
        }
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        errdefer arena.deinit();
        const a = arena.allocator();
        const work = try std.fs.cwd().realpathAlloc(a, try std.process.getEnvVarOwned(a, "BUILDRULES_TEST_WORK"));
        const dir = try std.fs.path.join(a, &.{ work, "isolation", name });
        try std.fs.cwd().makePath(dir);
        // Every allocation through `a` is made before the arena is copied into the result.
        const escape = try std.fs.path.join(a, &.{ work, "escape" });
        return .{ .arena = arena, .dir = dir, .escape = escape };
    }

    /// Deletes the test's directory (`deleteTree`, which removes a link, never what it leads to): it would live on in the build's own
    /// directory, where the next buck2 command walks it following links, and a test leaves links out of it there.
    fn deinit(c: *Case) void {
        std.fs.cwd().deleteTree(c.dir) catch {};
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
        return sandbox.run(sys.kernel, c.arena.allocator(), s, &diag) catch |e| {
            std.debug.print("the sandbox run failed: {s} {any}\n", .{ @errorName(e), diag });
            return e;
        };
    }
};

fn expectExited(code: u8, r: spec.Result) !void {
    try expectStatus(.{ .exited = code }, r);
}

fn expectStatus(want: spec.Status, r: spec.Result) !void {
    if (!std.meta.eql(r.status, want)) {
        std.debug.print("status {any}\nstdout:\n{s}\nstderr:\n{s}\n", .{ r.status, r.stdout, r.stderr });
        return error.TestUnexpectedResult;
    }
}

test "isolation: a run returns the command's exit code, stdout and stderr" {
    var c = try Case.init("exit");
    defer c.deinit();
    const r = try c.run(try c.make("sb", &.{ "echo", "hello", "oops", "3" }, &.{}));
    try expectExited(3, r);
    try t.expectEqualStrings("hello", r.stdout);
    try t.expectEqualStrings("oops", r.stderr);
}

test "isolation: an undeclared input is ENOENT, and / holds only the inputs, /dev and the outputs directory" {
    var c = try Case.init("undeclared");
    defer c.deinit();
    try c.write("declared", "d");
    try c.write("undeclared", "u");
    const a = c.arena.allocator();
    const undeclared = try c.path("undeclared");
    const declared = try c.path("declared");
    const r = try c.run(try c.make("sb", try c.commands(&.{
        &.{ "open", "/src/declared", "/src/undeclared", undeclared, declared, c.dir },
        &.{ "ls", "/" },
        &.{ "ls", "/src" },
        &.{ "ls", "/dev" },
    }), &.{.{ .path = "/src/declared", .source = declared, .kind = .file }}));
    try expectExited(0, r);
    const want = try std.fmt.allocPrint(a,
        \\/src/declared ok
        \\/src/undeclared ENOENT
        \\{s} ENOENT
        \\{s} ENOENT
        \\{s} ENOENT
        \\ls bin dev out src
        \\ls declared
        \\ls full null random urandom zero
        \\
    , .{ undeclared, declared, c.dir });
    try t.expectEqualStrings(want, r.stdout);
}

test "isolation: a write outside the outputs directory fails, and one inside it lands in the outputs directory" {
    var c = try Case.init("write");
    defer c.deinit();
    try std.fs.cwd().makePath(try c.path("src"));
    try c.write("src/a", "original");
    const r = try c.run(try c.make("sb", &.{
        "create", "/new", "/bin/new", "/src/new", "/src/a", "/dev/new", "/out/new", "/out/.tmp/t", "/out/.home/h",
    }, &.{.{ .path = "/src", .source = try c.path("src"), .kind = .directory }}));
    try expectExited(0, r);
    try t.expectEqualStrings(
        \\/new EROFS
        \\/bin/new EROFS
        \\/src/new EROFS
        \\/src/a EROFS
        \\/dev/new EROFS
        \\/out/new ok
        \\/out/.tmp/t ok
        \\/out/.home/h ok
        \\
    , r.stdout);
    try t.expectEqualStrings("x", try c.read("sb/out/new"));
    try t.expectEqualStrings("original", try c.read("src/a"));
    try t.expectError(error.FileNotFound, c.read("src/new"));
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

test "isolation: an outputs directory below an input covers the directory there, starts as the start directory, and what is beside it stays read-only and in reach, a link into it included" {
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
        \\../b/beside EROFS
        \\../new EROFS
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

test "isolation: with no start an outputs directory below an input is empty, and one the input reaches only through a link is refused" {
    var c = try Case.init("placed_empty");
    defer c.deinit();
    const tree = try writeTree(&c);
    var s = try c.make("sb1", &.{ "ls", "/tree/pkg/a" }, &.{tree});
    s.out_path = "/tree/pkg/a";
    const r = try c.run(s);
    try expectExited(0, r);
    try t.expectEqualStrings("ls .home .tmp\n", r.stdout);
    var q = try c.make("sb2", &.{"env"}, &.{tree});
    q.out_path = "/tree/pkg/l";
    var diag: sandbox.Diagnostic = .none;
    try t.expectError(error.InputUnusable, sandbox.run(sys.kernel, c.arena.allocator(), q, &diag));
    try t.expectEqual(sandbox.Diagnostic{ .out_path = .{ .index = 1, .errno = 0 } }, diag);
}

test "isolation: an input file cannot be modified, from the sandbox or from a user namespace made inside it" {
    var c = try Case.init("modify");
    defer c.deinit();
    try c.write("data", "original");
    const r = try c.run(try c.make("sb", &.{ "modify", "/src/data" }, &.{.{ .path = "/src/data", .source = try c.path("data"), .kind = .file }}));
    try expectExited(0, r);
    // Every attempt fails; which errno each gets is the kernel's choice. The user namespace itself may be made: what matters is that
    // nothing from inside it changes the file either.
    var tried: usize = 0;
    var lines = std.mem.splitScalar(u8, std.mem.trimRight(u8, r.stdout, "\n"), '\n');
    while (lines.next()) |l| {
        const space = std.mem.indexOfScalar(u8, l, ' ').?;
        if (std.mem.eql(u8, l[0..space], "userns")) continue;
        tried += 1;
        if (std.mem.eql(u8, l[space + 1 ..], "ok")) {
            std.debug.print("an attempt to change an input succeeded: {s}\n{s}\n", .{ l, r.stdout });
            return error.TestUnexpectedResult;
        }
    }
    try t.expect(tried >= 7);
    try t.expectEqualStrings("original", try c.read("data"));
    try t.expectError(error.FileNotFound, c.read("data.moved"));
}

test "isolation: a connect to a listener on the runner's loopback fails, and the sandbox's network has only lo, down" {
    var c = try Case.init("connect");
    defer c.deinit();
    const s = linux.socket(linux.AF.INET, linux.SOCK.STREAM | linux.SOCK.CLOEXEC | linux.SOCK.NONBLOCK, 0);
    try t.expect(!sys.failed(s));
    const fd: i32 = @intCast(s);
    defer _ = linux.close(fd);
    var addr = std.net.Address.initIp4(.{ 127, 0, 0, 1 }, 0);
    var len = addr.getOsSockLen();
    try t.expect(!sys.failed(linux.bind(fd, &addr.any, len)));
    try t.expect(!sys.failed(linux.listen(fd, 8)));
    try t.expect(!sys.failed(linux.getsockname(fd, &addr.any, &len)));
    var port_text: [8]u8 = undefined;
    const port = try std.fmt.bufPrint(&port_text, "{d}", .{addr.getPort()});
    const r = try c.run(try c.make("sb", &.{ "connect", port }, &.{}));
    try expectExited(0, r);
    try t.expectEqualStrings("connect ENETUNREACH\ninterfaces lo\nlo down\n", r.stdout);
    // Nothing reached the listener.
    try t.expectEqual(linux.E.AGAIN, linux.E.init(linux.accept4(fd, null, null, linux.SOCK.CLOEXEC)));
}

test "isolation: a descriptor of the runner above 2 is closed in the sandbox" {
    var c = try Case.init("fds");
    defer c.deinit();
    try c.write("held", "h");
    const p = try c.arena.allocator().dupeZ(u8, try c.path("held"));
    const rc = linux.open(p, .{}, 0);
    try t.expect(!sys.failed(rc));
    const held: i32 = @intCast(rc);
    defer _ = linux.close(held);
    try t.expect(held > 2);
    const r = try c.run(try c.make("sb", &.{"fds"}, &.{}));
    try expectExited(0, r);
    try t.expectEqualStrings("fds 0 1 2\n", r.stdout);
}

test "isolation: the command holds no capability, and its bounding set is empty, so none can come back by an exec" {
    var c = try Case.init("caps");
    defer c.deinit();
    const r = try c.run(try c.make("sb", &.{"caps"}, &.{}));
    try expectExited(0, r);
    try t.expectEqualStrings("caps 0 0 0\nbounding\n", r.stdout);
}

test "isolation: the store credential the runner holds is absent from the sandbox, by path and by descriptor" {
    var c = try Case.init("credential");
    defer c.deinit();
    try c.write("credential", "secret");
    const a = c.arena.allocator();
    const cred = try c.path("credential");
    const rc = linux.open(try a.dupeZ(u8, cred), .{}, 0);
    try t.expect(!sys.failed(rc));
    defer _ = linux.close(@intCast(rc));
    const r = try c.run(try c.make("sb", try c.commands(&.{ &.{ "open", cred }, &.{"fds"}, &.{ "ls", "/" } }), &.{}));
    try expectExited(0, r);
    try t.expectEqualStrings(try std.fmt.allocPrint(a, "{s} ENOENT\nfds 0 1 2\nls bin dev out\n", .{cred}), r.stdout);
}

test "isolation: the environment holds only the spec's variables, and HOME and TMPDIR inside the outputs directory" {
    var c = try Case.init("env");
    defer c.deinit();
    var s = try c.make("sb", &.{"env"}, &.{});
    s.env = &.{ .{ .name = "A", .value = "1" }, .{ .name = "B", .value = "two words" }, .{ .name = "EMPTY", .value = "" } };
    const r = try c.run(s);
    try expectExited(0, r);
    try t.expectEqualStrings("A=1\nB=two words\nEMPTY=\nHOME=/out/.home\nTMPDIR=/out/.tmp\n", r.stdout);
}

test "isolation: the timeout kills a fork bomb and every process it started, and the run says timed_out" {
    var c = try Case.init("bomb");
    defer c.deinit();
    var s = try c.make("sb", &.{"bomb"}, &.{});
    // Long enough for the set-up and the first line on a busy machine; the bomb then runs until it passes.
    s.timeout_ns = 5 * std.time.ns_per_s;
    s.limits.processes = 64;
    const r = try c.run(s);
    // The run returns only once stdout is at its end, and every process of the bomb holds it: so every one of them is gone, the
    // children that left the process group with setsid too.
    try t.expectEqual(spec.Status.timed_out, r.status);
    try t.expectEqualStrings("bomb\n", r.stdout);
}

test "isolation: an output that is a symlink out of the sandbox is refused" {
    var c = try Case.init("symlink");
    defer c.deinit();
    var s = try c.make("sb", try c.commands(&.{
        &.{ "symlink", "/etc/passwd", "/out/abs" },
        &.{ "symlink", "../x", "/out/up" },
        &.{ "create", "/out/real" },
        &.{ "mkdir", "/out/d", "/out/d/e" },
        &.{ "symlink", "../../../x", "/out/d/e/far" },
        &.{ "symlink", "d", "/out/via" },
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

test "isolation: the file-size limit ends a process that writes past it, and the address-space limit refuses a mapping past it" {
    var c = try Case.init("limits");
    defer c.deinit();
    var s = try c.make("sb1", &.{ "write", "/out/big", "8192" }, &.{});
    s.limits.file_size = 4096;
    const r = try c.run(s);
    try expectStatus(.{ .signaled = @intCast(linux.SIG.XFSZ) }, r);
    var m = try c.make("sb2", &.{ "alloc", "1073741824" }, &.{});
    m.limits.address_space = 64 << 20;
    const q = try c.run(m);
    try expectExited(0, q);
    try t.expectEqualStrings("alloc ENOMEM\n", q.stdout);
}

test "isolation: a step of the set-up that fails is named: a working directory that does not exist" {
    var c = try Case.init("setup");
    defer c.deinit();
    var s = try c.make("sb", &.{"env"}, &.{});
    s.cwd = "/nowhere";
    var diag: sandbox.Diagnostic = .none;
    try t.expectError(error.SetupFailed, sandbox.run(sys.kernel, c.arena.allocator(), s, &diag));
    try t.expectEqual(sandbox.Diagnostic{ .setup = .{ .step = .cwd, .index = 0, .errno = @intFromEnum(linux.E.NOENT) } }, diag);
}
