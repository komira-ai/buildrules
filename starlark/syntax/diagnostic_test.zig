//! The error renderer against annotate-snippets 0.12.18's plain rendering, as starlark-rust shows a lexer or parser error: one
//! case per shape of span (one line, empty, several lines, \r\n, tabs and wide characters, long and deeply indented lines), each
//! the exact bytes the renderer writes for the file name `x`. Each case is also rendered once with each of its allocations failing, and
//! once into a writer that has room for each shorter length of its text: each fails with that error.

const std = @import("std");
const syntax = @import("starlark_syntax");

const Case = struct { src: []const u8, begin: usize, end: usize, message: []const u8 = "msg", want: []const u8 };

fn expectRendered(cases: []const Case) !void {
    for (cases) |c| {
        var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        defer arena.deinit();
        var out: std.Io.Writer.Allocating = .init(arena.allocator());
        try syntax.diagnostic.render(arena.allocator(), &out.writer, "x", c.src, c.begin, c.end, c.message);
        std.testing.expectEqualStrings(c.want, out.written()) catch |e| {
            std.debug.print("span {d}..{d} of {s}\n", .{ c.begin, c.end, c.src });
            return e;
        };
        var buf: [4096]u8 = undefined;
        var fail_index: usize = 0;
        while (true) : (fail_index += 1) {
            var inner = std.heap.ArenaAllocator.init(std.testing.allocator);
            defer inner.deinit();
            var failing = std.testing.FailingAllocator.init(inner.allocator(), .{ .fail_index = fail_index });
            var w = std.Io.Writer.fixed(&buf);
            if (syntax.diagnostic.render(failing.allocator(), &w, "x", c.src, c.begin, c.end, c.message)) |_| {
                try std.testing.expect(!failing.has_induced_failure);
                break;
            } else |e| try std.testing.expectEqual(error.OutOfMemory, e);
        }
        for (0..c.want.len) |n| {
            var w = std.Io.Writer.fixed(buf[0..n]);
            try std.testing.expectError(error.WriteFailed, syntax.diagnostic.render(arena.allocator(), &w, "x", c.src, c.begin, c.end, c.message));
        }
    }
}

test "a span on one line has a caret under each of its display columns, after the line's number and bar" {
    try expectRendered(&.{
        .{ .src = "unknown $&%+ operator", .begin = 8, .end = 9, .message = "Parse error: invalid input `$`", .want = "error: Parse error: invalid input `$`\n --> x:1:9\n  |\n1 | unknown $&%+ operator\n  |         ^" },
        .{ .src = "test + ' of thing that\n'", .begin = 7, .end = 22, .message = "Parse error: unfinished string literal", .want = "error: Parse error: unfinished string literal\n --> x:1:8\n  |\n1 | test + ' of thing that\n  |        ^^^^^^^^^^^^^^^" },
        .{ .src = "abc def", .begin = 4, .end = 4, .want = "error: msg\n --> x:1:5\n  |\n1 | abc def\n  |     ^" },
        .{ .src = "abc", .begin = 3, .end = 3, .want = "error: msg\n --> x:1:4\n  |\n1 | abc\n  |    ^" },
        .{ .src = "abc\n", .begin = 3, .end = 4, .want = "error: msg\n --> x:1:4\n  |\n1 | abc\n  |    ^" },
        .{ .src = "abc\ndef\n", .begin = 4, .end = 8, .want = "error: msg\n --> x:2:1\n  |\n2 | def\n  | ^^^" },
        .{ .src = "l1\nl2\nl3\nl4\nl5\nl6\nl7\nl8\nl9\nl10\nl11\nl12\n", .begin = 27, .end = 30, .want = "error: msg\n  --> x:10:1\n   |\n10 | l10\n   | ^^^" },
        .{ .src = "l1\nl2\nl3\nl4\nl5\nl6\nl7\nl8\nl9\nl10\nl11\nl12\n", .begin = 24, .end = 26, .want = "error: msg\n --> x:9:1\n  |\n9 | l9\n  | ^^" },
    });
}

