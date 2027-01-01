//! The program that writes what the build files of a fixture project print as Buck2 loads them: the process's arguments and error stream,
//! given to prelude_prints.zig's `entry`.

const std = @import("std");
const prelude_prints = @import("prelude_prints.zig");

pub fn main() u8 {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    const a = arena.allocator();
    const argv = std.process.argsAlloc(a) catch return 1;
    var err_buf: [4096]u8 = undefined;
    var err = std.fs.File.stderr().writer(&err_buf);
    const status = prelude_prints.entry(a, argv[1..], &err.interface);
    err.interface.flush() catch {};
    return status;
}
