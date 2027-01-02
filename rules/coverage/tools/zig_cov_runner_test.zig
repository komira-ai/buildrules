//! The pure parts of zig_cov_runner.zig: the shares `--shard` makes of a list of cases (and `--sweep-share` of a sweep's runs), and where a block's counter increment ends, in machine code a zig 0.15 Debug build with `-ffuzz` wrote
//! (x86_64; the bytes are copied from such a build, with the addresses they had there).

const std = @import("std");
const runner = @import("zig_cov_runner.zig");

/// The error arm of `try f()`: a register reload, then the load, add and store of the counter at its absolute address, then the arm's code.
const reload_then_absolute = [_]u8{
    0x48, 0x8b, 0x7d, 0xb0, // mov rdi, [rbp-0x50]
    0x8a, 0x04, 0x25, 0xe8, 0xe8, 0x15, 0x01, // mov al, [0x115e8e8]
    0x04, 0x01, // add al, 1
    0x88, 0x04, 0x25, 0xe8, 0xe8, 0x15, 0x01, // mov [0x115e8e8], al
    0x66, 0x8b, 0x45, 0xe0, // mov ax, [rbp-0x20]: the arm's own first instruction
    0x66, 0x89, 0x45, 0xe8,
};

/// An arm that starts with its counter, named relative to the instruction's end.
const relative = [_]u8{
    0x8a, 0x05, 0x0a, 0xfb, 0x06, 0x00, // mov al, [rip+0x6fb0a]
    0x04, 0x01, // add al, 1
    0x88, 0x05, 0x02, 0xfb, 0x06, 0x00, // mov [rip+0x6fb02], al
    0x0f, 0xb7, 0x45, 0xf4, // movzx eax, word [rbp-0xc]
};

test "after a register reload, the counter's absolute load and store: the address after the store" {
    try std.testing.expectEqual(@as(?usize, 0x1040a22 + 20), runner.afterCounter(&reload_then_absolute, 0x1040a22, 0x115e8e8));
}

test "a counter named relative to the end of each instruction: the address after the store" {
    // 0x10f0024 + 6 + 0x6fb0a and 0x10f0024 + 14 + 0x6fb02 are both 0x115fb34.
    try std.testing.expectEqual(@as(?usize, 0x10f0024 + 14), runner.afterCounter(&relative, 0x10f0024, 0x115fb34));
}

test "another block's counter is not this block's: the code names no counter of the block, and the caller keeps the block's address" {
    try std.testing.expectEqual(@as(?usize, null), runner.afterCounter(&reload_then_absolute, 0x1040a22, 0x115e8e9));
    try std.testing.expectEqual(@as(?usize, null), runner.afterCounter(&relative, 0x10f0024, 0x115fb35));
    // The same bytes at another address: the relative names point elsewhere.
    try std.testing.expectEqual(@as(?usize, null), runner.afterCounter(&relative, 0x10f0025, 0x115fb34));
}

test "one instruction that increments the byte in place: the address after it" {
    // inc byte [0x115e8e8]; then a return.
    const in_place = [_]u8{ 0xfe, 0x04, 0x25, 0xe8, 0xe8, 0x15, 0x01, 0xc3 };
    try std.testing.expectEqual(@as(?usize, 0x2000 + 7), runner.afterCounter(&in_place, 0x2000, 0x115e8e8));
}

test "code shorter than a displacement, or cut inside the store: nothing past its end is read" {
    try std.testing.expectEqual(@as(?usize, null), runner.afterCounter(&.{}, 0x1000, 0x115e8e8));
    try std.testing.expectEqual(@as(?usize, null), runner.afterCounter(reload_then_absolute[0..3], 0x1040a22, 0x115e8e8));
    // The load is whole and the store's displacement is not: the load's end, as for an increment in place.
    try std.testing.expectEqual(@as(?usize, 0x1040a22 + 11), runner.afterCounter(reload_then_absolute[0..19], 0x1040a22, 0x115e8e8));
    // The store's displacement is the last four bytes.
    try std.testing.expectEqual(@as(?usize, 0x1040a22 + 20), runner.afterCounter(reload_then_absolute[0..20], 0x1040a22, 0x115e8e8));
}

test "a relative displacement that points backwards" {
    // mov al, [rip-0x10] at 0x5000: names 0x5000 + 6 - 0x10; the store mov [rip-0x18] at 0x5008 names 0x5008 + 6 - 0x18, the same byte.
    const backwards = [_]u8{ 0x8a, 0x05, 0xf0, 0xff, 0xff, 0xff, 0x04, 0x01, 0x88, 0x05, 0xe8, 0xff, 0xff, 0xff, 0xc3 };
    try std.testing.expectEqual(@as(?usize, 0x5000 + 14), runner.afterCounter(&backwards, 0x5000, 0x5000 + 6 - 0x10));
}

