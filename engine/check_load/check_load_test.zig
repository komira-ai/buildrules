//! The tests of the `check_load` module, one file each.

const std = @import("std");
const module = @import("check_load.zig");

test "check_load: the module answers to the name engine/modules.bzl lists it by" {
    try std.testing.expectEqualStrings("check_load", module.name());
}

test {
    _ = @import("call_stack_test.zig");
    _ = @import("command_test.zig");
    _ = @import("corpus_test.zig");
    _ = @import("stubs_test.zig");
    _ = @import("upstream_test.zig");
}
