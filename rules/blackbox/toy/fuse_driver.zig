//! The driver of the black-box test that mounts FUSE (rules/blackbox/tests, `fuse`): its one argument is the root the toy FUSE file system's package
//! was put onto (`/` on a farm). As the job's ordinary user, with no capability, it
//!
//!   1. makes a user namespace and a mount namespace of its own (unshare(2)), maps its own user and group to 0 there, and makes its mounts private,
//!      so nothing it mounts is seen outside it;
//!   2. makes an empty directory and starts `usr/bin/toy-fuse` (fusefs.zig) on it, which opens `/dev/fuse` and mounts a fuse file system there with
//!      mount(2), a file system a user namespace may mount, and says `mounted` when it has;
//!   3. reads `hello` through the mount: the directory was empty, so the bytes can only have come from toy-fuse;
//!   4. unmounts it (lazily) and requires toy-fuse to exit 0.
//!
//! It exits 0 when the file read `TEXT`, and 1 when any step failed, saying which (a job without `/dev/fuse` fails at step 2, saying so). What
//! toy-fuse said is on the test's own output. A fixture of the tests: it is not measured (rules/blackbox/BUCK).

const std = @import("std");
const linux = std.os.linux;
const posix = std.posix;

const TEXT = "read through FUSE\n";
const NAME = "hello";

const MS_REC = 0x4000;
const MS_PRIVATE = 1 << 18;
// A lazy unmount: the kernel may still hold the file just read until toy-fuse answers its RELEASE, and a plain unmount would then be EBUSY. The
// file system goes when its last reference does, and toy-fuse then exits.
const MNT_DETACH = 2;

fn say(comptime fmt: []const u8, args: anytype) void {
    var buf: [1024]u8 = undefined;
    const line = std.fmt.bufPrint(&buf, "fuse driver: " ++ fmt ++ "\n", args) catch return;
    std.fs.File.stdout().writeAll(line) catch {};
}

fn writeProc(a: std.mem.Allocator, path: []const u8, comptime fmt: []const u8, args: anytype) bool {
    const text = std.fmt.allocPrint(a, fmt, args) catch return false;
    const f = std.fs.openFileAbsolute(path, .{ .mode = .write_only }) catch |e| {
        say("cannot open {s}: {s}", .{ path, @errorName(e) });
        return false;
    };
    defer f.close();
    f.writeAll(text) catch |e| {
        say("cannot write `{s}` to {s}: {s}", .{ std.mem.trimRight(u8, text, "\n"), path, @errorName(e) });
        return false;
    };
    return true;
}

/// Step 1: a user namespace and a mount namespace of this process's own, its user and group mapped to 0 there, its mounts private.
fn ownNamespaces(a: std.mem.Allocator) bool {
    const uid = linux.getuid();
    const gid = linux.getgid();
    const rc = linux.unshare(linux.CLONE.NEWUSER | linux.CLONE.NEWNS);
    if (posix.errno(rc) != .SUCCESS) {
        say("cannot make a user namespace and a mount namespace of its own (unshare): {s}", .{@tagName(posix.errno(rc))});
        return false;
    }
    if (!writeProc(a, "/proc/self/setgroups", "deny", .{})) return false;
    if (!writeProc(a, "/proc/self/uid_map", "0 {d} 1\n", .{uid})) return false;
    if (!writeProc(a, "/proc/self/gid_map", "0 {d} 1\n", .{gid})) return false;
    const m = linux.mount(null, "/", null, MS_REC | MS_PRIVATE, 0);
    if (posix.errno(m) != .SUCCESS) {
        say("cannot make the mounts of its own mount namespace private: {s}", .{@tagName(posix.errno(m))});
        return false;
    }
    say("user {d} (group {d}) is 0 in a user namespace and a mount namespace of its own", .{ uid, gid });
    return true;
}

