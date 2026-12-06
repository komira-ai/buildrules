//! Tests of the Starlark integer module (int.zig): small and big arithmetic against hand-computed decimal values past 2^64, Python's
//! floored division and unbounded two's complement bit operations, shifts and their limits, exact comparison with floats, hashing,
//! formatting, and every allocation of the module failing in turn.

const std = @import("std");
const syntax = @import("starlark_syntax");
const int = @import("int.zig");

const Int = int.Int;
const Allocator = std.mem.Allocator;
const testing = std.testing;

// Rows are { a, b, a OP b } in decimal. The expected values were computed with exact arithmetic outside the module.
const add_cases = [_][3][]const u8{
    .{ "1", "2", "3" },
    .{ "9223372036854775807", "1", "9223372036854775808" },
    .{ "-9223372036854775808", "-1", "-9223372036854775809" },
    .{ "-9223372036854775808", "9223372036854775807", "-1" },
    .{ "18446744073709551616", "-18446744073709551611", "5" },
    .{ "18446744073709551616", "18446744073709551616", "36893488147419103232" },
    .{ "-18446744073709551616", "18446744073709551616", "0" },
    .{ "1267650600228229401496703205376", "-1267650600228229401496703205376", "0" },
    .{ "1267650600228229401496703205376", "1", "1267650600228229401496703205377" },
    .{ "9223372036854775808", "-1", "9223372036854775807" },
    .{ "-1267650600228229401496703205376", "5", "-1267650600228229401496703205371" },
    .{ "9223372036854775807", "9223372036854775807", "18446744073709551614" },
    .{ "18446744073709551616", "-18446744073709551615", "1" },
    .{ "5", "1267650600228229401496703205376", "1267650600228229401496703205381" },
    .{ "1267650600228229401496703205376", "-3", "1267650600228229401496703205373" },
    .{ "-9223372036854775808", "-9223372036854775808", "-18446744073709551616" },
};
const sub_cases = [_][3][]const u8{
    .{ "1", "2", "-1" },
    .{ "9223372036854775807", "1", "9223372036854775806" },
    .{ "-9223372036854775808", "-1", "-9223372036854775807" },
    .{ "-9223372036854775808", "9223372036854775807", "-18446744073709551615" },
    .{ "18446744073709551616", "-18446744073709551611", "36893488147419103227" },
    .{ "18446744073709551616", "18446744073709551616", "0" },
    .{ "-18446744073709551616", "18446744073709551616", "-36893488147419103232" },
    .{ "1267650600228229401496703205376", "-1267650600228229401496703205376", "2535301200456458802993406410752" },
    .{ "1267650600228229401496703205376", "1", "1267650600228229401496703205375" },
    .{ "9223372036854775808", "-1", "9223372036854775809" },
    .{ "-1267650600228229401496703205376", "5", "-1267650600228229401496703205381" },
    .{ "9223372036854775807", "9223372036854775807", "0" },
    .{ "18446744073709551616", "-18446744073709551615", "36893488147419103231" },
    .{ "5", "1267650600228229401496703205376", "-1267650600228229401496703205371" },
    .{ "1267650600228229401496703205376", "-3", "1267650600228229401496703205379" },
    .{ "-9223372036854775808", "-9223372036854775808", "0" },
};
const mul_cases = [_][3][]const u8{
    .{ "3", "4", "12" },
    .{ "-3", "4", "-12" },
    .{ "4294967296", "4294967296", "18446744073709551616" },
    .{ "4611686018427387904", "2", "9223372036854775808" },
    .{ "4611686018427387904", "-2", "-9223372036854775808" },
    .{ "9223372036854775807", "9223372036854775807", "85070591730234615847396907784232501249" },
    .{ "-9223372036854775808", "-1", "9223372036854775808" },
    .{ "18446744073709551616", "18446744073709551616", "340282366920938463463374607431768211456" },
    .{ "-18446744073709551616", "18446744073709551616", "-340282366920938463463374607431768211456" },
    .{ "18446744073709551616", "0", "0" },
    .{ "0", "1267650600228229401496703205376", "0" },
    .{ "1267650600228229401496703205376", "1267650600228229401496703205376", "1606938044258990275541962092341162602522202993782792835301376" },
    .{ "1267650600228229401496703205376", "-3", "-3802951800684688204490109616128" },
    .{ "-1267650600228229401496703205376", "-1267650600228229401496703205376", "1606938044258990275541962092341162602522202993782792835301376" },
    .{ "4294967296", "-2147483648", "-9223372036854775808" },
    .{ "-9223372036854775808", "1", "-9223372036854775808" },
    .{ "18446744073709551616", "-1", "-18446744073709551616" },
    .{ "-1", "-18446744073709551616", "18446744073709551616" },
};
const floordiv_cases = [_][3][]const u8{
    .{ "7", "2", "3" },
    .{ "-7", "2", "-4" },
    .{ "7", "-2", "-4" },
    .{ "-7", "-2", "3" },
    .{ "6", "3", "2" },
    .{ "-6", "3", "-2" },
    .{ "0", "5", "0" },
    .{ "-9223372036854775808", "-1", "9223372036854775808" },
    .{ "-9223372036854775808", "1", "-9223372036854775808" },
    .{ "9223372036854775807", "-1", "-9223372036854775807" },
    .{ "1267650600228229401496703205376", "3", "422550200076076467165567735125" },
    .{ "-1267650600228229401496703205376", "3", "-422550200076076467165567735126" },
    .{ "1267650600228229401496703205376", "-7", "-181092942889747057356671886483" },
    .{ "-1267650600228229401496703205376", "-7", "181092942889747057356671886482" },
    .{ "1267650600228229401496703205376", "18446744073709551616", "68719476736" },
    .{ "18446744073709551616", "-1267650600228229401496703205376", "-1" },
    .{ "-18446744073709551616", "1267650600228229401496703205376", "-1" },
    .{ "18446744073709551616", "1267650600228229401496703205376", "0" },
    .{ "1267650600228229401496703205376", "18446744073709551619", "68719476735" },
    .{ "-5", "18446744073709551616", "-1" },
    .{ "5", "-18446744073709551616", "-1" },
    .{ "5", "18446744073709551616", "0" },
    .{ "-1267650600228229401496703205376", "1267650600228229401496703205376", "-1" },
    .{ "1267650600228229401496703205377", "1267650600228229401496703205376", "1" },
    .{ "-1267650600228229401496703205377", "1267650600228229401496703205376", "-2" },
    .{ "1267650600228229401496703205376", "-1267650600228229401496703205376", "-1" },
    .{ "3802951800684688204490109616128", "1267650600228229401496703205376", "3" },
    .{ "9223372036854775808", "-1", "-9223372036854775808" },
    .{ "-18446744073709551616", "18446744073709551616", "-1" },
    .{ "18446744073709551616", "-18446744073709551616", "-1" },
    .{ "-55340232221128654848", "18446744073709551616", "-3" },
    .{ "1267650600228229401496703205376", "9223372036854775808", "137438953472" },
    .{ "1267650600228229401496703205376", "-9223372036854775808", "-137438953472" },
    .{ "-1267650600228229401496703205376", "-9223372036854775808", "137438953472" },
    .{ "18446744073709551616", "9223372036854775808", "2" },
    .{ "1606938044258990275541962092341162602522202993782792835313721", "1267650600228229401496703205383", "1267650600228229401496703205369" },
    .{ "-1606938044258990275541962092341162602522202993782792835313721", "1267650600228229401496703205383", "-1267650600228229401496703205370" },
    .{ "1606938044258990275541962092341162602522202993782792835313721", "-1267650600228229401496703205383", "-1267650600228229401496703205370" },
    .{ "-1606938044258990275541962092341162602522202993782792835313721", "-1267650600228229401496703205383", "1267650600228229401496703205369" },
};
const mod_cases = [_][3][]const u8{
    .{ "7", "2", "1" },
    .{ "-7", "2", "1" },
    .{ "7", "-2", "-1" },
    .{ "-7", "-2", "-1" },
    .{ "6", "3", "0" },
    .{ "-6", "3", "0" },
    .{ "0", "5", "0" },
    .{ "-9223372036854775808", "-1", "0" },
    .{ "-9223372036854775808", "1", "0" },
    .{ "9223372036854775807", "-1", "0" },
    .{ "1267650600228229401496703205376", "3", "1" },
    .{ "-1267650600228229401496703205376", "3", "2" },
    .{ "1267650600228229401496703205376", "-7", "-5" },
    .{ "-1267650600228229401496703205376", "-7", "-2" },
    .{ "1267650600228229401496703205376", "18446744073709551616", "0" },
    .{ "18446744073709551616", "-1267650600228229401496703205376", "-1267650600209782657422993653760" },
    .{ "-18446744073709551616", "1267650600228229401496703205376", "1267650600209782657422993653760" },
    .{ "18446744073709551616", "1267650600228229401496703205376", "18446744073709551616" },
    .{ "1267650600228229401496703205376", "18446744073709551619", "18446743867551121411" },
    .{ "-5", "18446744073709551616", "18446744073709551611" },
    .{ "5", "-18446744073709551616", "-18446744073709551611" },
    .{ "5", "18446744073709551616", "5" },
    .{ "-1267650600228229401496703205376", "1267650600228229401496703205376", "0" },
    .{ "1267650600228229401496703205377", "1267650600228229401496703205376", "1" },
    .{ "-1267650600228229401496703205377", "1267650600228229401496703205376", "1267650600228229401496703205375" },
    .{ "1267650600228229401496703205376", "-1267650600228229401496703205376", "0" },
    .{ "3802951800684688204490109616128", "1267650600228229401496703205376", "0" },
    .{ "9223372036854775808", "-1", "0" },
    .{ "-18446744073709551616", "18446744073709551616", "0" },
    .{ "18446744073709551616", "-18446744073709551616", "0" },
    .{ "-55340232221128654848", "18446744073709551616", "0" },
    .{ "1267650600228229401496703205376", "9223372036854775808", "0" },
    .{ "1267650600228229401496703205376", "-9223372036854775808", "0" },
    .{ "-1267650600228229401496703205376", "-9223372036854775808", "0" },
    .{ "18446744073709551616", "9223372036854775808", "0" },
    .{ "1606938044258990275541962092341162602522202993782792835313721", "1267650600228229401496703205383", "12394" },
    .{ "-1606938044258990275541962092341162602522202993782792835313721", "1267650600228229401496703205383", "1267650600228229401496703192989" },
    .{ "1606938044258990275541962092341162602522202993782792835313721", "-1267650600228229401496703205383", "-1267650600228229401496703192989" },
    .{ "-1606938044258990275541962092341162602522202993782792835313721", "-1267650600228229401496703205383", "-12394" },
};
const and_cases = [_][3][]const u8{
    .{ "255", "-1", "255" },
    .{ "-1", "255", "255" },
    .{ "-5", "3", "3" },
    .{ "5", "-3", "5" },
    .{ "-5", "-3", "-7" },
    .{ "0", "-1", "0" },
    .{ "-1", "0", "0" },
    .{ "9223372036854775807", "-9223372036854775808", "0" },
    .{ "18446744073709551616", "18446744073709551615", "0" },
    .{ "1267650600228229401496703205376", "-18446744073709551616", "1267650600228229401496703205376" },
    .{ "1267650600228229401496703205381", "-1180591620717411303424", "1267650600228229401496703205376" },
    .{ "-1267650600228229401496703205376", "-1180591620717411303425", "-1267650600228229401496703205376" },
    .{ "-1267650600228229401496703205376", "-1180591620717411303424", "-1267650600228229401496703205376" },
    .{ "1267650600228229401496703205376", "1267650600228229401496703205376", "1267650600228229401496703205376" },
    .{ "1267650600228229401496703205376", "1267650600228229401496703205377", "1267650600228229401496703205376" },
    .{ "-1267650600228229401496703205376", "255", "0" },
    .{ "1267650600228229401496703205376", "-1", "1267650600228229401496703205376" },
    .{ "-1267650600228229401496703205376", "-1267650600228229401496703205376", "-1267650600228229401496703205376" },
    .{ "1180591620717411303424", "1267650601408821022214114508800", "1180591620717411303424" },
    .{ "-18446744073709551616", "18446744073709551615", "0" },
    .{ "-18446744073709551616", "-1", "-18446744073709551616" },
    .{ "18446744073709551616", "5", "0" },
    .{ "3", "1267650600228229401496703205376", "0" },
    .{ "-3", "-1267650600228229401496703205376", "-1267650600228229401496703205376" },
    .{ "-3", "1267650600228229401496703205376", "1267650600228229401496703205376" },
    .{ "1267650601408821022214114508800", "-1267650600228229401496703205376", "1267650600228229401496703205376" },
};
const or_cases = [_][3][]const u8{
    .{ "255", "-1", "-1" },
    .{ "-1", "255", "-1" },
    .{ "-5", "3", "-5" },
    .{ "5", "-3", "-3" },
    .{ "-5", "-3", "-1" },
    .{ "0", "-1", "-1" },
    .{ "-1", "0", "-1" },
    .{ "9223372036854775807", "-9223372036854775808", "-1" },
    .{ "18446744073709551616", "18446744073709551615", "36893488147419103231" },
    .{ "1267650600228229401496703205376", "-18446744073709551616", "-18446744073709551616" },
    .{ "1267650600228229401496703205381", "-1180591620717411303424", "-1180591620717411303419" },
    .{ "-1267650600228229401496703205376", "-1180591620717411303425", "-1180591620717411303425" },
    .{ "-1267650600228229401496703205376", "-1180591620717411303424", "-1180591620717411303424" },
    .{ "1267650600228229401496703205376", "1267650600228229401496703205376", "1267650600228229401496703205376" },
    .{ "1267650600228229401496703205376", "1267650600228229401496703205377", "1267650600228229401496703205377" },
    .{ "-1267650600228229401496703205376", "255", "-1267650600228229401496703205121" },
    .{ "1267650600228229401496703205376", "-1", "-1" },
    .{ "-1267650600228229401496703205376", "-1267650600228229401496703205376", "-1267650600228229401496703205376" },
    .{ "1180591620717411303424", "1267650601408821022214114508800", "1267650601408821022214114508800" },
    .{ "-18446744073709551616", "18446744073709551615", "-1" },
    .{ "-18446744073709551616", "-1", "-1" },
    .{ "18446744073709551616", "5", "18446744073709551621" },
    .{ "3", "1267650600228229401496703205376", "1267650600228229401496703205379" },
    .{ "-3", "-1267650600228229401496703205376", "-3" },
    .{ "-3", "1267650600228229401496703205376", "-3" },
    .{ "1267650601408821022214114508800", "-1267650600228229401496703205376", "-1267650599047637780779291901952" },
};
const xor_cases = [_][3][]const u8{
    .{ "255", "-1", "-256" },
    .{ "-1", "255", "-256" },
    .{ "-5", "3", "-8" },
    .{ "5", "-3", "-8" },
    .{ "-5", "-3", "6" },
    .{ "0", "-1", "-1" },
    .{ "-1", "0", "-1" },
    .{ "9223372036854775807", "-9223372036854775808", "-1" },
    .{ "18446744073709551616", "18446744073709551615", "36893488147419103231" },
    .{ "1267650600228229401496703205376", "-18446744073709551616", "-1267650600246676145570412756992" },
    .{ "1267650600228229401496703205381", "-1180591620717411303424", "-1267650601408821022214114508795" },
    .{ "-1267650600228229401496703205376", "-1180591620717411303425", "1267650599047637780779291901951" },
    .{ "-1267650600228229401496703205376", "-1180591620717411303424", "1267650599047637780779291901952" },
    .{ "1267650600228229401496703205376", "1267650600228229401496703205376", "0" },
    .{ "1267650600228229401496703205376", "1267650600228229401496703205377", "1" },
    .{ "-1267650600228229401496703205376", "255", "-1267650600228229401496703205121" },
    .{ "1267650600228229401496703205376", "-1", "-1267650600228229401496703205377" },
    .{ "-1267650600228229401496703205376", "-1267650600228229401496703205376", "0" },
    .{ "1180591620717411303424", "1267650601408821022214114508800", "1267650600228229401496703205376" },
    .{ "-18446744073709551616", "18446744073709551615", "-1" },
    .{ "-18446744073709551616", "-1", "18446744073709551615" },
    .{ "18446744073709551616", "5", "18446744073709551621" },
    .{ "3", "1267650600228229401496703205376", "1267650600228229401496703205379" },
    .{ "-3", "-1267650600228229401496703205376", "1267650600228229401496703205373" },
    .{ "-3", "1267650600228229401496703205376", "-1267650600228229401496703205379" },
    .{ "1267650601408821022214114508800", "-1267650600228229401496703205376", "-2535301199275867182275995107328" },
};
const not_cases = [_][2][]const u8{
    .{ "0", "-1" },
    .{ "5", "-6" },
    .{ "-1", "0" },
    .{ "9223372036854775807", "-9223372036854775808" },
    .{ "-9223372036854775808", "9223372036854775807" },
    .{ "18446744073709551616", "-18446744073709551617" },
    .{ "-18446744073709551616", "18446744073709551615" },
    .{ "1267650600228229401496703205376", "-1267650600228229401496703205377" },
    .{ "-1267650600228229401496703205376", "1267650600228229401496703205375" },
    .{ "-9223372036854775809", "9223372036854775808" },
    .{ "9223372036854775808", "-9223372036854775809" },
};
const shl_cases = [_][3][]const u8{
    .{ "1", "0", "1" },
    .{ "1", "10", "1024" },
    .{ "3", "62", "13835058055282163712" },
    .{ "1", "63", "9223372036854775808" },
    .{ "-1", "63", "-9223372036854775808" },
    .{ "-1", "64", "-18446744073709551616" },
    .{ "3", "70", "3541774862152233910272" },
    .{ "-3", "70", "-3541774862152233910272" },
    .{ "0", "100", "0" },
    .{ "0", "5", "0" },
    .{ "1267650600228229401496703205376", "3", "10141204801825835211973625643008" },
    .{ "-1267650600228229401496703205376", "3", "-10141204801825835211973625643008" },
    .{ "18446744073709551616", "64", "340282366920938463463374607431768211456" },
    .{ "9223372036854775807", "1", "18446744073709551614" },
    .{ "-9223372036854775808", "1", "-18446744073709551616" },
};
const shr_cases = [_][3][]const u8{
    .{ "8", "1", "4" },
    .{ "-5", "1", "-3" },
    .{ "-1", "100", "-1" },
    .{ "5", "100", "0" },
    .{ "-5", "63", "-1" },
    .{ "5", "63", "0" },
    .{ "0", "7", "0" },
    .{ "-9223372036854775808", "63", "-1" },
    .{ "-9223372036854775808", "64", "-1" },
    .{ "1267650600228229401496703205376", "36", "18446744073709551616" },
    .{ "1267650600228229401496703205381", "36", "18446744073709551616" },
    .{ "1267650600228229401496703205376", "100", "1" },
    .{ "1267650600228229401496703205376", "101", "0" },
    .{ "-1267650600228229401496703205376", "3", "-158456325028528675187087900672" },
    .{ "-1267650600228229401496703205377", "99", "-3" },
    .{ "-1267650600228229401496703205377", "100", "-2" },
    .{ "-1267650600228229401496703205377", "101", "-1" },
    .{ "-1267650600228229401496703205376", "100", "-1" },
    .{ "-1267650600228229401496703205376", "99", "-2" },
    .{ "-18446744073709551616", "64", "-1" },
    .{ "-18446744073709551617", "64", "-2" },
    .{ "-18446744073709551616", "1", "-9223372036854775808" },
    .{ "18446744073709551616", "64", "1" },
    .{ "18446744073709551616", "65", "0" },
    .{ "18446744073709551616", "1", "9223372036854775808" },
    .{ "-18446744073709551616", "63", "-2" },
    .{ "-18446744073709551616", "65", "-1" },
    .{ "-1267650600228229401496703205377", "1180591620717411303424", "-1" },
    .{ "1267650600228229401496703205376", "1180591620717411303424", "0" },
    .{ "1267650600228229401496703205376", "1048576", "0" },
    .{ "18446744073709551617", "0", "18446744073709551617" },
    .{ "340282366920938463463374607431768211456", "64", "18446744073709551616" },
    .{ "-340282366920938463463374607431768211457", "64", "-18446744073709551617" },
    .{ "340282366920938463463374607431768211456", "128", "1" },
    .{ "340282366920938463463374607431768211455", "64", "18446744073709551615" },
    .{ "-340282366920938463463374607431768211456", "64", "-18446744073709551616" },
    .{ "-340282366920938463463374607431768211456", "127", "-2" },
    .{ "-340282366920938463463374607431768211455", "64", "-18446744073709551616" },
};

