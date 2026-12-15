//! The tests of the block positions case of zig_cover_exe_test.zig: `resolve` returns the error of `check` (0), a number (5) and the value for nothing
//! found (7); no test asks `lookup` for 9, so its error arm and the error arm of `try` in `resolve` do not run.
const std = @import("std");
const arms = @import("arms.zig");

test "the error check returns is returned" {
    try std.testing.expectError(error.Refused, arms.resolve(0));
}

test "a number found is checked" {
    try std.testing.expectEqual(@as(u32, 10), try arms.resolve(5));
}

test "nothing found is 1000" {
    try std.testing.expectEqual(@as(u32, 1000), try arms.resolve(7));
}
