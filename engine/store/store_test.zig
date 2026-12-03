//! The tests of the `store` module, one file each: the folder records (tstr_test.zig), the version 2 tree list (tstree_test.zig), the input
//! tree (input_tree_test.zig), and the golden files of the formats' upstream (vectors_test.zig).
const std = @import("std");
const module = @import("store.zig");

test {
    _ = @import("tstr_test.zig");
    _ = @import("tstree_test.zig");
    _ = @import("input_tree_test.zig");
    _ = @import("vectors_test.zig");
}

test "store: the module answers to the name engine/modules.bzl lists it by" {
    try std.testing.expectEqualStrings("store", module.name());
}
