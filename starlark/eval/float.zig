//! Floats: how a float is written (`str`, `repr` and the `%e`, `%f` and `%g` conversions of `%`) and read (`float(x)`), as
//! starlark-rust's `values/types/float/float.rs` writes and reads them (the commit starlark/conformance/data/PINS.tsv pins).

const std = @import("std");
const big = std.math.big;
const Writer = std.Io.Writer;
const value = @import("value.zig");
const Value = value.Value;
const Args = value.Args;
const int = @import("int.zig");
const interp = @import("interp.zig");
const Eval = interp.Eval;
const Error = interp.Error;

/// The digits after the point of `%e` and `%f` (upstream's `WRITE_PRECISION`).
const precision = 6;

/// The scale of those digits: `10^precision`.
const scale: u64 = 1_000_000;

/// `nan`, `+inf` or `-inf` (upstream `write_non_finite`).
fn writeNonFinite(w: *Writer, f: f64) Writer.Error!void {
    if (std.math.isNan(f)) return w.writeAll("nan");
    return w.writeAll(if (f > 0) "+inf" else "-inf");
}

/// A float as `str` and `repr` write it: `%g` with a lower-case `e`.
pub fn writeCompact(w: *Writer, f: f64) Writer.Error!void {
    return writeCompactCase(w, f, 'e');
}

/// The shortest decimal digits that read back as a finite float, and the decimal exponent of the first of them (`0` for zero).
const Shortest = struct {
    buf: [20]u8,
    len: usize,
    exponent: i32,

    fn digits(self: *const Shortest) []const u8 {
        return self.buf[0..self.len];
    }
};

/// The shortest round-trip digits of the finite `abs` (not negative), by the same Ryu conversion as Zig's `{e}`. Upstream takes the
/// exponent as `floor(log10(abs))`; the two agree except for a float within an ulp of a power of ten, where `log10` depends on the math
/// library and this does not.
fn shortest(abs: f64) Shortest {
    const d = std.fmt.float.binaryToDecimal(u64, @bitCast(abs), 52, 11, false, &std.fmt.float.Backend64_TablesFull);
    var out: Shortest = .{ .buf = undefined, .len = 0, .exponent = 0 };
    out.len = std.fmt.printInt(&out.buf, d.mantissa, 10, .lower, .{});
    out.exponent = d.exponent + @as(i32, @intCast(out.len)) - 1;
    return out;
}

/// The sign of an exponent as `%e` and `%g` write it.
fn exponentSign(exponent: i32) u8 {
    return if (exponent < 0) '-' else '+';
}

/// `-` for a float with its sign bit set, else nothing.
fn sign(f: f64) []const u8 {
    return if (std.math.signbit(f)) "-" else "";
}

/// A float as `%g` (`e`) and `%G` (`E`) write it, upstream's `write_compact`: the shortest digits that round-trip, positional (a whole
/// number with `.0`) when its decimal exponent is within five of zero, else scientific with a signed exponent of at least two digits
/// (`1e+06`, `9e-06`, `1.5e-61`). NaN is `nan`, the infinities `+inf` and `-inf`.
pub fn writeCompactCase(w: *Writer, f: f64, exponent_char: u8) Writer.Error!void {
    if (!std.math.isFinite(f)) return writeNonFinite(w, f);
    const abs = @abs(f);
    const short = shortest(abs);
    if (@abs(short.exponent) >= precision) {
        // The first digit, then the others after a point when there are others, then the exponent with at least two digits.
        const digits = short.digits();
        return w.print("{s}{c}{s}{s}{c}{c}{d:0>2}", .{
            sign(f),       digits[0],                    if (digits.len > 1) "." else "", digits[1..],
            exponent_char, exponentSign(short.exponent), @abs(short.exponent),
        });
    }
    return w.print("{s}{d}{s}", .{ sign(f), abs, if (@floor(abs) == abs) ".0" else "" });
}

/// A finite float as Rust's `ryu` writes it (`Buffer::format_finite`, which serde_json writes floats with): the shortest digits that
/// read back the same, positional with `.0` for a whole number while the point is within 16 digits of the first digit and at most five
/// zeros follow it, else `1e21`, `1.5e-7` (an exponent with no `+` and no leading zero); `0.0` and `-0.0` for zero.
pub fn writeRyu(w: *Writer, f: f64) Writer.Error!void {
    try w.writeAll(sign(f));
    const abs = @abs(f);
    if (abs == 0) return w.writeAll("0.0");
    const short = shortest(abs);
    const digits = short.digits();
    const length: i32 = @intCast(digits.len);
    // The digits are `0.d1d2...` times `10^kk`, and `d1d2...` times `10^k`.
    const kk = short.exponent + 1;
    const k = kk - length;
    if (k >= 0 and kk <= 16) {
        try w.writeAll(digits);
        try w.splatByteAll('0', @intCast(k));
        return w.writeAll(".0");
    }
    if (kk > 0 and kk <= 16) {
        const point: usize = @intCast(kk);
        return w.print("{s}.{s}", .{ digits[0..point], digits[point..] });
    }
    if (kk > -5 and kk <= 0) {
        try w.writeAll("0.");
        try w.splatByteAll('0', @intCast(-kk));
        return w.writeAll(digits);
    }
    try w.writeByte(digits[0]);
    if (digits.len > 1) try w.print(".{s}", .{digits[1..]});
    return w.print("e{d}", .{kk - 1});
}

