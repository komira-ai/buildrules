//! The tests of the `client` module, one file each: the capture of a working tree (capture_test.zig), what it leaves out
//! (ignore_test.zig), the digest cache (digest_cache_test.zig), the waves of a pattern (waves_test.zig), the farm runner (farm_test.zig,
//! against the fake farm of farm_kit_test.zig, and with each allocation failing in turn in farm_sweep_test.zig), the tree it mounts for
//! each job (farm_inputs_test.zig), the ids of its jobs (farm_ids_test.zig), the keyer and the pause a program gives it
//! (farm_program_test.zig) and its transport over HTTP (farm_http_test.zig).
const std = @import("std");
const module = @import("client.zig");

test {
    _ = @import("capture_test.zig");
    _ = @import("ignore_test.zig");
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
