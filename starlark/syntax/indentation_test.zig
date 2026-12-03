//! Indentation: blocks open and close with the indentation of a line (`indent`, one `dedent` per closed block, the open ones closed
//! at the end of the input), comment-only and blank lines, newlines inside brackets, and the two indentation errors (a tab, a dedent
//! to a column no open block starts at). Goldens: indentation, dedent, comment, final_comment, simple_example.

const std = @import("std");
const kit = @import("testkit.zig");
const syntax = @import("starlark_syntax");

test "the indentation goldens pass" {
    try kit.expectGolden("indentation.golden");
    try kit.expectGolden("dedent.golden");
}

test "the comment goldens pass" {
    try kit.expectGolden("comment.golden");
    try kit.expectGolden("final_comment.golden");
    try kit.expectGolden("simple_example.golden");
}

test "every block still open at the end of the input closes there, after the last newline" {
    try kit.expectLexed("def f():\n  if x:\n    pass",
        \\keyword 'def'             # def
        \\identifier 'f'            # f
        \\symbol '('                # (
        \\symbol ')'                # )
        \\symbol ':'                # :
        \\new line                  # \n
        \\new indentation block     #   
        \\keyword 'if'              # if
        \\identifier 'x'            # x
        \\symbol ':'                # :
        \\new line                  # \n
        \\new indentation block     #     
        \\keyword 'pass'            # pass
        \\new line                  # 
        \\end of indentation block  # 
        \\end of indentation block  #
        \\
    );
}

test "a line of only a comment gives a comment and neither a newline nor a change of block" {
    try kit.expectLexed("if x:\n  a\n# c\n  b",
        \\keyword 'if'              # if
        \\identifier 'x'            # x
        \\symbol ':'                # :
        \\new line                  # \n
        \\new indentation block     #   
        \\identifier 'a'            # a
        \\new line                  # \n
        \\comment ' c'              # # c
        \\identifier 'b'            # b
        \\new line                  # 
        \\end of indentation block  #
        \\
    );
}

test "a blank line inside a block gives a newline and no change of block" {
    try kit.expectLexed("if x:\n  a\n\n  b",
        \\keyword 'if'              # if
        \\identifier 'x'            # x
        \\symbol ':'                # :
        \\new line                  # \n
        \\new indentation block     #   
        \\identifier 'a'            # a
        \\new line                  # \n
        \\new line                  # \n
        \\identifier 'b'            # b
        \\new line                  # 
        \\end of indentation block  #
        \\
    );
}

test "a newline inside brackets is not a token and the next line's indentation is not read" {
    try kit.expectLexed("f(a,\n  b)\nc",
        \\identifier 'f'  # f
        \\symbol '('      # (
        \\identifier 'a'  # a
        \\symbol ','      # ,
        \\identifier 'b'  # b
        \\symbol ')'      # )
        \\new line        # \n
        \\identifier 'c'  # c
        \\new line        #
        \\
    );
}

fn expectFailure(src: []const u8, kind: syntax.lexer.ErrorKind, begin: usize, end: usize) !void {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const got = try syntax.listing.lexAll(arena.allocator(), src);
    try std.testing.expectEqual(kind, got.failure.kind);
    try std.testing.expectEqual(begin, got.failure.begin);
    try std.testing.expectEqual(end, got.failure.end);
}

test "a dedent to a column no open block starts at is an error from the newline to the code" {
    try expectFailure("if x:\n    a\n  b", .indentation, 11, 14);
}

test "a tab in the indentation is an error at the newline before it" {
    try expectFailure("if x:\n\tpass", .invalid_tab, 5, 5);
    try expectFailure("\tx", .invalid_tab, 0, 0);
    try expectFailure("if x:\n  \t  pass", .invalid_tab, 5, 5);
}

test "a tab after the indentation is an error where it starts" {
    try expectFailure("a\tb", .invalid_tab, 1, 1);
}

test "the indentation and tab errors are rendered with upstream's messages at their spans" {
    // The span runs from the newline to the code: the last character it holds is the space before `b`.
    try kit.expectLexed("if x:\n    a\n  b",
        \\error: Parse error: incorrect indentation
        \\ --> x:2:6
        \\  |
        \\2 |       a
        \\  |  ______^
        \\3 | |   b
        \\  | |__^
        \\
    );
    try kit.expectLexed("a\tb",
        \\error: Parse error: tabs are not allowed
        \\ --> x:1:2
        \\  |
        \\1 | a    b
        \\  |  ^
        \\
    );
    try kit.expectLexed("\tx",
        \\error: Parse error: tabs are not allowed
        \\ --> x:1:1
        \\  |
        \\1 |     x
        \\  | ^
        \\
    );
}

test "a comment line at the start, before code and at the end is a comment token, with a final carriage return left out" {
    try kit.expectLexed("# a\r\nx\n  # b\n# c",
        \\comment ' a'    # # a
        \\identifier 'x'  # x
        \\new line        # \n
        \\comment ' b'    # # b
        \\comment ' c'    # # c
        \\new line        #
        \\
    );
}

test "every allocation or write failure while lexing nested blocks is returned and leaks nothing" {
    try kit.expectFailuresHandled("def f():\n  if x:\n    # c\n    pass\n  y\n");
}
