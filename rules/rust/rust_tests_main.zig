//! The entry point of rust_tests (rust_tests.zig, whose `run` is the whole command): the process's arguments and working directory, then
//! what `run` said on stdout and stderr, and its status. Nothing else is here, so the tests of the library are the tests of the command;
//! rust_tests_exe_test.zig starts the built executable to hold this file to them.

const std = @import("std");
const R = @import("rust_tests.zig");

pub fn main() !u8 {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const argv = try std.process.argsAlloc(a);
    const args = try a.alloc([]const u8, argv.len - 1);
    for (argv[1..], args) |s, *d| d.* = s;
    var out = std.ArrayList(u8).empty;
    var err = std.ArrayList(u8).empty;
    const code = try R.run(a, std.fs.cwd(), args, &out, &err);
    std.fs.File.stdout().writeAll(out.items) catch {};
    std.fs.File.stderr().writeAll(err.items) catch {};
    return code;
}
