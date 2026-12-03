//! Starlark integers: any size, an i64 when the value fits and a big integer (std.math.big.int) when it does not. A value that fits an i64
//! is always `small`, so two equal integers have one representation, and `eql`, `order` and `hash` compare representations.
//!
//! Every function that can produce a big value takes an arena allocator and puts the limbs of the result there; nothing is ever freed
//! one value at a time. Every function returns a normalized value: when a result lands back inside the i64 range (a big minus a big,
//! a big divided by a big, a shift to the right) it comes back as `small`. Operations on two small values use overflow-checked
//! arithmetic and only fall back to the big path when the i64 result would not fit.
//!
//! Operand semantics follow Python: `floorDiv` rounds toward negative infinity and `mod` takes the sign of the divisor; the bit
//! operations act on two's complement of unbounded width (so `-1 & 255 == 255` and `~x == -x - 1`); `shr` rounds toward negative
//! infinity (`-5 >> 1 == -3`).

const std = @import("std");
const syntax = @import("starlark_syntax");

const Allocator = std.mem.Allocator;
const big = std.math.big.int;
const Limb = std.math.big.Limb;
const Const = big.Const;
const Mutable = big.Mutable;
const Order = std.math.Order;

comptime {
    // The one-limb scratch for a small operand and the static limb of 2^63 below both assume a 64-bit limb.
    std.debug.assert(@bitSizeOf(Limb) == 64);
}

/// An integer. `small` holds every value in i64's range; `big` holds only values outside it, with its limbs owned by the arena that
/// produced it. Never build a `big` by hand for a value that fits an i64.
pub const Int = union(enum) { small: i64, big: Const };

/// What the fallible operations report: the arena ran out of memory, or the operands have no result.
pub const Error = error{ DivisionByZero, NegativeShift, ShiftTooLarge } || Allocator.Error;

/// The largest left-shift count `shl` accepts: 2^20 (one Mi) bits. A larger count is `error.ShiftTooLarge`, so no shift can ask
/// for an allocation of more than about 128 KiB beyond the operand.
pub const max_shift: i64 = 1 << 20;

/// Limbs for a one-limb scratch copy of a small operand.
const Scratch = [1]Limb;

/// Limbs enough for any finite f64 as an integer (at most 1024 bits plus the sign slack of the std routines).
const float_limbs = big.calcTwosCompLimbCount(1026);

const two63: f64 = 9223372036854775808.0;

/// The magnitude of 2^63, the one value `neg` of i64's minimum needs a big for.
const two63_limbs = [1]Limb{@as(Limb, 1) << 63};

/// The integer with the value `v`.
pub fn fromI64(v: i64) Int {
    return .{ .small = v };
}

/// The integer `v`: a big past the largest i64 (the length of the widest range).
pub fn fromU64(arena: Allocator, v: u64) Allocator.Error!Int {
    if (v <= std.math.maxInt(i64)) return .{ .small = @intCast(v) };
    const limbs = try arena.alloc(Limb, big.calcLimbLen(v));
    return .{ .big = Mutable.init(limbs, v).toConst() };
}

/// The integer of a lexer token: a small i32, or the decimal digits of a literal too large for one. The digits are ASCII
/// '0'..'9' only (the lexer guarantees that); the result is normalized even if the digits describe a small value.
pub fn fromLiteral(arena: Allocator, tok: syntax.token.Int) Allocator.Error!Int {
    switch (tok) {
        .small => |v| return .{ .small = v },
        .big => |digits| {
            // Accumulate 18 digits at a time: value = value * 10^k + chunk. 18 digits always fit a limb.
            const n = big.calcSetStringLimbCount(10, digits.len) + 1;
            const mem = try arena.alloc(Limb, 2 * n);
            var cur = zero(mem[0..n]);
            var next = zero(mem[n..]);
            var i: usize = 0;
            while (i < digits.len) {
                const take = @min(18, digits.len - i);
                var chunk: Limb = 0;
                var scale: Limb = 1;
                for (digits[i..][0..take]) |d| {
                    chunk = chunk * 10 + (d - '0');
                    scale *= 10;
                }
                const factor = [1]Limb{scale};
                next.mulNoAlias(cur.toConst(), .{ .limbs = &factor, .positive = true }, null);
                next.addScalar(next.toConst(), chunk);
                std.mem.swap(Mutable, &cur, &next);
                i += take;
            }
            return normalize(cur.toConst());
        },
    }
}

