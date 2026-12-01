//! The driver of the black-box test that mounts NFS on a Mac (rules/blackbox/tests, `loopback_nfs`): its one argument is the root toy-nfs's package was
//! unpacked onto (absolute: `<job working directory>/blackbox-root`). It runs as the job's own non-root account under the job's sandbox profile, and
//! each step says `PASS step: what` or `FAIL step: what`; the first failure ends the run with exit 1, after the cleanup (toy-nfs stopped, the mount
//! point unmounted if it was mounted). The steps are
//!
//!   dirs     makes `ROOT/run` and `ROOT/mnt`;
//!   start    starts `ROOT/usr/bin/toy-nfs toy-nfs.sock` with `ROOT/run` as its working directory (the socket's name is relative, because a Unix socket
//!            path is at most 104 bytes on a Mac and the root is deep);
//!   control  connects to `toy-nfs.sock` there, by changing this program's own working directory to `ROOT/run` and connecting to the relative name,
//!            while the socket does not exist yet (at most 300 tries 100 ms apart; it stops at once when toy-nfs has exited, saying its status). A job
//!            that was not given Unix sockets (`kbf-network=loopback`) fails in toy-nfs, which says so on its stderr, and this step says toy-nfs ended;
//!   port     reads the port toy-nfs serves on;
//!   mount    runs `/sbin/mount_nfs -o vers=3,tcp,port=P,mountport=P,nolocks,locallocks,soft,intr,timeo=10,retrans=2 127.0.0.1:/ ROOT/mnt`, which a job
//!            that was not given a mount (`kbf-mount=local`) is refused;
//!   read     reads `ROOT/mnt/greeting.txt` and compares it with what toy-nfs serves;
//!   umount   runs `/sbin/umount ROOT/mnt`;
//!   stop     writes `stop\n` to toy-nfs and requires it to exit 0.
//!
//! On success the last line is `driver: greeting.txt read through the NFS mount at ROOT/mnt` and the exit status is 0. A fixture of the tests: it is not
//! measured (rules/blackbox/BUCK).

const std = @import("std");
const posix = std.posix;

const EXPECTED = "served over nfs by toy-nfs\n";
const SOCKET = "toy-nfs.sock";
/// The most tries to connect to the control socket, and the time between them.
const TRIES = 300;
const PAUSE_MS = 100;

fn say(comptime fmt: []const u8, args: anytype) void {
    var buf: [2048]u8 = undefined;
    const line = std.fmt.bufPrint(&buf, fmt ++ "\n", args) catch return;
    std.fs.File.stdout().writeAll(line) catch {};
}

fn pass(comptime step: []const u8, comptime fmt: []const u8, args: anytype) void {
    say("PASS " ++ step ++ ": " ++ fmt, args);
}

/// What the run holds that its cleanup needs.
const Run = struct {
    a: std.mem.Allocator,
    mnt: []const u8,
    mounted: bool = false,
    server: ?std.process.Child = null,
    control: ?std.net.Stream = null,

    /// Says `FAIL step: what`, cleans up, and gives the exit status 1.
    fn fail(r: *Run, comptime step: []const u8, comptime fmt: []const u8, args: anytype) u8 {
        say("FAIL " ++ step ++ ": " ++ fmt, args);
        r.cleanup();
        return 1;
    }

    fn cleanup(r: *Run) void {
        if (r.mounted) {
            var umount = std.process.Child.init(&.{ "/sbin/umount", r.mnt }, r.a);
            umount.stdin_behavior = .Ignore;
            if (umount.spawnAndWait()) |_| {} else |_| {}
            r.mounted = false;
        }
        if (r.control) |c| {
            c.close();
            r.control = null;
        }
        if (r.server) |*s| {
            _ = s.kill() catch {};
            r.server = null;
        }
    }
};

/// Runs `argv` and returns what it printed on both streams (trimmed) and how it ended: null for a status of 0.
fn runCommand(a: std.mem.Allocator, argv: []const []const u8) !?[]const u8 {
    const result = try std.process.Child.run(.{ .allocator = a, .argv = argv });
    const printed = try std.fmt.allocPrint(a, "{s}{s}", .{ std.mem.trim(u8, result.stdout, "\n "), std.mem.trim(u8, result.stderr, "\n ") });
    switch (result.term) {
        .Exited => |code| if (code == 0) return null else return try std.fmt.allocPrint(a, "status {d}, printed `{s}`", .{ code, printed }),
        else => return try std.fmt.allocPrint(a, "ended {any}, printed `{s}`", .{ result.term, printed }),
    }
}

/// How toy-nfs ended, when it has; null while it runs.
fn endedStatus(a: std.mem.Allocator, s: *std.process.Child) ?[]const u8 {
    const r = posix.waitpid(s.id, posix.W.NOHANG);
    if (r.pid != s.id) return null;
    s.id = 0;
    if (posix.W.IFEXITED(r.status)) return std.fmt.allocPrint(a, "exit status {d}", .{posix.W.EXITSTATUS(r.status)}) catch "exited";
    return std.fmt.allocPrint(a, "wait status {d}", .{r.status}) catch "ended";
}

