//! The tests of the `client` module, one file each: the capture of a working tree (capture_test.zig), what it leaves out
//! (ignore_test.zig), the digest cache (digest_cache_test.zig), the waves of a pattern (waves_test.zig), the farm runner (farm_test.zig,
//! against the fake farm of farm_kit_test.zig, and with each allocation failing in turn in farm_sweep_test.zig), the tree it mounts for
//! each job (farm_inputs_test.zig), the ids of its jobs (farm_ids_test.zig), the keyer and the pause a program gives it
//! (farm_program_test.zig) and its transport over HTTP (farm_http_test.zig); and the local runner's plan, placement, graph, jobs and
//! answers (plan_test.zig, place_test.zig, local_graph_test.zig, local_job_test.zig, local_run_test.zig, local_test.zig,
//! analyses_test.zig), the request's answers, its own arena and what it gives of a target (request_test.zig, request_arena_test.zig,
//! outputs_test.zig, and the failures of the store and the allocator on those paths in outputs_fail_test.zig).
const std = @import("std");
const module = @import("client.zig");

test {
    _ = @import("analyses_test.zig");
    _ = @import("capture_test.zig");
    _ = @import("ignore_test.zig");
    _ = @import("local_graph_test.zig");
    _ = @import("local_job_test.zig");
    _ = @import("local_run_test.zig");
    _ = @import("local_test.zig");
    _ = @import("outputs_fail_test.zig");
    _ = @import("outputs_test.zig");
    _ = @import("place_test.zig");
    _ = @import("plan_test.zig");
    _ = @import("request_arena_test.zig");
    _ = @import("request_test.zig");
    _ = @import("digest_cache_test.zig");
    _ = @import("waves_test.zig");
    _ = @import("farm_test.zig");
    _ = @import("farm_http_test.zig");
    _ = @import("farm_ids_test.zig");
    _ = @import("farm_inputs_test.zig");
    _ = @import("farm_program_test.zig");
    _ = @import("farm_sweep_test.zig");
}

test "client: the module answers to the name engine/modules.bzl lists it by" {
    try std.testing.expectEqualStrings("client", module.name());
}
