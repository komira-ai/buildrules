//! The driver of the CPU check (ci/cpu_check.zig, `//ci:cpu_check`).
//!
//! usage: cpu_check <isa.bzl> <cpuinfo>
//! Reads the level `DEFAULT_X86_64_LEVEL` of <isa.bzl> (the CI passes rules/isa.bzl) and <cpuinfo> (the CI passes /proc/cpuinfo), and exits 0 only when
//! the CPU names every flag of that level; otherwise prints the missing ones and exits 1, or exits 2 when it cannot tell which level <isa.bzl> names.
const std = @import("std");
const chk = @import("cpu_check.zig");

pub fn main() !u8 {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const argv = try std.process.argsAlloc(a);
    if (argv.len != 3) {
        std.debug.print("usage: cpu_check <isa.bzl> <cpuinfo>\n", .{});
        return 2;
    }
    const isa_bzl = try std.fs.cwd().readFileAlloc(a, argv[1], 1 << 22);
    const cpuinfo = try std.fs.cwd().readFileAlloc(a, argv[2], 1 << 22);
    const got = try chk.check(a, isa_bzl, cpuinfo);
    if (got.line.len != 0) std.debug.print("{s}\n", .{got.line});
    return got.code;
}
