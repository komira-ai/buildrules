//! The conformance runner's executable (runner.zig): the process's arguments and streams, and the real filesystem and processes (sys.zig).

const std = @import("std");
const runner = @import("runner.zig");
const sys = @import("sys.zig");

pub fn main() u8 {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    const a = arena.allocator();
    const argv = std.process.argsAlloc(a) catch return 2;
    var out_buf: [4096]u8 = undefined;
    var err_buf: [1024]u8 = undefined;
    var out = std.fs.File.stdout().writer(&out_buf);
    var err = std.fs.File.stderr().writer(&err_buf);
    const status = runner.entry(a, .{ .out = &out.interface, .err = &err.interface }, sys.real(), argv[1..]);
    out.interface.flush() catch {};
    err.interface.flush() catch {};
    return status;
}
