//! The tests of the `config` module, one or more files each; the `*kit_test.zig` are what they share.

const std = @import("std");
const module = @import("config.zig");

test "config: the module answers to the name engine/modules.bzl lists it by" {
    try std.testing.expectEqualStrings("config", module.name());
}

test {
    _ = @import("cells_test.zig");
    _ = @import("configured_dep_test.zig");
    _ = @import("configured_execution_test.zig");
    _ = @import("configured_test.zig");
    _ = @import("cquery_test.zig");
    _ = @import("data_test.zig");
    _ = @import("matrix_test.zig");
    _ = @import("modifier_test.zig");
    _ = @import("platform_test.zig");
    _ = @import("plugins_test.zig");
    _ = @import("providers_test.zig");
    _ = @import("resolve_test.zig");
    _ = @import("rules_test.zig");
    _ = @import("transition_adoption_test.zig");
    _ = @import("transition_reads_test.zig");
    _ = @import("transition_refusals_test.zig");
    _ = @import("transition_targets_test.zig");
    _ = @import("transition_test.zig");
}
