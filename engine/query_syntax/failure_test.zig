//! failure.zig: `fail` fills a failure with its class and the one message its parts make, and refuses with `QueryFailed`.

const std = @import("std");
const failures = @import("failure.zig");
const t = std.testing;

test "failure: fail concatenates the parts into the one message of the chain and keeps the class" {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    var f: failures.Failure = .{};
    try t.expectEqual(error.QueryFailed, failures.fail(arena.allocator(), &f, .unknown_function, &.{ "unknown function `", "x", "`" }));
    try t.expectEqual(failures.Class.unknown_function, f.class);
    try t.expectEqual(@as(usize, 1), f.chain.len);
    try t.expectEqualStrings("unknown function `x`", f.chain[0]);
    try t.expectEqual(@as(?failures.Span, null), f.span);
}

test "failure: a failure nothing filled is a graph failure with an empty chain" {
    const f: failures.Failure = .{};
    try t.expectEqual(failures.Class.graph, f.class);
    try t.expectEqual(@as(usize, 0), f.chain.len);
}

test "failure: running out of memory building the message or the chain is OutOfMemory, not a failure" {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    var f: failures.Failure = .{};
    // The first allocation is the message, the second the chain.
    var first = t.FailingAllocator.init(arena.allocator(), .{ .fail_index = 0 });
    try t.expectEqual(error.OutOfMemory, failures.fail(first.allocator(), &f, .graph, &.{"a"}));
    var second = t.FailingAllocator.init(arena.allocator(), .{ .fail_index = 1 });
    try t.expectEqual(error.OutOfMemory, failures.fail(second.allocator(), &f, .graph, &.{"a"}));
    try t.expectEqual(@as(usize, 0), f.chain.len);
}
