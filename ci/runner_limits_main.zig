//! The driver of the runner's limits (ci/runner_limits.zig, `//ci:runner_limits`): it reads the machine and hands the texts to the library.
//!
//! usage: runner_limits plan --per-job-mib <n> --out <argfile>
//!        runner_limits report
//! `plan` reads /proc/meminfo, the `memory.max` of the process's cgroup and of its ancestors under /sys/fs/cgroup (/proc/self/cgroup), the CPUs
//! the process may run on and statfs of the working directory; prints one line naming each and the job count, and writes buck2's
//! `--num-threads` to <argfile>. It exits 2 for a usage error or a figure it cannot read, and writes nothing then: the build is never given a
//! guessed count. `report` reads the cgroup's memory.peak, memory.swap.peak and memory.events, /proc/meminfo and the disk again, prints one
//! line with `unknown` for what it cannot read, and exits 0 unless its usage is wrong: it runs after the build whatever the build ended with,
//! and a figure it lacks does not turn the shard red.
const std = @import("std");
const linux = std.os.linux;
const rl = @import("runner_limits.zig");

const cgroup_root = "/sys/fs/cgroup";

fn read(a: std.mem.Allocator, path: []const u8) ?[]u8 {
    return std.fs.cwd().readFileAlloc(a, path, 1 << 20) catch null;
}

/// The directories of the process's cgroup v2 and its ancestors (ci/runner_limits.zig `cgroupDirs`); empty outside cgroup v2.
fn cgroupDirs(a: std.mem.Allocator) ![]const []const u8 {
    const path = rl.cgroupPath(read(a, "/proc/self/cgroup") orelse return &.{}) orelse return &.{};
    return rl.cgroupDirs(a, cgroup_root, path);
}

/// The text of the file `name` of each directory of `dirs`, null where it is absent.
fn texts(a: std.mem.Allocator, dirs: []const []const u8, name: []const u8) ![]const ?[]const u8 {
    const out = try a.alloc(?[]const u8, dirs.len);
    for (dirs, out) |d, *o| o.* = read(a, try std.fs.path.join(a, &.{ d, name }));
    return out;
}

/// struct statfs of x86_64 Linux.
const Statfs = extern struct { type: i64, bsize: i64, blocks: u64, bfree: u64, bavail: u64, files: u64, ffree: u64, fsid: [2]i32, namelen: i64, frsize: i64, flags: i64, spare: [4]i64 };

fn disk() ?rl.Disk {
    var s: Statfs = undefined;
    if (std.posix.errno(linux.syscall2(.statfs, @intFromPtr("."), @intFromPtr(&s))) != .SUCCESS) return null;
    return rl.diskOf(s.bsize, s.blocks, s.bavail) catch null;
}

fn fail(comptime fmt: []const u8, args: anytype) u8 {
    std.debug.print("runner_limits: " ++ fmt ++ "\n", args);
    return 2;
}

pub fn main() !u8 {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const argv = try std.process.argsAlloc(a);
    const cmd = rl.parseArgs(argv[1..]) orelse return fail("{s}", .{rl.usage});
    const out = std.io.getStdOut().writer();
    const dirs = try cgroupDirs(a);
    switch (cmd) {
        .plan => |p| {
            const cpus = std.Thread.getCpuCount() catch |e| return fail("cannot count the CPUs: {s}", .{@errorName(e)});
            const meminfo = read(a, "/proc/meminfo") orelse return fail("cannot read /proc/meminfo", .{});
            const memory = rl.parseMeminfo(meminfo) catch |e| return fail("cannot read /proc/meminfo: {s}", .{@errorName(e)});
            const limit = rl.tightestLimit(try texts(a, dirs, "memory.max")) catch return fail("a memory.max under {s} is not a number of bytes", .{cgroup_root});
            const got = try rl.plan(a, .{
                .cpus = @intCast(@min(cpus, std.math.maxInt(u32))),
                .memory = memory,
                .cgroup_max = limit,
                .disk = disk() orelse return fail("cannot statfs the working directory", .{}),
                .per_job_mib = p.per_job_mib,
            });
            std.fs.cwd().writeFile(p.out, try rl.argfile(a, got.jobs)) catch |e| return fail("cannot write {s}: {s}", .{ p.out, @errorName(e) });
            try out.print("{s}\n", .{got.line});
        },
        .report => {
            const own: ?[]const u8 = if (dirs.len == 0) null else dirs[0];
            const file = struct {
                fn of(al: std.mem.Allocator, dir: ?[]const u8, name: []const u8) ?[]const u8 {
                    return read(al, std.fs.path.join(al, &.{ dir orelse return null, name }) catch return null);
                }
            }.of;
            const after = rl.afterOf(file(a, own, "memory.peak"), file(a, own, "memory.swap.peak"), file(a, own, "memory.events"), read(a, "/proc/meminfo"), disk());
            try out.print("{s}\n", .{try rl.report(a, after)});
        },
    }
    return 0;
}