const p64 = "18446744073709551616"; // 2^64
const p100 = "1267650600228229401496703205376"; // 2^100

/// A decimal string (optionally negative) as an Int, built through the literal path.
fn lit(arena: Allocator, s: []const u8) !Int {
    if (s[0] == '-') return int.neg(arena, try int.fromLiteral(arena, .{ .big = s[1..] }));
    return int.fromLiteral(arena, .{ .big = s });
}

fn text(arena: Allocator, x: Int) ![]const u8 {
    var aw: std.Io.Writer.Allocating = .init(arena);
    try int.format(x, &aw.writer);
    return aw.written();
}

/// `got` prints as `want` and is normalized: big exactly when `want` is outside i64's range.
fn expectInt(arena: Allocator, want: []const u8, got: Int) !void {
    try testing.expectEqualStrings(want, try text(arena, got));
    const fits = if (std.fmt.parseInt(i64, want, 10)) |_| true else |_| false;
    try testing.expectEqual(fits, got == .small);
}

fn runTable(arena: Allocator, cases: []const [3][]const u8, comptime f: anytype) !void {
    for (cases) |row| {
        const got = try f(arena, try lit(arena, row[0]), try lit(arena, row[1]));
        expectInt(arena, row[2], got) catch |e| {
            std.debug.print("row {s} , {s}\n", .{ row[0], row[1] });
            return e;
        };
    }
}