test "the two references back to back: the address after the second" {
    // Two displacements naming the counter, with no byte between them, then a return.
    const adjacent = [_]u8{ 0x88, 0x04, 0x25, 0xe8, 0xe8, 0x15, 0x01, 0xe8, 0xe8, 0x15, 0x01, 0xc3 };
    try std.testing.expectEqual(@as(?usize, 0x3000 + 11), runner.afterCounter(&adjacent, 0x3000, 0x115e8e8));
}

test "the window: to the end of the executable segment that holds the address, at most counter_window bytes, none outside every segment" {
    const segments = [_]runner.Segment{ .{ .start = 0x1000, .end = 0x2000 }, .{ .start = 0x8000, .end = 0x8100 } };
    try std.testing.expectEqual(@as(usize, runner.counter_window), runner.windowAt(&segments, 0x1000));
    try std.testing.expectEqual(@as(usize, runner.counter_window), runner.windowAt(&segments, 0x2000 - runner.counter_window));
    try std.testing.expectEqual(@as(usize, runner.counter_window - 1), runner.windowAt(&segments, 0x2000 - runner.counter_window + 1));
    try std.testing.expectEqual(@as(usize, 1), runner.windowAt(&segments, 0x1fff));
    try std.testing.expectEqual(@as(usize, 0x10), runner.windowAt(&segments, 0x80f0));
    // The end of a segment, a gap between two, and an address of 0 are in none.
    try std.testing.expectEqual(@as(usize, 0), runner.windowAt(&segments, 0x2000));
    try std.testing.expectEqual(@as(usize, 0), runner.windowAt(&segments, 0x5000));
    try std.testing.expectEqual(@as(usize, 0), runner.windowAt(&segments, 0));
    try std.testing.expectEqual(@as(usize, 0), runner.windowAt(&.{}, 0x1000));
}

test "--shard: the shares of a list hold every case once, whatever the number of shares and of cases" {
    for (1..9) |n| {
        for (0..20) |index| {
            var held: usize = 0;
            for (1..n + 1) |k| held += @intFromBool((runner.Shard{ .k = k, .n = n }).holds(index));
            try std.testing.expectEqual(@as(usize, 1), held);
        }
    }
}

test "--shard: a share holds every n-th case from its own, and is empty when its number is past the last case" {
    const second: runner.Shard = .{ .k = 2, .n = 3 };
    for (0..7, [_]bool{ false, true, false, false, true, false, false }) |index, want| try std.testing.expectEqual(want, second.holds(index));
    // Three cases in four shares: the fourth has none, the third one.
    for (0..3) |index| try std.testing.expect(!(runner.Shard{ .k = 4, .n = 4 }).holds(index));
    try std.testing.expect((runner.Shard{ .k = 3, .n = 4 }).holds(2));
}

test "--shard: k/n is read, and a text that is not one, a share of 0 and a share past the number of shares are not" {
    try std.testing.expectEqual(@as(?runner.Shard, .{ .k = 2, .n = 7 }), runner.parseShard("2/7"));
    try std.testing.expectEqual(@as(?runner.Shard, .{ .k = 1, .n = 1 }), runner.parseShard("1/1"));
    try std.testing.expectEqual(@as(?runner.Shard, .{ .k = 7, .n = 7 }), runner.parseShard("7/7"));
    for ([_][]const u8{ "", "2", "/", "2/", "/7", "0/7", "8/7", "0/0", "-1/7", "2/7/9", "a/b" }) |text| {
        try std.testing.expectEqual(@as(?runner.Shard, null), runner.parseShard(text));
    }
}

test "sweepShare: every run of a sweep when --sweep-share is not given" {
    try std.testing.expectEqual(runner.Shard{ .k = 1, .n = 1 }, runner.sweepShare());
    // The share of the whole sweep holds every run.
    for (0..20) |index| try std.testing.expect(runner.sweepShare().holds(index));
}

test "skipIndex: only a case of exactly the listed name is left out, the first entry that names it; a prefix, a longer name or no list leaves it in" {
    const skips = [_][]const u8{ "a_test.test.one", "a_test.test.two", "a_test.test.one" };
    try std.testing.expectEqual(@as(?usize, 0), runner.skipIndex(&skips, "a_test.test.one"));
    try std.testing.expectEqual(@as(?usize, 1), runner.skipIndex(&skips, "a_test.test.two"));
    try std.testing.expectEqual(@as(?usize, null), runner.skipIndex(&skips, "a_test.test.on"));
    try std.testing.expectEqual(@as(?usize, null), runner.skipIndex(&skips, "a_test.test.one more"));
    try std.testing.expectEqual(@as(?usize, null), runner.skipIndex(&.{}, "a_test.test.one"));
}
