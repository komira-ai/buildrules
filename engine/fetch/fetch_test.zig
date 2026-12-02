const std = @import("std");
const module = @import("fetch.zig");

test "fetch: the module answers to the name engine/modules.bzl lists it by" {
    try std.testing.expectEqualStrings("fetch", module.name());
}
