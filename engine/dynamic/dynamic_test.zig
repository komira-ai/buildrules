//! The tests of the `dynamic` module, one file each; kit_test.zig is what they share.

const std = @import("std");
const module = @import("dynamic.zig");

test "dynamic: the module answers to the name engine/modules.bzl lists it by" {
    try std.testing.expectEqualStrings("dynamic", module.name());
}

test {
    _ = @import("capture_test.zig");
    _ = @import("new_test.zig");
    _ = @import("output_test.zig");
    _ = @import("step_actions_test.zig");
    _ = @import("step_test.zig");
    _ = @import("values_test.zig");
}
