//! The tests of the `sandbox` module, one file each: spec.zig (spec_test.zig), outputs.zig (outputs_test.zig), linux.zig on the fake kernel
//! (linux_test.zig; the fake is fake_test.zig) and on the kernel itself (isolation_test.zig).

const std = @import("std");
const module = @import("sandbox.zig");

test {
    _ = @import("fake_test.zig");
    _ = @import("spec_test.zig");
    _ = @import("outputs_test.zig");
    _ = @import("linux_test.zig");
    _ = @import("isolation_test.zig");
}

test "sandbox: the module answers to the name engine/modules.bzl lists it by" {
    try std.testing.expectEqualStrings("sandbox", module.name());
}
