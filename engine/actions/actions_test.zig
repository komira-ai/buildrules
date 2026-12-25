//! The tests of the `actions` module, one file each; kit_test.zig is what they share.

const std = @import("std");
const module = @import("actions.zig");

test "actions: the module answers to the name engine/modules.bzl lists it by" {
    try std.testing.expectEqualStrings("actions", module.name());
}

test {
    _ = @import("copy_test.zig");
    _ = @import("dep_file_test.zig");
    _ = @import("digest_config_test.zig");
    _ = @import("docs_test.zig");
    _ = @import("download_test.zig");
    _ = @import("dynamic_inputs_test.zig");
    _ = @import("json_test.zig");
    _ = @import("npm_test.zig");
    _ = @import("record_test.zig");
    _ = @import("run_test.zig");
    _ = @import("write_test.zig");
}
