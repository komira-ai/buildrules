//! The expected errors (`###`, script.zig) and the patterns they hold (regex.zig): what a chunk is expected to fail with, and which messages match.

const std = @import("std");
const t = std.testing;
const script = @import("script.zig");
const regex = @import("regex.zig");
const text = @import("text.zig");

fn one(a: std.mem.Allocator, bytes: []const u8) !script.Chunk {
    var d = text.Diag{};
    const cs = try script.split(a, "t.star", bytes, &.{}, &d);
    try t.expectEqual(@as(usize, 1), cs.len);
    return cs[0];
}

/// The message `split` refuses `bytes` with.
fn refused(bytes: []const u8) ![]const u8 {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    var d = text.Diag{};
    try t.expectError(error.Data, script.split(arena.allocator(), "t.star", bytes, &.{}, &d));
    return t.allocator.dupe(u8, d.message());
}

fn expectRefused(bytes: []const u8, want: []const u8) !void {
    const got = try refused(bytes);
    defer t.allocator.free(got);
    try t.expectEqualStrings(want, got);
}

fn pattern(a: std.mem.Allocator, src: []const u8) !regex.Pattern {
    var bad: usize = 0;
    return regex.compile(a, src, &bad);
}

test "expectation: ### \"x\" and ### `x` at the end of a line give the pattern x and its line; a chunk without ### expects success" {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const dq = try one(a, "x = 1\n(a, b) = 1 ### \"got int in sequence assignment\"\n");
    try t.expectEqual(@as(usize, 2), dq.expect.?.line);
    try t.expectEqualStrings("got int in sequence assignment", dq.expect.?.source);
    const bq = try one(a, "fail() ### `fail: $`  \n");
    try t.expectEqual(@as(usize, 1), bq.expect.?.line);
    try t.expectEqualStrings("fail: $", bq.expect.?.source);
    const esc = try one(a, "x ### \"a \\\"quoted\\\" \\\\. b\"\n");
    try t.expectEqualStrings("a \"quoted\" \\. b", esc.expect.?.source);
    try t.expect(esc.expect.?.pattern.matchesLine("a \"quoted\" . b"));
    try t.expect(!esc.expect.?.pattern.matchesLine("a \"quoted\" x b"));
    try t.expect((try one(a, "x = 1\n")).expect == null);
    // The marker and its pattern are part of the chunk's code, as upstream gives the whole line to the interpreter.
    try t.expectEqualStrings("fail() ### `fail: $`  \n", bq.code);
}

test "expectation: .* and $ match as Go's regexp does, not as a substring: the pinned scripts' own patterns against messages" {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const froze = try pattern(a, "name froze not found .*did you mean freeze");
    try t.expect(froze.matchesLine("load: name froze not found in module asserts.star; did you mean freeze?"));
    try t.expect(froze.matchesLine("name froze not found did you mean freeze"));
    try t.expect(!froze.matchesLine("name froze not found in module asserts.star"));
    try t.expect(!froze.matchesLine("name froze not found .*did you mean freez"));
    const end = try pattern(a, "fail: $");
    try t.expect(end.matchesLine("error: fail: "));
    try t.expect(!end.matchesLine("fail: 1"));
    try t.expect(!end.matchesLine("fail: $"));
    const start = try pattern(a, "^fail: 1");
    try t.expect(start.matchesLine("fail: 1 2 3"));
    try t.expect(!start.matchesLine("error: fail: 1"));
    const exact = try pattern(a, "^a.c$");
    try t.expect(exact.matchesLine("abc"));
    try t.expect(!exact.matchesLine("ac"));
    try t.expect(!exact.matchesLine("abcd"));
    const dot = try pattern(a, "1/2/3");
    try t.expect(dot.matchesLine("fail: 1/2/3"));
    try t.expect(!dot.matchesLine("fail: 1/2"));
    const escaped = try pattern(a, "a\\.b\\$\\*\\\\");
    try t.expect(escaped.matchesLine("xa.b$*\\"));
    try t.expect(!escaped.matchesLine("axb$*\\"));
    const empty = try pattern(a, "");
    try t.expect(empty.matchesLine(""));
    const last_dot = try pattern(a, "x.");
    try t.expect(last_dot.matchesLine("axy"));
    try t.expect(!last_dot.matchesLine("ax"));
    try t.expectEqualStrings("", (try one(a, "x ### \"\"\n")).expect.?.source);
    const anchors = try pattern(a, "^$");
    try t.expect(anchors.matchesLine(""));
    try t.expect(!anchors.matchesLine("x"));
    const run = try pattern(a, "a.*b.*c$");
    try t.expect(run.matchesLine("xxaYYbZZc"));
    try t.expect(!run.matchesLine("xxaYYbZZcd"));
    try t.expect(!run.matchesLine("cba"));
}

test "expectation: a pattern is tried against every line of stderr; a carriage return before a newline is not part of the line" {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const end = try pattern(a, "^fail: $");
    try t.expect(end.matchesSomeLine("Traceback:\n  t.star:3\nfail: \n"));
    try t.expect(end.matchesSomeLine("fail: \r\nmore"));
    try t.expect(!end.matchesSomeLine("Traceback:\nerror: fail: 1\n"));
    try t.expect(!(try pattern(a, "x")).matchesSomeLine(""));
}

