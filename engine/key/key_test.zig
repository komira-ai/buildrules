const std = @import("std");
const module = @import("key.zig");

test "key: the module answers to the name engine/modules.bzl lists it by" {
    try std.testing.expectEqualStrings("key", module.name());
}