test "fromLiteral reads small tokens and normalizes big digit strings" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    try expectInt(arena, "-7", try int.fromLiteral(arena, .{ .small = -7 }));
    try expectInt(arena, "0", try int.fromLiteral(arena, .{ .big = "0" }));
    try expectInt(arena, "4294967296", try int.fromLiteral(arena, .{ .big = "4294967296" }));
    try expectInt(arena, "9223372036854775807", try int.fromLiteral(arena, .{ .big = "9223372036854775807" }));
    const digits = [_][]const u8{
        "9223372036854775808",
        p64,
        p100,
        "100000000000000000000000000000000000", // 36 digits: two full chunks
        "1000000000000000000000000000000000000", // 37 digits: a one-digit last chunk
        "6277101735386680763835789423207666416102355444464034512896", // 2^192
    };
    for (digits) |d| {
        const x = try int.fromLiteral(arena, .{ .big = d });
        try expectInt(arena, d, x);
        try testing.expect(x == .big);
    }
    const two192 = try int.shl(arena, int.fromI64(1), int.fromI64(192));
    try testing.expect(int.eql(two192, try lit(arena, digits[5])));
    try testing.expectEqual(@as(?i64, -3), int.toI64(int.fromI64(-3)));
    try testing.expectEqual(@as(?i64, null), int.toI64(two192));
}

