//! The machine a shard of the public CI builds on (.github/workflows/ci.yml, the `shard` job), read from the machine itself, and how many
//! local actions buck2 runs at once there. Every shard builds in local mode on a hosted runner, and buck2's default is one action per CPU
//! whatever each action holds in memory: the coverage actions of engine/aquery (a compile of the engine and a run under kcov, one per test
//! part) took the runner down with the default, the job ending with no step failing ("the runner lost communication", "the runner has received a
//! shutdown signal"). So the job count is what the memory the runner can use holds at the figure per job the workflow passes (a chosen figure:
//! nothing checks it, and the peak the report prints is what to read it against), and never more than one per CPU.
//!
//! `//ci:runner_limits` (ci/runner_limits_main.zig) runs twice in a shard: `plan` before the build prints the CPUs, memory, swap and disk and
//! writes buck2's `--num-threads` to an argument file the build reads; `report` after it, whatever the build ended with, prints the peak memory
//! and swap of the job's cgroup (page cache included, over the cgroup's life), its out-of-memory events and the disk left. The functions here
//! take the texts of /proc/meminfo, /proc/self/cgroup and the cgroups' files, and the figures of statfs, so each rule is tested on text; the
//! driver only reads them.

const std = @import("std");
const t = std.testing;

const mib: u64 = 1024 * 1024;
const gib: u64 = 1024 * mib;

/// The four figures of /proc/meminfo the plan reads, in bytes.
pub const Memory = struct { total: u64, available: u64, swap_total: u64, swap_free: u64 };

pub const MeminfoError = error{ MissingField, BadNumber };

/// The figures of `text` (the text of /proc/meminfo: `Name:   <n> kB` per line). A field missing is `MissingField`; a value that is not a
/// number of kB, or too large for bytes, is `BadNumber`: the plan never guesses a figure.
pub fn parseMeminfo(text: []const u8) MeminfoError!Memory {
    const names = [_][]const u8{ "MemTotal", "MemAvailable", "SwapTotal", "SwapFree" };
    var got = [_]?u64{null} ** names.len;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        const colon = std.mem.indexOfScalar(u8, line, ':') orelse continue;
        for (names, 0..) |n, i| {
            if (!std.mem.eql(u8, line[0..colon], n)) continue;
            var words = std.mem.tokenizeAny(u8, line[colon + 1 ..], " \t\r");
            const value = words.next() orelse return error.BadNumber;
            const unit = words.next() orelse return error.BadNumber;
            if (!std.mem.eql(u8, unit, "kB") or words.next() != null) return error.BadNumber;
            const kib = std.fmt.parseInt(u64, value, 10) catch return error.BadNumber;
            got[i] = std.math.mul(u64, kib, 1024) catch return error.BadNumber;
        }
    }
    for (got) |g| {
        if (g == null) return error.MissingField;
    }
    return .{ .total = got[0].?, .available = got[1].?, .swap_total = got[2].?, .swap_free = got[3].? };
}

/// The cgroup v2 path of `text` (the text of /proc/self/cgroup): the path of its `0::<path>` line; null when it has none (cgroup v1 alone).
pub fn cgroupPath(text: []const u8) ?[]const u8 {
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        if (std.mem.startsWith(u8, line, "0::/")) return std.mem.trimRight(u8, line["0::".len..], " \r");
    }
    return null;
}

/// The directories under `root` of the cgroup `path` and of each of its ancestors, the cgroup's own first and `root` last: a limit set on any
/// of them bounds the job.
pub fn cgroupDirs(a: std.mem.Allocator, root: []const u8, path: []const u8) ![]const []const u8 {
    var out = std.ArrayList([]const u8).init(a);
    var p = std.mem.trimRight(u8, path, "/");
    while (true) {
        try out.append(if (p.len == 0) try a.dupe(u8, root) else try std.mem.concat(a, u8, &.{ root, p }));
        if (p.len == 0) break;
        p = p[0 .. std.mem.lastIndexOfScalar(u8, p, '/') orelse 0];
    }
    return out.toOwnedSlice();
}

