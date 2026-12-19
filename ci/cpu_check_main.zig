//! The driver of the CPU check (ci/cpu_check.zig, `//ci:cpu_check`).
//!
//! usage: cpu_check <cpuinfo>
//! Reads <cpuinfo> (the CI passes /proc/cpuinfo) and exits 0 only when it names every x86-64-v3 flag; otherwise prints the missing ones and exits 1.
const std = @import("std");
const chk = @import("cpu_check.zig");

pub fn main() !u8 {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const argv = try std.process.argsAlloc(a);
    if (argv.len != 2) {
        std.debug.print("usage: cpu_check <cpuinfo>\n", .{});
        return 2;
    }
    const text = try std.fs.cwd().readFileAlloc(a, argv[1], 1 << 22);
    const line = try chk.report(a, try chk.missing(a, text, &chk.x86_64_v3));
    if (line.len == 0) return 0;
    std.debug.print("{s}\n", .{line});
    return 1;
}