test "add and sub are exact across the i64 boundary and normalize back" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    try runTable(arena, &add_cases, int.add);
    try runTable(arena, &sub_cases, int.sub);
}

test "mul is exact past 2^64 and keeps results that fit as small" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    try runTable(arena_state.allocator(), &mul_cases, int.mul);
}

test "neg flips the sign, promoting i64 minimum and demoting 2^63" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    try expectInt(arena, "-5", try int.neg(arena, int.fromI64(5)));
    try expectInt(arena, "0", try int.neg(arena, int.fromI64(0)));
    try expectInt(arena, "9223372036854775808", try int.neg(arena, int.fromI64(std.math.minInt(i64))));
    try expectInt(arena, "-9223372036854775808", try int.neg(arena, try lit(arena, "9223372036854775808")));
    try expectInt(arena, "-" ++ p64, try int.neg(arena, try lit(arena, p64)));
    try expectInt(arena, p100, try int.neg(arena, try lit(arena, "-" ++ p100)));
}

test "floorDiv rounds toward negative infinity for every sign and size" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    try runTable(arena_state.allocator(), &floordiv_cases, int.floorDiv);
}

test "mod takes the sign of the divisor for every sign and size" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    try runTable(arena, &mod_cases, int.mod);
    for (mod_cases) |row| {
        const b = try lit(arena, row[1]);
        const r = try lit(arena, row[2]);
        try testing.expect(int.sign(r) == 0 or int.sign(r) == int.sign(b));
    }
}

