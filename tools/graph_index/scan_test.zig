//! The lexer of the scanners (scan.zig): what is a token, what is skipped (comments, the inside of strings and characters, directives), how
//! the lines, columns and brace depths are counted, and the language names and extensions. Each case reads a short text with the style of a language.

const std = @import("std");
const t = std.testing;
const kit = @import("testkit.zig");
const scan = @import("scan.zig");

const zig: scan.Style = .{ .slash_comments = true, .chars = .c_like, .line_strings = true };
const rust: scan.Style = .{ .slash_comments = true, .nested_block = true, .rust_strings = true, .chars = .rust_like };
const mojo: scan.Style = .{ .hash_comments = true, .python_strings = true };
const c_style: scan.Style = .{ .slash_comments = true, .chars = .c_like, .directives = true, .transparent_extern = true };
const plain: scan.Style = .{};

fn expectLex(style: scan.Style, text: []const u8, want: []const u8) !void {
    var c = kit.Case.init();
    defer c.deinit();
    try t.expectEqualStrings(want, try kit.lexed(&c, style, text, false));
}

fn expectLexAt(style: scan.Style, text: []const u8, want: []const u8) !void {
    var c = kit.Case.init();
    defer c.deinit();
    try t.expectEqualStrings(want, try kit.lexed(&c, style, text, true));
}

test "identifiers, numbers and one-byte punctuation are tokens; a non-ASCII byte is part of an identifier" {
    try expectLex(zig, "a1 = 12 + b_c;", "a1 = 12 + b_c ;");
    try expectLex(zig, "x$y \xc3\xa9t\xc3\xa9 0x1F 1.5", "x$y \xc3\xa9t\xc3\xa9 0x1F 1 . 5");
    try expectLex(zig, "", "");
    try expectLex(zig, " \t\r\n\x0b\x0c ", "");
}

test "a token has its line, its byte column and the depth of the braces around it" {
    try expectLexAt(zig, "ab cd\n  ef", "ab@0:0/0 cd@0:3/0 ef@1:2/0");
    try expectLexAt(zig, "\xc3\xa9 x", "\xc3\xa9@0:0/0 x@0:3/0");
    try expectLexAt(zig, "{ a { b } c } d", "{@0:0/0 a@0:2/1 {@0:4/1 b@0:6/2 }@0:8/1 c@0:10/1 }@0:12/0 d@0:14/0");
}

test "a closing brace with none open leaves the depth at 0" {
    try expectLexAt(zig, "} x { y }", "}@0:0/0 x@0:2/0 {@0:4/0 y@0:6/1 }@0:8/0");
}

test "comments are skipped, and the lines in them are counted" {
    try expectLexAt(zig, "a // b {\nc /* d\n } */ e", "a@0:0/0 c@1:0/0 e@2:6/0");
    try expectLexAt(zig, "a /* b", "a@0:0/0");
    try expectLexAt(zig, "a / b", "a@0:0/0 /@0:2/0 b@0:4/0");
    try expectLexAt(zig, "a /* b */ /* c */ d", "a@0:0/0 d@0:18/0");
    try expectLex(plain, "a // b", "a / / b");
}

test "block comments nest when the language nests them" {
    try expectLex(rust, "a /* x /* y */ z */ b", "a b");
    try expectLex(zig, "a /* x /* y */ z */ b", "a z * / b");
}

test "hash comments run to the end of the line" {
    try expectLexAt(mojo, "a # b {\nc", "a@0:0/0 c@1:0/0");
    try expectLex(zig, "a # b", "a # b");
}

test "a string is one token with its quotes, and what is in it is not read" {
    try expectLex(zig, "a \"b{\" c", "a \"b{\" c");
    try expectLexAt(zig, "\"\\\"}\" x", "\"\\\"}\"@0:0/0 x@0:6/0");
    try expectLex(zig, "\"\\\\\" x", "\"\\\\\" x");
    try expectLexAt(zig, "\"abc\nd", "\"abc@0:0/0 d@1:0/0");
    try expectLexAt(zig, "\"a\\\nb\" c", "\"a\\\nb\"@0:0/0 c@1:3/0");
    try expectLex(zig, "x \"a\\", "x \"a\\");
    try expectLex(zig, "x \"a", "x \"a");
}

