//! node_stub: stands in for node in the tests of run.zig (run_test.zig), so that what npm_run does around a command can be read back
//! without node. It appends one line to the file named by its environment's LOG: its arguments, `cwd=<its working directory>`, and every
//! variable of its environment, sorted, as ` NAME=value`. Then it acts on each argument in order:
//!
//!   --cat=PATH        appends ` PATH:<its bytes>` to the line (before it is written)
//!   --mode=PATH       appends ` PATH:<its permission bits in octal>`
//!   --write=PATH      writes `built` to PATH, making its directories
//!   --exec=PATH       the same, mode 0755
//!   --link=PATH       makes PATH a symbolic link to `elsewhere`
//!   --kill            kills itself with SIGKILL
//!   --exit=N          exits N
//!
//! and otherwise exits 0. Every other argument is only logged.
const std = @import("std");

pub fn main() !u8 {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    const a = arena.allocator();
    const args = try std.process.argsAlloc(a);
    var env = try std.process.getEnvMap(a);
    const cwd = std.fs.cwd();
    var line = std.ArrayList(u8).empty;
    for (args[1..], 0..) |x, i| {
        if (i > 0) try line.append(a, ' ');
        try line.appendSlice(a, x);
    }
    try line.appendSlice(a, " cwd=");
    try line.appendSlice(a, try std.process.getCwdAlloc(a));
    var names = std.ArrayList([]const u8).empty;
    var it = env.iterator();
    while (it.next()) |e| try names.append(a, e.key_ptr.*);
    std.mem.sort([]const u8, names.items, {}, struct {
        fn lt(_: void, x: []const u8, y: []const u8) bool {
            return std.mem.lessThan(u8, x, y);
        }
    }.lt);
    for (names.items) |n| try line.writer(a).print(" {s}={s}", .{ n, env.get(n).? });
    for (args[1..]) |x| {
        if (std.mem.startsWith(u8, x, "--cat=")) {
            try line.writer(a).print(" {s}:{s}", .{ x[6..], try cwd.readFileAlloc(a, x[6..], 1 << 20) });
        } else if (std.mem.startsWith(u8, x, "--mode=")) {
            const st = try cwd.statFile(x[7..]);
            try line.writer(a).print(" {s}:{o}", .{ x[7..], st.mode & 0o777 });
        }
    }
    try line.append(a, '\n');
    if (env.get("LOG")) |log| {
        const f = try cwd.createFile(log, .{ .truncate = false });
        defer f.close();
        try f.seekFromEnd(0);
        try f.writeAll(line.items);
    }
    for (args[1..]) |x| {
        if (std.mem.startsWith(u8, x, "--write=") or std.mem.startsWith(u8, x, "--exec=")) {
            const p = x[std.mem.indexOfScalar(u8, x, '=').? + 1 ..];
            if (std.fs.path.dirname(p)) |d| try cwd.makePath(d);
            try cwd.writeFile(.{ .sub_path = p, .data = "built\n", .flags = .{ .mode = if (x[2] == 'e') 0o755 else 0o644 } });
        } else if (std.mem.startsWith(u8, x, "--link=")) {
            if (std.fs.path.dirname(x[7..])) |d| try cwd.makePath(d);
            try cwd.symLink("elsewhere", x[7..], .{});
        } else if (std.mem.eql(u8, x, "--kill")) {
            try std.posix.raise(std.posix.SIG.KILL);
        } else if (std.mem.startsWith(u8, x, "--exit=")) {
            return try std.fmt.parseInt(u8, x[7..], 10);
        }
    }
    return 0;
}
