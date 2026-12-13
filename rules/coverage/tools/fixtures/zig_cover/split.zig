//! The code of the merge case of zig_cover_exe_test.zig: `listed` returns at once for fewer than two names and keeps the first of two or more.
//! The arm that returns and the arm that goes on are two blocks the compiler places at one source position, so a test of one name and a test of
//! two names, each in an executable of its own, each run one of the two.
const std = @import("std");

pub fn listed(gpa: std.mem.Allocator, out: *std.ArrayList(u32), names: []const u32) error{OutOfMemory}!void {
    if (names.len < 2) return;
    try out.append(gpa, names[0]);
}
