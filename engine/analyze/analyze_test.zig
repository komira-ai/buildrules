//! The tests of the `analyze` module, one file each; kit_test.zig is what they share.

const std = @import("std");
const module = @import("analyze.zig");

test "analyze: the module answers to the name engine/modules.bzl lists it by" {
    try std.testing.expectEqualStrings("analyze", module.name());
}

test "analyze: the natives are engine/analysis's with engine/tset's and engine/dynamic's, each name once, sorted (defect: a global lost)" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const n = try module.natives(arena.allocator());
    for ([_][]const u8{ "DefaultInfo", "TransitiveSet", "dynamic_actions", "dynattrs", "provider", "transitive_set" }) |name| {
        var found: usize = 0;
        for (n.globals) |g| found += @intFromBool(std.mem.eql(u8, g.name, name));
        try std.testing.expectEqual(@as(usize, 1), found);
    }
    for (n.globals[1..], n.globals[0 .. n.globals.len - 1]) |x, y| try std.testing.expect(std.mem.lessThan(u8, y.name, x.name));
}

test {
    _ = @import("command_test.zig");
    _ = @import("driver_test.zig");
    _ = @import("limits_test.zig");
    _ = @import("transitions_test.zig");
    _ = @import("validity_test.zig");
}