/// `10^n` by repeated squaring, as the runtime's `powi` computes it (upstream's `10f64.powi(n)`); `n` is not negative.
fn powi10(n: i32) f64 {
    var result: f64 = 1;
    var base: f64 = 10;
    var rest = n;
    while (true) {
        if (rest & 1 == 1) result *= base;
        rest = @divTrunc(rest, 2);
        if (rest == 0) return result;
        base *= base;
    }
}

/// A float as `%e` (`e`) and `%E` (`E`) write it, upstream's `write_scientific`: one digit, a point and six digits, then the exponent.
/// The digits are those of the float scaled by powers of ten in floating point, rounded half away from zero, so they follow upstream and
/// not the exact value (the exponent is that of `shortest`). NaN is `nan`, the infinities `+inf` and `-inf`.
pub fn writeScientific(w: *Writer, f: f64, exponent_char: u8) Writer.Error!void {
    if (!std.math.isFinite(f)) return writeNonFinite(w, f);
    const abs = @abs(f);
    var exponent = shortest(abs).exponent;
    var normal: f64 = abs;
    if (exponent >= 0) {
        normal = abs / powi10(exponent);
    } else {
        var remaining = -exponent;
        while (remaining != 0) {
            const step = @min(remaining, 308);
            normal *= powi10(step);
            remaining -= step;
        }
    }
    var scaled: u64 = @intFromFloat(@round(normal * @as(f64, @floatFromInt(scale))));
    if (scaled >= 10 * scale) {
        scaled /= 10;
        exponent += 1;
    }
    try w.print("{s}{d}.{d:0>6}{c}{c}{d:0>2}", .{ sign(f), scaled / scale, scaled % scale, exponent_char, exponentSign(exponent), @abs(exponent) });
}

/// Limbs enough for `abs * 10^6` of any finite `abs` (`2^53 * 10^6 * 2^971`, under 1100 bits), and one more for each step.
const limbs = 20;

/// Room for the decimal digits of a number of `limbs` limbs.
const digits_room = 20 * @bitSizeOf(big.Limb) * 3 / 10 + 2;

/// The decimal digits of `abs * 10^6` rounded to the nearest integer, ties to even, from the exact binary value of `abs` (finite, not
/// negative), written to `buf`.
fn scaledDigits(buf: *[digits_room]u8, abs: f64) []const u8 {
    const bits: u64 = @bitCast(abs);
    const biased = bits >> 52;
    const fraction = bits & ((@as(u64, 1) << 52) - 1);
    const mantissa = if (biased == 0) fraction else fraction | (@as(u64, 1) << 52);
    const exponent = @as(i32, @intCast(@max(biased, 1))) - 1075;
    var num_limbs: [limbs]big.Limb = undefined;
    const num = big.int.Mutable.init(&num_limbs, @as(u128, mantissa) * scale).toConst();
    var q_limbs: [limbs]big.Limb = undefined;
    var q = big.int.Mutable.init(&q_limbs, 0);
    if (exponent >= 0) {
        q.shiftLeft(num, @intCast(exponent));
    } else {
        // num / 2^shift: `half` holds the quotient and the round bit, `q` the quotient.
        const shift: usize = @intCast(-exponent);
        var half_limbs: [limbs]big.Limb = undefined;
        var half = big.int.Mutable.init(&half_limbs, 0);
        half.shiftRight(num, shift - 1);
        q.shiftRight(half.toConst(), 1);
        if (half.toConst().isOdd()) {
            // A tie when nothing is below the round bit: then the even quotient stays.
            var rest_limbs: [limbs]big.Limb = undefined;
            var rest = big.int.Mutable.init(&rest_limbs, 0);
            rest.shiftLeft(half.toConst(), shift - 1);
            rest.sub(num, rest.toConst());
            if (!rest.eqlZero() or q.toConst().isOdd()) q.addScalar(q.toConst(), 1);
        }
    }
    var scratch: [big.int.calcToStringLimbsBufferLen(limbs, 10)]big.Limb = undefined;
    return buf[0..q.toConst().toString(buf, 10, .lower, &scratch)];
}

