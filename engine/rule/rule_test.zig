const std = @import("std");
const module = @import("rule.zig");

test "rule: the module answers to the name engine/modules.bzl lists it by" {
    try std.testing.expectEqualStrings("rule", module.name());
}
