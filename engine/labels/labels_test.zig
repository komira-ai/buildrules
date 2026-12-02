const std = @import("std");
const module = @import("labels.zig");

test "labels: the module answers to the name engine/modules.bzl lists it by" {
    try std.testing.expectEqualStrings("labels", module.name());
}
