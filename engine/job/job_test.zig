//! The tests of the `job` module, one file each: the executor on `run` actions (executor_test.zig), on the actions it runs in-process
//! (in_process_test.zig), on downloads through the fetcher the job hands in (fetcher_test.zig), a graph of actions over a local store
//! (graph_test.zig), and its refusals and errors with the allocation and store sweeps (failures_test.zig); the target job
//! (target_job_test.zig, its refusals in target_job_failures_test.zig, what a job reads in target_job_reads_test.zig, its dynamic steps in
//! dynamic_steps_test.zig, its sweeps in target_job_sweep_test.zig and the events it writes in target_job_events_test.zig, over the
//! repository of repo_kit_test.zig), the
//! store watch it runs the executor through (store_watch_test.zig), the inputs of a target's actions and the content its dynamic steps
//! read (action_inputs_test.zig) and the paths of its input tree (input_paths_test.zig); kit_test.zig holds what they share. The stored
//! results of anon targets: anon_results_test.zig, over the jobs of anon_kit_test.zig. The npm actions: an unpack (npm_unpack_test.zig), a
//! tree (npm_tree_test.zig), and rules/npm's `npm_modules` built end to end against the tree `npm ci` made (npm_modules_test.zig).
const std = @import("std");
const module = @import("job.zig");

test {
    _ = @import("executor_test.zig");
    _ = @import("in_process_test.zig");
    _ = @import("fetcher_test.zig");
    _ = @import("graph_test.zig");
    _ = @import("failures_test.zig");
    _ = @import("target_job_test.zig");
    _ = @import("target_job_failures_test.zig");
    _ = @import("target_job_reads_test.zig");
    _ = @import("target_job_sweep_test.zig");
    _ = @import("dynamic_steps_test.zig");
    _ = @import("target_job_events_test.zig");
    _ = @import("store_watch_test.zig");
    _ = @import("action_inputs_test.zig");
    _ = @import("input_paths_test.zig");
    _ = @import("anon_results_test.zig");
    _ = @import("npm_modules_test.zig");
    _ = @import("npm_scripts_test.zig");
    _ = @import("npm_tree_test.zig");
    _ = @import("npm_unpack_test.zig");
}

test "job: the module answers to the name engine/modules.bzl lists it by" {
    try std.testing.expectEqualStrings("job", module.name());
}