test "a string can hold a newline in Rust" {
    try expectLexAt(rust, "\"a\nb\" c", "\"a\nb\"@0:0/0 c@1:3/0");
    try expectLexAt(rust, "\"a\\\nb\" c", "\"a\\\nb\"@0:0/0 c@1:3/0");
}

test "a character literal is skipped in Zig and C; a digit separator is not one" {
    try expectLex(zig, "x '{' y '\\'' z '\\\\' w", "x y z w");
    try expectLex(zig, "1'000 x", "1 000 x");
    try expectLex(zig, "a\nb 'c\nd", "a b d");
    try expectLex(plain, "a 'b' c", "a b c");
}

test "in Rust a character is skipped and a lifetime is only its quote" {
    try expectLex(rust, "f('a', '\\n', '\xc3\xa9', '{', '\xe2\x82\xac', '\xf0\x9f\x98\x80') x", "f ( , , , , , ) x");
    try expectLex(rust, "fn f<'a>(x: &'a str) -> &'static str {", "fn f < a > ( x : & a str ) - > & static str {");
    try expectLex(rust, "x '", "x");
    try expectLex(rust, "x 'a", "x a");
    try expectLex(rust, "x '\\'' y", "x y");
}

test "a Rust raw string is skipped, with its hashes" {
    try expectLex(rust, "a r\"x{\" b", "a b");
    try expectLex(rust, "a r#\"x\"y{\"# b", "a b");
    try expectLex(rust, "a br##\"z\"#}\"## b", "a b");
    try expectLexAt(rust, "a r#\"x\ny\"# b", "a@0:0/0 b@1:4/0");
    try expectLex(rust, "a r#\"never ends", "a");
    try expectLex(rust, "a r\"x\" r", "a r");
}

test "r and b are names unless a raw string follows" {
    try expectLex(rust, "r x b y br z bar", "r x b y br z bar");
    try expectLex(rust, "r#abc", "r # abc");
    try expectLex(rust, "b\"x{\" c", "b \"x{\" c");
}

test "Python style strings: triple quotes, single quotes, and a string that ends at its line" {
    try expectLexAt(mojo, "a \"\"\"x{\n}\"\"\" b", "a@0:0/0 b@1:5/0");
    try expectLexAt(mojo, "a '''x{\n}''' b", "a@0:0/0 b@1:5/0");
    try expectLex(mojo, "a \"\"\"never ends", "a");
    try expectLex(mojo, "a 'x{' b \"y}\" c", "a 'x{' b \"y}\" c");
    try expectLexAt(mojo, "a \"abc\nb", "a@0:0/0 \"abc@0:2/0 b@1:0/0");
}

test "a Zig line string is skipped to the end of the line" {
    try expectLexAt(zig, "a\n    \\\\ text { \"\n  b", "a@0:0/0 b@2:2/0");
    try expectLex(zig, "a \\ b", "a \\ b");
}

test "a C directive is skipped, and #define makes a token for the name" {
    try expectLexAt(c_style, "#define A 1\n#include <x>\nint x;", "define:A@0:8/0 int@2:0/0 x@2:4/0 ;@2:5/0");
    try expectLex(c_style, "#define F(x) ((x) + 1)\nint y;", "define:F int y ;");
    try expectLexAt(c_style, "#define A \\\n 1 { \\\n }\nint y;", "define:A@0:8/0 int@3:0/0 y@3:4/0 ;@3:5/0");
    try expectLexAt(c_style, "#define A \\\r\n 1\r\nint y;", "define:A@0:8/0 int@2:0/0 y@2:4/0 ;@2:5/0");
    try expectLex(c_style, "  #  define B\nint z;", "define:B int z ;");
    try expectLex(c_style, "#define\nint z;", "int z ;");
    try expectLex(c_style, "#define 1\nint z;", "int z ;");
    try expectLex(c_style, "#if X { \n#endif\nint z;", "int z ;");
    try expectLex(c_style, "#\nint z;", "int z ;");
    try expectLex(c_style, "#define A", "define:A");
    try expectLex(c_style, "#define A \\", "define:A");
}

