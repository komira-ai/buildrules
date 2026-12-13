//! The tests of split_one_test.zig and split_two_test.zig in one executable.
const std = @import("std");
const split = @import("split.zig");

test "one name is not kept" {
    var out: std.ArrayList(u32) = .empty;
    defer out.deinit(std.testing.allocator);
    try split.listed(std.testing.allocator, &out, &.{1});
    try std.testing.expectEqual(@as(usize, 0), out.items.len);
}

test "the first of two names is kept" {
    var out: std.ArrayList(u32) = .empty;
    defer out.deinit(std.testing.allocator);
    try split.listed(std.testing.allocator, &out, &.{ 1, 2 });
    try std.testing.expectEqualSlices(u32, &.{1}, out.items);
}
