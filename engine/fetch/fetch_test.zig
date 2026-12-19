//! The tests of the `fetch` module, one file each: `download` over an `Http` in memory, with the sweeps (download_test.zig); the real
//! `Client` against a server on loopback (client_test.zig); `fetch`, a download run as an ordinary action through the executor
//! (action_test.zig); and `sriPin`, an SRI string read into a pin, and downloads pinned by one (sri_test.zig); kit_test.zig holds what
//! they share.
const std = @import("std");
const module = @import("fetch.zig");

test {
    _ = @import("action_test.zig");
    _ = @import("client_test.zig");
    _ = @import("download_test.zig");
    _ = @import("sri_test.zig");
}

test "fetch: the module answers to the name engine/modules.bzl lists it by" {
    try std.testing.expectEqualStrings("fetch", module.name());
}
