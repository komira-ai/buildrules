//! Integer and float literals: decimal, hex, octal and binary integers and values past i32 and u64, the leading-zero error, floats
//! as Rust prints them, and a number written against a keyword or a name. Goldens: int_lit, int_lit.fail, float_lit,
//! number_collated_with_keywords_or_identifier.

const std = @import("std");
const kit = @import("testkit.zig");
const syntax = @import("starlark_syntax");

test "the number goldens pass" {
    try kit.expectGolden("int_lit.golden");
    try kit.expectGolden("int_lit.fail.golden");
    try kit.expectGolden("float_lit.golden");
    try kit.expectGolden("number_collated_with_keywords_or_identifier.golden");
}

test "a number against a keyword is two tokens" {
    try kit.expectLexed("1if",
        \\integer literal '1'  # 1
        \\keyword 'if'         # if
        \\new line             #
        \\
    );
}

test "integers past i32 and past u64 print every digit, in every base" {
    try kit.expectLexed("2147483647 2147483648 0x7fffffff 0x80000000 18446744073709551615 18446744073709551616 0xffffffffffffffffffffffff",
        \\integer literal '2147483647'                     # 2147483647
        \\integer literal '2147483648'                     # 2147483648
        \\integer literal '2147483647'                     # 0x7fffffff
        \\integer literal '2147483648'                     # 0x80000000
        \\integer literal '18446744073709551615'           # 18446744073709551615
        \\integer literal '18446744073709551616'           # 18446744073709551616
        \\integer literal '79228162514264337593543950335'  # 0xffffffffffffffffffffffff
        \\new line                                         #
        \\
    );
}

test "an integer is an i32 while it fits and its decimal digits after" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const tokens = try kit.tokensOf(arena.allocator(), "2147483647 2147483648 1000000000000000000000000000");
    try std.testing.expectEqual(@as(i32, 2147483647), tokens[0].token.int.small);
    try std.testing.expectEqualStrings("2147483648", tokens[1].token.int.big);
    try std.testing.expectEqualStrings("1000000000000000000000000000", tokens[2].token.int.big);
}

test "a base prefix with no digit of its base is a zero and a name" {
    try kit.expectLexed("0x 0b2 0o8",
        \\integer literal '0'  # 0
        \\identifier 'x'       # x
        \\integer literal '0'  # 0
        \\identifier 'b2'      # b2
        \\integer literal '0'  # 0
        \\identifier 'o8'      # o8
        \\new line             #
        \\
    );
}

test "a decimal integer with a leading zero is an error, and a float with one is not" {
    try kit.expectLexed("00",
        \\error: Parse error: integer cannot have leading 0, got `00`
        \\ --> x:1:1
        \\  |
        \\1 | 00
        \\  | ^^
        \\
    );
    try kit.expectLexed("0x",
        \\integer literal '0'  # 0
        \\identifier 'x'       # x
        \\new line             #
        \\
    );
}

test "floats print the shortest digits that read back, without an exponent, and inf past f64" {
    try kit.expectLexed("1e999 1.e5 1.5e-3 1e22 1e23 123.456 007.5",
        \\float literal 'inf'                       # 1e999
        \\float literal '100000'                    # 1.e5
        \\float literal '0.0015'                    # 1.5e-3
        \\float literal '10000000000000000000000'   # 1e22
        \\float literal '100000000000000000000000'  # 1e23
        \\float literal '123.456'                   # 123.456
        \\float literal '7.5'                       # 007.5
        \\new line                                  #
        \\
    );
    try kit.expectLexed("5e-324",
        \\float literal '0.000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000005'  # 5e-324
        \\new line                                                                                                                                                                                                                                                                                                                                                #
        \\
    );
}

test "an exponent needs a digit, or the e is a name" {
    try kit.expectLexed("1e 1e+",
        \\integer literal '1'  # 1
        \\identifier 'e'       # e
        \\integer literal '1'  # 1
        \\identifier 'e'       # e
        \\symbol '+'           # +
        \\new line             #
        \\
    );
}

test "dots: an ellipsis, two dots, and floats that start or end with the point" {
    try kit.expectLexed("... .. 1. .2",
        \\symbol '...'         # ...
        \\symbol '.'           # .
        \\symbol '.'           # .
        \\float literal '1'    # 1.
        \\float literal '0.2'  # .2
        \\new line             #
        \\
    );
}

test "the largest float prints as its 309 digits" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const out = try kit.lexed(arena.allocator(), "1.7976931348623157e308");
    try std.testing.expect(std.mem.startsWith(u8, out, "float literal '17976931348623157" ++ "0" ** 292 ++ "'  # 1.7976931348623157e308\n"));
}

test "every allocation or write failure while lexing numbers is returned and leaks nothing" {
    try kit.expectFailuresHandled("1 2147483648 18446744073709551616 0x1f 1.5 .5e1\n");
}
