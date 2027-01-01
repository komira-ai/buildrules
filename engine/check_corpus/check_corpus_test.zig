//! The tests of the `check_corpus` module, one file each.

const std = @import("std");
const module = @import("check_corpus.zig");

test "check_corpus: the module answers to the name engine/modules.bzl lists it by" {
    try std.testing.expectEqualStrings("check_corpus", module.name());
}

test {
    _ = @import("command_test.zig");
    _ = @import("compare_test.zig");
    _ = @import("evaluate_test.zig");
    _ = @import("listed_test.zig");
    _ = @import("page_test.zig");
    _ = @import("summary_test.zig");
}
