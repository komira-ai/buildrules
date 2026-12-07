//! How floats are written and read: `str`, `repr`, `%e`, `%f`, `%g` and `float(x)` (float.zig).

const std = @import("std");
const t = std.testing;
const kit = @import("testkit.zig");
const float = kit.eval.float;

fn written(comptime write: anytype, f: f64, c: u8) ![]u8 {
    var out: std.Io.Writer.Allocating = .init(t.allocator);
    errdefer out.deinit();
    try write(&out.writer, f, c);
    return out.toOwnedSlice();
}

fn expectWritten(comptime write: anytype, f: f64, c: u8, want: []const u8) !void {
    const got = try written(write, f, c);
    defer t.allocator.free(got);
    try t.expectEqualStrings(want, got);
}

fn compact(f: f64, want: []const u8) !void {
    try expectWritten(float.writeCompactCase, f, 'e', want);
}

fn scientific(f: f64, want: []const u8) !void {
    try expectWritten(float.writeScientific, f, 'e', want);
}

test "writeCompact writes NaN and the infinities as nan, +inf and -inf" {
    try compact(std.math.nan(f64), "nan");
    try compact(std.math.inf(f64), "+inf");
    try compact(-std.math.inf(f64), "-inf");
}

test "writeCompact writes a whole number with .0 and any other with its shortest round-trip digits" {
    try compact(0, "0.0");
    try compact(-0.0, "-0.0");
    try compact(123, "123.0");
    try compact(100000, "100000.0");
    try compact(std.math.pi, "3.141592653589793");
    try compact(-std.math.e, "-2.718281828459045");
    try compact(1e-5, "0.00001");
    try compact(0.1, "0.1");
    try compact(999999.5, "999999.5");
}

test "writeCompact writes a float of exponent six or more in either direction in scientific form with a signed two-digit exponent" {
    try compact(9e-6, "9e-06");
    try compact(1e6, "1e+06");
    try compact(1e10, "1e+10");
    try compact(1.23e45, "1.23e+45");
    try compact(-3.14e-145, "-3.14e-145");
    try compact(1e300, "1e+300");
}

test "writeCompact in scientific form writes the shortest mantissa that round-trips" {
    try compact(12345678.0, "1.2345678e+07");
    try compact(-12345678.0, "-1.2345678e+07");
    try compact(9007199254740992.0, "9.007199254740992e+15");
    try compact(1.2345678901234567e-30, "1.2345678901234567e-30");
    try compact(@bitCast(@as(u64, 1)), "5e-324");
    try compact(std.math.floatMax(f64), "1.7976931348623157e+308");
}

test "writeCompactCase writes the exponent character it is given" {
    try expectWritten(float.writeCompactCase, 12345678.0, 'E', "1.2345678E+07");
    try expectWritten(float.writeCompactCase, 1.5, 'E', "1.5");
}

test "writeScientific writes six digits after the point and a signed two-digit exponent" {
    try scientific(std.math.nan(f64), "nan");
    try scientific(std.math.inf(f64), "+inf");
    try scientific(-std.math.inf(f64), "-inf");
    try scientific(0, "0.000000e+00");
    try scientific(-0.0, "-0.000000e+00");
    try scientific(1.23e45, "1.230000e+45");
    try scientific(-3.14e-145, "-3.140000e-145");
    try scientific(1e300, "1.000000e+300");
    try scientific(123, "1.230000e+02");
    try scientific(0.5, "5.000000e-01");
}

test "writeScientific carries a mantissa that rounds up to ten into the exponent and writes the smallest subnormal" {
    try scientific(9.9999999e10, "1.000000e+11");
    try scientific(@bitCast(@as(u64, 1)), "4.940656e-324");
    try expectWritten(float.writeScientific, 1.5, 'E', "1.500000E+00");
}

