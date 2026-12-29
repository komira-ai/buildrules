//! The tests of the `test` module: each file's own, and the module's name.
const std = @import("std");
const module = @import("test.zig");

test {
    _ = @import("kit_test.zig");
    _ = @import("npm_node_test.zig");
    _ = @import("npm_rules_test.zig");
    _ = @import("repository_test.zig");
    _ = @import("runner_events_test.zig");
    _ = @import("runner_failures_test.zig");
    _ = @import("runner_sweep_test.zig");
    _ = @import("runner_test.zig");
    _ = @import("selection_test.zig");
    _ = @import("spec_test.zig");
    _ = @import("test_record_test.zig");
}

test "test: the module answers to the name engine/modules.bzl lists it by" {
    try std.testing.expectEqualStrings("test", module.name());
}
