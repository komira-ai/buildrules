//! The golden test driver's program: forwards its arguments to `golden.run` (golden.zig), which holds all of its logic and its tests.

const std = @import("std");
const golden = @import("golden");

pub fn main() u8 {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    const a = arena.allocator();
    const args = std.process.argsAlloc(a) catch return 1;
    var out_buf: [4096]u8 = undefined;
    var err_buf: [4096]u8 = undefined;
    var out = std.fs.File.stdout().writer(&out_buf);
    var err = std.fs.File.stderr().writer(&err_buf);
    const code = golden.run(a, args[1..], &out.interface, &err.interface);
    out.interface.flush() catch {};
    err.interface.flush() catch {};
    return code;
}
