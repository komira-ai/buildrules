//! The tests of the `tset` module, one file each; kit_test.zig is what they share.

const std = @import("std");
const module = @import("tset.zig");

test "tset: the module answers to the name engine/modules.bzl lists it by" {
    try std.testing.expectEqualStrings("tset", module.name());
}

test {
    _ = @import("dag_test.zig");
    _ = @import("definition_test.zig");
    _ = @import("order_test.zig");
    _ = @import("projection_test.zig");
    _ = @import("set_test.zig");
    _ = @import("users_test.zig");
}
