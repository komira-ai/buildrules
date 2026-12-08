//! driver.zig: the driver of the buck2 re-attach contract (README.md). It runs inside one farm job: it starts a stand-in remote-execution service
//! (reapi.zig, served by server.zig) and a TCP proxy in front of it (proxy.zig) as threads of itself, writes a small Buck2 project whose execution platform
//! is remote-only and whose remote-execution addresses are the proxy's port, runs the pinned buck2 on four actions of it, and judges what happened.
//!
//! `run(root, mode)` is the whole of it. The runner of a `blackbox_test` gives a driver the root the packages were unpacked over as its one argument, so the
//! three executables (driver_healthy.zig, driver_reset.zig, driver_blackhole.zig) each name their scenario. The pieces are separate functions so each has
//! its cases: the zstd file the package holds, the work directory, the text of the project, the process runner (a bound on the run, a group kill, the output
//! of both streams), the stand-in services and the checks. `runWith` takes what a case replaces: the sizes the zstd file is held to, the bound, and the
//! program that stands for buck2 (`Options.build`).
//!
//! The bound on a run is a watchdog and never a condition of passing: a buck2 that has not exited when it is reached is killed with its process group, and
//! the run is red.

const std = @import("std");
const reapi = @import("reapi.zig");
const proxy_mod = @import("proxy.zig");
const server_mod = @import("server.zig");
const posix = std.posix;
const net = std.net;
const Allocator = std.mem.Allocator;

pub const Mode = reapi.Mode;

/// The actions of the project, and so the operations in flight when the fault is made.
pub const targets = [_][]const u8{ "a", "b", "c", "d" };
pub const executes_expected: u32 = targets.len;

/// How long buck2 may run before the driver kills it; and how long `buck2 kill` may.
pub const bound_ns: u64 = 480 * std.time.ns_per_s;
pub const kill_bound_ns: u64 = 60 * std.time.ns_per_s;

/// The window the zstd frame of buck2 may use (the decoder refuses a frame whose window does not fit: 128 MiB is that of the highest level), and the least
/// size of the executable it holds: a file that gives less is a short or a wrong one.
pub const default_window_len: u32 = 1 << 27;
pub const min_buck2_size: u64 = 16 * 1024 * 1024;

/// Where the package puts the pinned buck2, under the root.
pub const zst_path = "usr/lib/buck2-contract/buck2.zst";

// ---- the project -------------------------------------------------------------------------------------------------------------------------------

/// The `.buckconfig` of the project: one cell and no prelude (the rules are the project's own, so nothing is loaded into its BUCK file), a remote-only execution
/// platform, and every remote-execution address the proxy's port.
pub fn buckconfig(gpa: Allocator, port: u16) Allocator.Error![]u8 {
    return std.fmt.allocPrint(gpa,
        \\[cells]
        \\root = .
        \\
        \\[buildfile]
        \\name = BUCK
        \\
        \\[build]
        \\execution_platforms = root//:platforms
        \\
        \\[buck2]
        \\digest_algorithms = SHA256
        \\
        \\[buck2_re_client]
        \\engine_address = grpc://127.0.0.1:{d}
        \\cas_address = grpc://127.0.0.1:{d}
        \\action_cache_address = grpc://127.0.0.1:{d}
        \\tls = false
        \\
    , .{ port, port, port });
}

/// The rules: an execution platform whose one executor is remote and has no local fallback, and an action that runs a shell and makes one file.
pub const defs_bzl =
    \\def _platforms_impl(ctx):
    \\    platform = ExecutionPlatformInfo(
    \\        label = ctx.label.raw_target(),
    \\        configuration = ConfigurationInfo(constraints = {}, values = {}),
    \\        executor_config = CommandExecutorConfig(
    \\            local_enabled = False,
    \\            remote_enabled = True,
    \\            remote_execution_properties = {"stand-in": "true"},
    \\            remote_execution_use_case = "buck2-default",
    \\            remote_cache_enabled = False,
    \\        ),
    \\    )
    \\    return [
    \\        DefaultInfo(),
    \\        ExecutionPlatformRegistrationInfo(platforms = [platform]),
    \\    ]
    \\
    \\contract_platforms = rule(impl = _platforms_impl, attrs = {})
    \\
    \\def _action_impl(ctx):
    \\    out = ctx.actions.declare_output("out.txt")
    \\    ctx.actions.run(
    \\        cmd_args("contract-action", ctx.label.name, out.as_output()),
    \\        category = "contract_action",
    \\    )
    \\    return [DefaultInfo(default_output = out)]
    \\
    \\contract_action = rule(impl = _action_impl, attrs = {})
    \\
;