test "an empty span, an empty line and the end of the input get one caret, one past the last character at the end of a line" {
    try expectRendered(&.{
        .{ .src = "abc def\nxyz\n", .begin = 7, .end = 7, .want = "error: msg\n --> x:1:8\n  |\n1 | abc def\n  |        ^" },
        .{ .src = "", .begin = 0, .end = 0, .want = "error: msg\n --> x:1:1\n  |\n1 |\n  | ^" },
        .{ .src = "abc\n", .begin = 4, .end = 4, .want = "error: msg\n --> x:2:1\n  |\n2 |\n  | ^" },
        .{ .src = "a\n\nb\n", .begin = 2, .end = 2, .want = "error: msg\n --> x:2:1\n  |\n2 |\n  | ^" },
        .{ .src = "abc\ndef\n", .begin = 4, .end = 4, .want = "error: msg\n --> x:2:1\n  |\n2 | def\n  | ^" },
        .{ .src = "ab\r\ncd\r\n", .begin = 2, .end = 2, .message = "m", .want = "error: m\n --> x:1:3\n  |\n1 | ab\n  |   ^" },
    });
}

test "a span over several lines draws every line, starting with / in the indentation or _^ after text, and ending in |_^ under its last character" {
    try expectRendered(&.{
        .{ .src = "abc\ndef\nghi\n", .begin = 0, .end = 4, .want = "error: msg\n --> x:1:1\n  |\n1 | / abc\n2 | | def\n  | |_^" },
        .{ .src = "abc\ndef\n", .begin = 0, .end = 8, .want = "error: msg\n --> x:1:1\n  |\n1 | / abc\n2 | | def\n  | |____^" },
        .{ .src = "abc\ndef", .begin = 0, .end = 7, .want = "error: msg\n --> x:1:1\n  |\n1 | / abc\n2 | | def\n  | |___^" },
        .{ .src = "def f(x):\n    return x + 1\n\nf(2)\n", .begin = 0, .end = 20, .want = "error: msg\n --> x:1:1\n  |\n1 | / def f(x):\n2 | |     return x + 1\n  | |__________^" },
        .{ .src = "def f(x):\n    return x + 1\n\nf(2)\n", .begin = 14, .end = 31, .want = "error: msg\n --> x:2:5\n  |\n2 | /     return x + 1\n3 | |\n4 | | f(2)\n  | |___^" },
        .{ .src = "def f(x):\n    return x + 1\n\nf(2)\n", .begin = 4, .end = 22, .want = "error: msg\n --> x:1:5\n  |\n1 |   def f(x):\n  |  _____^\n2 | |     return x + 1\n  | |____________^" },
        .{ .src = "def f(x):\n    return x + 1\n\nf(2)\n", .begin = 4, .end = 26, .want = "error: msg\n --> x:1:5\n  |\n1 |   def f(x):\n  |  _____^\n2 | |     return x + 1\n  | |________________^" },
        .{ .src = "def f(x):\n    return x + 1\n\nf(2)\n", .begin = 14, .end = 28, .want = "error: msg\n --> x:2:5\n  |\n2 | /     return x + 1\n3 | |\n4 | | f(2)\n  | |_^" },
        .{ .src = "def f(x):\n    return x + 1\n\nf(2)\n", .begin = 14, .end = 27, .want = "error: msg\n --> x:2:5\n  |\n2 | /     return x + 1\n3 | |\n  | |_^" },
        .{ .src = "a = 1\nb = foo(\n    1,\n    2)\nc = 4\n", .begin = 10, .end = 28, .want = "error: msg\n --> x:2:5\n  |\n2 |   b = foo(\n  |  _____^\n3 | |     1,\n4 | |     2)\n  | |______^" },
        .{ .src = "line1 x\nline2 x\nline3 x\nline4 x\nline5 x\nline6 x\nline7 x\nline8 x\nline9 x\nline10 x\nline11 x\nline12 x\nline13 x\nline14 x\n", .begin = 13, .end = 103, .want = "error: msg\n  --> x:2:6\n   |\n 2 |   line2 x\n   |  ______^\n 3 | | line3 x\n 4 | | line4 x\n 5 | | line5 x\n 6 | | line6 x\n 7 | | line7 x\n 8 | | line8 x\n 9 | | line9 x\n10 | | line10 x\n11 | | line11 x\n12 | | line12 x\n13 | | line13 x\n   | |____^" },
        .{ .src = "l1\nl2\nl3\nl4\nl5\nl6\nl7\nl8\nl9\nl10\nl11\nl12\n", .begin = 25, .end = 29, .want = "error: msg\n  --> x:9:2\n   |\n 9 |   l9\n   |  __^\n10 | | l10\n   | |__^" },
        .{ .src = "if x:   \n   \n\n    y\n", .begin = 0, .end = 18, .want = "error: msg\n --> x:1:1\n  |\n1 | / if x:   \n2 | |    \n3 | |\n4 | |     y\n  | |____^" },
        .{ .src = "abc\ndef", .begin = 3, .end = 4, .message = "m", .want = "error: m\n --> x:1:4\n  |\n1 |   abc\n  |  ____^\n2 | | def\n  | |_^" },
        .{ .src = "  foo(\n    a,\n    b)\nz\n", .begin = 1, .end = 20, .message = "m", .want = "error: m\n --> x:1:2\n  |\n1 | /   foo(\n2 | |     a,\n3 | |     b)\n  | |______^" },
        .{ .src = "x = foo(\n  1,\n  2)\n", .begin = 4, .end = 19, .message = "m", .want = "error: m\n --> x:1:5\n  |\n1 |   x = foo(\n  |  _____^\n2 | |   1,\n3 | |   2)\n  | |_____^" },
        .{ .src = "x = foo(\n  1,\n  2)", .begin = 4, .end = 18, .message = "m", .want = "error: m\n --> x:1:5\n  |\n1 |   x = foo(\n  |  _____^\n2 | |   1,\n3 | |   2)\n  | |____^" },
        .{ .src = "a\nb\nc\n", .begin = 0, .end = 5, .message = "m", .want = "error: m\n --> x:1:1\n  |\n1 | / a\n2 | | b\n3 | | c\n  | |_^" },
        .{ .src = "l1\nl2\nl3\nl4\nl5\nl6\nl7\nl8\nfoo(\n  1)\nz\n", .begin = 24, .end = 33, .message = "m", .want = "error: m\n  --> x:9:1\n   |\n 9 | / foo(\n10 | |   1)\n   | |____^" },
        .{ .src = "x = a(\n\nz\n", .begin = 4, .end = 8, .message = "m", .want = "error: m\n --> x:1:5\n  |\n1 |   x = a(\n  |  _____^\n2 | |\n3 | | z\n  | |_^" },
    });
}

