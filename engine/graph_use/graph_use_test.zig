//! The tests of the `graph_use` module, one file each.

const std = @import("std");
const module = @import("graph_use.zig");

test "graph_use: the module answers to the name engine/modules.bzl lists it by" {
    try std.testing.expectEqualStrings("graph_use", module.name());
}

test {
    _ = @import("analysis_test.zig");
    _ = @import("base_test.zig");
    _ = @import("calls_test.zig");
    _ = @import("command_test.zig");
    _ = @import("configured_test.zig");
    _ = @import("delta_equals_full_rebuild_test.zig");
    _ = @import("delta_test.zig");
    _ = @import("deterministic_test.zig");
    _ = @import("edits_test.zig");
    _ = @import("failed_package_test.zig");
    _ = @import("job_test.zig");
    _ = @import("overlay_failures_test.zig");
    _ = @import("overlay_test.zig");
    _ = @import("page_test.zig");
    _ = @import("paths_test.zig");
    _ = @import("produce_test.zig");
    _ = @import("reconfigure_test.zig");
    _ = @import("sources_test.zig");
    _ = @import("sweep_test.zig");
}
