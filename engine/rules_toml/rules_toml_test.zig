const std = @import("std");
const module = @import("rules_toml.zig");

test "rules_toml: the module answers to the name engine/modules.bzl lists it by" {
    try std.testing.expectEqualStrings("rules_toml", module.name());
}