test "\\r\\n ends a line as \\n does, and a lone \\r shows as its picture" {
    try expectRendered(&.{
        .{ .src = "abc\r\ndef\r\nghi\r\n", .begin = 3, .end = 5, .want = "error: msg\n --> x:1:4\n  |\n1 |   abc\n  |  ____^\n2 | | def\n  | |_^" },
        .{ .src = "abc\r\ndef\r\nghi\r\n", .begin = 3, .end = 4, .want = "error: msg\n --> x:1:4\n  |\n1 | abc\n  |    ^" },
        .{ .src = "abc\r\ndef\r\nghi\r\n", .begin = 4, .end = 5, .want = "error: msg\n --> x:1:5\n  |\n1 |   abc\n  |  ____^\n2 | | def\n  | |_^" },
        .{ .src = "abc\r\ndef\r\nghi\r\n", .begin = 4, .end = 4, .want = "error: msg\n --> x:1:5\n  |\n1 | abc\n  |    ^" },
        .{ .src = "abc\r\n", .begin = 3, .end = 5, .want = "error: msg\n --> x:1:4\n  |\n1 | abc\n  |    ^" },
        .{ .src = "ab\r\ncd\r\n", .begin = 0, .end = 2, .message = "m", .want = "error: m\n --> x:1:1\n  |\n1 | ab\n  | ^^" },
        .{ .src = "ab\r\ncd\r\nef\r\n", .begin = 1, .end = 9, .message = "m", .want = "error: m\n --> x:1:2\n  |\n1 |   ab\n  |  __^\n2 | | cd\n3 | | ef\n  | |_^" },
        .{ .src = "a\rb$\n", .begin = 3, .end = 4, .message = "m", .want = "error: m\n --> x:1:4\n  |\n1 | a␍b$\n  |    ^" },
    });
}

