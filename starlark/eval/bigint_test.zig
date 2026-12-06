//! Integers past 64 bits in programs: arithmetic, bit operations, comparisons with floats, conversion and formatting, each checked against
//! a value computed by hand (int.zig's own tests check the arithmetic itself, int_test.zig).

const kit = @import("testkit.zig");

test "arithmetic past 2^64 against hand-computed values" {
    try kit.expectRuns(
        \\two64 = 1 << 64
        \\assert_eq(two64, 18446744073709551616)
        \\assert_eq(two64 + 1, 18446744073709551617)
        \\assert_eq(two64 - 1, 18446744073709551615)
        \\assert_eq(two64 * two64, 340282366920938463463374607431768211456)
        \\assert_eq(-two64 // 3, -6148914691236517206)
        \\assert_eq(two64 // 3, 6148914691236517205)
        \\assert_eq(two64 % 7, 2)
        \\assert_eq(-two64 % 7, 5)
        \\assert_eq((1 << 100) >> 99, 2)
        \\assert_eq(9223372036854775807 + 1, 9223372036854775808)
        \\assert_eq(-9223372036854775808 - 1, -9223372036854775809)
        \\assert_eq(-(-9223372036854775808), 9223372036854775808)
        \\assert_eq(two64 - two64, 0)
        \\assert_eq(~two64, -18446744073709551617)
        \\assert_eq(two64 & (two64 - 1), 0)
        \\assert_eq(two64 | 1, 18446744073709551617)
        \\assert_eq(two64 ^ two64, 0)
        \\assert_eq(+two64, two64)
        \\x = two64
        \\x += 1
        \\x *= 2
        \\assert_eq(x, 36893488147419103234)
    );
}

test "a big integer compares exactly with ints and floats, and hashes as the float it equals" {
    try kit.expectRuns(
        \\two64 = 1 << 64
        \\assert_eq(two64 == 18446744073709551616.0, True)
        \\assert_eq(two64 + 1 > 18446744073709551616.0, True)
        \\assert_eq(two64 + 1 == 18446744073709551616.0, False)
        \\assert_eq((1 << 53) + 1 > 9007199254740992.0, True)
        \\assert_eq(9007199254740992.0 < (1 << 53) + 1, True)
        \\assert_eq(two64 > 9223372036854775807, True)
        \\assert_eq(-two64 < -9223372036854775808, True)
        \\assert_eq({two64: "a"}[18446744073709551616.0], "a")
        \\assert_eq({18446744073709551616: "b"}[two64], "b")
    );
}

test "conversion and formatting of big integers" {
    try kit.expectRuns(
        \\two64 = 1 << 64
        \\assert_eq(str(two64), "18446744073709551616")
        \\assert_eq(repr(-two64), "-18446744073709551616")
        \\assert_eq(int(1e19), 10000000000000000000)
        \\assert_eq(int(-1e19), -10000000000000000000)
        \\assert_eq(float(two64), 1.8446744073709552e19)
        \\assert_eq(two64 / 2, 9.223372036854776e18)
        \\assert_eq(two64 * 1.0, 1.8446744073709552e19)
        \\assert_eq("%d" % two64, "18446744073709551616")
        \\assert_eq("%x" % two64, "10000000000000000")
        \\assert_eq("%X %o" % (255, 8), "FF 10")
        \\assert_eq("%x" % -255, "-ff")
        \\assert_eq(f"{two64}", "18446744073709551616")
    );
}

test "the limits of big integers: shifts, division by zero, conversion to float and repetition" {
    try kit.expectError("1 << -1", "negative shift count");
    try kit.expectError("1 >> -1", "negative shift count");
    try kit.expectError("1 << 2000000", "shift count too large");
    try kit.expectError("(1 << 64) // 0", "floored division by zero");
    try kit.expectError("(1 << 64) % 0", "integer modulo by zero");
    try kit.expectError("float(1 << 1100)", "int too large to convert to float");
    try kit.expectError("(1 << 1100) / 2", "int too large to convert to float");
    try kit.expectError("2 / (1 << 1100)", "int too large to convert to float");
    try kit.expectError("(1 << 1100) * 1.5", "int too large to convert to float");
    try kit.expectError("1.5 + (1 << 1100)", "int too large to convert to float");
    try kit.expectError("[1] * (1 << 64)", "repeat count 18446744073709551616 too large");
    try kit.expectError("'ab' * (1 << 30)", "excessive repeat (2 * 1073741824 elements)");
}
