// SPDX-License-Identifier: Apache-2.0
//! The tests of syntax.zig: TOML and JSON texts that parse, each fault's line, column and message, and every allocation failing.

const std = @import("std");
const run = @import("run.zig");
const syntax = @import("syntax.zig");
const t = std.testing;

fn expectFault(want: ?run.Fault, got: ?run.Fault) !void {
    if (want) |w| {
        const g = got orelse return error.TestExpectedFault;
        try t.expectEqual(w.line, g.line);
        try t.expectEqual(w.column, g.column);
        try t.expectEqualStrings(w.message, g.message);
    } else {
        if (got) |g| std.debug.print("unexpected fault: line {d}, column {d}: {s}\n", .{ g.line, g.column, g.message });
        try t.expect(got == null);
    }
}

const Case = struct { text: []const u8, want: ?run.Fault };

test "toml: a document that parses has no fault; one that does not is faulted at the parser's line and column, with its message" {
    const cases = [_]Case{
        .{ .text = "", .want = null },
        .{ .text = "[server]\nport = 8080\nwhen = 1979-05-27T07:32:00Z\n", .want = null },
        .{ .text = "a = 1\nb = \n", .want = .{ .line = 2, .column = 5, .message = "expected a value" } },
        .{ .text = "a = 1\na = 2\n", .want = .{ .line = 2, .column = 1, .message = "a key is defined twice" } },
        .{ .text = "s = \"open\n", .want = .{ .line = 1, .column = 5, .message = "a string is not closed" } },
    };
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    for (cases) |c| try expectFault(c.want, try syntax.tomlCheck(arena.allocator(), c.text));
}

test "json: one value parses; a syntax error, a second value and an end inside a value are faulted at their line and column" {
    const cases = [_]Case{
        .{ .text = "{\"a\": [1, 2.5, \"x\", true, null]}\n", .want = null },
        .{ .text = "  42  \n", .want = null },
        .{ .text = "{\n  \"a\": 1,\n}\n", .want = .{ .line = 3, .column = 1, .message = "not JSON here" } },
        .{ .text = "{\"a\": 1}\n{\"b\": 2}\n", .want = .{ .line = 2, .column = 1, .message = "not JSON here" } },
        .{ .text = "{\"a\": [1,\n", .want = .{ .line = 2, .column = 1, .message = "the text ends inside a JSON value" } },
        .{ .text = "", .want = .{ .line = 1, .column = 1, .message = "the text ends inside a JSON value" } },
    };
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    for (cases) |c| try expectFault(c.want, try syntax.jsonCheck(arena.allocator(), c.text));
}

test "the rows of the table: json and toml, sorted, each checked by docblocks with no program" {
    try t.expectEqual(@as(usize, 2), syntax.table.len);
    try t.expectEqualStrings("json", syntax.table[0].lang);
    try t.expectEqualStrings("toml", syntax.table[1].lang);
    for (syntax.table) |r| try t.expect(r.run == null and r.check == null and r.syntax != null and r.binding == null and r.skip == null);
}

/// Both checks of `text`, with an arena over `alloc`, as `docblocks run` gives them one.
fn checkBoth(alloc: std.mem.Allocator, text: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(alloc);
    defer arena.deinit();
    _ = try syntax.tomlCheck(arena.allocator(), text);
    _ = try syntax.jsonCheck(arena.allocator(), text);
}

test "every allocation failing is OutOfMemory" {
    // Nesting deep enough that the JSON scanner's stack grows; TOML that fails late, after it has allocated its tree.
    const texts = [_][]const u8{ "[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[1]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]", "[a]\nb = [1, 2, {c = 3}]\nd = \n" };
    for (texts) |text| try t.checkAllAllocationFailures(t.allocator, checkBoth, .{text});
}
