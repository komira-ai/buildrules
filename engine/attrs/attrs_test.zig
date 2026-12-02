const std = @import("std");
const module = @import("attrs.zig");

test "attrs: the module answers to the name engine/modules.bzl lists it by" {
    try std.testing.expectEqualStrings("attrs", module.name());
}