/// The first line `child` writes on stdout, or null when it closes stdout first.
fn firstLine(child: *std.process.Child, buf: []u8) ?[]const u8 {
    const out = child.stdout orelse return null;
    var n: usize = 0;
    while (n < buf.len) {
        const got = out.read(buf[n .. n + 1]) catch return null;
        if (got == 0) return null;
        if (buf[n] == '\n') return buf[0..n];
        n += 1;
    }
    return buf[0..n];
}

fn unmount(dir: [:0]const u8) void {
    const rc = linux.umount2(dir, MNT_DETACH);
    if (posix.errno(rc) != .SUCCESS) say("cannot unmount {s}: {s}", .{ dir, @tagName(posix.errno(rc)) });
}

pub fn main() u8 {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    const a = arena.allocator();
    const argv = std.process.argsAlloc(a) catch return 1;
    if (argv.len != 2) {
        say("the one argument is the root the packages were put onto", .{});
        return 2;
    }
    if (!ownNamespaces(a)) return 1;

    // Step 2. The mount point is new and empty, under the root the job may write.
    const root = std.mem.trimRight(u8, argv[1], "/");
    const mountpoint = std.fmt.allocPrintSentinel(a, "{s}/tmp/toy-fuse.{d}", .{ root, linux.getpid() }, 0) catch return 1;
    std.fs.makeDirAbsolute(mountpoint) catch |e| {
        say("cannot make {s}: {s}", .{ mountpoint, @errorName(e) });
        return 1;
    };
    const server_bin = std.fs.path.join(a, &.{ argv[1], "usr/bin/toy-fuse" }) catch return 1;
    var server = std.process.Child.init(&.{ server_bin, mountpoint, NAME, TEXT }, a);
    server.stdin_behavior = .Ignore;
    server.stdout_behavior = .Pipe;
    server.spawn() catch |e| {
        say("cannot start {s}: {s}", .{ server_bin, @errorName(e) });
        return 1;
    };
    var line_buf: [1024]u8 = undefined;
    const line = firstLine(&server, &line_buf) orelse {
        const term = server.wait() catch |e| {
            say("toy-fuse did not mount, and cannot be waited for: {s}", .{@errorName(e)});
            return 1;
        };
        say("toy-fuse ended ({any}) before it mounted {s}", .{ term, mountpoint });
        return 1;
    };
    if (!std.mem.startsWith(u8, line, "mounted ")) {
        say("toy-fuse said `{s}`, not that it mounted", .{line});
        _ = server.kill() catch {};
        return 1;
    }
    say("toy-fuse mounted {s}", .{mountpoint});

    // Step 3.
    const file = std.fs.path.join(a, &.{ mountpoint, NAME }) catch return 1;
    const got = std.fs.cwd().readFileAlloc(a, file, 1 << 20) catch |e| {
        say("cannot read {s} through the mount: {s}", .{ file, @errorName(e) });
        unmount(mountpoint);
        _ = server.kill() catch {};
        return 1;
    };
    if (!std.mem.eql(u8, got, TEXT)) {
        say("{s} read `{s}`, not `{s}`", .{ file, got, TEXT });
        unmount(mountpoint);
        _ = server.kill() catch {};
        return 1;
    }
    say("{s} read `{s}` through FUSE", .{ file, std.mem.trimRight(u8, got, "\n") });

    // Step 4.
    const rc = linux.umount2(mountpoint, MNT_DETACH);
    if (posix.errno(rc) != .SUCCESS) {
        say("cannot unmount {s}: {s}", .{ mountpoint, @tagName(posix.errno(rc)) });
        _ = server.kill() catch {};
        return 1;
    }
    const term = server.wait() catch |e| {
        say("toy-fuse cannot be waited for: {s}", .{@errorName(e)});
        return 1;
    };
    switch (term) {
        .Exited => |code| if (code != 0) {
            say("toy-fuse exited {d} after the unmount", .{code});
            return 1;
        },
        else => {
            say("toy-fuse ended ({any}) after the unmount", .{term});
            return 1;
        },
    }
    say("unmounted, and toy-fuse exited 0", .{});
    return 0;
}
