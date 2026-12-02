const std = @import("std");
const module = @import("job.zig");

test "job: the module answers to the name engine/modules.bzl lists it by" {
    try std.testing.expectEqualStrings("job", module.name());
}
