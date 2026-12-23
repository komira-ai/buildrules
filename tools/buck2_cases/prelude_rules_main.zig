//! The program that writes the rules Buck2 gives a build file from its prelude: the process's arguments and error stream, given to
//! prelude_rules.zig's `entry`.

const std = @import("std");
const prelude_rules = @import("prelude_rules.zig");

pub fn main() u8 {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    const a = arena.allocator();
    const argv = std.process.argsAlloc(a) catch return 1;
    var err_buf: [4096]u8 = undefined;
    var err = std.fs.File.stderr().writer(&err_buf);
    const status = prelude_rules.entry(a, argv[1..], &err.interface);
    err.interface.flush() catch {};
    return status;
}