/// A figure of one cgroup file (`memory.max`, `memory.peak`, `memory.swap.peak`): bytes, or null for `max` (no limit). A text that is neither is an error.
pub fn parseCgroupBytes(text: []const u8) error{BadNumber}!?u64 {
    const v = std.mem.trim(u8, text, " \t\r\n");
    if (std.mem.eql(u8, v, "max")) return null;
    return std.fmt.parseInt(u64, v, 10) catch error.BadNumber;
}

/// The tightest limit of `texts`, the `memory.max` of each directory of `cgroupDirs` (null where the directory has none, as the root has not):
/// null when none of them sets one.
pub fn tightestLimit(texts: []const ?[]const u8) error{BadNumber}!?u64 {
    var out: ?u64 = null;
    for (texts) |text| {
        const limit = try parseCgroupBytes(text orelse continue) orelse continue;
        out = if (out) |o| @min(o, limit) else limit;
    }
    return out;
}

/// The `oom` and `oom_kill` counts of a cgroup's `memory.events`.
pub const OomEvents = struct { oom: u64 = 0, oom_kill: u64 = 0 };

/// The counts of `text` (the text of `memory.events`); a count the text lacks is 0, a line without a number is an error.
pub fn parseEvents(text: []const u8) error{BadNumber}!OomEvents {
    var out = OomEvents{};
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        var words = std.mem.tokenizeAny(u8, line, " \t\r");
        const key = words.next() orelse continue;
        const value = words.next() orelse return error.BadNumber;
        const n = std.fmt.parseInt(u64, value, 10) catch return error.BadNumber;
        if (std.mem.eql(u8, key, "oom")) out.oom = n;
        if (std.mem.eql(u8, key, "oom_kill")) out.oom_kill = n;
    }
    return out;
}

/// The disk of the workspace: bytes free to the build (f_bavail) and the size of the file system.
pub const Disk = struct { free: u64, total: u64 };

/// The disk of statfs's block size and counts; a negative block size, or a size too large for bytes, is an error.
pub fn diskOf(bsize: i64, blocks: u64, bavail: u64) error{BadStatfs}!Disk {
    const block = std.math.cast(u64, bsize) orelse return error.BadStatfs;
    return .{
        .free = std.math.mul(u64, bavail, block) catch return error.BadStatfs,
        .total = std.math.mul(u64, blocks, block) catch return error.BadStatfs,
    };
}

/// The memory the build may count on: what the machine has available, and no more than the tightest cgroup limit when there is one.
pub fn usable(mem: Memory, cgroup_max: ?u64) u64 {
    return if (cgroup_max) |m| @min(mem.available, m) else mem.available;
}

/// How many local actions buck2 runs at once: as many as `usable` bytes hold at `per_job` bytes each, at least one, and no more than `cpus`.
pub fn jobs(cpus: u32, usable_bytes: u64, per_job: u64) u32 {
    const by_memory = usable_bytes / @max(per_job, 1);
    const n: u32 = @intCast(@min(by_memory, cpus));
    return @max(n, 1);
}

/// What `plan` reads from the machine, and the figure per job it was given (at most `max_per_job_mib`, which `parseArgs` holds).
pub const Machine = struct { cpus: u32, memory: Memory, cgroup_max: ?u64, disk: Disk, per_job_mib: u64 };

/// The largest figure per job `parseArgs` takes: its bytes fit in a u64.
pub const max_per_job_mib: u64 = std.math.maxInt(u64) / mib;

/// The argument file the build reads (`@file`): buck2's job count, one argument per line.
pub fn argfile(a: std.mem.Allocator, n: u32) ![]u8 {
    return std.fmt.allocPrint(a, "--num-threads\n{d}\n", .{n});
}

fn fmtMib(a: std.mem.Allocator, bytes: u64) ![]u8 {
    return std.fmt.allocPrint(a, "{d} MiB", .{bytes / mib});
}

fn fmtGib(a: std.mem.Allocator, bytes: u64) ![]u8 {
    return std.fmt.allocPrint(a, "{d}.{d} GiB", .{ bytes / gib, (bytes % gib) * 10 / gib });
}

fn fmtLimit(a: std.mem.Allocator, bytes: ?u64) ![]u8 {
    return if (bytes) |b| fmtMib(a, b) else a.dupe(u8, "none");
}

