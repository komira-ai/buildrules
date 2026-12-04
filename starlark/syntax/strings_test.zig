//! String and bytes literals: quotes and prefixes (`r`, `b`, `br`, `rb`), triple quotes, every escape and what an invalid one is
//! reported as, line continuations, carriage returns, and unfinished literals. Goldens: string_escape, string_escape.fail,
//! string_lit.fail, escape_newline, multiline_triple.

const std = @import("std");
const kit = @import("testkit.zig");
const syntax = @import("starlark_syntax");

test "the string goldens pass" {
    try kit.expectGolden("string_escape.golden");
    try kit.expectGolden("string_escape.fail.golden");
    try kit.expectGolden("string_lit.fail.golden");
    try kit.expectGolden("escape_newline.golden");
    try kit.expectGolden("multiline_triple.golden");
}

test "every one-character escape is resolved, and the value prints as Rust's {:?} prints it" {
    try kit.expectLexed("'\\n\\t\\r\\a\\b\\f\\v\\\\\\'\\\"'",
        \\string literal "\n\t\r\u{7}\u{8}\u{c}\u{b}\\'\""  # '\n\t\r\a\b\f\v\\\'\"'
        \\new line                                          #
        \\
    );
}

test "hex, \\u, \\U and octal escapes give a character" {
    try kit.expectLexed("'\\x41\\u00e9\\U0001F600\\101\\7\\xFF\\777'",
        \\string literal "Aé😀A\u{7}ÿǿ"  # '\x41\u00e9\U0001F600\101\7\xFF\777'
        \\new line                      #
        \\
    );
}

test "an unknown escape keeps its backslash" {
    try kit.expectLexed("'\\w\\8'",
        \\string literal "\\w\\8"  # '\w\8'
        \\new line                 #
        \\
    );
}

test "a backslash before a newline continues the string on the next line" {
    try kit.expectLexed("'a\\\nb' 'c\\d'",
        \\string literal "ab"    # 'a\\nb'
        \\string literal "c\\d"  # 'c\d'
        \\new line               #
        \\
    );
}

test "a raw string keeps its backslashes, and one before a quote keeps the quote in the string" {
    try kit.expectLexed("r'\\n' r'\\'' r\"\\\"\"",
        \\string literal "\\n"  # r'\n'
        \\string literal "'"    # r'\''
        \\string literal "\""   # r"\""
        \\new line              #
        \\
    );
}

test "a triple-quoted string holds quotes and newlines" {
    try kit.expectLexed("'''a''b''' \"\"\"x\ny\"\"\"",
        \\string literal "a''b"  # '''a''b'''
        \\string literal "x\ny"  # """x\ny"""
        \\new line               #
        \\
    );
}

test "bytes literals print their length; \\x and octal give one byte, \\u its UTF-8" {
    try kit.expectLexed("b'ab\\x80\\xff\\u00e9' rb'\\x41' br\"\\n\" b'\\101'",
        \\bytes literal (6 bytes)  # b'ab\x80\xff\u00e9'
        \\bytes literal (4 bytes)  # rb'\x41'
        \\bytes literal (2 bytes)  # br"\n"
        \\bytes literal (1 bytes)  # b'\101'
        \\new line                 #
        \\
    );
}

test "only r, f, fr, b, br and rb start a literal: another word before a quote is an identifier" {
    try kit.expectLexed("x'a' rf'a' R\"a\"",
        \\identifier 'x'      # x
        \\string literal "a"  # 'a'
        \\identifier 'rf'     # rf
        \\string literal "a"  # 'a'
        \\identifier 'R'      # R
        \\string literal "a"  # "a"
        \\new line            #
        \\
    );
}

fn valueOf(a: std.mem.Allocator, src: []const u8) ![]const u8 {
    const tokens = try kit.tokensOf(a, src);
    return switch (tokens[0].token) {
        .string => |s| s,
        .bytes => |b| b,
        else => error.TestUnexpectedResult,
    };
}

test "the value of a literal is its text with the escapes resolved" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try std.testing.expectEqualStrings("ab\x80\xff\xc3\xa9", try valueOf(a, "b'ab\\x80\\xff\\u00e9'"));
    try std.testing.expectEqualStrings("\xc3\xbf", try valueOf(a, "'\\xFF'"));
    try std.testing.expectEqualStrings("\x008", try valueOf(a, "'\\08'"));
    try std.testing.expectEqualStrings("\x01x", try valueOf(a, "'\\1x'"));
    try std.testing.expectEqualStrings("\\\xc3\xa9", try valueOf(a, "'\\\xc3\xa9'"));
    try std.testing.expectEqualStrings("plain", try valueOf(a, "'plain'"));
}

