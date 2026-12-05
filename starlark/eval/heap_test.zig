//! The budget and the counting allocator (heap.zig), directly: allocation, growth and shrinking in place, moving, freeing, and a refusal
//! past the cap recorded with what was needed; and the countdown the tests refuse one allocation with.

const std = @import("std");
const t = std.testing;
const heap = @import("starlark_eval").heap;

test "allocations count against the budget and frees give them back" {
    var budget: heap.Budget = .{ .cap = null };
    var c: heap.Counting = .{ .backing = t.allocator, .budget = &budget };
    const a = c.allocator();
    const x = try a.alloc(u8, 10);
    try t.expectEqual(@as(usize, 10), budget.held);
    a.free(x);
    try t.expectEqual(@as(usize, 0), budget.held);
    try t.expectEqual(@as(?usize, null), budget.refused);
}

test "an allocation past the cap is refused, and the budget records the bytes it would have held" {
    var budget: heap.Budget = .{ .cap = 16 };
    var c: heap.Counting = .{ .backing = t.allocator, .budget = &budget };
    const a = c.allocator();
    const x = try a.alloc(u8, 10);
    defer a.free(x);
    try t.expectError(error.OutOfMemory, a.alloc(u8, 7));
    try t.expectEqual(@as(?usize, 17), budget.refused);
    const y = try a.alloc(u8, 6);
    defer a.free(y);
    try t.expectEqual(@as(usize, 16), budget.held);
}

test "growing in place and moving count the difference; a growth past the cap is refused, a shrink never is" {
    var budget: heap.Budget = .{ .cap = 100 };
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var c: heap.Counting = .{ .backing = arena.allocator(), .budget = &budget };
    const a = c.allocator();
    var x = try a.alloc(u8, 10);
    // The arena grows its last allocation in place.
    try t.expect(a.resize(x, 20));
    x = x.ptr[0..20];
    try t.expectEqual(@as(usize, 20), budget.held);
    try t.expect(!a.resize(x, 200));
    try t.expectEqual(@as(?usize, 200), budget.refused);
    try t.expect(a.resize(x, 5));
    x = x.ptr[0..5];
    try t.expectEqual(@as(usize, 5), budget.held);
    x = a.remap(x, 30).?;
    try t.expectEqual(@as(usize, 30), budget.held);
    try t.expectEqual(@as(?[]u8, null), a.remap(x, 500));
    // An allocation that is not the arena's last cannot grow in place, under the cap or not.
    const y = try a.alloc(u8, 1);
    try t.expect(!a.resize(x, 40));
    try t.expectEqual(@as(?[]u8, null), a.remap(x, 40));
    try t.expectEqual(@as(usize, 31), budget.held);
    a.free(y);
    a.free(x);
    try t.expectEqual(@as(usize, 0), budget.held);
}

test "fail_after refuses every allocation and growth after that many, as out of memory and not as the cap" {
    var budget: heap.Budget = .{ .cap = null, .fail_after = 1 };
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var c: heap.Counting = .{ .backing = arena.allocator(), .budget = &budget };
    const a = c.allocator();
    const x = try a.alloc(u8, 4);
    try t.expect(!budget.exhausted);
    // The arena could grow its last allocation in place; the budget refuses it.
    try t.expect(!a.resize(x, 8));
    try t.expect(budget.exhausted);
    try t.expectError(error.OutOfMemory, a.alloc(u8, 4));
    try t.expectEqual(@as(?[]u8, null), a.remap(x, 16));
    try t.expectEqual(@as(?usize, null), budget.refused);
    // A shrink is never refused.
    try t.expect(a.resize(x, 2));
    try t.expectEqual(@as(usize, 2), budget.held);
}
