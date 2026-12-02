const std = @import("std");
const module = @import("store.zig");

test "store: the module answers to the name engine/modules.bzl lists it by" {
    try std.testing.expectEqualStrings("store", module.name());
}
