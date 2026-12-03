//! graph_index (README.md): the program only gathers the process's arguments and streams and calls the library (driver.zig).

const std = @import("std");
const driver = @import("driver.zig");

pub fn main() u8 {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    const a = arena.allocator();
    const argv = std.process.argsAlloc(a) catch return 1;
    return driver.process(a, argv[1..], std.fs.File.stdout(), std.fs.File.stderr());
}