test "floorDiv and mod satisfy a == (a // b) * b + a % b" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    for (floordiv_cases) |row| {
        const a = try lit(arena, row[0]);
        const b = try lit(arena, row[1]);
        const q = try int.floorDiv(arena, a, b);
        const r = try int.mod(arena, a, b);
        try testing.expect(int.eql(a, try int.add(arena, try int.mul(arena, q, b), r)));
    }
}

test "division by zero is an error for small and big dividends" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const zero = int.fromI64(0);
    const big = try lit(arena, p100);
    try testing.expectError(error.DivisionByZero, int.floorDiv(arena, int.fromI64(5), zero));
    try testing.expectError(error.DivisionByZero, int.floorDiv(arena, zero, zero));
    try testing.expectError(error.DivisionByZero, int.floorDiv(arena, big, zero));
    try testing.expectError(error.DivisionByZero, int.mod(arena, int.fromI64(5), zero));
    try testing.expectError(error.DivisionByZero, int.mod(arena, big, zero));
}

test "bitAnd, bitOr and bitXor act on infinite two's complement" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    try runTable(arena, &and_cases, int.bitAnd);
    try runTable(arena, &or_cases, int.bitOr);
    try runTable(arena, &xor_cases, int.bitXor);
}

test "bitNot is -a - 1 for small and big values" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    for (not_cases) |row| {
        try expectInt(arena, row[1], try int.bitNot(arena, try lit(arena, row[0])));
    }
}

