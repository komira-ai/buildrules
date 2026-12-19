//! The tests of the `store` module, one file each: the folder records (tstr_test.zig), the version 2 tree list (tstree_test.zig), the input
//! tree (input_tree_test.zig), the golden files of the formats' upstream (vectors_test.zig), and the provider format: its bytes
//! (provider_format_test.zig), what analyses give in it (provider_values_test.zig) and its golden files (provider_golden_test.zig); and
//! the action cache record: its bytes and the store (ac_record_test.zig) and its golden files (ac_record_golden_test.zig); the target result
//! record: its bytes (tr_record_test.zig) and its golden files (tr_record_golden_test.zig); and the records of a build in a store, by
//! namespace (records_test.zig).
const std = @import("std");
const module = @import("store.zig");

test {
    _ = @import("tstr_test.zig");
    _ = @import("tstree_test.zig");
    _ = @import("input_tree_test.zig");
    _ = @import("vectors_test.zig");
    _ = @import("provider_format_test.zig");
    _ = @import("provider_values_test.zig");
    _ = @import("provider_golden_test.zig");
    _ = @import("ac_record_test.zig");
    _ = @import("ac_record_golden_test.zig");
    _ = @import("tr_record_test.zig");
    _ = @import("tr_record_golden_test.zig");
    _ = @import("records_test.zig");
}

test "store: the module answers to the name engine/modules.bzl lists it by" {
    try std.testing.expectEqualStrings("store", module.name());
}