pub fn main() u8 {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    const a = arena.allocator();
    const argv = std.process.argsAlloc(a) catch return 1;
    if (argv.len != 2) {
        say("driver: the one argument is the root the package was unpacked onto", .{});
        return 2;
    }
    const root = std.mem.trimRight(u8, argv[1], "/");
    const run_dir = std.fmt.allocPrint(a, "{s}/run", .{root}) catch return 1;
    const mnt = std.fmt.allocPrint(a, "{s}/mnt", .{root}) catch return 1;
    var r = Run{ .a = a, .mnt = mnt };

    // dirs
    for ([_][]const u8{ run_dir, mnt }) |d| {
        std.fs.cwd().makePath(d) catch |e| return r.fail("dirs", "cannot make {s}: {s}", .{ d, @errorName(e) });
    }
    pass("dirs", "made {s} and {s}", .{ run_dir, mnt });

    // start
    const server_bin = std.fmt.allocPrint(a, "{s}/usr/bin/toy-nfs", .{root}) catch return 1;
    var server = std.process.Child.init(&.{ server_bin, SOCKET }, a);
    server.cwd = run_dir;
    server.stdin_behavior = .Ignore;
    server.spawn() catch |e| return r.fail("start", "cannot start {s}: {s}", .{ server_bin, @errorName(e) });
    r.server = server;
    pass("start", "started {s} {s} in {s}", .{ server_bin, SOCKET, run_dir });

    // control
    std.posix.chdir(run_dir) catch |e| return r.fail("control", "cannot change the working directory to {s}: {s}", .{ run_dir, @errorName(e) });
    var stream: ?std.net.Stream = null;
    var last: anyerror = error.FileNotFound;
    var tries: usize = 0;
    while (tries < TRIES) : (tries += 1) {
        if (std.net.connectUnixSocket(SOCKET)) |s| {
            stream = s;
            break;
        } else |e| last = e;
        if (endedStatus(a, &r.server.?)) |status| {
            r.server = null; // reaped: nothing is left to kill
            return r.fail("control", "toy-nfs ended ({s}) before it took a connection on {s}/{s}; its own output is above", .{ status, run_dir, SOCKET });
        }
        posix.nanosleep(0, PAUSE_MS * std.time.ns_per_ms);
    }
    const control = stream orelse return r.fail("control", "no connection to {s}/{s} in {d} tries: {s}", .{ run_dir, SOCKET, TRIES, @errorName(last) });
    r.control = control;
    pass("control", "connected to {s}/{s}", .{ run_dir, SOCKET });

    // port
    var line: [32]u8 = undefined;
    var n: usize = 0;
    while (n < line.len) {
        const got = control.read(line[n .. n + 1]) catch |e| return r.fail("port", "cannot read the port: {s}", .{@errorName(e)});
        if (got == 0 or line[n] == '\n') break;
        n += 1;
    }
    const port = std.fmt.parseInt(u16, line[0..n], 10) catch return r.fail("port", "toy-nfs said `{s}`, not a port", .{line[0..n]});
    pass("port", "toy-nfs serves on 127.0.0.1:{d}", .{port});

    // mount
    const options = std.fmt.allocPrint(a, "vers=3,tcp,port={d},mountport={d},nolocks,locallocks,soft,intr,timeo=10,retrans=2", .{ port, port }) catch return 1;
    const mount_failure = runCommand(a, &.{ "/sbin/mount_nfs", "-o", options, "127.0.0.1:/", mnt }) catch |e|
        return r.fail("mount", "cannot run /sbin/mount_nfs: {s}", .{@errorName(e)});
    if (mount_failure) |why| return r.fail("mount", "/sbin/mount_nfs -o {s} 127.0.0.1:/ {s}: {s}", .{ options, mnt, why });
    r.mounted = true;
    pass("mount", "mounted 127.0.0.1:/ at {s}", .{mnt});

    // read
    const file = std.fmt.allocPrint(a, "{s}/greeting.txt", .{mnt}) catch return 1;
    const got = std.fs.cwd().readFileAlloc(a, file, 1 << 20) catch |e| return r.fail("read", "cannot read {s}: {s}", .{ file, @errorName(e) });
    if (!std.mem.eql(u8, got, EXPECTED)) return r.fail("read", "{s} holds `{s}`, not `{s}`", .{ file, got, EXPECTED });
    pass("read", "{s} holds `{s}`", .{ file, std.mem.trimRight(u8, got, "\n") });

    // umount
    const umount_failure = runCommand(a, &.{ "/sbin/umount", mnt }) catch |e| return r.fail("umount", "cannot run /sbin/umount: {s}", .{@errorName(e)});
    if (umount_failure) |why| return r.fail("umount", "/sbin/umount {s}: {s}", .{ mnt, why });
    r.mounted = false;
    pass("umount", "unmounted {s}", .{mnt});

    // stop
    control.writeAll("stop\n") catch |e| return r.fail("stop", "cannot write stop to toy-nfs: {s}", .{@errorName(e)});
    const term = r.server.?.wait() catch |e| return r.fail("stop", "cannot wait for toy-nfs: {s}", .{@errorName(e)});
    r.server = null;
    switch (term) {
        .Exited => |code| if (code != 0) return r.fail("stop", "toy-nfs exited {d}", .{code}),
        else => return r.fail("stop", "toy-nfs ended {any}", .{term}),
    }
    control.close();
    r.control = null;
    pass("stop", "toy-nfs exited 0", .{});
    say("driver: greeting.txt read through the NFS mount at {s}", .{mnt});
    return 0;
}