/// The targets: the platform, and four actions.
pub const build_file =
    \\load(":defs.bzl", "contract_action", "contract_platforms")
    \\
    \\contract_platforms(name = "platforms")
    \\
    \\contract_action(name = "a")
    \\
    \\contract_action(name = "b")
    \\
    \\contract_action(name = "c")
    \\
    \\contract_action(name = "d")
    \\
;

/// A trust store for buck2, which reads its system's root certificates when it starts (to make its HTTP client) and will not start with none: the image
/// has none. Nothing in the run is fetched over TLS; this is one public root certificate (ISRG Root X1), so that the store is not empty. buck2 is given
/// its path in `SSL_CERT_FILE` (`buildEnv`).
pub const roots_pem = @embedFile("roots.pem");
pub const roots_name = "roots.pem";

/// Writes the three files of the project and the trust store into `dir`.
pub fn writeProject(gpa: Allocator, dir: std.fs.Dir, port: u16) !void {
    const config = try buckconfig(gpa, port);
    defer gpa.free(config);
    try dir.writeFile(.{ .sub_path = ".buckconfig", .data = config });
    try dir.writeFile(.{ .sub_path = "defs.bzl", .data = defs_bzl });
    try dir.writeFile(.{ .sub_path = "BUCK", .data = build_file });
    try dir.writeFile(.{ .sub_path = roots_name, .data = roots_pem });
}

// ---- the work directory and buck2 --------------------------------------------------------------------------------------------------------------

/// The directories of a run, as absolute paths: `work` holds buck2 and the three below it.
pub const Layout = struct {
    work: []u8,
    buck2: []u8,
    home: []u8,
    tmp: []u8,
    project: []u8,

    pub fn deinit(self: Layout, gpa: Allocator) void {
        gpa.free(self.work);
        gpa.free(self.buck2);
        gpa.free(self.home);
        gpa.free(self.tmp);
        gpa.free(self.project);
    }
};

/// Where the runs' directories are, under the root: on the image's own file system, where the packages were put and their programs run, and not
/// `/tmp`, which a job may have mounted without the right to run what is in it.
pub const work_parent = "var/lib/buck2-contract";

/// Makes `<root>/var/lib/buck2-contract/<name>` with `home`, `tmp` and `project` in it. A directory of that name that exists is refused (`WorkDirExists`): a run has a
/// directory of its own.
pub fn makeLayout(gpa: Allocator, root: []const u8, name: []const u8) !Layout {
    var root_dir = try std.fs.cwd().openDir(root, .{});
    defer root_dir.close();
    var parent = try root_dir.makeOpenPath(work_parent, .{});
    defer parent.close();
    parent.makeDir(name) catch |e| return if (e == error.PathAlreadyExists) error.WorkDirExists else e;
    var work_dir = try parent.openDir(name, .{});
    defer work_dir.close();
    try makeSubdirs(work_dir);
    return layoutPaths(gpa, root, name);
}

/// Makes `home`, `tmp` and `project` in the run's directory `work_dir`; one that is already there is an error.
pub fn makeSubdirs(work_dir: std.fs.Dir) !void {
    for ([_][]const u8{ "home", "tmp", "project" }) |sub| try work_dir.makeDir(sub);
}

/// The paths of the run's directory `<root>/var/lib/buck2-contract/<name>` and of what is in it.
pub fn layoutPaths(gpa: Allocator, root: []const u8, name: []const u8) Allocator.Error!Layout {
    const work = try std.fs.path.join(gpa, &.{ root, work_parent, name });
    errdefer gpa.free(work);
    const buck2 = try std.fs.path.join(gpa, &.{ work, "buck2" });
    errdefer gpa.free(buck2);
    const home = try std.fs.path.join(gpa, &.{ work, "home" });
    errdefer gpa.free(home);
    const tmp = try std.fs.path.join(gpa, &.{ work, "tmp" });
    errdefer gpa.free(tmp);
    const project = try std.fs.path.join(gpa, &.{ work, "project" });
    return .{ .work = work, .buck2 = buck2, .home = home, .tmp = tmp, .project = project };
}

pub const ExtractError = std.compress.zstd.Decompress.Error || std.Io.Writer.Error || Allocator.Error || error{ TooShort, NotAnExecutable };

/// Decompresses the zstd file `compressed` into `out` and returns the size. `window_len` is the largest window a frame may use. A file that is not whole or
/// not zstd is the decoder's error (`BadMagic`, `EndOfStream`, `WindowOversize`, ...), one that gives fewer than `min_size` octets is `TooShort`, and one
/// that does not begin as an executable of Linux is `NotAnExecutable`.
pub fn decompress(gpa: Allocator, compressed: []const u8, out: *std.Io.Writer, window_len: u32, min_size: u64) ExtractError!u64 {
    var input: std.Io.Reader = .fixed(compressed);
    return decompressReader(gpa, &input, out, window_len, min_size);
}

