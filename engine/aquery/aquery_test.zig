//! The tests of the `aquery` module, one file each.

const std = @import("std");
const module = @import("aquery.zig");

test "aquery: the module answers to the name engine/modules.bzl lists it by" {
    try std.testing.expectEqualStrings("aquery", module.name());
}

test {
    _ = @import("android_test.zig");
    _ = @import("apple_test.zig");
    _ = @import("cxx_test.zig");
    _ = @import("go_test.zig");
    _ = @import("jvm_test.zig");
    _ = @import("langs_test.zig");
    _ = @import("listing_test.zig");
    _ = @import("project_test.zig");
    _ = @import("python_test.zig");
    _ = @import("rust_test.zig");
    _ = @import("upstream_test.zig");
}
