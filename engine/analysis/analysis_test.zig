//! The tests of the `analysis` module, one file each; kit_test.zig is what they share.

const std = @import("std");
const module = @import("analysis.zig");

test "analysis: the module answers to the name engine/modules.bzl lists it by" {
    try std.testing.expectEqualStrings("analysis", module.name());
}

test {
    _ = @import("artifact_test.zig");
    _ = @import("build_info_test.zig");
    _ = @import("cmd_args_test.zig");
    _ = @import("collection_test.zig");
    _ = @import("config_info_test.zig");
    _ = @import("context_test.zig");
    _ = @import("for_actions_test.zig");
    _ = @import("for_dynamic_test.zig");
    _ = @import("macros_test.zig");
    _ = @import("out_path_test.zig");
    _ = @import("outputs_test.zig");
    _ = @import("plugins_test.zig");
    _ = @import("promise_artifact_test.zig");
    _ = @import("provider_test.zig");
    _ = @import("query_test.zig");
    _ = @import("render_test.zig");
    _ = @import("roots_test.zig");
    _ = @import("storable_test.zig");
    _ = @import("subtarget_test.zig");
    _ = @import("tag_test.zig");
    _ = @import("test_info_test.zig");
    _ = @import("transition_info_test.zig");
    _ = @import("writers_test.zig");
}