/// `decompress` of what `input` gives. An input that fails without the decoder having a reason is `ReadFailed`.
pub fn decompressReader(gpa: Allocator, input: *std.Io.Reader, out: *std.Io.Writer, window_len: u32, min_size: u64) ExtractError!u64 {
    const window = try gpa.alloc(u8, @as(usize, window_len) + std.compress.zstd.block_size_max);
    defer gpa.free(window);
    var dz = std.compress.zstd.Decompress.init(input, window, .{ .window_len = window_len });
    var chunk: [64 * 1024]u8 = undefined;
    var total: u64 = 0;
    var magic: [4]u8 = .{ 0, 0, 0, 0 };
    while (true) {
        const n = dz.reader.readSliceShort(&chunk) catch return dz.err orelse error.ReadFailed;
        if (total == 0 and n >= magic.len) @memcpy(&magic, chunk[0..magic.len]);
        try out.writeAll(chunk[0..n]);
        total += n;
        if (n < chunk.len) break;
    }
    if (total < min_size) return error.TooShort;
    if (!std.mem.eql(u8, &magic, "\x7fELF")) return error.NotAnExecutable;
    return total;
}

/// Writes the file at `dest` (a path of the file system as a whole), mode 0755, from the package's `zst_path` under `root`.
pub fn extractBuck2(gpa: Allocator, root: std.fs.Dir, dest: []const u8, window_len: u32, min_size: u64) !void {
    const compressed = try root.readFileAlloc(gpa, zst_path, 1 << 31);
    defer gpa.free(compressed);
    var file = try std.fs.cwd().createFile(dest, .{ .mode = 0o755 });
    // Closed before buck2 is run: a file still open for writing cannot be executed.
    defer file.close();
    try writeExecutable(gpa, compressed, file, window_len, min_size);
}

/// Decompresses `compressed` into `file`, flushes it, and makes it mode 0755.
pub fn writeExecutable(gpa: Allocator, compressed: []const u8, file: std.fs.File, window_len: u32, min_size: u64) !void {
    var buf: [64 * 1024]u8 = undefined;
    var fw = file.writer(&buf);
    _ = try decompress(gpa, compressed, &fw.interface, window_len, min_size);
    try fw.interface.flush();
    try file.chmod(0o755);
}

/// The environment of buck2: a home and a temporary directory of the run's, and the system's `PATH`, nothing else.
pub fn buildEnv(gpa: Allocator, layout: Layout) !std.process.EnvMap {
    var env = std.process.EnvMap.init(gpa);
    errdefer env.deinit();
    try env.put("HOME", layout.home);
    try env.put("PATH", "/usr/bin:/bin");
    try env.put("TMPDIR", layout.tmp);
    const roots = try std.fs.path.join(gpa, &.{ layout.project, roots_name });
    defer gpa.free(roots);
    try env.put("SSL_CERT_FILE", roots);
    return env;
}

/// A name for the run's directory that no earlier run has: `buck2-contract-` and sixteen hexadecimal digits of the system's random bytes.
pub const name_len = "buck2-contract-".len + 16;

pub fn uniqueName(buf: *[name_len]u8) []const u8 {
    var bytes: [8]u8 = undefined;
    std.crypto.random.bytes(&bytes);
    const prefix = "buck2-contract-";
    @memcpy(buf[0..prefix.len], prefix);
    buf[prefix.len..].* = std.fmt.bytesToHex(bytes, .lower);
    return buf;
}

// ---- running a process -------------------------------------------------------------------------------------------------------------------------

/// What to run, where, and how long it may take; `service` and `port` are for a program that stands for buck2 in a case.
pub const BuildSpec = struct {
    argv: []const []const u8,
    cwd: []const u8,
    env: *const std.process.EnvMap,
    bound_ns: u64,
    service: *reapi.Service,
    port: u16,
};

/// How a process ended, and what it wrote.
pub const Outcome = struct {
    term: std.process.Child.Term,
    /// The bound was reached and the process was killed with its group.
    timed_out: bool,
    stdout: []const u8,
    stderr: []const u8,

    pub fn exitedZero(self: Outcome) bool {
        if (self.timed_out) return false;
        return switch (self.term) {
            .Exited => |code| code == 0,
            else => false,
        };
    }

    pub fn deinit(self: Outcome, gpa: Allocator) void {
        gpa.free(self.stdout);
        gpa.free(self.stderr);
    }
};

