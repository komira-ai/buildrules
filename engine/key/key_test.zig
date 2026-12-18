//! The tests of the `key` module, one file each: the action key (action_key_test.zig), its golden files (action_key_golden_test.zig),
//! and one action analysed in two checkouts (checkout_test.zig).
const std = @import("std");
const module = @import("key.zig");

test {
    _ = @import("action_key_test.zig");
    _ = @import("action_key_golden_test.zig");
    _ = @import("checkout_test.zig");
}

test "key: the module answers to the name engine/modules.bzl lists it by" {
    try std.testing.expectEqualStrings("key", module.name());
}
