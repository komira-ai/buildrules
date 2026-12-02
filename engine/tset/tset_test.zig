const std = @import("std");
const module = @import("tset.zig");

test "tset: the module answers to the name engine/modules.bzl lists it by" {
    try std.testing.expectEqualStrings("tset", module.name());
}
