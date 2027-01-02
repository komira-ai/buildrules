//! The tests of the `audit_actions` module, one file each.

const std = @import("std");
const module = @import("audit_actions.zig");

test "audit_actions: the module answers to the name engine/modules.bzl lists it by" {
    try std.testing.expectEqualStrings("audit_actions", module.name());
}

test {
    _ = @import("bxl_test.zig");
    _ = @import("canonical_test.zig");
    _ = @import("command_test.zig");
    _ = @import("compare_test.zig");
    _ = @import("listed_test.zig");
    _ = @import("page_test.zig");
    _ = @import("program_test.zig");
}
