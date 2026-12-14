//! A test of `listed` given one name: the arm that returns.
const std = @import("std");
const split = @import("split.zig");

test "one name is not kept" {
    var out: std.ArrayList(u32) = .empty;
    defer out.deinit(std.testing.allocator);
    try split.listed(std.testing.allocator, &out, &.{1});
    try std.testing.expectEqual(@as(usize, 0), out.items.len);
}
