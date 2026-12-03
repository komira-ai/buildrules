const std = @import("std");
const module = @import("actions.zig");

test "actions: the module answers to the name engine/modules.bzl lists it by" {
    try std.testing.expectEqualStrings("actions", module.name());
}
