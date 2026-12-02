const std = @import("std");
const module = @import("test.zig");

test "test: the module answers to the name engine/modules.bzl lists it by" {
    try std.testing.expectEqualStrings("test", module.name());
}