/// `a + b`.
pub fn add(arena: Allocator, a: Int, b: Int) Allocator.Error!Int {
    if (a == .small and b == .small) {
        const r, const overflow = @addWithOverflow(a.small, b.small);
        if (overflow == 0) return .{ .small = r };
    }
    var sa: Scratch = undefined;
    var sb: Scratch = undefined;
    const x = view(a, &sa);
    const y = view(b, &sb);
    var r = zero(try arena.alloc(Limb, @max(x.limbs.len, y.limbs.len) + 1));
    r.add(x, y);
    return normalize(r.toConst());
}

/// `a - b`.
pub fn sub(arena: Allocator, a: Int, b: Int) Allocator.Error!Int {
    if (a == .small and b == .small) {
        const r, const overflow = @subWithOverflow(a.small, b.small);
        if (overflow == 0) return .{ .small = r };
    }
    var sa: Scratch = undefined;
    var sb: Scratch = undefined;
    const x = view(a, &sa);
    const y = view(b, &sb);
    var r = zero(try arena.alloc(Limb, @max(x.limbs.len, y.limbs.len) + 1));
    r.sub(x, y);
    return normalize(r.toConst());
}

/// `a * b`.
pub fn mul(arena: Allocator, a: Int, b: Int) Allocator.Error!Int {
    if (a == .small and b == .small) {
        const r, const overflow = @mulWithOverflow(a.small, b.small);
        if (overflow == 0) return .{ .small = r };
    }
    var sa: Scratch = undefined;
    var sb: Scratch = undefined;
    const x = view(a, &sa);
    const y = view(b, &sb);
    var r = zero(try arena.alloc(Limb, x.limbs.len + y.limbs.len));
    r.mulNoAlias(x, y, null);
    return normalize(r.toConst());
}

/// `-a`. Never allocates: the negation of i64's minimum is a static big, and a big's negation shares its limbs.
pub fn neg(arena: Allocator, a: Int) Allocator.Error!Int {
    _ = arena;
    switch (a) {
        .small => |v| {
            if (v == std.math.minInt(i64)) return .{ .big = .{ .limbs = &two63_limbs, .positive = true } };
            return .{ .small = -v };
        },
        .big => |x| return normalize(x.negate()),
    }
}

/// `a // b`: the quotient rounded toward negative infinity. `b == 0` is `error.DivisionByZero`.
pub fn floorDiv(arena: Allocator, a: Int, b: Int) Error!Int {
    if (toI64(b) == 0) return error.DivisionByZero;
    if (a == .small and b == .small) {
        // i64 minimum divided by -1 is the one quotient that does not fit.
        if (b.small == -1) return neg(arena, a);
        return .{ .small = @divFloor(a.small, b.small) };
    }
    return bigDivision(arena, a, b, .quotient);
}

/// `a % b`: the remainder with the sign of `b`, so that `a == (a // b) * b + a % b`. `b == 0` is `error.DivisionByZero`.
pub fn mod(arena: Allocator, a: Int, b: Int) Error!Int {
    if (toI64(b) == 0) return error.DivisionByZero;
    if (a == .small and b == .small) {
        if (b.small == -1) return .{ .small = 0 };
        return .{ .small = @mod(a.small, b.small) };
    }
    return bigDivision(arena, a, b, .remainder);
}

/// `a & b` on two's complement of unbounded width.
pub fn bitAnd(arena: Allocator, a: Int, b: Int) Allocator.Error!Int {
    return bitwise(arena, a, b, .bit_and);
}

/// `a | b` on two's complement of unbounded width.
pub fn bitOr(arena: Allocator, a: Int, b: Int) Allocator.Error!Int {
    return bitwise(arena, a, b, .bit_or);
}

/// `a ^ b` on two's complement of unbounded width.
pub fn bitXor(arena: Allocator, a: Int, b: Int) Allocator.Error!Int {
    return bitwise(arena, a, b, .bit_xor);
}

/// `~a`, which is `-a - 1`.
pub fn bitNot(arena: Allocator, a: Int) Allocator.Error!Int {
    switch (a) {
        .small => |v| return .{ .small = ~v },
        .big => |x| {
            var r = zero(try arena.alloc(Limb, x.limbs.len + 1));
            r.copy(x.negate());
            r.addScalar(r.toConst(), -1);
            return normalize(r.toConst());
        },
    }
}

/// `a << n`. A negative `n` is `error.NegativeShift`; an `n` above `max_shift` is `error.ShiftTooLarge`.
pub fn shl(arena: Allocator, a: Int, n: Int) Error!Int {
    const count = try shiftCount(n);
    if (count > max_shift) return error.ShiftTooLarge;
    const c: usize = @intCast(count);
    if (a == .small and c < 64) {
        const s: u6 = @intCast(c);
        const r = a.small << s;
        // The shift lost no bits when shifting back gives the operand again.
        if (r >> s == a.small) return .{ .small = r };
    }
    var sa: Scratch = undefined;
    const x = view(a, &sa);
    var r = zero(try arena.alloc(Limb, x.limbs.len + c / @bitSizeOf(Limb) + 1));
    r.shiftLeft(x, c);
    return normalize(r.toConst());
}

