const std = @import("std");
const module = @import("config.zig");

test "config: the module answers to the name engine/modules.bzl lists it by" {
    try std.testing.expectEqualStrings("config", module.name());
}