/// The job count for `m` and the one line `plan` prints, which names every figure it came from.
pub const Plan = struct { jobs: u32, line: []const u8 };

pub fn plan(a: std.mem.Allocator, m: Machine) !Plan {
    const use = usable(m.memory, m.cgroup_max);
    const n = jobs(m.cpus, use, m.per_job_mib * mib);
    const line = try std.fmt.allocPrint(
        a,
        "runner: {d} CPUs; memory {s}, available {s}, cgroup limit {s}; swap {s}, free {s}; disk {s} free of {s}; local jobs {d} ({s} usable at {d} MiB per job, at most one per CPU)",
        .{
            m.cpus,
            try fmtMib(a, m.memory.total),
            try fmtMib(a, m.memory.available),
            try fmtLimit(a, m.cgroup_max),
            try fmtMib(a, m.memory.swap_total),
            try fmtMib(a, m.memory.swap_free),
            try fmtGib(a, m.disk.free),
            try fmtGib(a, m.disk.total),
            n,
            try fmtMib(a, use),
            m.per_job_mib,
        },
    );
    return .{ .jobs = n, .line = line };
}

/// What `report` has after the build; each figure null when the machine did not give it (a file absent or unreadable, or a text that does not parse).
pub const After = struct { memory_peak: ?u64, swap_peak: ?u64, events: ?OomEvents, memory: ?Memory, disk: ?Disk };

/// The figures of the texts `report` read (null for a file it could not read) and of the disk: what does not parse is null, never a guess.
pub fn afterOf(peak: ?[]const u8, swap_peak: ?[]const u8, events: ?[]const u8, meminfo: ?[]const u8, disk: ?Disk) After {
    const bytes = struct {
        fn of(text: ?[]const u8) ?u64 {
            return parseCgroupBytes(text orelse return null) catch null;
        }
    }.of;
    return .{
        .memory_peak = bytes(peak),
        .swap_peak = bytes(swap_peak),
        .events = if (events) |e| parseEvents(e) catch null else null,
        .memory = if (meminfo) |m| parseMeminfo(m) catch null else null,
        .disk = disk,
    };
}

/// The one line `report` prints; `unknown` for each figure it does not have.
pub fn report(a: std.mem.Allocator, r: After) ![]u8 {
    const unknown = "unknown";
    const oom = if (r.events) |e| try std.fmt.allocPrint(a, "out of memory {d} time(s), {d} process(es) killed", .{ e.oom, e.oom_kill }) else "out-of-memory events unknown";
    const mem = if (r.memory) |m| try std.fmt.allocPrint(a, "memory available {s}, swap free {s}", .{ try fmtMib(a, m.available), try fmtMib(a, m.swap_free) }) else "memory unknown";
    const dsk = if (r.disk) |d| try std.fmt.allocPrint(a, "disk {s} free of {s}", .{ try fmtGib(a, d.free), try fmtGib(a, d.total) }) else "disk unknown";
    return std.fmt.allocPrint(a, "runner after the build: cgroup memory peak {s}, swap peak {s}, {s}; {s}; {s}", .{
        if (r.memory_peak) |p| try fmtMib(a, p) else unknown,
        if (r.swap_peak) |p| try fmtMib(a, p) else unknown,
        oom,
        mem,
        dsk,
    });
}

/// The command line of `//ci:runner_limits`: `plan` with the figure per job and the argument file to write, or `report`.
pub const Command = union(enum) { plan: struct { per_job_mib: u64, out: []const u8 }, report };

pub const usage = "usage: runner_limits plan --per-job-mib <n> --out <argfile>\n       runner_limits report";