/// `a >> n`, rounding toward negative infinity: `-5 >> 1 == -3`. A negative `n` is `error.NegativeShift`. A count at or beyond the
/// bit length of `a` (however large, even a big) gives 0 for a non-negative `a` and -1 for a negative one, without allocating
/// anything proportional to the count.
pub fn shr(arena: Allocator, a: Int, n: Int) Error!Int {
    const count = try shiftCount(n);
    switch (a) {
        .small => |v| return .{ .small = v >> @intCast(@min(count, 63)) },
        .big => |x| {
            const c: usize = @intCast(@min(count, x.limbs.len * @bitSizeOf(Limb)));
            var r = zero(try arena.alloc(Limb, x.limbs.len + 1));
            r.shiftRight(x, c);
            return normalize(r.toConst());
        },
    }
}

/// Three-way comparison of the two integers.
pub fn order(a: Int, b: Int) Order {
    switch (a) {
        .small => |x| switch (b) {
            .small => |y| return std.math.order(x, y),
            // A big is outside i64's range, so its sign alone decides.
            .big => |y| return if (y.positive) .lt else .gt,
        },
        .big => |x| switch (b) {
            .small => return if (x.positive) .gt else .lt,
            .big => |y| return x.order(y),
        },
    }
}

/// Whether the two integers are equal.
pub fn eql(a: Int, b: Int) bool {
    return order(a, b) == .eq;
}

/// -1, 0 or 1 for a negative, zero or positive integer.
pub fn sign(a: Int) i2 {
    switch (a) {
        .small => |v| return if (v < 0) -1 else if (v > 0) 1 else 0,
        .big => |x| return if (x.positive) 1 else -1,
    }
}

/// The value as an i64, or null when it is a big.
pub fn toI64(a: Int) ?i64 {
    switch (a) {
        .small => |v| return v,
        .big => return null,
    }
}

/// The nearest f64 (ties to even, also for bigs), or null when the magnitude is too large for any finite f64 (the value would round
/// to infinity).
pub fn toFloat(a: Int) ?f64 {
    switch (a) {
        .small => |v| return @floatFromInt(v),
        .big => |x| {
            const f, _ = x.toFloat(f64, .nearest_even);
            return if (std.math.isInf(f)) null else f;
        },
    }
}

/// The integer part of the finite float `f` (truncated toward zero), exactly: `1e30` is `1000000000000000019884624838656`.
/// `f` must not be NaN or infinite.
pub fn fromFloat(arena: Allocator, f: f64) Allocator.Error!Int {
    if (f >= -two63 and f < two63) return .{ .small = @intFromFloat(f) };
    var r = zero(try arena.alloc(Limb, big.calcLimbLen(f)));
    _ = r.setFloat(f, .trunc);
    return normalize(r.toConst());
}

/// Exact three-way comparison of the integer with a float that is not NaN. Infinity is greater than every integer, negative
/// infinity less than every integer. Nothing is rounded: 2^53 + 1 is greater than 9007199254740992.0.
pub fn orderFloat(a: Int, f: f64) Order {
    if (std.math.isInf(f)) return if (f > 0) .lt else .gt;
    var storage: [float_limbs]Limb = undefined;
    var whole = zero(&storage);
    _ = whole.setFloat(f, .trunc);
    var sa: Scratch = undefined;
    const o = view(a, &sa).order(whole.toConst());
    if (o != .eq) return o;
    // The integer part is equal; a fractional part makes the float the larger (positive) or smaller (negative) one.
    const fraction = f - @trunc(f);
    return if (fraction > 0) .lt else if (fraction < 0) .gt else .eq;
}

/// A 64-bit hash of the value: equal integers hash equal because the representation is normalized. A float with an integral value
/// is hashed by the evaluator as `hash(fromFloat(f))` (`hashWhole`), which is what keeps `1 == 1.0` consistent.
pub fn hash(a: Int) u64 {
    switch (a) {
        .small => |v| return std.hash.Wyhash.hash(0, std.mem.asBytes(&v)),
        .big => |x| {
            var h = std.hash.Wyhash.init(1);
            h.update(&[1]u8{@intFromBool(x.positive)});
            h.update(std.mem.sliceAsBytes(x.limbs));
            return h.final();
        },
    }
}

