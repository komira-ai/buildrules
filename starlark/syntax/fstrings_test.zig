//! f-strings: the start, text, expression and end tokens, `{{` and `}}`, the `!` of a conversion against `!=`, brackets and nested
//! f-strings inside an expression, raw and triple-quoted f-strings, and their errors. Goldens: f_string, f_string_expressions.

const std = @import("std");
const kit = @import("testkit.zig");
const syntax = @import("starlark_syntax");

test "the f-string goldens pass" {
    try kit.expectGolden("f_string.golden");
    try kit.expectGolden("f_string_expressions.golden");
}

test "an f-string is f-string tokens, and the same text without the f is a string literal" {
    try kit.expectLexed("f\"a\" \"a\"",
        \\f-string start      # f"
        \\f-string text "a"   # a
        \\f-string end        # "
        \\string literal "a"  # "a"
        \\new line            #
        \\
    );
}

test "! at the top of an expression is a conversion, and != is a comparison" {
    try kit.expectLexed("f\"{a!r}\"",
        \\f-string start                 # f"
        \\f-string expression start '{'  # {
        \\identifier 'a'                 # a
        \\f-string bang '!'              # !
        \\identifier 'r'                 # r
        \\f-string expression end '}'    # }
        \\f-string end                   # "
        \\new line                       #
        \\
    );
    try kit.expectLexed("f\"{a!=b}\"",
        \\f-string start                 # f"
        \\f-string expression start '{'  # {
        \\identifier 'a'                 # a
        \\symbol '!='                    # !=
        \\identifier 'b'                 # b
        \\f-string expression end '}'    # }
        \\f-string end                   # "
        \\new line                       #
        \\
    );
}

test "braces and brackets inside an expression are symbols, and the expression ends at its own closing brace" {
    try kit.expectLexed("f\"{ {1: 2}[1] }\"",
        \\f-string start                 # f"
        \\f-string expression start '{'  # {
        \\symbol '{'                     # {
        \\integer literal '1'            # 1
        \\symbol ':'                     # :
        \\integer literal '2'            # 2
        \\symbol '}'                     # }
        \\symbol '['                     # [
        \\integer literal '1'            # 1
        \\symbol ']'                     # ]
        \\f-string expression end '}'    # }
        \\f-string end                   # "
        \\new line                       #
        \\
    );
}

test "an f-string inside an expression has tokens of its own" {
    try kit.expectLexed("f\"{f'{x}'}\"",
        \\f-string start                 # f"
        \\f-string expression start '{'  # {
        \\f-string start                 # f'
        \\f-string expression start '{'  # {
        \\identifier 'x'                 # x
        \\f-string expression end '}'    # }
        \\f-string end                   # '
        \\f-string expression end '}'    # }
        \\f-string end                   # "
        \\new line                       #
        \\
    );
}

test "a triple-quoted f-string holds fewer than three of its quotes" {
    try kit.expectLexed("f'''a''b'''",
        \\f-string start        # f'''
        \\f-string text "a''b"  # a''b
        \\f-string end          # '''
        \\new line              #
        \\
    );
}

test "an expression still open at the end of the input is left to the parser" {
    try kit.expectLexed("f\"{x",
        \\f-string start                 # f"
        \\f-string expression start '{'  # {
        \\identifier 'x'                 # x
        \\new line                       #
        \\
    );
}

test "a } alone in an f-string's text is an error" {
    try kit.expectLexed("f\"a}b\"",
        \\error: Parse error: invalid input `}`
        \\ --> x:1:4
        \\  |
        \\1 | f"a}b"
        \\  |    ^
        \\
    );
}

test "an f-string without its closing quote is unfinished from its text on" {
    try kit.expectLexed("f\"abc",
        \\error: Parse error: unfinished string literal
        \\ --> x:1:3
        \\  |
        \\1 | f"abc
        \\  |   ^^^
        \\
    );
}

test "a string left open inside an expression is reported as the expression missing its brace" {
    try kit.expectLexed("f\"{'a}\"",
        \\error: Parse error: f-string expression is missing closing `}`
        \\ --> x:1:4
        \\  |
        \\1 | f"{'a}"
        \\  |    ^^^^
        \\
    );
}

test "an invalid escape in an f-string is reported as a backslash, after what it read" {
    try kit.expectLexed("f\"\\x4\"",
        \\error: Parse error: invalid string escape sequence `\`
        \\ --> x:1:6
        \\  |
        \\1 | f"\x4"
        \\  |      ^
        \\
    );
}

fn textOf(a: std.mem.Allocator, src: []const u8, index: usize) ![]const u8 {
    return (try kit.tokensOf(a, src))[index].token.fstring_text;
}

test "an f-string's text has its escapes resolved; a raw one keeps its backslashes" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try std.testing.expectEqualStrings("a\tb{", try textOf(a, "f'a\\tb{{'", 1));
    try std.testing.expectEqualStrings("a\\tb", try textOf(a, "fr'a\\tb'", 1));
    try std.testing.expectEqualStrings("\\\xc3\xa9", try textOf(a, "fr'\\\xc3\xa9'", 1));
    try std.testing.expectEqualStrings("ab", try textOf(a, "f'a\rb'", 1));
    try std.testing.expectEqualStrings("a\nb", try textOf(a, "f'''a\nb'''", 1));
}

fn expectFailure(src: []const u8, kind: syntax.lexer.ErrorKind, begin: usize, end: usize) !void {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const got = (try syntax.listing.lexAll(arena.allocator(), src)).failure;
    try std.testing.expectEqual(kind, got.kind);
    try std.testing.expectEqual(begin, got.begin);
    try std.testing.expectEqual(end, got.end);
}

test "a newline in a one-line f-string, or the end of the input after a raw backslash, leaves it unfinished" {
    try expectFailure("f\"ab\n\"", .unfinished_string_literal, 2, 5);
    try expectFailure("fr'a\\", .unfinished_string_literal, 3, 5);
}

test "a ! inside brackets of an expression is not a conversion: it is invalid input" {
    try expectFailure("f\"{g(a!r)}\"", .invalid_input, 6, 7);
}

test "the lexer that returned an error returns it again" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var lx = syntax.lexer.Lexer.init(arena.allocator(), "f\"a}\"");
    try std.testing.expectEqual(syntax.token.Token{ .fstring_start = .double }, (try lx.next()).?.token);
    try std.testing.expectError(error.Lex, lx.next());
    try std.testing.expectError(error.Lex, lx.next());
    try std.testing.expectEqual(syntax.lexer.ErrorKind.invalid_input, lx.failure.?.kind);
}

test "every allocation or write failure while lexing f-strings is returned and leaks nothing" {
    try kit.expectFailuresHandled("f\"a{x!r}b{ {1: [2]}[1] }{f'{y}'}c\\t\" fr'\\n{z}'\n");
}
