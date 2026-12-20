//! query_checks (README.md): the program only gathers the process's arguments and streams and calls the library (cli.zig).

const std = @import("std");
const cli = @import("cli.zig");

pub fn main() u8 {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    const a = arena.allocator();
    const argv = std.process.argsAlloc(a) catch return cli.exit_fail;
    var out_buf: [4096]u8 = undefined;
    var err_buf: [4096]u8 = undefined;
    var out = std.fs.File.stdout().writer(&out_buf);
    var err = std.fs.File.stderr().writer(&err_buf);
    return cli.run(.{ .a = a, .cwd = std.fs.cwd(), .out = &out.interface, .err = &err.interface }, argv[1..]);
}