/// The words for how a process ended, to be printed with `{f}`.
pub const TermText = struct {
    term: std.process.Child.Term,

    pub fn format(self: TermText, w: *std.Io.Writer) std.Io.Writer.Error!void {
        const what: struct { []const u8, u32 } = switch (self.term) {
            .Exited => |code| .{ "exit status", code },
            .Signal => |sig| .{ "killed by signal", sig },
            .Stopped => |sig| .{ "stopped by signal", sig },
            .Unknown => |status| .{ "unknown status", status },
        };
        try w.print("{s} {d}", .{ what[0], what[1] });
    }
};

pub fn termText(term: std.process.Child.Term) TermText {
    return .{ .term = term };
}

/// A program that replaces the real process in a case (`Options.build`): it gets what `runProcess` gets.
pub const Build = struct {
    ctx: ?*anyopaque,
    run: *const fn (ctx: ?*anyopaque, gpa: Allocator, spec: *const BuildSpec, echo: *std.Io.Writer) anyerror!Outcome,
};

/// Kills a process group; false when there was none to kill.
pub fn killGroup(pid: posix.pid_t) bool {
    posix.kill(-pid, posix.SIG.KILL) catch return false;
    return true;
}

/// Waits for the process, and tells the reader of the output that it has ended.
pub const Waiter = struct {
    child: *std.process.Child,
    wake: posix.fd_t,
    result: anyerror!std.process.Child.Term = error.NotWaited,

    pub fn run(self: *Waiter) void {
        self.result = self.child.wait();
        _ = posix.write(self.wake, "x") catch 0;
    }
};

/// Kills the process and its group when the bound is reached before the process has ended (`done` is set).
pub const Watch = struct {
    pid: posix.pid_t,
    bound_ns: u64,
    done: std.Thread.ResetEvent = .{},
    timed_out: std.atomic.Value(bool) = .init(false),

    pub fn run(self: *Watch) void {
        self.done.timedWait(self.bound_ns) catch {
            if (killGroup(self.pid)) self.timed_out.store(true, .release);
        };
    }
};

/// What a case may replace to make a call of the system fail: how the two threads are started, and `poll`.
pub const Seams = struct {
    spawn_waiter: *const fn (*Waiter) std.Thread.SpawnError!std.Thread = spawnWaiter,
    spawn_watch: *const fn (*Watch) std.Thread.SpawnError!std.Thread = spawnWatch,
    poll: PollFn = posix.poll,
};

pub const PollFn = *const fn ([]posix.pollfd, i32) posix.PollError!usize;

fn spawnWaiter(w: *Waiter) std.Thread.SpawnError!std.Thread {
    return std.Thread.spawn(.{}, Waiter.run, .{w});
}

fn spawnWatch(w: *Watch) std.Thread.SpawnError!std.Thread {
    return std.Thread.spawn(.{}, Watch.run, .{w});
}

/// Adds what came to the list, and echoes it; the echo is a courtesy to whoever watches, and its failure is not the run's.
pub fn take(gpa: Allocator, list: *std.ArrayList(u8), chunk: []const u8, echo: *std.Io.Writer) !void {
    try list.appendSlice(gpa, chunk);
    echo.writeAll(chunk) catch {};
    echo.flush() catch {};
}

/// Reads both pipes, echoing what comes, until the process has ended; then what is left in them, without waiting for an end of stream (a process that
/// the process started may hold the pipes open). A pipe that cannot be read is at its end, and a `poll` that fails ends the wait.
pub fn pump(gpa: Allocator, out_list: *std.ArrayList(u8), err_list: *std.ArrayList(u8), out_fd: posix.fd_t, err_fd: posix.fd_t, wake_fd: posix.fd_t, echo: *std.Io.Writer, poll: PollFn) !void {
    const lists = [2]*std.ArrayList(u8){ out_list, err_list };
    const pipes = [2]posix.fd_t{ out_fd, err_fd };
    var open = [2]bool{ true, true };
    var buf: [16 * 1024]u8 = undefined;
    while (true) {
        var fds = [3]posix.pollfd{
            .{ .fd = if (open[0]) out_fd else -1, .events = posix.POLL.IN, .revents = 0 },
            .{ .fd = if (open[1]) err_fd else -1, .events = posix.POLL.IN, .revents = 0 },
            .{ .fd = wake_fd, .events = posix.POLL.IN, .revents = 0 },
        };
        _ = poll(&fds, -1) catch break;
        for (0..2) |i| {
            if (fds[i].revents == 0) continue;
            const n = posix.read(pipes[i], &buf) catch 0;
            if (n == 0) {
                open[i] = false;
            } else {
                try take(gpa, lists[i], buf[0..n], echo);
            }
        }
        if (fds[2].revents != 0) break;
    }
    for (0..2) |i| {
        if (!open[i]) continue;
        while (true) {
            var one = [1]posix.pollfd{.{ .fd = pipes[i], .events = posix.POLL.IN, .revents = 0 }};
            if ((poll(&one, 0) catch 0) == 0) break;
            const n = posix.read(pipes[i], &buf) catch 0;
            if (n == 0) break;
            try take(gpa, lists[i], buf[0..n], echo);
        }
    }
}