/// `args` (the arguments after the program's name) as a command, or null when they are not one: a missing or repeated flag, a figure that
/// is not a whole number from 1 to `max_per_job_mib`, an empty path, or anything else.
pub fn parseArgs(args: []const []const u8) ?Command {
    if (args.len == 1 and std.mem.eql(u8, args[0], "report")) return .report;
    if (args.len != 5 or !std.mem.eql(u8, args[0], "plan")) return null;
    var per_job: ?u64 = null;
    var out: ?[]const u8 = null;
    var i: usize = 1;
    while (i < args.len) : (i += 2) {
        const flag = args[i];
        const value = args[i + 1];
        if (std.mem.eql(u8, flag, "--per-job-mib") and per_job == null) {
            const n = std.fmt.parseInt(u64, value, 10) catch return null;
            if (n == 0 or n > max_per_job_mib) return null;
            per_job = n;
        } else if (std.mem.eql(u8, flag, "--out") and out == null and value.len != 0) {
            out = value;
        } else return null;
    }
    return .{ .plan = .{ .per_job_mib = per_job.?, .out = out.? } };
}

const meminfo_16g =
    \\MemTotal:       16373008 kB
    \\MemFree:         9000000 kB
    \\MemAvailable:   14680064 kB
    \\Buffers:          100000 kB
    \\SwapCached:            0 kB
    \\SwapTotal:       4194300 kB
    \\SwapFree:        4194300 kB
    \\
;

test "meminfo: the four figures in bytes, whatever the other lines and the spacing" {
    const m = try parseMeminfo(meminfo_16g);
    try t.expectEqual(Memory{ .total = 16373008 * 1024, .available = 14680064 * 1024, .swap_total = 4194300 * 1024, .swap_free = 4194300 * 1024 }, m);
    const tabs = "SwapFree:\t0 kB\r\nSwapTotal:\t0 kB\nMemAvailable: 1 kB\nMemTotal: 2 kB";
    try t.expectEqual(Memory{ .total = 2048, .available = 1024, .swap_total = 0, .swap_free = 0 }, try parseMeminfo(tabs));
}

test "meminfo: a missing figure, a figure with no unit, another unit, a trailing word or a non-number is refused" {
    try t.expectError(error.MissingField, parseMeminfo(""));
    try t.expectError(error.MissingField, parseMeminfo("MemTotal: 1 kB\nMemAvailable: 1 kB\nSwapTotal: 1 kB\n"));
    // A longer name is not the field.
    try t.expectError(error.MissingField, parseMeminfo("MemTotal: 1 kB\nMemAvailableX: 1 kB\nSwapTotal: 1 kB\nSwapFree: 1 kB\n"));
    try t.expectError(error.BadNumber, parseMeminfo("MemTotal: 1\n"));
    try t.expectError(error.BadNumber, parseMeminfo("MemTotal:\n"));
    try t.expectError(error.BadNumber, parseMeminfo("MemTotal: 1 MB\n"));
    try t.expectError(error.BadNumber, parseMeminfo("MemTotal: 1 kB x\n"));
    try t.expectError(error.BadNumber, parseMeminfo("MemTotal: -1 kB\n"));
    try t.expectError(error.BadNumber, parseMeminfo("MemTotal: 18446744073709551615 kB\n"));
}

test "cgroup path: the v2 line's path, or null on a v1-only text" {
    try t.expectEqualStrings("/system.slice/runner.service", cgroupPath("12:cpu:/x\n0::/system.slice/runner.service\n").?);
    try t.expectEqualStrings("/", cgroupPath("0::/\r\n").?);
    try t.expect(cgroupPath("1:name=systemd:/x\n") == null);
    try t.expect(cgroupPath("") == null);
}

test "cgroup dirs: the cgroup's own directory, each ancestor's, then the root; the root cgroup alone is the root" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    try t.expectEqualDeep(@as([]const []const u8, &.{ "/sys/fs/cgroup/system.slice/runner.service", "/sys/fs/cgroup/system.slice", "/sys/fs/cgroup" }), try cgroupDirs(a, "/sys/fs/cgroup", "/system.slice/runner.service"));
    try t.expectEqualDeep(@as([]const []const u8, &.{ "/sys/fs/cgroup/a", "/sys/fs/cgroup" }), try cgroupDirs(a, "/sys/fs/cgroup", "/a/"));
    try t.expectEqualDeep(@as([]const []const u8, &.{"/sys/fs/cgroup"}), try cgroupDirs(a, "/sys/fs/cgroup", "/"));
}

