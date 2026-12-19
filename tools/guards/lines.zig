//! A list of lines grown one line at a time.

const std = @import("std");
const Allocator = std.mem.Allocator;

/// Appends `line` to `list`, its storage grown to hold exactly one more line. A check's lists are short, and so each line added is an
/// allocation of its own: the error of each `try` that adds one is that line's, which a test that fails each allocation in turn reaches.
pub fn push(a: Allocator, list: *std.ArrayList([]const u8), line: []const u8) Allocator.Error!void {
    try list.ensureTotalCapacityPrecise(a, list.items.len + 1);
    list.appendAssumeCapacity(line);
}