/// Runs `spec.argv` in `spec.cwd` with exactly `spec.env`, in a process group of its own, with the output of both streams collected and echoed to `echo`.
/// When `spec.bound_ns` has passed and it has not ended, the process group is killed (`timed_out`).
pub fn runProcess(gpa: Allocator, spec: *const BuildSpec, echo: *std.Io.Writer) anyerror!Outcome {
    return runProcessWith(gpa, spec, echo, .{});
}

/// `runProcess` with the calls of `seams`.
pub fn runProcessWith(gpa: Allocator, spec: *const BuildSpec, echo: *std.Io.Writer, seams: Seams) anyerror!Outcome {
    const wake = try posix.pipe2(.{ .CLOEXEC = true });
    defer posix.close(wake[0]);
    defer posix.close(wake[1]);
    var child = std.process.Child.init(spec.argv, gpa);
    child.cwd = spec.cwd;
    child.env_map = spec.env;
    child.stdin_behavior = .Ignore;
    child.stdout_behavior = .Pipe;
    child.stderr_behavior = .Pipe;
    child.pgid = 0;
    try child.spawn();
    const pid = child.id;
    // The child puts itself in its own group (`pgid = 0`) between fork and exec, but `spawn` returns before that: made here as well, so the group
    // exists before the watch can kill it. The answer is of no use: when it fails, the child has already exec'd and so made its group itself.
    _ = posix.system.setpgid(pid, pid);
    const out_fd = child.stdout.?.handle;
    const err_fd = child.stderr.?.handle;
    // The pipes are closed here, not by `wait`: it would close them when the process has ended, with output in them still.
    child.stdout = null;
    child.stderr = null;
    defer posix.close(out_fd);
    defer posix.close(err_fd);

    var waiter: Waiter = .{ .child = &child, .wake = wake[1] };
    var watch: Watch = .{ .pid = pid, .bound_ns = spec.bound_ns };
    const waiter_thread = seams.spawn_waiter(&waiter) catch |e| {
        _ = killGroup(pid);
        // Reaped here, as the thread would have, so that no process is left; what it gave is of no use.
        waiter.run();
        return e;
    };
    const watch_thread = seams.spawn_watch(&watch) catch |e| {
        _ = killGroup(pid);
        waiter_thread.join();
        return e;
    };

    var out_list: std.ArrayList(u8) = .empty;
    defer out_list.deinit(gpa);
    var err_list: std.ArrayList(u8) = .empty;
    defer err_list.deinit(gpa);
    const pumped = pump(gpa, &out_list, &err_list, out_fd, err_fd, wake[0], echo, seams.poll);
    waiter_thread.join();
    watch.done.set();
    watch_thread.join();
    try pumped;
    return .{
        .term = try waiter.result,
        .timed_out = watch.timed_out.load(.acquire),
        .stdout = try out_list.toOwnedSlice(gpa),
        .stderr = try err_list.toOwnedSlice(gpa),
    };
}

// ---- the stand-in services -----------------------------------------------------------------------------------------------------------------

const HookCtx = struct {
    srv: *server_mod.Server,
    prox: *proxy_mod.Proxy,
    mode: proxy_mod.FaultMode,
};

fn hookRun(ctx: ?*anyopaque) u32 {
    const h: *HookCtx = @ptrCast(@alignCast(ctx.?));
    // What the service has written is with the proxy before the proxy cuts: on loopback it may still be on its way.
    h.srv.settle();
    return h.prox.fault(h.mode);
}

/// The generation of a connection the service sees, from the port of its peer: that of the pair of the proxy whose upstream socket has the port. A call
/// that did not come through the proxy has none, and counts as the first generation.
pub fn generationOf(ctx: ?*anyopaque, peer_port: u16) u32 {
    const prox: *proxy_mod.Proxy = @ptrCast(@alignCast(ctx.?));
    return prox.generationOf(peer_port) orelse 0;
}

