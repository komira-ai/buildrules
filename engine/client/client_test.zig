const std = @import("std");
const module = @import("client.zig");

test "client: the module answers to the name engine/modules.bzl lists it by" {
    try std.testing.expectEqualStrings("client", module.name());
}