/// A float as `%f` and `%F` write it, upstream's `write_decimal` (Rust's `{:.6}`): the exact value rounded to six digits after the point,
/// ties to even. NaN is `nan`, the infinities `+inf` and `-inf`.
fn writeDecimal(ev: *Eval, w: *Writer, f: f64) Error!void {
    if (!std.math.isFinite(f)) return writeNonFinite(w, f) catch return ev.oom();
    var buf: [digits_room]u8 = undefined;
    const digits = scaledDigits(&buf, @abs(f));
    const whole = if (digits.len > precision) digits.len - precision else 0;
    // The whole part (`0` when there is none), the point, and the six digits after it, zeros first when there are fewer.
    const zeros = "000000"[0 .. precision - (digits.len - whole)];
    w.print("{s}{s}{s}.{s}{s}", .{ sign(f), if (whole == 0) "0" else "", digits[0..whole], zeros, digits[whole..] }) catch return ev.oom();
}

/// The conversion `%c` (`e`, `E`, `f`, `F`, `g` or `G`) of `x` by `%`, written to `w` as upstream's `interpolation.rs` writes it: an int
/// is converted to a float first (an int too large for one is an error), anything but an int or a float is an error.
pub fn percent(ev: *Eval, w: *Writer, c: u8, x: Value) Error!void {
    const f: f64 = switch (x) {
        .float => |v| v,
        .int => |i| int.toFloat(i) orelse return ev.fail("int too large to convert to float", &.{}),
        else => return ev.fail("%{} format requires float, not {}", &.{ .{ .s = &[_]u8{c} }, .{ .t = x } }),
    };
    switch (c) {
        'e', 'E' => writeScientific(w, f, c) catch return ev.oom(),
        'f', 'F' => try writeDecimal(ev, w, f),
        'g' => writeCompactCase(w, f, 'e') catch return ev.oom(),
        else => writeCompactCase(w, f, 'E') catch return ev.oom(),
    }
}

/// Whether `s` is the decimal literal Rust's `f64::from_str` takes after an optional sign: digits with an optional point and fraction
/// (at least one digit in all), then an optional exponent with an optional sign and digits.
fn isDecimal(s: []const u8) bool {
    var i: usize = 0;
    var digits: usize = 0;
    while (i < s.len and std.ascii.isDigit(s[i])) : (i += 1) digits += 1;
    if (i < s.len and s[i] == '.') {
        i += 1;
        while (i < s.len and std.ascii.isDigit(s[i])) : (i += 1) digits += 1;
    }
    if (digits == 0) return false;
    if (i < s.len and (s[i] == 'e' or s[i] == 'E')) {
        i += 1;
        if (i < s.len and (s[i] == '+' or s[i] == '-')) i += 1;
        const start = i;
        while (i < s.len and std.ascii.isDigit(s[i])) : (i += 1) {}
        if (i == start) return false;
    }
    return i == s.len;
}

/// `float(x=0.0)`: a float, an int converted (to the nearest float, an error when none is finite), a bool as 0.0 or 1.0, or a string read
/// as Rust's `str::parse::<f64>` reads it with upstream's checks: an optional sign then a decimal literal, `inf`, `infinity` or `nan` in
/// any case; a finite literal that overflows is an error.
pub fn floatFn(ev: *Eval, _: ?Value, args: Args) Error!Value {
    try args.count(ev, "float", 0, 1);
    if (args.positional.len == 0) return .{ .float = 0 };
    const x = args.positional[0];
    switch (x) {
        .float => return x,
        .bool => |b| return .{ .float = if (b) 1 else 0 },
        .int => |i| return .{ .float = int.toFloat(i) orelse return ev.fail("int too large to convert to float", &.{}) },
        .string => |s| return .{ .float = try parse(ev, s) },
        else => return ev.fail("float: got {}, want number or string", &.{.{ .t = x }}),
    }
}

/// The float the text `s` denotes (float.rs `float`).
fn parse(ev: *Eval, s: []const u8) Error!f64 {
    const negative = s.len > 0 and s[0] == '-';
    const body = if (s.len > 0 and (s[0] == '-' or s[0] == '+')) s[1..] else s;
    if (std.ascii.eqlIgnoreCase(body, "inf") or std.ascii.eqlIgnoreCase(body, "infinity")) {
        return if (negative) -std.math.inf(f64) else std.math.inf(f64);
    }
    if (std.ascii.eqlIgnoreCase(body, "nan")) return std.math.nan(f64);
    if (!isDecimal(body)) return ev.fail("float: invalid float literal: {}", &.{.{ .s = s }});
    const f = std.fmt.parseFloat(f64, s) catch unreachable;
    if (std.math.isInf(f)) return ev.fail("float: floating-point number too large: {}", &.{.{ .s = s }});
    return f;
}
