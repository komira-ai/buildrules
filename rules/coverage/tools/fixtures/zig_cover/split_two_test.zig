//! A test of `listed` given two names: the arm that goes on.
const std = @import("std");
const split = @import("split.zig");

test "the first of two names is kept" {
    var out: std.ArrayList(u32) = .empty;
    defer out.deinit(std.testing.allocator);
    try split.listed(std.testing.allocator, &out, &.{ 1, 2 });
    try std.testing.expectEqualSlices(u32, &.{1}, out.items);
}