test "a tab is four columns, a wide character two and a combining mark none; the column after the file name counts characters" {
    try expectRendered(&.{
        .{ .src = "\tfoo bar\n", .begin = 1, .end = 4, .want = "error: msg\n --> x:1:2\n  |\n1 |     foo bar\n  |     ^^^" },
        .{ .src = "a\t=\t1\n", .begin = 1, .end = 4, .want = "error: msg\n --> x:1:2\n  |\n1 | a    =    1\n  |  ^^^^^^^^^" },
        .{ .src = "# ún = ú + foo\n", .begin = 13, .end = 16, .want = "error: msg\n --> x:1:12\n  |\n1 | # ún = ú + foo\n  |            ^^^" },
        .{ .src = "x = '日本語' + foo\n", .begin = 18, .end = 21, .want = "error: msg\n --> x:1:13\n  |\n1 | x = '日本語' + foo\n  |                ^^^" },
        .{ .src = "x = '日本語' + foo\n", .begin = 5, .end = 14, .want = "error: msg\n --> x:1:6\n  |\n1 | x = '日本語' + foo\n  |      ^^^^^^" },
        .{ .src = "a\x01b\x7f\tc\u{202e}d\n", .begin = 5, .end = 6, .want = "error: msg\n --> x:1:6\n  |\n1 | a␁b␡    c�d\n  |         ^" },
        .{ .src = "\tx = foo(\n\t  1)\n", .begin = 5, .end = 15, .want = "error: msg\n --> x:1:6\n  |\n1 |       x = foo(\n  |  _________^\n2 | |       1)\n  | |________^" },
        .{ .src = "a = '😀' + foo\n", .begin = 13, .end = 16, .want = "error: msg\n --> x:1:11\n  |\n1 | a = '😀' + foo\n  |            ^^^" },
        .{ .src = "e\u{301}x = foo\n", .begin = 7, .end = 10, .want = "error: msg\n --> x:1:7\n  |\n1 | e\u{301}x = foo\n  |      ^^^" },
        .{ .src = "表意 = $\n", .begin = 9, .end = 10, .message = "m", .want = "error: m\n --> x:1:6\n  |\n1 | 表意 = $\n  |        ^" },
        .{ .src = "a🐛b$\n", .begin = 6, .end = 7, .message = "m", .want = "error: m\n --> x:1:4\n  |\n1 | a🐛b$\n  |     ^" },
        .{ .src = "a\u{200d}b\u{202e}$\n", .begin = 8, .end = 9, .message = "m", .want = "error: m\n --> x:1:5\n  |\n1 | ab�$\n  |    ^" },
    });
}

test "a message of several lines is indented under the first, and an empty message leaves error: alone" {
    try expectRendered(&.{
        .{ .src = "x\n", .begin = 0, .end = 1, .message = "first line\nsecond\n\nfourth\twith tab", .want = "error: first line\n       second\n       \n       fourth    with tab\n --> x:1:1\n  |\n1 | x\n  | ^" },
        .{ .src = "x\n", .begin = 0, .end = 1, .message = "", .want = "error: \n --> x:1:1\n  |\n1 | x\n  | ^" },
        .{ .src = "abc\n", .begin = 1, .end = 2, .message = "line1\n", .want = "error: line1\n       \n --> x:1:2\n  |\n1 | abc\n  |  ^" },
    });
}