test "str and repr write floats as %g does" {
    try kit.expectRuns(
        \\assert_eq(str(0.), "0.0")
        \\assert_eq(str(.0), "0.0")
        \\assert_eq(str(0.0), "0.0")
        \\assert_eq(str(123.0), "123.0")
        \\assert_eq(str(1.23e45), "1.23e+45")
        \\assert_eq(str(-1.23e-45), "-1.23e-45")
        \\assert_eq(str(float("nan")), "nan")
        \\assert_eq(str(float("inf")), "+inf")
        \\assert_eq(str(-float("inf")), "-inf")
        \\assert_eq(str(-1e-323 / 10), "-0.0")
        \\assert_eq(str(1.23e-45 - (1.23 / 1000000000000000000000000000000000000000000000)), "-1.5557538194652854e-61")
        \\assert_eq(str(100.0 / 7.0), "14.285714285714286")
        \\assert_eq(repr(float(1 << 53)), "9.007199254740992e+15")
        \\assert_eq(str(12345678.0), "1.2345678e+07")
        \\assert_eq(str(1.2e3 + 5.6e7), "5.60012e+07")
        \\assert_eq(str([1.5, 2.0, 1e6]), "[1.5, 2.0, 1e+06]")
        \\assert_eq(str({float("inf"): 1, -float("inf"): 2}), "{+inf: 1, -inf: 2}")
        \\assert_eq(float(str(12345678.0)), 12345678.0)
        \\assert_eq(float(repr(1.2345678901234567e-30)), 1.2345678901234567e-30)
    );
}

test "%g writes a float as str does, with an upper-case exponent for %G" {
    try kit.expectRuns(
        \\assert_eq("%g" % 0, "0.0")
        \\assert_eq("%g" % 0.0, "0.0")
        \\assert_eq("%g" % 123, "123.0")
        \\assert_eq("%g" % 123.0, "123.0")
        \\assert_eq("%g" % 1.110, "1.11")
        \\assert_eq("%g" % 1e5, "100000.0")
        \\assert_eq("%g" % 1e6, "1e+06")
        \\assert_eq("%g" % 1.23e45, "1.23e+45")
        \\assert_eq("%g" % -1.23e-45, "-1.23e-45")
        \\assert_eq("%g" % float("nan"), "nan")
        \\assert_eq("%g" % float("inf"), "+inf")
        \\assert_eq("%g" % -float("inf"), "-inf")
        \\assert_eq("%g" % (-1e-323 / 10), "-0.0")
        \\assert_eq("%g" % 12345678.0, "1.2345678e+07")
        \\assert_eq("%G" % 12345678.0, "1.2345678E+07")
        \\assert_eq("%G" % 2.5, "2.5")
        \\assert_eq("%g and %g" % (1, 2.5), "1.0 and 2.5")
    );
}

test "%e writes six digits after the point and a signed exponent, for an int as well as a float" {
    try kit.expectRuns(
        \\assert_eq("%e" % 0, "0.000000e+00")
        \\assert_eq("%e" % 0.0, "0.000000e+00")
        \\assert_eq("%e" % 123, "1.230000e+02")
        \\assert_eq("%e" % 123.0, "1.230000e+02")
        \\assert_eq("%e" % 1.23e45, "1.230000e+45")
        \\assert_eq("%e" % -1.23e-45, "-1.230000e-45")
        \\assert_eq("%e" % float("nan"), "nan")
        \\assert_eq("%e" % float("inf"), "+inf")
        \\assert_eq("%e" % -float("inf"), "-inf")
        \\assert_eq("%e" % (-1e-323 / 10), "-0.000000e+00")
        \\assert_eq("%E" % 123.0, "1.230000E+02")
        \\assert_eq("%E" % 5e-324, "4.940656E-324")
    );
}

test "%f writes the exact value rounded to six digits after the point, for an int as well as a float" {
    try kit.expectRuns(
        \\assert_eq("%f" % 0, "0.000000")
        \\assert_eq("%f" % 0.0, "0.000000")
        \\assert_eq("%f" % 123, "123.000000")
        \\assert_eq("%f" % 123.0, "123.000000")
        \\assert_eq("%f" % 1.23e45, "1229999999999999973814869011019624571608236032.000000")
        \\assert_eq("%f" % -1.23e-45, "-0.000000")
        \\assert_eq("%f" % float("nan"), "nan")
        \\assert_eq("%f" % float("inf"), "+inf")
        \\assert_eq("%f" % -float("inf"), "-inf")
        \\assert_eq("%f" % (-1e-323 / 10), "-0.000000")
        \\assert_eq("%F" % 3.141592653589793, "3.141593")
        \\assert_eq("%f" % -2.718281828459045, "-2.718282")
        \\assert_eq("%f" % 1e10, "10000000000.000000")
        \\assert_eq("%f" % 0.5, "0.500000")
        \\assert_eq("%f" % 0.1, "0.100000")
        \\assert_eq("%f" % 0.000123, "0.000123")
        \\assert_eq("%f" % 5e-324, "0.000000")
        \\assert_eq("%f" % 1e22, "10000000000000000000000.000000")
    );
}

