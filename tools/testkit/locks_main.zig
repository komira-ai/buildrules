//! The driver of the check that no test takes the owner's read or search away from a path itself (tools/testkit/locks_check.zig,
//! `//ci:tests_lock_outside_checkout`). It forwards the command line to `cli` there, which its unit tests hold:
//! `locks <out> [--require <path>]... (<path> <file>)...`. It writes the report to <out> unless the command line was refused, prints the
//! same text, and exits with the status `cli` gives (0 green, 1 red, 2 a refused command line).
const std = @import("std");
const chk = @import("locks_check.zig");

fn read(a: std.mem.Allocator, file: []const u8) anyerror![]const u8 {
    return std.fs.cwd().readFileAlloc(a, file, 64 << 20);
}

pub fn main() !u8 {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const argv = try std.process.argsAlloc(a);
    const o = try chk.cli(a, argv[1..], read);
    if (o.out) |path| try std.fs.cwd().writeFile(.{ .sub_path = path, .data = o.text });
    std.debug.print("{s}", .{o.text});
    return o.code;
}
