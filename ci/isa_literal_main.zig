//! The driver of the check that no rule hard-codes an x86-64 level outside rules/isa.bzl (ci/isa_literal_check.zig, `//ci:x86_64_level_only_in_isa_bzl`).
//! It forwards the command line to `cli` there, which its unit tests hold: `isa_literal <out> [--require <path>]... (<path> <file>)...`. It writes the
//! report to <out> unless the command line was refused, prints the same text, and exits with the status `cli` gives (0 green, 1 red, 2 a refused command line).
const std = @import("std");
const chk = @import("isa_literal_check.zig");

fn read(a: std.mem.Allocator, file: []const u8) anyerror![]const u8 {
    return std.fs.cwd().readFileAlloc(a, file, 64 << 20);
}

pub fn main() !u8 {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const argv = try std.process.argsAlloc(a);
    const o = try chk.cli(a, argv[1..], read);
    if (o.out) |path| try std.fs.cwd().writeFile(path, o.text);
    std.debug.print("{s}", .{o.text});
    return o.code;
}
