//! The sweep of the kit (testkit.zig) in shares: the runs the coverage runner's `--sweep-share` spreads over several programs
//! (rules/coverage/tools/zig_cov_runner.zig). Together the shares make every run of the whole sweep, each share a bounded part of them, and a
//! share ends as the whole sweep ends. Counted in runs, not timed.

const std = @import("std");
const t = std.testing;
const kit = @import("testkit.zig");

/// A program whose runs allocate: a function, a list built in a loop, and a dict.
const program =
    \\def build(n):
    \\    out = []
    \\    for i in range(n):
    \\        out.append({"i": i, "s": str(i)})
    \\    return out
    \\assert_eq(len(build(6)), 6)
    \\assert_eq(build(2)[1]["s"], "1")
;

/// The runs of the whole sweep of `program`: one for each allocation the program makes, and the run that refuses none.
fn wholeRuns(a: std.mem.Allocator, full: kit.Ran) !usize {
    return kit.sweepShare(a, program, .{}, full, .{});
}

test "the whole sweep: one run for each allocation and the run that makes them all" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const full = try kit.run(a, program, .{ .sweep = false });
    try t.expectEqual(@as(?kit.eval.interp.Error, null), full.err);
    const runs = try wholeRuns(a, full);
    // The program allocates (a list, dicts, strings), so the sweep is more than its last run.
    try t.expect(runs > 10);
}

test "n shares make every run of the whole sweep, and each also makes the run that ends it" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const full = try kit.run(a, program, .{ .sweep = false });
    const whole = try wholeRuns(a, full);
    // The runs that refuse an allocation, spread over the shares; each share ends with a run that refuses none.
    const refusing = whole - 1;
    for (1..8) |n| {
        var sum: usize = 0;
        for (0..n) |first| {
            const runs = try kit.sweepShare(a, program, .{}, full, .{ .first = first, .stride = n });
            // The runs at first, first + n, ... below `refusing`, and the one that ends the share.
            const own = if (first < refusing) (refusing - first + n - 1) / n else 0;
            try t.expectEqual(own + 1, runs);
            // Bounded: no share makes more than its n-th of the refusing runs, rounded up, and its last run.
            try t.expect(runs <= (refusing + n - 1) / n + 1);
            sum += runs;
        }
        try t.expectEqual(whole + n - 1, sum);
    }
}

test "a share past the last refusing run makes only the run that ends it" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const full = try kit.run(a, program, .{ .sweep = false });
    const whole = try wholeRuns(a, full);
    try t.expectEqual(@as(usize, 1), try kit.sweepShare(a, program, .{}, full, .{ .first = whole - 1, .stride = whole + 3 }));
    try t.expectEqual(@as(usize, 1), try kit.sweepShare(a, program, .{}, full, .{ .first = whole + 5, .stride = 2 }));
}

test "a share checks its runs as the whole sweep does: a run that ends otherwise than the program fails the share" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const full = try kit.run(a, program, .{ .sweep = false });
    // What the program printed, made different: the run that refuses nothing no longer ends as `full` did.
    var other = full;
    other.out = "something else\n";
    try t.expectError(error.TestExpectedEqual, kit.sweepShare(a, program, .{}, other, .{ .first = 0, .stride = 3 }));
}