test "%f rounds a tie to the even digit and anything past it to the nearest" {
    try kit.expectRuns(
        \\assert_eq("%f" % 0.0078125, "0.007812")
        \\assert_eq("%f" % 0.0234375, "0.023438")
        \\assert_eq("%f" % 0.0000005000001, "0.000001")
        \\assert_eq("%f" % 0.9999996, "1.000000")
        \\assert_eq("%f" % 0.0000004999, "0.000000")
    );
}

test "%e, %f and %g refuse what is not a number, and an int too large for a float" {
    try kit.expectError("'%e' % '123'", "%e format requires float, not string");
    try kit.expectError("'%f' % '123'", "%f format requires float, not string");
    try kit.expectError("'%g' % '123'", "%g format requires float, not string");
    try kit.expectError("'%G' % None", "%G format requires float, not NoneType");
    try kit.expectError("'%F' % True", "%F format requires float, not bool");
    try kit.expectError("'%e' % (1 << 2000)", "int too large to convert to float");
    try kit.expectError("'%f' % -(1 << 2000)", "int too large to convert to float");
    try kit.expectError("'%g' % (1 << 2000)", "int too large to convert to float");
}

test "float of a number or a bool converts it, and of nothing is 0.0" {
    try kit.expectRuns(
        \\assert_eq(float(), 0.0)
        \\assert_eq(float(False), 0.0)
        \\assert_eq(float(True), 1.0)
        \\assert_eq(float(0), 0.0)
        \\assert_eq(float(123), 123.0)
        \\assert_eq(float(1.1), 1.1)
        \\assert_eq(float(123 * 1000000 * 1000000 * 1000000 * 1000000 * 1000000), 1.23e+32)
        \\assert_eq(type(float(7)), "float")
    );
}

test "float of an int rounds to the nearest float, a tie to the even one" {
    try kit.expectRuns(
        \\p53 = 1 << 53
        \\assert_eq(float(p53 - 1), p53 - 1)
        \\assert_eq(float(p53 + 0), p53 + 0)
        \\assert_eq(float(p53 + 1), p53 + 0)
        \\assert_eq(float(p53 + 2), p53 + 2)
        \\assert_eq(float(p53 + 3), p53 + 4)
        \\assert_eq(float(p53 + 4), p53 + 4)
        \\assert_eq(float(p53 + 5), p53 + 4)
        \\assert_eq(float(p53 + 6), p53 + 6)
        \\assert_eq(float(p53 + 7), p53 + 8)
        \\assert_eq(float(p53 + 8), p53 + 8)
        \\assert_eq(float(-(p53 + 3)), -(p53 + 4))
        \\assert_eq(float(p53 + 1) != p53 + 1, True)
        \\assert_eq(float(p53 + 1) - (p53 + 1), 0)
        \\assert_eq(int(float((1 << 63) - 1)), 9223372036854775808)
    );
}

test "float of an int whose float would be infinite is an error" {
    try kit.expectError("float(123 << 500 << 500 << 50)", "int too large to convert to float");
    try kit.expectError("float(-123 << 500 << 500 << 50)", "int too large to convert to float");
}

test "float of a string reads a decimal literal with an optional sign and exponent" {
    try kit.expectRuns(
        \\assert_eq(float("1.1"), 1.1)
        \\assert_eq(float("-1.1"), -1.1)
        \\assert_eq(float("+1.1"), 1.1)
        \\assert_eq(float("1"), 1.0)
        \\assert_eq(float(".25"), 0.25)
        \\assert_eq(float("5."), 5.0)
        \\assert_eq(float("1e2"), 100.0)
        \\assert_eq(float("1E+2"), 100.0)
        \\assert_eq(float("2.5e-1"), 0.25)
        \\assert_eq(float("0"), 0.0)
        \\assert_eq(str(float("-0")), "-0.0")
        \\assert_eq(float("1e-400"), 0.0)
        \\assert_eq(float(str(-123 << 500 << 20)), -123 << 500 << 20)
        \\assert_eq(float("9007199254740993"), 9007199254740992.0)
    );
}

