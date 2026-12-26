//! The tests of the `anon` module, one file each; kit_test.zig is what they share.

const std = @import("std");
const module = @import("anon.zig");

test "anon: the module answers to the name engine/modules.bzl lists it by" {
    try std.testing.expectEqualStrings("anon", module.name());
}

test {
    _ = @import("anon_target_test.zig");
    _ = @import("attr_test.zig");
    _ = @import("cargo_coverage_step_test.zig");
    _ = @import("cargo_package_lint_test.zig");
    _ = @import("cargo_package_test.zig");
    _ = @import("cargo_test_step_test.zig");
    _ = @import("cargo_unit_test.zig");
    _ = @import("promise_test.zig");
    _ = @import("registry_test.zig");
    _ = @import("step_request_test.zig");
    _ = @import("stored_test.zig");
}
