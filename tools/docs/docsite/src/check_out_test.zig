//! check_out.zig: a refusal added with its message formatted, its line kept, and an allocation that fails.

const std = @import("std");
const out = @import("check_out.zig");
const t = std.testing;

test "add keeps the code, the file and the line, and formats the message" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var o: out.Out = .{ .alloc = arena.allocator() };
    try o.add(.orphan, "a.html", 0, std.fmt.allocPrint(o.alloc, "no link reaches {s}", .{"`a.html`"}));
    try o.add(.budget, "m.js", 7, std.fmt.allocPrint(o.alloc, "{d} bytes", .{65537}));
    try t.expectEqual(@as(usize, 2), o.list.items.len);
    try t.expectEqual(out.Code.orphan, o.list.items[0].code);
    try t.expectEqualStrings("a.html", o.list.items[0].file);
    try t.expectEqual(@as(u32, 0), o.list.items[0].line);
    try t.expectEqualStrings("no link reaches `a.html`", o.list.items[0].message);
    try t.expectEqual(out.Code.budget, o.list.items[1].code);
    try t.expectEqual(@as(u32, 7), o.list.items[1].line);
    try t.expectEqualStrings("65537 bytes", o.list.items[1].message);
}

test "add on every allocation failing is error.OutOfMemory" {
    var n: usize = 0;
    while (true) : (n += 1) {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        betweenRuns();
        var failing = t.FailingAllocator.init(arena.allocator(), .{ .fail_index = n });
        var o: out.Out = .{ .alloc = failing.allocator() };
        if (o.add(.title, "p.html", 2, std.fmt.allocPrint(o.alloc, "{s}", .{"x"}))) |_| {
            try t.expect(!failing.has_induced_failure);
            return;
        } else |err| try t.expectEqual(error.OutOfMemory, err);
    }
}

/// The coverage runner's step between runs (rules/coverage/README.md, `saturateCounters`): a block that runs once in each of the many
/// runs of a sweep must not count round to zero. Nothing under zig's own test runner.
fn betweenRuns() void {
    const root = @import("root");
    if (@hasDecl(root, "saturateCounters")) root.saturateCounters();
}
