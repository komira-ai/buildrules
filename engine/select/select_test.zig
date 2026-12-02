const std = @import("std");
const module = @import("select.zig");

test "select: the module answers to the name engine/modules.bzl lists it by" {
    try std.testing.expectEqualStrings("select", module.name());
}
