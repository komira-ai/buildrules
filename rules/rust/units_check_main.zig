//! The entry point of units_check (units_check.zig, whose `run` is the whole command): the process's arguments and working directory,
//! then what `run` said and its status. Nothing else is here, so the tests of the library are the tests of the command.

const std = @import("std");
const C = @import("units_check.zig");

pub fn main() !u8 {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const argv = try std.process.argsAlloc(a);
    const args = try a.alloc([]const u8, argv.len - 1);
    for (argv[1..], args) |s, *d| d.* = s;
    var err = std.ArrayList(u8).empty;
    const code = try C.run(a, std.fs.cwd(), args, &err);
    std.fs.File.stderr().writeAll(err.items) catch {};
    return code;
}