test "cgroup bytes: a number, `max` as no limit, and anything else refused" {
    try t.expectEqual(@as(?u64, 8 * gib), try parseCgroupBytes("8589934592\n"));
    try t.expectEqual(@as(?u64, null), try parseCgroupBytes("max\n"));
    try t.expectError(error.BadNumber, parseCgroupBytes(""));
    try t.expectError(error.BadNumber, parseCgroupBytes("8G"));
}

test "tightest limit: the smallest set limit over the cgroup and its ancestors, none when every one is `max` or absent" {
    try t.expectEqual(@as(?u64, 6 * gib), try tightestLimit(&.{ "max\n", "6442450944\n", null, "8589934592\n" }));
    try t.expectEqual(@as(?u64, 6 * gib), try tightestLimit(&.{ "6442450944\n", "8589934592\n" }));
    try t.expectEqual(@as(?u64, null), try tightestLimit(&.{ "max\n", null }));
    try t.expectEqual(@as(?u64, null), try tightestLimit(&.{}));
    try t.expectError(error.BadNumber, tightestLimit(&.{ "max\n", "6G\n" }));
}

test "memory.events: oom and oom_kill, 0 when absent, a line without a number refused" {
    try t.expectEqual(OomEvents{ .oom = 2, .oom_kill = 3 }, try parseEvents("low 0\nhigh 0\nmax 5\noom 2\noom_kill 3\noom_group_kill 0\n"));
    try t.expectEqual(OomEvents{}, try parseEvents("low 0\n\n"));
    try t.expectError(error.BadNumber, parseEvents("oom\n"));
    try t.expectError(error.BadNumber, parseEvents("oom x\n"));
}

test "disk: statfs's counts in bytes; a negative block size or a size past a u64 refused" {
    try t.expectEqual(Disk{ .free = 4096 * 10, .total = 4096 * 100 }, try diskOf(4096, 100, 10));
    try t.expectError(error.BadStatfs, diskOf(-1, 100, 10));
    try t.expectError(error.BadStatfs, diskOf(4096, std.math.maxInt(u64), 10));
    try t.expectError(error.BadStatfs, diskOf(4096, 100, std.math.maxInt(u64)));
}

test "jobs: what the usable memory holds, never above one per CPU and never below one" {
    try t.expectEqual(@as(u32, 3), jobs(4, 14 * gib, 4 * gib));
    try t.expectEqual(@as(u32, 4), jobs(4, 16 * gib, 4 * gib)); // exactly four jobs' worth
    try t.expectEqual(@as(u32, 4), jobs(4, 64 * gib, 4 * gib)); // memory for 16, CPUs for 4
    try t.expectEqual(@as(u32, 1), jobs(4, 1 * gib, 4 * gib)); // less than one job's worth still runs one
    try t.expectEqual(@as(u32, 1), jobs(4, 0, 4 * gib));
    try t.expectEqual(@as(u32, 1), jobs(0, 64 * gib, 4 * gib)); // a count of 0 CPUs still runs one
    try t.expectEqual(@as(u32, 2), jobs(2, std.math.maxInt(u64), 0)); // a figure of 0 is one byte, so the CPUs bound it
}

test "usable: the available memory, capped by the cgroup's limit when it has one" {
    const m = try parseMeminfo(meminfo_16g);
    try t.expectEqual(m.available, usable(m, null));
    try t.expectEqual(m.available, usable(m, 64 * gib));
    try t.expectEqual(@as(u64, 6 * gib), usable(m, 6 * gib));
}

test "plan: the line names every figure, and the count is the memory's at the figure per job" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const m = Machine{ .cpus = 4, .memory = try parseMeminfo(meminfo_16g), .cgroup_max = null, .disk = .{ .free = 20 * gib + gib / 2, .total = 72 * gib }, .per_job_mib = 4096 };
    const p = try plan(a, m);
    try t.expectEqual(@as(u32, 3), p.jobs);
    try t.expectEqualStrings("runner: 4 CPUs; memory 15989 MiB, available 14336 MiB, cgroup limit none; swap 4095 MiB, free 4095 MiB; disk 20.5 GiB free of 72.0 GiB; local jobs 3 (14336 MiB usable at 4096 MiB per job, at most one per CPU)", p.line);
    var capped = m;
    capped.cgroup_max = 5 * gib;
    const q = try plan(a, capped);
    try t.expectEqual(@as(u32, 1), q.jobs);
    try t.expectEqualStrings("runner: 4 CPUs; memory 15989 MiB, available 14336 MiB, cgroup limit 5120 MiB; swap 4095 MiB, free 4095 MiB; disk 20.5 GiB free of 72.0 GiB; local jobs 1 (5120 MiB usable at 4096 MiB per job, at most one per CPU)", q.line);
    var largest = m;
    largest.per_job_mib = max_per_job_mib;
    try t.expectEqual(@as(u32, 1), (try plan(a, largest)).jobs);
    try t.expectEqualStrings("--num-threads\n3\n", try argfile(a, p.jobs));
}

