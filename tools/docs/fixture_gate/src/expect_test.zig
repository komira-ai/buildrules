//! expect.zig: what an expect.json names (codes of refusals and listed rows, classes of rows, each once), every way a text is not a
//! report, and where a report differs from it, byte for byte.

const std = @import("std");
const expect = @import("expect.zig");
const t = std.testing;

fn namesOf(text: []const u8, key: @import("plan.zig").Key) ![]const u8 {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const got = switch (try expect.names(a, text, key)) {
        .names => |n| try std.mem.join(a, " ", n),
        .bad => |why| try std.fmt.allocPrint(a, "bad: {s}", .{why}),
    };
    return t.allocator.dupe(u8, got);
}

fn expectNames(want: []const u8, text: []const u8, key: @import("plan.zig").Key) !void {
    const got = try namesOf(text, key);
    defer t.allocator.free(got);
    try t.expectEqualStrings(want, got);
}

test "the codes of the refusals, then of the listed rows, each once" {
    try expectNames("link-dead anchor-dead link-external-listed",
        \\{"refusals":[{"file":"a.md","line":1,"code":"link-dead","message":"x"},{"code":"anchor-dead"},{"code":"link-dead"}],
        \\ "listed":[{"code":"link-external-listed"},{"code":"anchor-dead"}]}
    , .code);
    try expectNames("", "{\"refusals\":[]}", .code);
}

test "the classes of the rows, each once; the refusals of a run report are not classes" {
    try expectNames("ran hang", "{\"page\":\"p.md\",\"rows\":[{\"class\":\"ran\"},{\"class\":\"hang\"},{\"class\":\"ran\"}],\"refusals\":[{\"code\":\"x\"}]}", .class);
}

test "a text that is not a report: each fault said" {
    try expectNames("bad: not JSON: SyntaxError", "{\"refusals\":]}", .code);
    try expectNames("bad: not JSON: UnexpectedEndOfInput", "", .code);
    try expectNames("bad: not a JSON object", "[]", .code);
    try expectNames("bad: no `refusals` array", "{\"rows\":[]}", .code);
    try expectNames("bad: no `rows` array", "{\"refusals\":[]}", .class);
    try expectNames("bad: `refusals` is not an array", "{\"refusals\":{}}", .code);
    try expectNames("bad: `listed` is not an array", "{\"refusals\":[],\"listed\":1}", .code);
    try expectNames("bad: row 1 of `refusals` has no string `code`", "{\"refusals\":[{\"code\":\"a\"},\"b\"]}", .code);
    try expectNames("bad: row 0 of `rows` has no string `class`", "{\"rows\":[{\"line\":3}]}", .class);
    try expectNames("bad: row 0 of `listed` has no string `code`", "{\"refusals\":[],\"listed\":[{\"code\":7}]}", .code);
}

test "names fails cleanly on every allocation that fails" {
    const texts = [_][]const u8{ "{\"refusals\":[{\"code\":\"a\"}],\"listed\":[{\"code\":\"b\"}]}", "[]", "{\"refusals\":[1]}" };
    for (texts) |text| {
        var n: usize = 0;
        while (true) : (n += 1) {
            var arena = std.heap.ArenaAllocator.init(t.allocator);
            defer arena.deinit();
            var failing = std.testing.FailingAllocator.init(arena.allocator(), .{ .fail_index = n });
            if (expect.names(failing.allocator(), text, .code)) |_| break else |e| try t.expectEqual(error.OutOfMemory, e);
        }
    }
}

test "the same bytes have no difference" {
    try t.expect(expect.difference("{\"a\":1}\n", "{\"a\":1}\n") == null);
    try t.expect(expect.difference("", "") == null);
}

test "one byte changed is a difference on its line, each side's line shown" {
    const d = expect.difference("one\n{\"code\":\"page-h1\"}\nthree\n", "one\n{\"code\":\"page-h2\"}\nthree\n").?;
    try t.expectEqual(@as(usize, 2), d.line);
    try t.expectEqualStrings("{\"code\":\"page-h1\"}", d.want);
    try t.expectEqualStrings("{\"code\":\"page-h2\"}", d.got);
    const first = expect.difference("{\"a\":1}\n", "{\"a\":2}\n").?;
    try t.expectEqual(@as(usize, 1), first.line);
    try t.expectEqualStrings("{\"a\":1}", first.want);
}

test "one byte more or less is a difference: a newline missing, a newline more, a file that is empty" {
    const short = expect.difference("{}\n", "{}").?;
    try t.expectEqual(@as(usize, 1), short.line);
    try t.expectEqualStrings("{}", short.want);
    try t.expectEqualStrings("{}", short.got);
    const long = expect.difference("a\n", "a\nb\n").?;
    try t.expectEqual(@as(usize, 2), long.line);
    try t.expectEqualStrings("", long.want);
    try t.expectEqualStrings("b", long.got);
    const empty = expect.difference("{}\n", "").?;
    try t.expectEqual(@as(usize, 1), empty.line);
    try t.expectEqualStrings("", empty.got);
}
