//! The repository in memory the runner's tests build (kit_test.zig): its targets are all built, and none is run by building it.
const std = @import("std");
const kit = @import("kit_test.zig");
const t = std.testing;

test "kit: every target of the repository is built, and a suite's member is its configured label" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const k = try kit.Kit.init(ar.allocator(), &kit.files, null);
    try t.expectEqual(@as(usize, 10), k.nodes.items.len);
    try t.expectEqualStrings(k.label("//t:t1"), k.node("//t:all").deps[0]);
    try t.expectEqual(@as(usize, 0), k.builds.runs);
}
