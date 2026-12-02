const std = @import("std");
const module = @import("dynamic.zig");

test "dynamic: the module answers to the name engine/modules.bzl lists it by" {
    try std.testing.expectEqualStrings("dynamic", module.name());
}