test "report: the peaks, the events and what is left, and `unknown` for each figure the machine does not give" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const disk = Disk{ .free = 3 * gib, .total = 72 * gib };
    const all = afterOf("15728640000\n", "2147483648\n", "oom 1\noom_kill 2\n", meminfo_16g, disk);
    try t.expectEqualStrings(
        "runner after the build: cgroup memory peak 15000 MiB, swap peak 2048 MiB, out of memory 1 time(s), 2 process(es) killed; memory available 14336 MiB, swap free 4095 MiB; disk 3.0 GiB free of 72.0 GiB",
        try report(a, all),
    );
    const none = afterOf(null, null, null, null, null);
    try t.expectEqualStrings(
        "runner after the build: cgroup memory peak unknown, swap peak unknown, out-of-memory events unknown; memory unknown; disk unknown",
        try report(a, none),
    );
    // a text that does not parse is unknown too, not 0
    const bad = afterOf("x", "max", "oom x\n", "MemTotal: 1\n", disk);
    try t.expectEqualDeep(After{ .memory_peak = null, .swap_peak = null, .events = null, .memory = null, .disk = disk }, bad);
    try t.expectEqualDeep(OomEvents{}, afterOf(null, null, "low 0\n", null, null).events.?);
}

test "args: plan with both flags in either order, and report alone" {
    const p = parseArgs(&.{ "plan", "--per-job-mib", "4096", "--out", "jobs.args" }).?;
    try t.expectEqual(@as(u64, 4096), p.plan.per_job_mib);
    try t.expectEqualStrings("jobs.args", p.plan.out);
    const q = parseArgs(&.{ "plan", "--out", "o", "--per-job-mib", "1" }).?;
    try t.expectEqual(@as(u64, 1), q.plan.per_job_mib);
    try t.expectEqualStrings("o", q.plan.out);
    try t.expect(parseArgs(&.{"report"}).? == .report);
    const top = try std.fmt.allocPrint(t.allocator, "{d}", .{max_per_job_mib});
    defer t.allocator.free(top);
    try t.expectEqual(max_per_job_mib, parseArgs(&.{ "plan", "--per-job-mib", top, "--out", "o" }).?.plan.per_job_mib);
}

test "args: a missing, repeated or unknown flag, a figure of 0, past the largest or not a number, an empty path and extra words are refused" {
    const past = try std.fmt.allocPrint(t.allocator, "{d}", .{max_per_job_mib + 1});
    defer t.allocator.free(past);
    const bad = [_][]const []const u8{
        &.{},
        &.{"plan"},
        &.{ "report", "x" },
        &.{ "plan", "--per-job-mib", "4096" },
        &.{ "plan", "--per-job-mib", "4096", "--per-job-mib", "4096" },
        &.{ "plan", "--out", "a", "--out", "b" },
        &.{ "plan", "--per-job-mib", "0", "--out", "o" },
        &.{ "plan", "--per-job-mib", past, "--out", "o" },
        &.{ "plan", "--per-job-mib", "4G", "--out", "o" },
        &.{ "plan", "--per-job-mib", "4096", "--out", "" },
        &.{ "plan", "--per-job-mib", "4096", "--jobs", "o" },
        &.{ "plan", "--per-job-mib", "4096", "--out", "o", "x" },
        &.{ "other", "--per-job-mib", "4096", "--out", "o" },
    };
    for (bad) |args| try t.expect(parseArgs(args) == null);
}
