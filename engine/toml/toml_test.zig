const std = @import("std");
const module = @import("toml.zig");

test "toml: the module answers to the name engine/modules.bzl lists it by" {
    try std.testing.expectEqualStrings("toml", module.name());
}
