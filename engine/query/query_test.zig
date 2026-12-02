const std = @import("std");
const module = @import("query.zig");

test "query: the module answers to the name engine/modules.bzl lists it by" {
    try std.testing.expectEqualStrings("query", module.name());
}