test "expectation: a|b matches where either branch does, each branch with its own ^ and $, as set.star's `set | list` needs" {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const set_list = try pattern(a, "unknown binary op: set | list");
    try t.expect(set_list.matchesLine("unknown binary op: set | list"));
    try t.expect(set_list.matchesLine("x: list"));
    try t.expect(!set_list.matchesLine("unknown binary op: tuple | dict"));
    const anchored = try pattern(a, "^a$|^b|c$");
    try t.expect(anchored.matchesLine("a"));
    try t.expect(!anchored.matchesLine("ab"));
    try t.expect(anchored.matchesLine("bx"));
    try t.expect(!anchored.matchesLine("xb"));
    try t.expect(anchored.matchesLine("xc"));
    try t.expect(!anchored.matchesLine("cx"));
    // A backslash before `|` makes it the character itself; an empty branch matches every line, as in Go.
    const escaped = try pattern(a, "a\\|b");
    try t.expectEqual(@as(usize, 1), escaped.branches.len);
    try t.expect(escaped.matchesLine("a|b"));
    try t.expect(!escaped.matchesLine("b"));
    try t.expect((try pattern(a, "x|")).matchesLine("anything"));
    // A character outside the subset is refused at its offset in the whole pattern, in any branch.
    var bad: usize = 99;
    try t.expectError(error.Unsupported, regex.compile(a, "ok|a$b", &bad));
    try t.expectEqual(@as(usize, 4), bad);
}

test "expectation: . is one character: a UTF-8 sequence, or one byte that starts none, a cut one, or a sequence that is not valid" {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const one_char = try pattern(a, "^.$");
    try t.expect(one_char.matchesLine("\xc3\xa9"));
    try t.expect(one_char.matchesLine("\xe2\x82\xac"));
    try t.expect(one_char.matchesLine("\xff"));
    try t.expect(one_char.matchesLine("\xc3"));
    try t.expect(!one_char.matchesLine("\xc3\x28"));
    try t.expect((try pattern(a, "^..$")).matchesLine("\xc3\x28"));
    try t.expect(!one_char.matchesLine(""));
    // A search starts at each character, never inside one: the second byte of a two-byte character is not a place a match starts.
    try t.expect((try pattern(a, "^.x")).matchesLine("\xc3\xa9x"));
    try t.expect(!(try pattern(a, ".\xa9")).matchesLine("\xc3\xa9"));
    try t.expect((try pattern(a, "x.*$")).matchesLine("x\xc3\xa9\xe2\x82"));
}

test "expectation: a pattern outside the subset is refused at its offset, naming the script's line" {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const outside = [_]struct { []const u8, usize }{
        .{ "a+", 1 },  .{ "a?", 1 },  .{ "a|b+", 3 },   .{ "(a)", 0 }, .{ "[ab]", 0 }, .{ "a]", 1 },  .{ "a{2}", 1 },
        .{ "a}", 1 },  .{ "a*", 1 },  .{ "*a", 0 },     .{ "a^", 1 },  .{ "a$b", 1 },  .{ "\\d", 0 }, .{ "\\n", 0 },
        .{ "a\\", 1 }, .{ "\\ ", 0 }, .{ "\\\xc3", 0 }, .{ "x)", 1 },
    };
    for (outside) |o| {
        var bad: usize = 99;
        try t.expectError(error.Unsupported, regex.compile(a, o[0], &bad));
        try t.expectEqual(o[1], bad);
    }
    try expectRefused("x ### `a+b`\n", "t.star:1: the pattern a+b has a character at offset 1 outside what the runner matches (README.md, \"Expected errors\")");
}

test "expectation: a chunk with two expected errors is an error of the data, naming both lines" {
    try expectRefused("a ### \"x\"\nb\n### \"y\"\n", "t.star:3: a second expected error in the chunk whose expected error is on line 1");
    // One per chunk is fine.
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    var d = text.Diag{};
    const cs = try script.split(arena.allocator(), "t.star", "a ### \"x\"\n---\nb ### \"y\"\n", &.{}, &d);
    try t.expectEqualStrings("x", cs[0].expect.?.source);
    try t.expectEqualStrings("y", cs[1].expect.?.source);
}

test "expectation: what follows ### must be one string the runner reads" {
    try expectRefused("x ###\n", "t.star:1: what follows ### is not one quoted string: ");
    try expectRefused("x ### \"\n", "t.star:1: what follows ### is not one quoted string: \"");
    try expectRefused("x ### oops\n", "t.star:1: what follows ### is not one quoted string: oops");
    try expectRefused("x ### \"a`\n", "t.star:1: what follows ### is not one quoted string: \"a`");
    try expectRefused("x ### 'a'\n", "t.star:1: what follows ### is not one quoted string: 'a'");
    const unread = "t.star:1: the expected error {s} is not a string the runner reads (a raw string without a backquote, or a double-quoted one whose only escapes are \\\\ and \\\")";
    inline for (.{ "`a`b`", "\"a\"b\"", "\"a\\nb\"", "\"a\\\"" }) |q| {
        var buf: [512]u8 = undefined;
        try expectRefused("x ### " ++ q ++ "\n", try std.fmt.bufPrint(&buf, unread, .{q}));
    }
}

test "expectation: every expected error of the pinned scripts is read and its pattern is in the subset" {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const kit = @import("testkit.zig");
    var markers: usize = 0;
    for ([_][]const u8{ "assign", "bool", "builtin", "control", "dict", "float", "function", "misc", "set", "tuple" }) |name| {
        const bytes = try std.fs.cwd().readFileAlloc(a, try kit.staged(a, try std.fmt.allocPrint(a, "data/eval_go/{s}.star", .{name})), 1 << 20);
        var d = text.Diag{};
        const cs = try script.split(a, name, bytes, &.{}, &d);
        for (cs) |c| markers += @intFromBool(c.expect != null);
    }
    // assign 23, builtin 4, dict 3, misc 4.
    try t.expectEqual(@as(usize, 34), markers);
}
