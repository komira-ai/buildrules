const std = @import("std");
const module = @import("graph_use.zig");

test "graph_use: the module answers to the name engine/modules.bzl lists it by" {
    try std.testing.expectEqualStrings("graph_use", module.name());
}
