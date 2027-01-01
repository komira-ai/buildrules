//! A test that never ends: it waits for a byte on a pipe whose write end it holds itself, so neither a byte nor the end of the file can come.
//! zig_cover must stop it at its limit and say where the run was.
const std = @import("std");
const mini = @import("mini.zig");

test "waits on a pipe for ever" {
    try std.testing.expectEqualStrings("zero", mini.classify(0));
    const p = try std.posix.pipe();
    var b: [1]u8 = undefined;
    _ = try std.posix.read(p[0], &b);
}
