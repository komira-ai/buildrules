//! The program that runs one group of Buck2's test data against the engine (engine/testdata/README.md): the process's arguments and error
//! stream, given to the harness's `entry` with the real directories (sys.zig) and the engine itself.

const std = @import("std");
const testdata = @import("testdata");
const sys = @import("sys.zig");

pub fn main() u8 {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    const a = arena.allocator();
    const argv = std.process.argsAlloc(a) catch return testdata.exit_error;
    var err_buf: [4096]u8 = undefined;
    var err = std.fs.File.stderr().writer(&err_buf);
    const status = testdata.entry(a, std.heap.page_allocator, argv[1..], sys.real(), testdata.engine.real(), &err.interface);
    err.interface.flush() catch {};
    return status;
}