/// The three of them: the service answers on the server, the proxy forwards to the server, and when the service has the operations it expects in flight
/// it has the proxy cut every connection that exists, in the mode of the scenario.
pub const Rig = struct {
    gpa: Allocator,
    svc: reapi.Service,
    srv: *server_mod.Server,
    prox: *proxy_mod.Proxy,
    hook: HookCtx,

    pub fn start(gpa: Allocator, mode: Mode) !*Rig {
        const self = try gpa.create(Rig);
        errdefer gpa.destroy(self);
        self.gpa = gpa;
        self.svc = reapi.Service.init(gpa, mode, executes_expected);
        errdefer self.svc.deinit();
        self.srv = try server_mod.Server.start(gpa, self.svc.handler());
        errdefer self.srv.stop();
        self.prox = try proxy_mod.Proxy.start(gpa, net.Address.initIp4(.{ 127, 0, 0, 1 }, self.srv.port()));
        errdefer self.prox.stop();
        self.hook = .{ .srv = self.srv, .prox = self.prox, .mode = if (mode == .blackhole) .blackhole else .reset };
        self.svc.hook = .{ .ctx = &self.hook, .run = hookRun };
        self.svc.generation_of = .{ .ctx = self.prox, .get = generationOf };
        return self;
    }

    /// The port buck2 is told: the proxy's.
    pub fn port(self: *const Rig) u16 {
        return self.prox.port();
    }

    /// Ends every connection, the server and the service, and frees the rig.
    pub fn stop(self: *Rig) void {
        self.prox.stop();
        self.srv.stop();
        self.svc.deinit();
        self.gpa.destroy(self);
    }
};

// ---- the checks --------------------------------------------------------------------------------------------------------------------------------

/// The lines of the verdict: one for each check, PASS or FAIL, and whether every one passed.
const Report = struct {
    w: *std.Io.Writer,
    ok: bool = true,

    fn line(self: *Report, passed: bool, comptime fmt: []const u8, args: anytype) !void {
        try self.verdict(passed);
        try self.w.print(fmt ++ "\n", args);
    }

    /// The start of a line: `driver: PASS ` or `driver: FAIL `; a FAIL makes the whole of it not ok.
    fn verdict(self: *Report, passed: bool) !void {
        if (!passed) self.ok = false;
        try self.w.print("driver: {s} ", .{if (passed) "PASS" else "FAIL"});
    }
};

/// The absolute paths `--show-full-output` printed: on each line, the text after the last space when it begins with `/`. Slices of `stdout`.
pub fn printedPaths(gpa: Allocator, stdout: []const u8) Allocator.Error![]const []const u8 {
    var list: std.ArrayList([]const u8) = .empty;
    errdefer list.deinit(gpa);
    var lines = std.mem.splitScalar(u8, stdout, '\n');
    while (lines.next()) |raw| {
        const text = std.mem.trimRight(u8, raw, "\r");
        const space = std.mem.lastIndexOfScalar(u8, text, ' ') orelse continue;
        const path = text[space + 1 ..];
        if (path.len > 0 and path[0] == '/') try list.append(gpa, path);
    }
    return list.toOwnedSlice(gpa);
}

/// The `__<target>__` directory of a path the stand-in was asked for, or null when it has none.
fn targetDir(rel: []const u8) ?[]const u8 {
    var parts = std.mem.splitScalar(u8, rel, '/');
    while (parts.next()) |p| {
        if (p.len > 4 and std.mem.startsWith(u8, p, "__") and std.mem.endsWith(u8, p, "__")) return p;
    }
    return null;
}

/// The printed `path` is the output the stand-in was asked for as `rel`: it lies under the same `__<target>__` directory and has the same
/// file name. buck2 names an output in the Command (`buck-out/v2/art/root/__a__/output_artifacts/out.txt`) and materializes it elsewhere
/// (`<project>/buck-out/v2/art/root/<configuration hash>/__a__/out.txt`), so the two are matched by target and file name, not whole path.
pub fn pathIs(path: []const u8, rel: []const u8) bool {
    const dir = targetDir(rel) orelse return false;
    const name = std.fs.path.basename(rel);
    var parts = std.mem.splitScalar(u8, path, '/');
    var under = false;
    var last: []const u8 = "";
    while (parts.next()) |p| {
        if (std.mem.eql(u8, p, dir)) under = true;
        last = p;
    }
    return under and !std.mem.eql(u8, name, dir) and std.mem.eql(u8, last, name);
}

const Problem = enum { none, not_printed, unreadable, other_bytes };

fn outputProblem(gpa: Allocator, printed: []const []const u8, rel: []const u8) !Problem {
    var found: ?[]const u8 = null;
    for (printed) |p| {
        if (pathIs(p, rel)) {
            found = p;
            break;
        }
    }
    const path = found orelse return .not_printed;
    const want = try reapi.outputContent(gpa, rel);
    defer gpa.free(want);
    const got = std.fs.cwd().readFileAlloc(gpa, path, 1 << 20) catch |e| switch (e) {
        error.OutOfMemory => return e,
        else => return .unreadable,
    };
    defer gpa.free(got);
    return if (std.mem.eql(u8, got, want)) .none else .other_bytes;
}