test "shl multiplies by a power of two and promotes on overflow" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    try runTable(arena_state.allocator(), &shl_cases, int.shl);
}

test "shr rounds toward negative infinity and saturates to 0 or -1" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    try runTable(arena_state.allocator(), &shr_cases, int.shr);
}

test "shift counts: negative is an error, huge shl is too large, huge shr is free" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const one = int.fromI64(1);
    const huge = try lit(arena, "1180591620717411303424"); // 2^70
    const huge_neg = try lit(arena, "-1180591620717411303424");
    try testing.expectError(error.NegativeShift, int.shl(arena, one, int.fromI64(-1)));
    try testing.expectError(error.NegativeShift, int.shl(arena, one, huge_neg));
    try testing.expectError(error.NegativeShift, int.shr(arena, one, int.fromI64(-1)));
    try testing.expectError(error.NegativeShift, int.shr(arena, try lit(arena, p100), huge_neg));
    try testing.expectError(error.ShiftTooLarge, int.shl(arena, one, int.fromI64(int.max_shift + 1)));
    try testing.expectError(error.ShiftTooLarge, int.shl(arena, one, huge));
    try testing.expectError(error.ShiftTooLarge, int.shl(arena, int.fromI64(0), huge));
    // The largest accepted shift works and shifts back exactly.
    const max = int.fromI64(int.max_shift);
    const top = try int.shl(arena, one, max);
    try testing.expect(top == .big);
    try testing.expectEqual(std.math.Order.eq, int.order(try int.shr(arena, top, max), one));
    try testing.expectEqual(std.math.Order.eq, int.order(try int.shr(arena, top, int.fromI64(int.max_shift + 1)), int.fromI64(0)));
    const neg_top = try int.shl(arena, int.fromI64(-1), max);
    try expectInt(arena, "-1", try int.shr(arena, neg_top, max));
    try expectInt(arena, "-1", try int.shr(arena, neg_top, huge));
}

test "order, eql, sign and toI64 over small and big operands" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    // Strictly increasing.
    const ascending = [_][]const u8{ "-" ++ p100, "-" ++ p64, "-9223372036854775809", "-9223372036854775808", "-1", "0", "1", "9223372036854775807", "9223372036854775808", p64, p100 };
    for (ascending, 0..) |sa, i| {
        const a = try lit(arena, sa);
        for (ascending, 0..) |sb, j| {
            const b = try lit(arena, sb);
            try testing.expectEqual(std.math.order(i, j), int.order(a, b));
            try testing.expectEqual(i == j, int.eql(a, b));
        }
        const want: i2 = if (i < 5) -1 else if (i == 5) 0 else 1;
        try testing.expectEqual(want, int.sign(a));
        try testing.expectEqual(i >= 3 and i <= 7, int.toI64(a) != null);
    }
    try testing.expectEqual(@as(?i64, std.math.minInt(i64)), int.toI64(try lit(arena, "-9223372036854775808")));
}

test "toFloat rounds to nearest even and reports out-of-range as null" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    try testing.expectEqual(@as(?f64, 3.0), int.toFloat(int.fromI64(3)));
    try testing.expectEqual(@as(?f64, 0x1p63), int.toFloat(int.fromI64(std.math.maxInt(i64))));
    try testing.expectEqual(@as(?f64, 0x1p64), int.toFloat(try lit(arena, p64)));
    try testing.expectEqual(@as(?f64, -0x1p100), int.toFloat(try lit(arena, "-" ++ p100)));
    try testing.expectEqual(@as(?f64, 0x1p64), int.toFloat(try lit(arena, "18446744073709553664"))); // tie, even is down
    try testing.expectEqual(@as(?f64, 0x1p64 + 4096), int.toFloat(try lit(arena, "18446744073709553665")));
    try testing.expectEqual(@as(?f64, 0x1p64 + 8192), int.toFloat(try lit(arena, "18446744073709557760"))); // tie, even is up
    try testing.expectEqual(@as(?f64, -(0x1p64 + 4096)), int.toFloat(try lit(arena, "-18446744073709553665")));
    const one = int.fromI64(1);
    const two1024 = try int.shl(arena, one, int.fromI64(1024));
    const first_inf = try int.sub(arena, two1024, try int.shl(arena, one, int.fromI64(970)));
    const last_finite = try int.sub(arena, first_inf, one);
    try testing.expectEqual(@as(?f64, null), int.toFloat(two1024));
    try testing.expectEqual(@as(?f64, null), int.toFloat(try int.neg(arena, two1024)));
    try testing.expectEqual(@as(?f64, null), int.toFloat(first_inf));
    try testing.expectEqual(@as(?f64, std.math.floatMax(f64)), int.toFloat(last_finite));
}