test "float of a string reads inf, infinity and nan in any case with an optional sign" {
    try kit.expectRuns(
        \\inf = float("+Inf")
        \\assert_eq(inf, 1e300 * 1e300)
        \\assert_eq(float("-Inf"), -inf)
        \\assert_eq(float("NaN"), float("nan"))
        \\assert_eq(float("+NAN"), float("nan"))
        \\assert_eq(float("-nan"), float("nan"))
        \\assert_eq(str(float("Inf")), "+inf")
        \\assert_eq(str(float("+INF")), "+inf")
        \\assert_eq(str(float("-inf")), "-inf")
        \\assert_eq(str(float("+InFiniTy")), "+inf")
        \\assert_eq(str(float("-iNFiniTy")), "-inf")
        \\assert_eq(str(float("infinity")), "+inf")
        \\assert_eq(str(float("nan")), "nan")
    );
}

test "float of a string that is not a decimal literal fails, naming the string" {
    try kit.expectError("float('1.1abc')", "float: invalid float literal: 1.1abc");
    try kit.expectError("float('1e100.0')", "float: invalid float literal: 1e100.0");
    try kit.expectError("float('one point two')", "float: invalid float literal: one point two");
    try kit.expectError("float('1.2.3')", "float: invalid float literal: 1.2.3");
    try kit.expectError("float('')", "float: invalid float literal: ");
    try kit.expectError("float('-')", "float: invalid float literal: -");
    try kit.expectError("float('+')", "float: invalid float literal: +");
    try kit.expectError("float('.')", "float: invalid float literal: .");
    try kit.expectError("float('e5')", "float: invalid float literal: e5");
    try kit.expectError("float('1e')", "float: invalid float literal: 1e");
    try kit.expectError("float('1e+')", "float: invalid float literal: 1e+");
    try kit.expectError("float(' 1')", "float: invalid float literal:  1");
    try kit.expectError("float('1_0')", "float: invalid float literal: 1_0");
    try kit.expectError("float('0x10')", "float: invalid float literal: 0x10");
    try kit.expectError("float('--1')", "float: invalid float literal: --1");
    try kit.expectError("float('infinit')", "float: invalid float literal: infinit");
    try kit.expectError("float('1,5')", "float: invalid float literal: 1,5");
}

test "float of a finite literal too large for a float fails, naming the string" {
    try kit.expectError("float('1e1000')", "float: floating-point number too large: 1e1000");
    try kit.expectError("float('-1e1000')", "float: floating-point number too large: -1e1000");
    try kit.expectError("float('1" ++ "0" ** 400 ++ "')", "float: floating-point number too large: 1" ++ "0" ** 400);
    try kit.expectError("float('-1" ++ "0" ** 400 ++ "')", "float: floating-point number too large: -1" ++ "0" ** 400);
}

test "float of anything else fails, naming its type" {
    try kit.expectError("float(None)", "float: got NoneType, want number or string");
    try kit.expectError("float([])", "float: got list, want number or string");
    try kit.expectError("float(1, 2)", "float: got 2 arguments, want at most 1");
}

test "writeRyu writes as Rust's ryu does, and fails in a writer too short for it" {
    const cases = [_]struct { f: f64, want: []const u8 }{
        .{ .f = 0.0, .want = "0.0" },
        .{ .f = -0.0, .want = "-0.0" },
        .{ .f = 100.0, .want = "100.0" },
        .{ .f = -1.5, .want = "-1.5" },
        .{ .f = 0.00012, .want = "0.00012" },
        .{ .f = 1e-7, .want = "1e-7" },
        .{ .f = 1.5e300, .want = "1.5e300" },
        .{ .f = 1e16, .want = "1e16" },
        .{ .f = 1e15, .want = "1000000000000000.0" },
    };
    var buf: [32]u8 = undefined;
    for (cases) |c| {
        var full: std.Io.Writer = .fixed(&buf);
        try float.writeRyu(&full, c.f);
        try t.expectEqualStrings(c.want, full.buffered());
        for (0..c.want.len) |n| {
            var w: std.Io.Writer = .fixed(buf[0..n]);
            try t.expectError(error.WriteFailed, float.writeRyu(&w, c.f));
        }
    }
}