fn freePaths(gpa: Allocator, paths: [][]u8) void {
    for (paths) |p| gpa.free(p);
    gpa.free(paths);
}

fn checkOutputs(gpa: Allocator, rep: *Report, svc: *reapi.Service, stdout: []const u8) !void {
    const wanted = try svc.outputPaths(gpa);
    defer freePaths(gpa, wanted);
    if (wanted.len == 0) return rep.line(false, "the stand-in was asked for no output file", .{});
    const printed = try printedPaths(gpa, stdout);
    defer gpa.free(printed);
    for (wanted) |rel| {
        const problem = try outputProblem(gpa, printed, rel);
        const why: []const u8 = switch (problem) {
            .none => "",
            .not_printed => ": --show-full-output names no file for it",
            .unreadable => ": the file it names cannot be read",
            .other_bytes => ": the file holds other bytes",
        };
        try rep.line(problem == .none, "output {s} holds exactly the stand-in's bytes{s}", .{ rel, why });
    }
}

/// buck2's stderr says `RE channel error` on a line that is not a warning that it retries the call. buck2 logs each retry of a call whose connection was lost
/// as one line, `Remote execution failed (retry 1/5), retrying in 102ms: RE channel error: ...`, and goes on; a build that fails with the error says it on a
/// line with no retry before it.
pub fn failedWithChannelError(stderr: []const u8) bool {
    var lines = std.mem.splitScalar(u8, stderr, '\n');
    while (lines.next()) |line| {
        const at = std.mem.indexOf(u8, line, "RE channel error") orelse continue;
        if (std.mem.indexOf(u8, line[0..at], "), retrying in ") == null) return true;
    }
    return false;
}

/// A WaitExecution of operation `op` came on a connection of the fault's generation or later (so there was a fault) and was answered done.
pub fn reattachedOn(log: []const reapi.Event, op: u32, fault_generation: u32) bool {
    for (log) |e| {
        if (e.kind == .wait_execution and e.op == op and e.answered_done and fault_generation > 0 and e.generation >= fault_generation) return true;
    }
    return false;
}

/// Judges the run. Prints the stand-in's own summary, then one PASS or FAIL line for each check, to `w`; true when every one passed.
pub fn evaluate(gpa: Allocator, w: *std.Io.Writer, svc: *reapi.Service, mode: Mode, outcome: Outcome, bound: u64) !bool {
    try svc.summary(w);
    const s = svc.stats();
    var rep: Report = .{ .w = w };
    const faulting = mode != .healthy;

    if (outcome.timed_out) {
        const after: []const u8 = if (faulting) " after the fault" else "";
        try rep.line(false, "buck2 exited with status 0: it had not exited {d} s after it started, and the driver killed it; it waited out the bound{s}", .{ bound / std.time.ns_per_s, after });
    } else {
        try rep.line(outcome.exitedZero(), "buck2 exited with status 0 ({f})", .{termText(outcome.term)});
    }
    try rep.line(!failedWithChannelError(outcome.stderr), "buck2's stderr does not say `RE channel error` other than in a warning that it retries", .{});
    try rep.line(s.executes == executes_expected, "the stand-in was asked to Execute {d} times (expected {d})", .{ s.executes, executes_expected });
    try checkOutputs(gpa, &rep, svc, outcome.stdout);

    if (faulting) {
        try rep.line(s.faults == 1, "the stand-in made the fault once ({d} faults)", .{s.faults});
        const log = try svc.eventLog(gpa);
        defer gpa.free(log);
        var n: u32 = 1;
        while (n <= executes_expected) : (n += 1) {
            const found = reattachedOn(log, n, s.fault_generation);
            try rep.line(found, "operations/{d}: a WaitExecution came on a connection made after the fault and was answered done", .{n});
        }
    } else {
        try rep.line(s.faults == 0 and s.wait_executions == 0, "no fault was made and no WaitExecution was needed ({d} faults, {d} waits)", .{ s.faults, s.wait_executions });
    }
    return rep.ok;
}

// ---- the run -----------------------------------------------------------------------------------------------------------------------------------

/// What a case may replace.
pub const Options = struct {
    window_len: u32 = default_window_len,
    min_size: u64 = min_buck2_size,
    bound_ns: u64 = bound_ns,
    kill_bound_ns: u64 = kill_bound_ns,
    /// A program that stands for buck2 (and for `buck2 kill`); the real process when null.
    build: ?Build = null,
};