test "fromFloat truncates toward zero and is exact" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    try expectInt(arena, "1000000000000000019884624838656", try int.fromFloat(arena, 1e30));
    try expectInt(arena, "-1000000000000000019884624838656", try int.fromFloat(arena, -1e30));
    try expectInt(arena, p100, try int.fromFloat(arena, 0x1p100));
    try expectInt(arena, "1180591620717412352000", try int.fromFloat(arena, 0x1p70 + 0x1p20));
    try expectInt(arena, "9223372036854775808", try int.fromFloat(arena, 0x1p63));
    try expectInt(arena, "-9223372036854775808", try int.fromFloat(arena, -0x1p63));
    try expectInt(arena, "-9223372036854777856", try int.fromFloat(arena, -0x1p63 - 0x1p11)); // the next float below -2^63
    try expectInt(arena, "1", try int.fromFloat(arena, 1.9));
    try expectInt(arena, "-1", try int.fromFloat(arena, -1.9));
    try expectInt(arena, "0", try int.fromFloat(arena, 0.5));
    try expectInt(arena, "0", try int.fromFloat(arena, -0.0));
    try expectInt(arena, "9223372036854774784", try int.fromFloat(arena, 0x1.fffffffffffffp62));
    const max = try int.fromFloat(arena, std.math.floatMax(f64));
    try testing.expectEqual(@as(?f64, std.math.floatMax(f64)), int.toFloat(max));
    try testing.expectEqual(std.math.Order.eq, int.orderFloat(max, std.math.floatMax(f64)));
    try expectInt(arena, "1000000000000000052504760255204420248704468581108159154915854115511802457988908195786371375080447864043704443832883878176942523235360430575644792184786706982848387200926575803737830233794788090059368953234970799945081119038967640880074652742780142494579258788820056842838115669472196386865459400540160", try int.fromFloat(arena, 1e300));
}

test "orderFloat compares exactly, with no rounding of the integer" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const Case = struct { []const u8, f64, std.math.Order };
    const cases = [_]Case{
        .{ "9007199254740993", 0x1p53, .gt }, // 2^53 + 1 against 2^53
        .{ "9007199254740992", 0x1p53, .eq },
        .{ "9007199254740991", 0x1p53, .lt },
        .{ "9223372036854775807", 0x1p63, .lt },
        .{ "-9223372036854775808", -0x1p63, .eq },
        .{ "-9223372036854775809", -0x1p63, .lt },
        .{ p64, 0x1p64, .eq },
        .{ "18446744073709551617", 0x1p64, .gt },
        .{ "18446744073709551615", 0x1p64, .lt },
        .{ p100, 0x1p100, .eq },
        .{ "1267650600228229401496703205377", 0x1p100, .gt },
        .{ p100, 1e30, .gt },
        .{ "-" ++ p100, -1e30, .lt },
        .{ p64, 0.5, .gt },
        .{ "-" ++ p64, 0.5, .lt },
        .{ "5", 5.5, .lt },
        .{ "5", 4.5, .gt },
        .{ "-5", -5.5, .gt },
        .{ "-5", -4.5, .lt },
        .{ "5", 5.0, .eq },
        .{ "0", 0.5, .lt },
        .{ "0", -0.5, .gt },
        .{ "0", -0.0, .eq },
        .{ "1", std.math.inf(f64), .lt },
        .{ p100, std.math.inf(f64), .lt },
        .{ "-" ++ p100, std.math.inf(f64), .lt },
        .{ "1", -std.math.inf(f64), .gt },
        .{ p100, -std.math.inf(f64), .gt },
        .{ "-" ++ p100, -std.math.inf(f64), .gt },
    };
    for (cases) |c| {
        try testing.expectEqual(c[2], int.orderFloat(try lit(arena, c[0]), c[1]));
    }
}

test "equal integers hash equal however they were built" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    try testing.expectEqual(int.hash(int.fromI64(5)), int.hash(try lit(arena, "5")));
    const by_shift = try int.shl(arena, int.fromI64(1), int.fromI64(100));
    try testing.expectEqual(int.hash(by_shift), int.hash(try lit(arena, p100)));
    try testing.expectEqual(int.hash(by_shift), int.hash(try int.fromFloat(arena, 0x1p100)));
    const negated = try int.neg(arena, try lit(arena, "-" ++ p64));
    try testing.expectEqual(int.hash(negated), int.hash(try lit(arena, p64)));
    const small_again = try int.sub(arena, try lit(arena, p64), try lit(arena, "18446744073709551611"));
    try testing.expectEqual(int.hash(small_again), int.hash(int.fromI64(5)));
    // Distinct values and signs are told apart.
    try testing.expect(int.hash(int.fromI64(1)) != int.hash(int.fromI64(-1)));
    try testing.expect(int.hash(try lit(arena, p64)) != int.hash(try lit(arena, "-" ++ p64)));
    try testing.expect(int.hash(try lit(arena, p64)) != int.hash(try lit(arena, p100)));
}

