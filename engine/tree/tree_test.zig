const std = @import("std");
const module = @import("tree.zig");

test "tree: the module answers to the name engine/modules.bzl lists it by" {
    try std.testing.expectEqualStrings("tree", module.name());
}
