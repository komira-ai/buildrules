//! The tests of the `analysis` module, one file each; kit_test.zig is what they share.

const std = @import("std");
const module = @import("analysis.zig");

test "analysis: the module answers to the name engine/modules.bzl lists it by" {
    try std.testing.expectEqualStrings("analysis", module.name());
}

test {
    _ = @import("artifact_test.zig");
    _ = @import("cmd_args_test.zig");
    _ = @import("collection_test.zig");
    _ = @import("context_test.zig");
    _ = @import("out_path_test.zig");
    _ = @import("outputs_test.zig");
    _ = @import("provider_test.zig");
    _ = @import("render_test.zig");
    _ = @import("storable_test.zig");
}
