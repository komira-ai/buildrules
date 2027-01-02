//! The sweep case of zig_cover_exe_test.zig: one test that runs a hot loop over `mini.classify` in ten runs, as a test kit's sweep repeats one
//! program (starlark/eval/testkit.zig), and asks the coverage runner for its share of the runs (`sweepShare`, given `--sweep-share`) as that
//! kit does. Run 2 alone reaches the negative arm and run 7 alone the zero arm, so a share that lacks either run misses that arm. The test
//! prints how many runs it made, which the case reads.
const std = @import("std");
const mini = @import("mini.zig");

const runs = 10;

/// The first run of this program's share and the distance to its next: every run under zig's own runner, which has no `sweepShare`.
fn share() struct { first: usize, stride: usize } {
    const root = @import("root");
    if (@hasDecl(root, "sweepShare")) {
        const s = root.sweepShare();
        return .{ .first = s.k - 1, .stride = s.n };
    }
    return .{ .first = 0, .stride = 1 };
}

test "a sweep of ten runs of a hot loop" {
    const s = share();
    var k = s.first;
    var made: usize = 0;
    while (k < runs) : (k += s.stride) {
        var n: i32 = 1;
        for (0..100) |i| {
            n = @intCast(i + 1);
            try std.testing.expectEqualStrings("positive", mini.classify(n));
        }
        if (k == 2) try std.testing.expectEqualStrings("negative", mini.classify(n - 200));
        if (k == 7) try std.testing.expectEqualStrings("zero", mini.classify(n - 100));
        made += 1;
        // Between the runs, as the kit does: a block's 8-bit counter must not come round to zero.
        const root = @import("root");
        if (@hasDecl(root, "saturateCounters")) root.saturateCounters();
    }
    std.debug.print("runs made: {d}\n", .{made});
}