test "hashWhole hashes a whole float as the integer it equals, small, past 2^64 and negative" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    try testing.expectEqual(int.hash(int.fromI64(1)), int.hashWhole(1.0));
    try testing.expectEqual(int.hash(int.fromI64(-7)), int.hashWhole(-7.0));
    try testing.expectEqual(int.hash(int.fromI64(0)), int.hashWhole(-0.0));
    try testing.expectEqual(int.hash(try lit(arena, p100)), int.hashWhole(0x1p100));
    try testing.expectEqual(int.hash(try lit(arena, "-" ++ p64)), int.hashWhole(-0x1p64));
    try testing.expectEqual(int.hash(try int.fromFloat(arena, std.math.floatMax(f64))), int.hashWhole(std.math.floatMax(f64)));
}

test "format prints decimal with a minus sign, also past the stack scratch size" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    try testing.expectEqualStrings("0", try text(arena, int.fromI64(0)));
    try testing.expectEqualStrings("-5", try text(arena, int.fromI64(-5)));
    try testing.expectEqualStrings("-9223372036854775808", try text(arena, int.fromI64(std.math.minInt(i64))));
    try testing.expectEqualStrings("-" ++ p100, try text(arena, try lit(arena, "-" ++ p100)));
    // 2^100000 has 30103 digits, far more scratch than the 2 KiB on the stack.
    const huge = try int.shl(arena, int.fromI64(1), int.fromI64(100000));
    const s = try text(arena, huge);
    try testing.expectEqual(@as(usize, 30103), s.len);
    try testing.expectEqualStrings("999002093014", s[0..12]);
    try testing.expectEqual(@as(u8, '6'), s[s.len - 1]);
}

test "formatWith reports WriteFailed when its scratch allocator fails" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const x = try lit(arena, p100);
    var buf: [64]u8 = undefined;
    for (0..2) |fail_index| {
        var failing = std.testing.FailingAllocator.init(testing.allocator, .{ .fail_index = fail_index });
        var w = std.Io.Writer.fixed(&buf);
        try testing.expectError(error.WriteFailed, int.formatWith(failing.allocator(), x, &w));
    }
    var w = std.Io.Writer.fixed(&buf);
    try int.formatWith(testing.allocator, x, &w);
    try testing.expectEqualStrings(p100, w.buffered());
}

/// One of every operation that allocates, on big operands, so that each allocation can be made to fail.
fn exerciseAll(scratch: Allocator, ops: []const Int) !void {
    const big = ops[0];
    const neg_big = ops[1];
    const small = ops[2];
    const x = try int.fromLiteral(scratch, .{ .big = p100 });
    _ = try int.add(scratch, big, small);
    _ = try int.sub(scratch, big, neg_big);
    _ = try int.mul(scratch, big, neg_big);
    _ = try int.floorDiv(scratch, big, small);
    _ = try int.mod(scratch, neg_big, small);
    _ = try int.bitAnd(scratch, big, neg_big);
    _ = try int.bitOr(scratch, big, neg_big);
    _ = try int.bitXor(scratch, big, neg_big);
    _ = try int.bitNot(scratch, big);
    _ = try int.shl(scratch, small, int.fromI64(100));
    _ = try int.shr(scratch, big, int.fromI64(3));
    _ = try int.fromFloat(scratch, 1e30);
    _ = try int.fromU64(scratch, std.math.maxInt(u64));
    var buf: [64]u8 = undefined;
    var w = std.Io.Writer.fixed(&buf);
    int.formatWith(scratch, x, &w) catch return error.OutOfMemory;
}

test "every allocation in the module fails cleanly with OutOfMemory" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const ops = [_]Int{ try lit(arena, p100), try lit(arena, "-" ++ p100), int.fromI64(7) };
    var fail_index: usize = 0;
    while (true) : (fail_index += 1) {
        var backing = std.heap.ArenaAllocator.init(testing.allocator);
        defer backing.deinit();
        var failing = std.testing.FailingAllocator.init(backing.allocator(), .{ .fail_index = fail_index });
        const result = exerciseAll(failing.allocator(), &ops);
        if (!failing.has_induced_failure) {
            try result;
            break;
        }
        try testing.expectError(error.OutOfMemory, result);
    }
    // 1 literal + 12 arithmetic allocations + 2 for the formatting scratch, so the loop ran past that many failures.
    try testing.expect(fail_index >= 15);
}

test "fromU64 is small up to the largest i64 and a big past it" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    try testing.expect(int.eql(int.fromI64(std.math.maxInt(i64)), try int.fromU64(arena, std.math.maxInt(i64))));
    try testing.expect((try int.fromU64(arena, std.math.maxInt(i64))) == .small);
    try testing.expect(int.eql(try lit(arena, "9223372036854775808"), try int.fromU64(arena, 1 << 63)));
    try testing.expect(int.eql(try lit(arena, "18446744073709551615"), try int.fromU64(arena, std.math.maxInt(u64))));
}
