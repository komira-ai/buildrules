//! The tests of the `job` module, one file each: the executor on `run` actions (executor_test.zig), on the actions it runs in-process
//! (in_process_test.zig), on downloads through the fetcher the job hands in (fetcher_test.zig), a graph of actions over a local store
//! (graph_test.zig), and its refusals and errors with the allocation and store sweeps (failures_test.zig); kit_test.zig holds what they
//! share. The stored results of anon targets: anon_results_test.zig, over the jobs of anon_kit_test.zig. The npm actions: an unpack
//! (npm_unpack_test.zig), a tree (npm_tree_test.zig), and rules/npm's `npm_modules` built end to end against the tree `npm ci` made
//! (npm_modules_test.zig).
const std = @import("std");
const module = @import("job.zig");

test {
    _ = @import("executor_test.zig");
    _ = @import("in_process_test.zig");
    _ = @import("fetcher_test.zig");
    _ = @import("graph_test.zig");
    _ = @import("failures_test.zig");
    _ = @import("anon_results_test.zig");
    _ = @import("npm_modules_test.zig");
    _ = @import("npm_tree_test.zig");
    _ = @import("npm_unpack_test.zig");
}

test "job: the module answers to the name engine/modules.bzl lists it by" {
    try std.testing.expectEqualStrings("job", module.name());
}
