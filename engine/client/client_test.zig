//! The tests of the `client` module, one file each: the capture of a working tree (capture_test.zig), what it leaves out
//! (ignore_test.zig), the digest cache (digest_cache_test.zig) and the runner interface (runner_test.zig).
const std = @import("std");
const module = @import("client.zig");

test {
    _ = @import("capture_test.zig");
    _ = @import("ignore_test.zig");
    _ = @import("digest_cache_test.zig");
    _ = @import("runner_test.zig");
}

test "client: the module answers to the name engine/modules.bzl lists it by" {
    try std.testing.expectEqualStrings("client", module.name());
}
