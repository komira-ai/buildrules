//! What zig_cover prints when its run under kcov passes its time limit (`--limit-s`), read before anything is killed: which test was running,
//! and every process of the run with its state, its tracer and where it waits in the kernel. A hang under kcov is two processes that wait on each
//! other (kcov traces the test and every process it starts, and a traced process that stops waits for its tracer), and these are the fields that
//! show who waits on whom.
//!
//!   hang limit: <label> did not finish within <N> s and was stopped; ... (the line every hang limit of these rules prints, rules/gate/supervise.zig)
//!   zig_cover: the test running at the limit: <name>
//!   zig_cover: the processes of the run at the limit, below the one zig_cover started (pid ppid state tracer wchan name):
//!   zig_cover:   <pid> <ppid> <State of /proc/<pid>/status> tracer <TracerPid> wchan <wchan> <Name>
//!   zig_cover:     ...                    (two spaces more per generation)
//!   zig_cover: the last output of the run:
//!   <the last bytes of the run's stdout and stderr>
//!
//! The test is the one the runner (zig_cov_runner.zig, or zig's own) last announced with `<i>/<n> <name>...` and did not end with `OK`, `SKIP`,
//! `FAIL` or `NOT UNDER KCOV`; a run between two tests names the last one that ended, and a run that announced none says so.

const std = @import("std");

pub const Proc = struct {
    pid: i32,
    ppid: i32,
    /// The `State:` of /proc/<pid>/status, as the kernel writes it: `S (sleeping)`, `t (tracing stop)`.
    state: []const u8,
    /// The `TracerPid:` of /proc/<pid>/status: 0 when nothing traces the process.
    tracer: i32,
    /// /proc/<pid>/wchan: the kernel function the process sleeps in, `0` when it runs; `?` when it could not be read.
    wchan: []const u8,
    name: []const u8,
};

/// One /proc/<pid>/status; null when it has no `Pid:` line. `wchan` is left `?` (it is another file).
pub fn parseStatus(text: []const u8) ?Proc {
    var p = Proc{ .pid = 0, .ppid = 0, .state = "?", .tracer = 0, .wchan = "?", .name = "?" };
    var have_pid = false;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        const colon = std.mem.indexOfScalar(u8, line, ':') orelse continue;
        const key = line[0..colon];
        const val = std.mem.trim(u8, line[colon + 1 ..], " \t");
        if (std.mem.eql(u8, key, "Pid")) {
            p.pid = std.fmt.parseInt(i32, val, 10) catch return null;
            have_pid = true;
        } else if (std.mem.eql(u8, key, "PPid")) {
            p.ppid = std.fmt.parseInt(i32, val, 10) catch 0;
        } else if (std.mem.eql(u8, key, "TracerPid")) {
            p.tracer = std.fmt.parseInt(i32, val, 10) catch 0;
        } else if (std.mem.eql(u8, key, "State")) {
            p.state = val;
        } else if (std.mem.eql(u8, key, "Name")) {
            p.name = val;
        }
    }
    return if (have_pid) p else null;
}

fn isPid(name: []const u8) bool {
    if (name.len == 0) return false;
    for (name) |c| if (c < '0' or c > '9') return false;
    return true;
}

/// Every process of the directory `proc` (the system's /proc; a test gives a directory of its own), each with its wchan. A process that exits
/// while it is read is left out; a wchan that cannot be read is `?`.
pub fn readProcs(a: std.mem.Allocator, proc: std.fs.Dir) ![]Proc {
    var out = std.ArrayList(Proc).empty;
    var it = proc.iterate();
    while (try it.next()) |e| {
        if (!isPid(e.name)) continue;
        var sub = proc.openDir(e.name, .{}) catch continue;
        defer sub.close();
        const status = sub.readFileAlloc(a, "status", 1 << 16) catch continue;
        var p = parseStatus(status) orelse continue;
        if (sub.readFileAlloc(a, "wchan", 4096)) |w| {
            const trimmed = std.mem.trim(u8, w, " \t\n");
            if (trimmed.len != 0) p.wchan = trimmed;
        } else |_| {}
        try out.append(a, p);
    }
    return out.toOwnedSlice(a);
}

pub const Row = struct { depth: usize, proc: Proc };

fn lessPid(_: void, x: Proc, y: Proc) bool {
    return x.pid < y.pid;
}