/// The hash of the integer the finite whole float `f` equals: `hash(fromFloat(f))`, with no allocation (its digits are held on the
/// stack), so the evaluator can hash `1.0` as `1`.
pub fn hashWhole(f: f64) u64 {
    var storage: [float_limbs]Limb = undefined;
    var whole = zero(&storage);
    _ = whole.setFloat(f, .trunc);
    return hash(normalize(whole.toConst()));
}

/// Writes the decimal digits, with a leading `-` for a negative value. A big needs scratch memory for the conversion; this takes
/// it from the stack when it is small and from the page allocator otherwise, and releases it before returning.
pub fn format(a: Int, w: *std.Io.Writer) std.Io.Writer.Error!void {
    var fallback = std.heap.stackFallback(2048, std.heap.page_allocator);
    return formatWith(fallback.get(), a, w);
}

/// Like `format`, with the scratch memory of the conversion taken from `scratch` (and freed again). When `scratch` cannot supply it
/// the result is `error.WriteFailed`.
pub fn formatWith(scratch: Allocator, a: Int, w: *std.Io.Writer) std.Io.Writer.Error!void {
    switch (a) {
        .small => |v| return w.print("{d}", .{v}),
        .big => |x| {
            const digits = scratch.alloc(u8, x.sizeInBaseUpperBound(10)) catch return error.WriteFailed;
            defer scratch.free(digits);
            const limbs = scratch.alloc(Limb, big.calcToStringLimbsBufferLen(x.limbs.len, 10)) catch return error.WriteFailed;
            defer scratch.free(limbs);
            return w.writeAll(digits[0..x.toString(digits, 10, .lower, limbs)]);
        },
    }
}

// --- helpers ---

/// A Mutable over `limbs` holding zero.
fn zero(limbs: []Limb) Mutable {
    limbs[0] = 0;
    return .{ .limbs = limbs, .len = 1, .positive = true };
}

/// The value of `x` as a Const; a small one is written into `scratch`, which must outlive the result.
fn view(x: Int, scratch: *Scratch) Const {
    switch (x) {
        .small => |v| return Mutable.init(scratch, v).toConst(),
        .big => |c| return c,
    }
}

/// The Int for `c`: small when it fits an i64, else the big itself (whose limbs the caller has allocated in the arena).
fn normalize(c: Const) Int {
    if (c.toInt(i64)) |v| return .{ .small = v } else |_| return .{ .big = c };
}

/// A shift count: the value of `n`, or the largest u64 when it is a big (any big is beyond every limit).
fn shiftCount(n: Int) error{NegativeShift}!u64 {
    switch (n) {
        .small => |v| {
            if (v < 0) return error.NegativeShift;
            return @intCast(v);
        },
        .big => |x| {
            if (!x.positive) return error.NegativeShift;
            return std.math.maxInt(u64);
        },
    }
}

const Part = enum { quotient, remainder };

/// The floored quotient or remainder of `a / b` when at least one is a big and `b` is not zero.
fn bigDivision(arena: Allocator, a: Int, b: Int, part: Part) Allocator.Error!Int {
    var sa: Scratch = undefined;
    var sb: Scratch = undefined;
    const x = view(a, &sa);
    const y = view(b, &sb);
    // The quotient and remainder get slack for the floor correction (one more limb) and for a remainder that copies the dividend.
    const q_len = x.limbs.len + 2;
    const r_len = @max(x.limbs.len, y.limbs.len) + 2;
    const scratch_len = big.calcDivLimbsBufferLen(x.limbs.len, y.limbs.len);
    const mem = try arena.alloc(Limb, q_len + r_len + scratch_len);
    var q = zero(mem[0..q_len]);
    var r = zero(mem[q_len..][0..r_len]);
    q.divFloor(&r, x, y, mem[q_len + r_len ..]);
    return normalize(switch (part) {
        .quotient => q.toConst(),
        .remainder => r.toConst(),
    });
}

const Bitwise = enum { bit_and, bit_or, bit_xor };

fn bitwise(arena: Allocator, a: Int, b: Int, comptime op: Bitwise) Allocator.Error!Int {
    if (a == .small and b == .small) {
        // The result of a bit operation on two i64 values is an i64 (the sign bit is the operation on the sign bits).
        return .{ .small = switch (op) {
            .bit_and => a.small & b.small,
            .bit_or => a.small | b.small,
            .bit_xor => a.small ^ b.small,
        } };
    }
    var sa: Scratch = undefined;
    var sb: Scratch = undefined;
    const x = view(a, &sa);
    const y = view(b, &sb);
    var r = zero(try arena.alloc(Limb, @max(x.limbs.len, y.limbs.len) + 1));
    switch (op) {
        .bit_and => r.bitAnd(x, y),
        .bit_or => r.bitOr(x, y),
        .bit_xor => r.bitXor(x, y),
    }
    return normalize(r.toConst());
}
