//! The tests of the `job` module, one file each: the executor on `run` actions (executor_test.zig), on the actions it runs in-process
//! (in_process_test.zig), a graph of actions over a local store (graph_test.zig), and its refusals and errors with the allocation and store
//! sweeps (failures_test.zig); kit_test.zig holds what they share.
const std = @import("std");
const module = @import("job.zig");

test {
    _ = @import("executor_test.zig");
    _ = @import("in_process_test.zig");
    _ = @import("graph_test.zig");
    _ = @import("failures_test.zig");
    _ = @import("target_job_test.zig");
    _ = @import("target_job_failures_test.zig");
    _ = @import("action_inputs_test.zig");
    _ = @import("input_paths_test.zig");
}

test "job: the module answers to the name engine/modules.bzl lists it by" {
    try std.testing.expectEqualStrings("job", module.name());
}