fn runOne(gpa: Allocator, opts: Options, spec: *const BuildSpec, log: *std.Io.Writer) anyerror!Outcome {
    if (opts.build) |b| return b.run(b.ctx, gpa, spec, log);
    return runProcess(gpa, spec, log);
}

/// Runs `buck2 kill`; one that cannot be run is told in the log, and is not the run's error.
fn stopBuck2(gpa: Allocator, opts: Options, spec: *const BuildSpec, log: *std.Io.Writer) !void {
    const killed = runOne(gpa, opts, spec, log) catch |e| return log.print("driver: buck2 kill could not be run: {s}\n", .{@errorName(e)});
    killed.deinit(gpa);
}

/// The scenario: extracts buck2, writes the project, starts the services, runs the build and `buck2 kill`, judges. The lines of the verdict, and the
/// output of buck2, go to `log`. True when every check passed. An error is a run that could not be made (no directory, no program), named by the caller.
pub fn runWith(gpa: Allocator, root: []const u8, name: []const u8, mode: Mode, opts: Options, log: *std.Io.Writer) !bool {
    const layout = try makeLayout(gpa, root, name);
    defer layout.deinit(gpa);
    {
        var root_dir = try std.fs.cwd().openDir(root, .{});
        defer root_dir.close();
        extractBuck2(gpa, root_dir, layout.buck2, opts.window_len, opts.min_size) catch |e| switch (e) {
            // Memory that ran out says nothing of the file.
            error.OutOfMemory => return e,
            else => {
                try log.print("driver: FAIL {s} is not a usable buck2: {s}\n", .{ zst_path, @errorName(e) });
                try log.flush();
                return false;
            },
        };
    }
    const rig = try Rig.start(gpa, mode);
    defer rig.stop();
    {
        var project = try std.fs.cwd().openDir(layout.project, .{});
        defer project.close();
        try writeProject(gpa, project, rig.port());
    }
    var env = try buildEnv(gpa, layout);
    defer env.deinit();

    const build_argv = [_][]const u8{ layout.buck2, "build", "--console", "simple", "--show-full-output", "--materializations", "all", "//:a", "//:b", "//:c", "//:d" };
    const build_spec: BuildSpec = .{ .argv = &build_argv, .cwd = layout.project, .env = &env, .bound_ns = opts.bound_ns, .service = &rig.svc, .port = rig.port() };
    const outcome = try runOne(gpa, opts, &build_spec, log);
    defer outcome.deinit(gpa);

    const kill_argv = [_][]const u8{ layout.buck2, "kill" };
    const kill_spec: BuildSpec = .{ .argv = &kill_argv, .cwd = layout.project, .env = &env, .bound_ns = opts.kill_bound_ns, .service = &rig.svc, .port = rig.port() };
    try stopBuck2(gpa, opts, &kill_spec, log);

    const ok = try evaluate(gpa, log, &rig.svc, mode, outcome, opts.bound_ns);
    try log.flush();
    return ok;
}

/// Turns what `runWith` gave into the exit status of the driver: 0 when every check passed, else 1, and an error is named.
pub fn finish(result: anyerror!bool, log: *std.Io.Writer) u8 {
    const ok = result catch |e| {
        log.print("driver: FAIL the run could not be made: {s}\n", .{@errorName(e)}) catch {};
        log.flush() catch {};
        return 1;
    };
    log.flush() catch {};
    return if (ok) 0 else 1;
}

/// The run of a driver executable: `root` is what the runner passes. Returns the exit status.
pub fn run(root: []const u8, mode: Mode) u8 {
    var buf: [4096]u8 = undefined;
    // Streaming: the runner's stderr may be a file it shares with the driver, and a positional writer would write over what is there.
    var fw = std.fs.File.stderr().writerStreaming(&buf);
    var name: [name_len]u8 = undefined;
    return finish(runWith(std.heap.page_allocator, root, uniqueName(&name), mode, .{}, &fw.interface), &fw.interface);
}

/// What a driver executable does with its arguments: exactly one, the root. Returns the exit status.
pub fn start(mode: Mode, root: ?[]const u8, extra: ?[]const u8) u8 {
    const r = root orelse {
        std.debug.print("usage: driver ROOT\n", .{});
        return 2;
    };
    if (extra != null) {
        std.debug.print("usage: driver ROOT (one argument, the root the packages were unpacked over)\n", .{});
        return 2;
    }
    return run(r, mode);
}

/// The whole of a driver executable's `main`.
pub fn mainFor(mode: Mode) u8 {
    var it = std.process.args();
    _ = it.skip();
    const root = it.next();
    const extra = it.next();
    return start(mode, root, extra);
}
