//! The tests of the `key` module, one file each; kit_test.zig is what they share.

const std = @import("std");
const module = @import("key.zig");

test "key: the module answers to the name engine/modules.bzl lists it by" {
    try std.testing.expectEqualStrings("key", module.name());
}

test {
    _ = @import("encoding_test.zig");
    _ = @import("gather_test.zig");
    _ = @import("validity_test.zig");
}