test "a carriage return in a string is dropped, and backslash, carriage return, newline continues the line" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try std.testing.expectEqualStrings("ab", try valueOf(a, "'a\rb'"));
    try std.testing.expectEqualStrings("ab", try valueOf(a, "'a\\\r\nb'"));
    try std.testing.expectEqualStrings("ab", try valueOf(a, "b'a\rb'"));
}

test "a triple-quoted string with escapes keeps its newlines and drops its closing quotes" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try std.testing.expectEqualStrings("a\tb\nc", try valueOf(a, "'''a\\tb\nc'''"));
    try std.testing.expectEqualStrings("x\ty", try valueOf(a, "'''x\\ty'''"));
    try std.testing.expectEqualStrings("q\"", try valueOf(a, "\"\"\"q\\\"\"\"\"\"\""));
    try std.testing.expectEqualStrings("a\nb", try valueOf(a, "b'''a\\nb'''"));
}

test "raw literals keep a backslash before any character but a quote" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try std.testing.expectEqualStrings("a'b", try valueOf(a, "r'a\\'b'"));
    try std.testing.expectEqualStrings("a\\nb", try valueOf(a, "r'a\\nb'"));
    try std.testing.expectEqualStrings("\\\xc3\xa9", try valueOf(a, "r'\\\xc3\xa9'"));
    try std.testing.expectEqualStrings("\\x41\"", try valueOf(a, "br'\\x41\\\"'"));
}

test "an invalid escape is an error naming what follows the backslash, at the backslash" {
    try kit.expectLexed("'\\x4'",
        \\error: Parse error: invalid string escape sequence `x4'`
        \\ --> x:1:2
        \\  |
        \\1 | '\x4'
        \\  |  ^^^^
        \\
    );
    try kit.expectLexed("'\\uD800'",
        \\error: Parse error: invalid string escape sequence `uD800`
        \\ --> x:1:2
        \\  |
        \\1 | '\uD800'
        \\  |  ^^^^^^
        \\
    );
    try kit.expectLexed("b'a\\x80\\400'",
        \\error: Parse error: invalid string escape sequence `400`
        \\ --> x:1:8
        \\  |
        \\1 | b'a\x80\400'
        \\  |        ^^^^
        \\
    );
}

test "a backslash at the end of the input is a missing escape" {
    try kit.expectLexed("'abc\\",
        \\error: Parse error: missing string escape sequence, only saw `\`
        \\ --> x:1:5
        \\  |
        \\1 | 'abc\
        \\  |     ^
        \\
    );
}

fn expectFailure(src: []const u8, kind: syntax.lexer.ErrorKind, text: []const u8, begin: usize, end: usize) !void {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const got = (try syntax.listing.lexAll(arena.allocator(), src)).failure;
    try std.testing.expectEqual(kind, got.kind);
    try std.testing.expectEqualStrings(text, got.text);
    try std.testing.expectEqual(begin, got.begin);
    try std.testing.expectEqual(end, got.end);
}

test "a backslash and a carriage return not before a newline is an invalid escape of both and what follows" {
    try expectFailure("'a\\\rb'", .invalid_escape_sequence, "\rb", 2, 5);
    try expectFailure("'a\\\r", .invalid_escape_sequence, "\r", 2, 4);
}

test "an unfinished literal is an error over what there is of it, up to the end of the line" {
    try kit.expectLexed("'''abc",
        \\error: Parse error: unfinished string literal
        \\ --> x:1:1
        \\  |
        \\1 | '''abc
        \\  | ^^^^^^
        \\
    );
    try kit.expectLexed("r'a\\",
        \\error: Parse error: unfinished string literal
        \\ --> x:1:1
        \\  |
        \\1 | r'a\
        \\  | ^^^^
        \\
    );
    try kit.expectLexed("'a\\tb\n'",
        \\error: Parse error: unfinished string literal
        \\ --> x:1:1
        \\  |
        \\1 | 'a\tb
        \\  | ^^^^^
        \\
    );
    try expectFailure("'a\rb", .unfinished_string_literal, "", 0, 4);
    try expectFailure("b'ab", .unfinished_string_literal, "", 0, 4);
    try expectFailure("b'a\\nb", .unfinished_string_literal, "", 0, 6);
}

test "a backslash before a newline continues a one-line string: neither is in its value" {
    try kit.expectLexed("'a\\\nb'",
        \\string literal "ab"  # 'a\\nb'
        \\new line             #
        \\
    );
}

test "every allocation or write failure while lexing literals is returned and leaks nothing" {
    try kit.expectFailuresHandled("x = 'a\\tb' + b'\\x00' + r'\\n' + '''q\nr''' + 'plain'\n");
}
