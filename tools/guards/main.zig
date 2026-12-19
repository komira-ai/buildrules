//! `guards`: forwards its command line to cli.zig, with the standard streams and the files of the working directory.

const std = @import("std");
const cli = @import("cli.zig");

pub fn main() !u8 {
    var arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
    defer arena.deinit();
    const argv = try std.process.argsAlloc(arena.allocator());
    var out_buf: [4096]u8 = undefined;
    var err_buf: [1024]u8 = undefined;
    var out = std.fs.File.stdout().writer(&out_buf);
    var err = std.fs.File.stderr().writer(&err_buf);
    const code = cli.run(.{ .arena = arena.allocator(), .out = &out.interface, .err = &err.interface, .files = cli.cwd_files }, argv[1..]);
    try out.interface.flush();
    try err.interface.flush();
    return code;
}
