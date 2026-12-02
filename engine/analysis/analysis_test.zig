const std = @import("std");
const module = @import("analysis.zig");

test "analysis: the module answers to the name engine/modules.bzl lists it by" {
    try std.testing.expectEqualStrings("analysis", module.name());
}