test "a # that does not start a line is not a directive" {
    try expectLex(c_style, "x # y", "x # y");
    try expectLex(c_style, "/* c */ #define Q", "# define Q");
    try expectLex(zig, "#define A", "# define A");
}

test "the braces of extern \"C\" do not count" {
    try expectLexAt(c_style, "extern \"C\" { int f(); }", "extern@0:0/0 \"C\"@0:7/0 int@0:13/0 f@0:17/0 (@0:18/0 )@0:19/0 ;@0:20/0");
    try expectLexAt(c_style, "extern { a } b", "extern@0:0/0 {@0:7/0 a@0:9/1 }@0:11/0 b@0:13/0");
    try expectLexAt(c_style, "extern \"C\" { { a } } }", "extern@0:0/0 \"C\"@0:7/0 {@0:13/0 a@0:15/1 }@0:17/0 }@0:21/0");
    try expectLexAt(c_style, "a \"s\" { b }", "a@0:0/0 \"s\"@0:2/0 {@0:6/0 b@0:8/1 }@0:10/0");
    try expectLexAt(c_style, "a \"s\" { b }", "a@0:0/0 \"s\"@0:2/0 {@0:6/0 b@0:8/1 }@0:10/0");
    try expectLexAt(zig, "extern \"C\" { a }","extern@0:0/0 \"C\"@0:7/0 {@0:11/0 a@0:13/1 }@0:15/0");
}

test "language names and the extensions of their sources" {
    try t.expectEqual(scan.Language.zig, scan.Language.parse("zig").?);
    try t.expectEqual(scan.Language.rust, scan.Language.parse("rust").?);
    try t.expectEqual(scan.Language.mojo, scan.Language.parse("mojo").?);
    try t.expectEqual(scan.Language.c, scan.Language.parse("c").?);
    try t.expectEqual(@as(?scan.Language, null), scan.Language.parse("go"));
    try t.expectEqual(@as(?scan.Language, null), scan.Language.parse(""));
    try t.expectEqual(@as(usize, 1), scan.Language.zig.extensions().len);
    try t.expectEqualStrings(".rs", scan.Language.rust.extensions()[0]);
    try t.expectEqualStrings(".mojo", scan.Language.mojo.extensions()[0]);
    try t.expectEqual(@as(usize, 8), scan.Language.c.extensions().len);
}

test "a failed allocation ends the lexing as out of memory" {
    var c = kit.Case.init();
    defer c.deinit();
    const text = "#define A 1\nextern \"C\" { int f(void); }\nstruct s { int a; };\n";
    var index: usize = 0;
    while (true) : (index += 1) {
        var failing = t.FailingAllocator.init(c.a(), .{ .fail_index = index, .resize_fail_index = 0 });
        if (scan.lex(failing.allocator(), c_style, text)) |_| {
            try t.expect(!failing.has_induced_failure);
            break;
        } else |e| try t.expectEqual(error.OutOfMemory, e);
        if (index > 500) return error.NeverSucceeded;
    }
    try t.expect(index > 0);
}

test "a comment that runs to the end of the text, with no newline, ends there" {
    try expectLex(zig, "a // c", "a");
    try expectLex(mojo, "a # c", "a");
    try expectLex(zig, "a \\\\ c", "a");
}

test "a quote at the very start of the text is a character literal in the C style" {
    try expectLex(zig, "'x' y", "y");
    try expectLex(zig, "a'b c", "a b c");
}
