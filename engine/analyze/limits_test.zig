//! The limits of one analysis: their defaults, and the two flags that set them, a malformed value refused naming the flag.

const std = @import("std");
const limits = @import("limits.zig");
const Limits = limits.Limits;
const t = std.testing;

test "limits: the defaults are 200000000 steps and 2 GiB (defect: a default that stops no runaway rule, or every real one)" {
    const l: Limits = .{};
    try t.expectEqual(@as(u64, 200_000_000), l.max_steps);
    try t.expectEqual(@as(usize, 2 * 1024 * 1024 * 1024), l.max_bytes);
}

test "limits: --analysis-max-steps and --analysis-max-bytes set their cap; any other argument is not theirs (defect: a flag read as the other)" {
    var l: Limits = .{};
    var r: Limits.Refusal = .{};
    try t.expect(try l.flag("--analysis-max-steps=1000", &r));
    try t.expectEqual(@as(u64, 1000), l.max_steps);
    try t.expectEqual(Limits.default_max_bytes, l.max_bytes);
    try t.expect(try l.flag("--analysis-max-bytes=4096", &r));
    try t.expectEqual(@as(usize, 4096), l.max_bytes);
    try t.expectEqual(@as(u64, 1000), l.max_steps);
    for ([_][]const u8{ "--analysis-max-steps", "--analysis-max-stepsx=1", "--analysis-max", "-analysis-max-steps=1", "--analysis-max-bytes", "" }) |arg| {
        try t.expect(!try l.flag(arg, &r));
    }
    try t.expectEqual(@as(u64, 1000), l.max_steps);
    try t.expectEqual(@as(usize, 4096), l.max_bytes);
}

test "limits: a value that is not a number of at least 1 that fits is refused, naming the flag and the value (defect: a cap of 0 or a silent default)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const cases = [_][2][]const u8{
        .{ "--analysis-max-steps=", "--analysis-max-steps: `` is not a number of at least 1" },
        .{ "--analysis-max-steps=0", "--analysis-max-steps: `0` is not a number of at least 1" },
        .{ "--analysis-max-steps=-5", "--analysis-max-steps: `-5` is not a number of at least 1" },
        .{ "--analysis-max-steps=+5", "--analysis-max-steps: `+5` is not a number of at least 1" },
        .{ "--analysis-max-steps=1e9", "--analysis-max-steps: `1e9` is not a number of at least 1" },
        .{ "--analysis-max-steps=18446744073709551616", "--analysis-max-steps: `18446744073709551616` is not a number of at least 1" },
        .{ "--analysis-max-bytes=12k", "--analysis-max-bytes: `12k` is not a number of at least 1" },
        .{ "--analysis-max-bytes=", "--analysis-max-bytes: `` is not a number of at least 1" },
        .{ "--analysis-max-bytes=0", "--analysis-max-bytes: `0` is not a number of at least 1" },
        .{ "--analysis-max-bytes=18446744073709551616", "--analysis-max-bytes: `18446744073709551616` is not a number of at least 1" },
    };
    for (cases) |c| {
        var l: Limits = .{};
        var r: Limits.Refusal = .{};
        try t.expectError(error.InvalidFlag, l.flag(c[0], &r));
        try t.expectEqualStrings(c[1], try limits.message(arena.allocator(), r));
        try t.expectEqual(Limits{}, l);
    }
    // The largest value that fits is taken.
    var l: Limits = .{};
    var r: Limits.Refusal = .{};
    try t.expect(try l.flag("--analysis-max-steps=18446744073709551615", &r));
    try t.expectEqual(std.math.maxInt(u64), l.max_steps);
}