/// `root` and every process below it, by parent pid: root first, each process followed by its children in pid order, `depth` the generations
/// below root. Empty when root is not in `procs`.
pub fn tree(a: std.mem.Allocator, procs: []const Proc, root: i32) ![]Row {
    const sorted = try a.dupe(Proc, procs);
    std.mem.sort(Proc, sorted, {}, lessPid);
    var out = std.ArrayList(Row).empty;
    for (sorted) |p| {
        if (p.pid == root) {
            try out.append(a, .{ .depth = 0, .proc = p });
            break;
        }
    }
    // Depth first: the children of the row at `i` go right after it. A pid is listed once, so a parent loop in a torn reading cannot repeat.
    var i: usize = 0;
    while (i < out.items.len) : (i += 1) {
        const parent = out.items[i];
        var at = i + 1;
        while (at < out.items.len and out.items[at].depth > parent.depth) at += 1;
        for (sorted) |p| {
            if (p.ppid != parent.proc.pid or p.pid == parent.proc.pid) continue;
            var listed = false;
            for (out.items) |r| listed = listed or r.proc.pid == p.pid;
            if (listed) continue;
            try out.insert(a, at, .{ .depth = parent.depth + 1, .proc = p });
            at += 1;
        }
    }
    return out.toOwnedSlice(a);
}

pub const Current = union(enum) {
    /// No `<i>/<n> <name>...` in the output.
    none,
    /// Announced and not ended: the test that was running.
    running: []const u8,
    /// Every announced test ended; the last one.
    after: []const u8,
};

/// The test the output says was running (module comment). The announcement is a line that starts with `<digits>/<digits> `; the name runs to
/// the first `...` after it (a test's own output may follow on the same line, or on the next lines).
pub fn currentTest(output: []const u8) Current {
    var last: ?[]const u8 = null;
    var last_rest: []const u8 = "";
    var start: usize = 0;
    while (start < output.len) {
        const end = std.mem.indexOfScalarPos(u8, output, start, '\n') orelse output.len;
        const line = output[start..end];
        if (announcement(line)) |name_end| {
            last = line[0..name_end];
            last_rest = output[@min(start + name_end + 3, output.len)..];
        }
        start = end + 1;
    }
    const a = last orelse return .none;
    const name = a[std.mem.indexOfScalar(u8, a, ' ').? + 1 ..];
    for ([_][]const u8{ "OK\n", "SKIP\n", "FAIL (", "NOT UNDER KCOV\n" }) |verdict| {
        if (std.mem.indexOf(u8, last_rest, verdict) != null) return .{ .after = name };
    }
    return .{ .running = name };
}

/// The index of the `...` that ends the test name of an announcement line, or null when the line is none.
fn announcement(line: []const u8) ?usize {
    var i: usize = 0;
    while (i < line.len and std.ascii.isDigit(line[i])) i += 1;
    if (i == 0 or i >= line.len or line[i] != '/') return null;
    i += 1;
    const d = i;
    while (i < line.len and std.ascii.isDigit(line[i])) i += 1;
    if (i == d or i >= line.len or line[i] != ' ') return null;
    const dots = std.mem.indexOfPos(u8, line, i + 1, "...") orelse return null;
    return dots;
}

/// How many bytes of the run's output the report ends with.
pub const tail_bytes = 4096;

/// The report (module comment). `hang_line` is the one line of the hang limit, newline included.
pub fn render(a: std.mem.Allocator, hang_line: []const u8, rows: []const Row, output: []const u8) ![]u8 {
    var o = std.ArrayList(u8).empty;
    try o.appendSlice(a, hang_line);
    switch (currentTest(output)) {
        .none => try o.appendSlice(a, "zig_cover: no test had started at the limit\n"),
        .running => |n| try o.print(a, "zig_cover: the test running at the limit: {s}\n", .{n}),
        .after => |n| try o.print(a, "zig_cover: no test was running at the limit; the last to end was: {s}\n", .{n}),
    }
    if (rows.len == 0) {
        try o.appendSlice(a, "zig_cover: the processes of the run could not be read: the one zig_cover started is not in /proc\n");
    } else {
        try o.appendSlice(a, "zig_cover: the processes of the run at the limit, below the one zig_cover started (pid ppid state tracer wchan name):\n");
        for (rows) |r| {
            try o.appendSlice(a, "zig_cover:   ");
            try o.appendNTimes(a, ' ', 2 * r.depth);
            try o.print(a, "{d} {d} {s} tracer {d} wchan {s} {s}\n", .{ r.proc.pid, r.proc.ppid, r.proc.state, r.proc.tracer, r.proc.wchan, r.proc.name });
        }
    }
    try o.appendSlice(a, "zig_cover: the last output of the run:\n");
    const tail = output[output.len -| tail_bytes..];
    try o.appendSlice(a, tail);
    if (tail.len != 0 and tail[tail.len - 1] != '\n') try o.append(a, '\n');
    return o.toOwnedSlice(a);
}
