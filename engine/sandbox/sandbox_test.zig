const std = @import("std");
const module = @import("sandbox.zig");

test "sandbox: the module answers to the name engine/modules.bzl lists it by" {
    try std.testing.expectEqualStrings("sandbox", module.name());
}