test "a line wider than the terminal, or deeply indented, is cut to a window around the span with ... at each cut" {
    try expectRendered(&.{
        .{ .src = "                              foo(bar)\n", .begin = 34, .end = 37, .want = "error: msg\n --> x:1:35\n  |\n1 | ...                   foo(bar)\n  |                           ^^^" },
        .{ .src = "                          foo(bar)\n", .begin = 30, .end = 33, .want = "error: msg\n --> x:1:31\n  |\n1 |                           foo(bar)\n  |                               ^^^" },
        .{ .src = "x = [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31, 32, 33, 34, 35, 36, 37, 38, 39, 40, 41, 42, 43, 44, 45, 46, 47, 48, 49, 50, 51, 52, 53, 54, 55, 56, 57, 58, 59]  # tail\n", .begin = 236, .end = 242, .want = "error: msg\n --> x:1:237\n  |\n1 | ... 45, 46, 47, 48, 49, 50, 51, 52, 53, 54, 55, 56, 57, 58, 59]  # tail\n  |                                                                  ^^^^^^" },
        .{ .src = "x = [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31, 32, 33, 34, 35, 36, 37, 38, 39, 40, 41, 42, 43, 44, 45, 46, 47, 48, 49, 50, 51, 52, 53, 54, 55, 56, 57, 58, 59]  # tail\n", .begin = 5, .end = 6, .want = "error: msg\n --> x:1:6\n  |\n1 | x = [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31, 32, 33, 34...\n  |      ^" },
        .{ .src = "xxxxxxxxxx yyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyy zwwwwwwwwwwwwwwwwwwwwwwwwwwwwwwwwwwwwwwwwwwwwwwwwwwwwwwwwwwwwwwwwwwwwwwwwwwwwwwwwwwwwwwwwwwwwwwwwwwww\n", .begin = 11, .end = 311, .want = "error: msg\n --> x:1:12\n  |\n1 | ...xx yyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyy...yyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyy zw...\n  |       ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^...^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^" },
        .{ .src = "                           foo bar\n", .begin = 31, .end = 34, .message = "m", .want = "error: m\n --> x:1:32\n  |\n1 | ...                   foo bar\n  |                           ^^^" },
        .{ .src = "012345678901234567890123456789012345678901234567890123456789012345678901234567890123456789012345678901234567890123456789012345678901234567890123456789012345678901234567890123456789012345678901234567890123456789012345678901234567890123456789012345678901234567890123456789012345678901234567890123456789\n", .begin = 150, .end = 153, .message = "m", .want = "error: m\n --> x:1:151\n  |\n1 | ...7890123456789012345678901234567890123456789012345678901234567890123456789012345678901234567890123456789012345678901234567890123456...\n  |                                                                   ^^^" },
        .{ .src = "012345678901234567890123456789012345678901234567890123456789012345678901234567890123456789012345678901234567890123456789012345678901234567890123456789012345678901234567890123456789012345678901234567890123456789012345678901234567890123456789012345678901234567890123456789012345678901234567890123456789\n", .begin = 10, .end = 290, .message = "m", .want = "error: m\n --> x:1:11\n  |\n1 | ...789012345678901234567890123456789012345678901234...567890123456789012345678901234567890123456789012...\n  |       ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^...^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^" },
        .{ .src = "012345678901234567890123456789012345678901234567890123456789012345678901234567890123456789012345678901234567890123456789012345678901234567890123456789012345678901234567890123456789012345678901234567890123456789012345678901234567890123456789012345678901234567890123456789012345678901234567890123456789\n", .begin = 297, .end = 300, .message = "m", .want = "error: m\n --> x:1:298\n  |\n1 | ...456789012345678901234567890123456789012345678901234567890123456789\n  |                                                                   ^^^" },
        .{ .src = "                              f(\n\n                              )\n", .begin = 31, .end = 65, .want = "error: msg\n --> x:1:32\n  |\n1 |   ...                   f(\n  |  ________________________^\n2 | | ...\n3 | | ...                   )\n  | |_______________________^" },
    });
}

test "a byte that starts no UTF-8 character shows as U+FFFD" {
    try expectRendered(&.{
        .{ .src = "a\xffb\xe6\x97$", .begin = 5, .end = 6, .want = "error: msg\n --> x:1:6\n  |\n1 | a\u{fffd}b\u{fffd}\u{fffd}$\n  |      ^" },
    });
}

test "a file name of any characters is written as those characters" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var out: std.Io.Writer.Allocating = .init(arena.allocator());
    try syntax.diagnostic.render(arena.allocator(), &out.writer, "d\u{e9}j\u{e0}/\u{4e2d}.bzl\xff", "$", 0, 1, "msg");
    try std.testing.expectEqualStrings("error: msg\n --> d\u{e9}j\u{e0}/\u{4e2d}.bzl\u{fffd}:1:1\n  |\n1 | $\n  | ^", out.written());
}
