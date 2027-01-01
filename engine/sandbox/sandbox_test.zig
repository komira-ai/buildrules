//! The tests of the `sandbox` module, one file each: spec.zig (spec_test.zig), outputs.zig (outputs_test.zig), linux.zig on the fake kernel
//! (linux_test.zig; the fake is fake_test.zig, and its `forward` mode, which passes calls to the kernel, fake_forward_test.zig) and on
//! the kernel itself (isolation_test.zig), and macos.zig and macos_outputs.zig on the fake libSystem (macos_test.zig and
//! macos_outputs_test.zig; the fake is macos_fake_test.zig) and on macOS itself (macos_isolation_test.zig). The tests on a fake run on
//! every system; those on a system run on that system only.

const std = @import("std");
const builtin = @import("builtin");
const module = @import("sandbox.zig");

test {
    _ = @import("fake_test.zig");
    _ = @import("macos_fake_test.zig");
    _ = @import("macos_outputs_test.zig");
    _ = @import("macos_test.zig");
    _ = @import("spec_test.zig");
    if (builtin.os.tag == .linux) {
        _ = @import("fake_forward_test.zig");
        _ = @import("outputs_test.zig");
        _ = @import("linux_test.zig");
        _ = @import("isolation_test.zig");
    }
    if (builtin.os.tag == .macos) _ = @import("macos_isolation_test.zig");
}

test "sandbox: the module answers to the name engine/modules.bzl lists it by" {
    try std.testing.expectEqualStrings("sandbox", module.name());
}
