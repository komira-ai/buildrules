//! Operators and symbols (the longest one wins), keywords, reserved words, identifiers and input that is no token. Goldens:
//! operators, symbols, keywords, identifier, reserved.fail, error_messages.fail.

const std = @import("std");
const kit = @import("testkit.zig");
const syntax = @import("starlark_syntax");

test "the operator, keyword and identifier goldens pass" {
    try kit.expectGolden("operators.golden");
    try kit.expectGolden("symbols.golden");
    try kit.expectGolden("keywords.golden");
    try kit.expectGolden("identifier.golden");
}

test "the reserved-word and error-message goldens pass" {
    try kit.expectGolden("reserved.fail.golden");
    try kit.expectGolden("error_messages.fail.golden");
}

test "every symbol is one token" {
    try kit.expectLexed(", ; : += -= *= /= //= %= == != <= >= ** -> = < > - + * % / // . & | ^ << >> ~ &= |= ^= <<= >>= ... [ { ( ] } )",
        \\symbol ','    # ,
        \\symbol ';'    # ;
        \\symbol ':'    # :
        \\symbol '+='   # +=
        \\symbol '-='   # -=
        \\symbol '*='   # *=
        \\symbol '/='   # /=
        \\symbol '//='  # //=
        \\symbol '%='   # %=
        \\symbol '=='   # ==
        \\symbol '!='   # !=
        \\symbol '<='   # <=
        \\symbol '>='   # >=
        \\symbol '**'   # **
        \\symbol '->'   # ->
        \\symbol '='    # =
        \\symbol '<'    # <
        \\symbol '>'    # >
        \\symbol '-'    # -
        \\symbol '+'    # +
        \\symbol '*'    # *
        \\symbol '%'    # %
        \\symbol '/'    # /
        \\symbol '//'   # //
        \\symbol '.'    # .
        \\symbol '&'    # &
        \\symbol '|'    # |
        \\symbol '^'    # ^
        \\symbol '<<'   # <<
        \\symbol '>>'   # >>
        \\symbol '~'    # ~
        \\symbol '&='   # &=
        \\symbol '|='   # |=
        \\symbol '^='   # ^=
        \\symbol '<<='  # <<=
        \\symbol '>>='  # >>=
        \\symbol '...'  # ...
        \\symbol '['    # [
        \\symbol '{'    # {
        \\symbol '('    # (
        \\symbol ']'    # ]
        \\symbol '}'    # }
        \\symbol ')'    # )
        \\new line      #
        \\
    );
}

test "the longest symbol wins, whatever follows" {
    try kit.expectLexed("a->b <<= >>= &= |= ^= ~ ** //= // /",
        \\identifier 'a'  # a
        \\symbol '->'     # ->
        \\identifier 'b'  # b
        \\symbol '<<='    # <<=
        \\symbol '>>='    # >>=
        \\symbol '&='     # &=
        \\symbol '|='     # |=
        \\symbol '^='     # ^=
        \\symbol '~'      # ~
        \\symbol '**'     # **
        \\symbol '//='    # //=
        \\symbol '//'     # //
        \\symbol '/'      # /
        \\new line        #
        \\
    );
}

test "a word that only starts with a keyword or a reserved word is an identifier" {
    try kit.expectLexed("android notx in_ iff defs asx",
        \\identifier 'android'  # android
        \\identifier 'notx'     # notx
        \\identifier 'in_'      # in_
        \\identifier 'iff'      # iff
        \\identifier 'defs'     # defs
        \\identifier 'asx'      # asx
        \\new line              #
        \\
    );
}

test "every reserved word is an error, not an identifier" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    for (syntax.token.reserved) |word| {
        const got = try syntax.listing.lexAll(arena.allocator(), word);
        try std.testing.expectEqual(syntax.lexer.ErrorKind.reserved_keyword, got.failure.kind);
        try std.testing.expectEqualStrings(word, got.failure.text);
    }
    try kit.expectLexed("x = await",
        \\error: Parse error: cannot use reserved keyword `await`
        \\ --> x:1:5
        \\  |
        \\1 | x = await
        \\  |     ^^^^^
        \\
    );
}

test "a character that starts no token is invalid input, a whole UTF-8 character at a time" {
    try kit.expectLexed("a ? b",
        \\error: Parse error: invalid input `?`
        \\ --> x:1:3
        \\  |
        \\1 | a ? b
        \\  |   ^
        \\
    );
    try kit.expectLexed("x = é",
        \\error: Parse error: invalid input `é`
        \\ --> x:1:5
        \\  |
        \\1 | x = é
        \\  |     ^
        \\
    );
    try kit.expectLexed("a ! b",
        \\error: Parse error: invalid input `!`
        \\ --> x:1:3
        \\  |
        \\1 | a ! b
        \\  |   ^
        \\
    );
    try kit.expectLexed("a \\ b",
        \\error: Parse error: invalid input `\`
        \\ --> x:1:3
        \\  |
        \\1 | a \ b
        \\  |   ^
        \\
    );
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const cr = (try syntax.listing.lexAll(arena.allocator(), "a\rb")).failure;
    try std.testing.expectEqual(syntax.lexer.ErrorKind.invalid_input, cr.kind);
    try std.testing.expectEqualStrings("\r", cr.text);
    const cut = (try syntax.listing.lexAll(arena.allocator(), "\xe2\x82")).failure;
    try std.testing.expectEqualStrings("\xe2\x82", cut.text);
}

test "a closing bracket with none open leaves the count below zero, and newlines are then not tokens" {
    try kit.expectLexed(")\nx",
        \\symbol ')'      # )
        \\identifier 'x'  # x
        \\new line        #
        \\
    );
}

test "every symbol prints as its own text" {
    for (std.enums.values(syntax.token.Symbol), syntax.token.symbol_texts) |s, t| {
        try std.testing.expectEqualStrings(t, s.text());
    }
}

test "every allocation or write failure while lexing operators is returned and leaks nothing" {
    try kit.expectFailuresHandled("a = (b + c) * d // e if f else g[1:2]\n");
}
