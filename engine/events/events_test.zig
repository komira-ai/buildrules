//! The tests of the `events` module, one file each: the event record (record_test.zig), the writer of a stream (writer_test.zig), the
//! log of a request read back, merged and summed up (log_test.zig), and the build report (report_test.zig); kit_test.zig holds what they
//! share.
const std = @import("std");
const module = @import("events.zig");

test {
    _ = @import("record_test.zig");
    _ = @import("writer_test.zig");
    _ = @import("log_test.zig");
    _ = @import("report_test.zig");
}

test "events: the module answers to the name engine/modules.bzl lists it by" {
    try std.testing.expectEqualStrings("events", module.name());
}
