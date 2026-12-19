//! The tests of the `cquery` module, one file each; kit_test.zig is what they share.

const std = @import("std");
const module = @import("cquery.zig");

test "cquery: the module answers to the name engine/modules.bzl lists it by" {
    try std.testing.expectEqualStrings("cquery", module.name());
}

test {
    _ = @import("closure_test.zig");
    _ = @import("command_test.zig");
    _ = @import("nodes_test.zig");
    _ = @import("universe_test.zig");
    _ = @import("uquery_test.zig");
}
