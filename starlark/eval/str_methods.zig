//! The methods of strings (`"abc".upper()`), as starlark-rust's `values/types/string/methods.rs` has them (the commit
//! starlark/conformance/data/PINS.tsv pins): every parameter is positional only, as upstream's `require = pos` has it, and an index is a
//! character (code point) index, not a byte index (`starlark_syntax/src/fast_string.rs`, `convert_str_indices`).
//!
//! The Unicode behind the case and class methods is the tables below, not the full Unicode database: simple case mappings of the Latin
//! (to Latin Extended-B and Latin Extended Additional), Greek, Cyrillic and Armenian letters, the fullwidth Latin letters and the
//! digraphs with a titlecase form, the German sharp s (`ß` becomes `SS`), the dotted capital I, the final sigma of `lower`, and the
//! letters and numbers of the scripts the range tables list. Whitespace is Rust's `char::is_whitespace`.

const std = @import("std");
const Allocator = std.mem.Allocator;
const syntax = @import("starlark_syntax");
const value = @import("value.zig");
const Value = value.Value;
const Args = value.Args;
const int = @import("int.zig");
const interp = @import("interp.zig");
const ops = @import("ops.zig");
const args_ = @import("args.zig");
const methods = @import("methods.zig");
const Eval = interp.Eval;
const Error = interp.Error;
const Method = methods.Method;
const method = methods.method;
const Param = args_.Param;
const format = @import("format.zig");

/// The methods, sorted by name.
pub const table = [_]Method{
    mapper("capitalize", capitalizeText),
    method("codepoints", strCodepoints),
    method("count", strCount),
    method("elems", strElems),
    affix("endswith", true),
    finder("find", false, false),
    method("format", strFormat),
    finder("index", false, true),
    predicate("isalnum", isAlnum),
    predicate("isalpha", isAlpha),
    predicate("isdigit", isDigit),
    predicate("islower", isLower),
    predicate("isspace", isSpace),
    predicate("istitle", isTitle),
    predicate("isupper", isUpper),
    method("join", strJoin),
    mapper("lower", lowerText),
    stripper("lstrip", true, false),
    method("partition", strPartition),
    remover("removeprefix", false),
    remover("removesuffix", true),
    method("replace", strReplace),
    finder("rfind", true, false),
    finder("rindex", true, true),
    method("rpartition", strRpartition),
    splitter("rsplit", true),
    stripper("rstrip", false, true),
    splitter("split", false),
    method("splitlines", strSplitlines),
    affix("startswith", false),
    stripper("strip", true, true),
    mapper("title", titleText),
    mapper("upper", upperText),
};

// ---------------------------------------------------------------------------------------------------------------------------------
// Characters.

/// A character: its code point and the bytes it takes.
const Char = struct { cp: u21, len: usize };

/// The character that starts at byte `i` of `s` (a byte that starts no character is one of its own).
fn charAt(s: []const u8, i: usize) Char {
    const n = syntax.token.charLen(s[i..]);
    const c = s[i .. i + n];
    if (n == 1) return .{ .cp = c[0], .len = 1 };
    var cp: u21 = c[0] & (@as(u8, 0x7f) >> @intCast(n));
    for (c[1..]) |b| cp = (cp << 6) | (b & 0x3f);
    return .{ .cp = cp, .len = n };
}

/// The start of the character that ends at byte `end` of `s`.
fn charBefore(s: []const u8, end: usize) usize {
    var i = end - 1;
    while (i > 0 and s[i] & 0xc0 == 0x80) i -= 1;
    return i;
}

/// The code points of a string, in order.
const Chars = struct {
    s: []const u8,
    i: usize = 0,

    fn next(it: *Chars) ?u21 {
        if (it.i == it.s.len) return null;
        const c = charAt(it.s, it.i);
        it.i += c.len;
        return c.cp;
    }
};

/// `cp` written to `out` as UTF-8.
fn appendChar(a: Allocator, out: *std.ArrayList(u8), cp: u21) Allocator.Error!void {
    var buf: [4]u8 = undefined;
    var n: usize = 1;
    if (cp < 0x80) {
        buf[0] = @intCast(cp);
    } else if (cp < 0x800) {
        n = 2;
        buf[0] = 0xc0 | @as(u8, @intCast(cp >> 6));
        buf[1] = 0x80 | @as(u8, @intCast(cp & 0x3f));
    } else if (cp < 0x10000) {
        n = 3;
        buf[0] = 0xe0 | @as(u8, @intCast(cp >> 12));
        buf[1] = 0x80 | @as(u8, @intCast((cp >> 6) & 0x3f));
        buf[2] = 0x80 | @as(u8, @intCast(cp & 0x3f));
    } else {
        n = 4;
        buf[0] = 0xf0 | @as(u8, @intCast(cp >> 18));
        buf[1] = 0x80 | @as(u8, @intCast((cp >> 12) & 0x3f));
        buf[2] = 0x80 | @as(u8, @intCast((cp >> 6) & 0x3f));
        buf[3] = 0x80 | @as(u8, @intCast(cp & 0x3f));
    }
    try out.appendSlice(a, buf[0..n]);
}

/// A range of upper-case letters and the lower-case letters they map to: every `stride`th code point of `lo` to `hi` is upper case, and
/// its lower case is `delta` more.
const CaseRule = struct { lo: u21, hi: u21, delta: i32, stride: u21 };

const case_rules = [_]CaseRule{
    .{ .lo = 0x41, .hi = 0x5a, .delta = 32, .stride = 1 },
    .{ .lo = 0xc0, .hi = 0xd6, .delta = 32, .stride = 1 },
    .{ .lo = 0xd8, .hi = 0xde, .delta = 32, .stride = 1 },
    .{ .lo = 0x100, .hi = 0x12f, .delta = 1, .stride = 2 },
    .{ .lo = 0x132, .hi = 0x137, .delta = 1, .stride = 2 },
    .{ .lo = 0x139, .hi = 0x148, .delta = 1, .stride = 2 },
    .{ .lo = 0x14a, .hi = 0x177, .delta = 1, .stride = 2 },
    .{ .lo = 0x178, .hi = 0x178, .delta = -121, .stride = 1 },
    .{ .lo = 0x179, .hi = 0x17e, .delta = 1, .stride = 2 },
    .{ .lo = 0x1c4, .hi = 0x1c4, .delta = 2, .stride = 1 },
    .{ .lo = 0x1c7, .hi = 0x1c7, .delta = 2, .stride = 1 },
    .{ .lo = 0x1ca, .hi = 0x1ca, .delta = 2, .stride = 1 },
    .{ .lo = 0x1cd, .hi = 0x1dc, .delta = 1, .stride = 2 },
    .{ .lo = 0x1de, .hi = 0x1ef, .delta = 1, .stride = 2 },
    .{ .lo = 0x1f1, .hi = 0x1f1, .delta = 2, .stride = 1 },
    .{ .lo = 0x1f8, .hi = 0x21f, .delta = 1, .stride = 2 },
    .{ .lo = 0x222, .hi = 0x233, .delta = 1, .stride = 2 },
    .{ .lo = 0x386, .hi = 0x386, .delta = 38, .stride = 1 },
    .{ .lo = 0x388, .hi = 0x38a, .delta = 37, .stride = 1 },
    .{ .lo = 0x38c, .hi = 0x38c, .delta = 64, .stride = 1 },
    .{ .lo = 0x38e, .hi = 0x38f, .delta = 63, .stride = 1 },
    .{ .lo = 0x391, .hi = 0x3a1, .delta = 32, .stride = 1 },
    .{ .lo = 0x3a3, .hi = 0x3ab, .delta = 32, .stride = 1 },
    .{ .lo = 0x400, .hi = 0x40f, .delta = 80, .stride = 1 },
    .{ .lo = 0x410, .hi = 0x42f, .delta = 32, .stride = 1 },
    .{ .lo = 0x460, .hi = 0x481, .delta = 1, .stride = 2 },
    .{ .lo = 0x48a, .hi = 0x4bf, .delta = 1, .stride = 2 },
    .{ .lo = 0x4d0, .hi = 0x52f, .delta = 1, .stride = 2 },
    .{ .lo = 0x531, .hi = 0x556, .delta = 48, .stride = 1 },
    .{ .lo = 0x1e00, .hi = 0x1e95, .delta = 1, .stride = 2 },
    .{ .lo = 0x1ea0, .hi = 0x1eff, .delta = 1, .stride = 2 },
    .{ .lo = 0xff21, .hi = 0xff3a, .delta = 32, .stride = 1 },
};

/// The digraphs written with an upper case first letter and a lower case second (`ǅ`): neither upper nor lower case, cased.
const titlecase = [_]u21{ 0x1c5, 0x1c8, 0x1cb, 0x1f2 };

/// The lower-case letters whose upper case is not the one the rules give: the micro sign, the dotless i, the long s and the final sigma.
const upper_exceptions = [_][2]u21{ .{ 0xb5, 0x39c }, .{ 0x131, 0x49 }, .{ 0x17f, 0x53 }, .{ 0x3c2, 0x3a3 } };

/// The lower-case letters with no simple upper case: the sharp s, the ordinal indicators and the Kra.
const lone_lower = [_]u21{ 0xaa, 0xba, 0xdf, 0x138 };

fn contains(set: []const u21, cp: u21) bool {
    return std.mem.indexOfScalar(u21, set, cp) != null;
}

fn inRanges(cp: u21, ranges: []const [2]u21) bool {
    for (ranges) |r| if (cp >= r[0] and cp <= r[1]) return true;
    return false;
}

fn rangeUpper(r: CaseRule, cp: i32) bool {
    return cp >= r.lo and cp <= r.hi and @rem(cp - r.lo, @as(i32, r.stride)) == 0;
}

fn lowerOf(cp: u21) u21 {
    for (case_rules) |r| if (rangeUpper(r, cp)) return @intCast(@as(i32, cp) + r.delta);
    if (contains(&titlecase, cp)) return cp + 1;
    return cp;
}

fn upperOf(cp: u21) u21 {
    for (upper_exceptions) |e| if (cp == e[0]) return e[1];
    for (case_rules) |r| {
        const u = @as(i32, cp) - r.delta;
        if (rangeUpper(r, u)) return @intCast(u);
    }
    if (contains(&titlecase, cp)) return cp - 1;
    return cp;
}

fn isTitleChar(cp: u21) bool {
    return contains(&titlecase, cp);
}

/// Rust's `char::is_lowercase`.
fn isLowerChar(cp: u21) bool {
    return (upperOf(cp) != cp and !isTitleChar(cp)) or contains(&lone_lower, cp);
}

/// Rust's `char::is_uppercase` (the dotted capital I is upper case with no simple lower case).
fn isUpperChar(cp: u21) bool {
    return (lowerOf(cp) != cp and !isTitleChar(cp)) or cp == 0x130;
}

/// A letter with a case: upper, lower or titlecase (upstream's `is_cased`).
fn isCased(cp: u21) bool {
    return isLowerChar(cp) or isUpperChar(cp) or isTitleChar(cp);
}

/// Rust's `char::is_whitespace`.
fn isWhitespace(cp: u21) bool {
    return inRanges(cp, &.{
        .{ 0x9, 0xd },       .{ 0x20, 0x20 },     .{ 0x85, 0x85 },     .{ 0xa0, 0xa0 },     .{ 0x1680, 0x1680 },
        .{ 0x2000, 0x200a }, .{ 0x2028, 0x2029 }, .{ 0x202f, 0x202f }, .{ 0x205f, 0x205f }, .{ 0x3000, 0x3000 },
    });
}

/// The letters with no case, by script.
const letter_ranges = [_][2]u21{
    .{ 0xc0, 0xd6 },     .{ 0xd8, 0xf6 },     .{ 0xf8, 0x2c1 },      .{ 0x370, 0x373 },   .{ 0x376, 0x377 },   .{ 0x37b, 0x37d },
    .{ 0x388, 0x3f5 },   .{ 0x3f7, 0x481 },   .{ 0x48a, 0x52f },     .{ 0x561, 0x587 },   .{ 0x5d0, 0x5ea },   .{ 0x620, 0x64a },
    .{ 0x671, 0x6d3 },   .{ 0x904, 0x939 },   .{ 0xe01, 0xe30 },     .{ 0x10a0, 0x10ff }, .{ 0x1100, 0x11ff }, .{ 0x1e00, 0x1eff },
    .{ 0x3041, 0x3096 }, .{ 0x30a1, 0x30fa }, .{ 0x3105, 0x312f },   .{ 0x3400, 0x4dbf }, .{ 0x4e00, 0x9fff }, .{ 0xac00, 0xd7a3 },
    .{ 0xf900, 0xfaff }, .{ 0xff66, 0xffdc }, .{ 0x20000, 0x3fffd },
};

/// Rust's `char::is_numeric`, for the digits, superscripts, fractions and numerals the table lists.
const number_ranges = [_][2]u21{
    .{ 0x30, 0x39 },     .{ 0xb2, 0xb3 },     .{ 0xb9, 0xb9 },     .{ 0xbc, 0xbe },     .{ 0x660, 0x669 },   .{ 0x6f0, 0x6f9 },
    .{ 0x966, 0x96f },   .{ 0x2070, 0x2070 }, .{ 0x2074, 0x2079 }, .{ 0x2080, 0x2089 }, .{ 0x2150, 0x2189 }, .{ 0x2460, 0x249b },
    .{ 0x3007, 0x3007 }, .{ 0x3021, 0x3029 }, .{ 0xff10, 0xff19 },
};

/// Rust's `char::is_alphabetic`.
fn isLetter(cp: u21) bool {
    return isCased(cp) or inRanges(cp, &letter_ranges);
}

fn isNumber(cp: u21) bool {
    return inRanges(cp, &number_ranges);
}

/// `cp` in upper case (`upper`) or lower case written to `out`.
fn appendCase(a: Allocator, out: *std.ArrayList(u8), cp: u21, upper: bool) Allocator.Error!void {
    if (upper) {
        if (cp == 0xdf) return out.appendSlice(a, "SS");
        return appendChar(a, out, upperOf(cp));
    }
    if (cp == 0x130) return out.appendSlice(a, "i\u{307}");
    return appendChar(a, out, lowerOf(cp));
}

// ---------------------------------------------------------------------------------------------------------------------------------
// Methods without parameters: the case maps and the predicates.

/// A method with no parameter that maps the string to a string.
fn mapper(comptime name: []const u8, comptime f: fn (*Eval, []const u8) Error![]const u8) Method {
    return method(name, struct {
        fn call(ev: *Eval, self: ?Value, args: Args) Error!Value {
            try args.count(ev, name, 0, 0);
            return .{ .string = try f(ev, self.?.string) };
        }
    }.call);
}

/// A method with no parameter that tells whether the string is of a kind.
fn predicate(comptime name: []const u8, comptime f: fn ([]const u8) bool) Method {
    return method(name, struct {
        fn call(ev: *Eval, self: ?Value, args: Args) Error!Value {
            try args.count(ev, name, 0, 0);
            return if (f(self.?.string)) Value.true else Value.false;
        }
    }.call);
}

/// `str.upper()`: every character in upper case.
fn upperText(ev: *Eval, s: []const u8) Error![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var it: Chars = .{ .s = s };
    while (it.next()) |cp| try appendCase(ev.arena, &out, cp, true);
    return out.items;
}

/// `str.lower()`: every character in lower case; a capital sigma that ends a word (after a cased letter, before none) is the final sigma.
fn lowerText(ev: *Eval, s: []const u8) Error![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var it: Chars = .{ .s = s };
    var after_cased = false;
    while (it.next()) |cp| {
        // The final sigma is lower case already.
        const final_sigma = cp == 0x3a3 and after_cased and !(it.i < s.len and isCased(charAt(s, it.i).cp));
        try appendCase(ev.arena, &out, if (final_sigma) 0x3c2 else cp, false);
        after_cased = isCased(cp);
    }
    return out.items;
}

/// `str.capitalize()`: the first character in upper case, the others in lower case.
fn capitalizeText(ev: *Eval, s: []const u8) Error![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var it: Chars = .{ .s = s };
    var first = true;
    while (it.next()) |cp| {
        try appendCase(ev.arena, &out, cp, first);
        first = false;
    }
    return out.items;
}

/// `str.title()`: a cased letter that follows an uncased character in upper case, every other in lower case.
fn titleText(ev: *Eval, s: []const u8) Error![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var it: Chars = .{ .s = s };
    var after_cased = false;
    while (it.next()) |cp| {
        try appendCase(ev.arena, &out, cp, !after_cased);
        after_cased = isCased(cp);
    }
    return out.items;
}

/// Whether `s` is not empty and every character is `is`.
fn allChars(s: []const u8, comptime is: fn (u21) bool) bool {
    if (s.len == 0) return false;
    var it: Chars = .{ .s = s };
    while (it.next()) |cp| if (!is(cp)) return false;
    return true;
}

fn isAlnum(s: []const u8) bool {
    return allChars(s, struct {
        fn is(cp: u21) bool {
            return isLetter(cp) or isNumber(cp);
        }
    }.is);
}

fn isAlpha(s: []const u8) bool {
    return allChars(s, isLetter);
}

/// `isdigit` is upstream's `is_numeric` test: any number, not only the decimal digits.
fn isDigit(s: []const u8) bool {
    return allChars(s, isNumber);
}

fn isSpace(s: []const u8) bool {
    return allChars(s, isWhitespace);
}

/// Whether `s` has a character with the case `is` and none with the other case.
fn hasCase(s: []const u8, comptime is: fn (u21) bool) bool {
    var found = false;
    var it: Chars = .{ .s = s };
    while (it.next()) |cp| {
        if (is(cp)) found = true else if (isCased(cp)) return false;
    }
    return found;
}

fn isLower(s: []const u8) bool {
    return hasCase(s, isLowerChar);
}

fn isUpper(s: []const u8) bool {
    return hasCase(s, isUpperChar);
}

/// Whether every word starts with an upper case letter and goes on with lower case letters, and there is a cased letter.
fn isTitle(s: []const u8) bool {
    var after_cased = false;
    var found = false;
    var it: Chars = .{ .s = s };
    while (it.next()) |cp| {
        if (!isCased(cp)) {
            after_cased = false;
            continue;
        }
        if (isLowerChar(cp) != after_cased) return false;
        found = true;
        after_cased = true;
    }
    return found;
}

/// `str.elems()`: the string's characters, each a string of one.
fn strElems(ev: *Eval, self: ?Value, args: Args) Error!Value {
    try args.count(ev, "elems", 0, 0);
    const s = self.?.string;
    const out = try ev.arena.alloc(Value, syntax.token.charCount(s));
    var at: usize = 0;
    for (out) |*o| {
        const n = charAt(s, at).len;
        o.* = .{ .string = s[at .. at + n] };
        at += n;
    }
    return .{ .tuple = out };
}

/// `str.codepoints()`: the string's code points, as ints.
fn strCodepoints(ev: *Eval, self: ?Value, args: Args) Error!Value {
    try args.count(ev, "codepoints", 0, 0);
    const s = self.?.string;
    const out = try ev.arena.alloc(Value, syntax.token.charCount(s));
    var it: Chars = .{ .s = s };
    for (out) |*o| o.* = Value.of(it.next().?);
    return .{ .tuple = out };
}

/// `str.format(*args, **kwargs)`: the fields of the string filled from the arguments (format.zig, `formatNamed`).
fn strFormat(ev: *Eval, self: ?Value, args: Args) Error!Value {
    return .{ .string = try format.formatNamed(ev, self.?.string, args.positional, args.named) };
}

// ---------------------------------------------------------------------------------------------------------------------------------
// Arguments.

fn opt(comptime name: []const u8) Param {
    return .{ .name = name, .positional_only = true };
}

fn req(comptime name: []const u8) Param {
    return .{ .name = name, .positional_only = true, .required = true };
}

/// The string `v` of the parameter `param` of `func`.
fn stringArg(ev: *Eval, func: []const u8, param: []const u8, v: Value) Error![]const u8 {
    if (v != .string) return args_.wrongType(ev, func, param, v, "string");
    return v.string;
}

/// An argument that is an int or `None` (null for both) or not given.
fn optionalInt(ev: *Eval, func: []const u8, param: []const u8, v: ?Value) Error!?i64 {
    const x = v orelse return null;
    if (x == .none) return null;
    return try args_.int32(ev, func, param, x, "int");
}

/// An argument that is a string or `None` (null for both) or not given.
fn optionalString(ev: *Eval, func: []const u8, param: []const u8, v: ?Value) Error!?[]const u8 {
    const x = v orelse return null;
    if (x == .none) return null;
    return try stringArg(ev, func, param, x);
}

// ---------------------------------------------------------------------------------------------------------------------------------
// Character ranges: `start` and `end`.

/// The part of a string that `start` and `end` select, and the character index it starts at.
const Hay = struct { start: usize, text: []const u8 };

/// The byte offset of character `n` of `s`: `full` is false when `s` has fewer characters, and the offset its end.
const Offset = struct { off: usize, full: bool };

fn offsetOf(s: []const u8, n: usize) Offset {
    var i: usize = 0;
    var k: usize = 0;
    while (k < n) : (k += 1) {
        if (i == s.len) return .{ .off = s.len, .full = false };
        i += syntax.token.charLen(s[i..]);
    }
    return .{ .off = i, .full = true };
}

/// A bound of `convert_str_indices`: `i` counted from the end when negative, kept within the `n` characters.
fn bound(i: ?i64, default: usize, n: usize) usize {
    const x = i orelse return default;
    if (x < 0) return n -| @as(usize, @intCast(-x));
    return @min(@as(usize, @intCast(x)), n);
}

/// `s[start:end]` as the search methods take their range (upstream `convert_str_indices`): null when the range is empty by having its
/// start past its end or past the string, with no clamping, so that even the empty needle does not match in it.
fn indices(s: []const u8, start: ?i64, end: ?i64) ?Hay {
    const from = start orelse 0;
    if (from >= 0 and (end orelse 0) >= 0) {
        if (end) |e| if (from > e) return null;
        const at = offsetOf(s, @intCast(from));
        if (!at.full) return null;
        const rest = s[at.off..];
        const stop = if (end) |e| offsetOf(rest, @intCast(e - from)).off else rest.len;
        return .{ .start = @intCast(from), .text = rest[0..stop] };
    }
    const n = syntax.token.charCount(s);
    const lo = bound(start, 0, n);
    const hi = bound(end, n, n);
    if (lo > hi) return null;
    const a = offsetOf(s, lo).off;
    return .{ .start = lo, .text = s[a .. a + offsetOf(s[a..], hi - lo).off] };
}

/// The arguments of `count`, `find` and their kin: the needle and the range.
const Search = struct { needle: []const u8, start: ?i64, end: ?i64 };

const search_params = [_]Param{ req("needle"), opt("start"), opt("end") };

fn searchArgs(ev: *Eval, func: []const u8, args: Args) Error!Search {
    var out: [3]?Value = undefined;
    try args_.bind(ev, func, args, &search_params, &out);
    return .{
        .needle = try stringArg(ev, func, "needle", out[0].?),
        .start = try optionalInt(ev, func, "start", out[1]),
        .end = try optionalInt(ev, func, "end", out[2]),
    };
}

/// `str.count(needle, start=None, end=None)`: how many times `needle` occurs in the range without overlapping (the empty needle: once at
/// each character boundary).
fn strCount(ev: *Eval, self: ?Value, args: Args) Error!Value {
    const q = try searchArgs(ev, "count", args);
    const h = indices(self.?.string, q.start, q.end) orelse return Value.of(0);
    if (q.needle.len == 0) return Value.of(@intCast(syntax.token.charCount(h.text) + 1));
    return Value.of(@intCast(std.mem.count(u8, h.text, q.needle)));
}

/// `find`, `index`, `rfind` and `rindex`: the character index of the first (`last` false) or last occurrence of the needle in the range,
/// else -1 or, when `must`, the error `Substring '<needle>' not found in '<string>'`.
fn finder(comptime name: []const u8, comptime last: bool, comptime must: bool) Method {
    return method(name, struct {
        fn call(ev: *Eval, self: ?Value, args: Args) Error!Value {
            const s = self.?.string;
            const q = try searchArgs(ev, name, args);
            if (indices(s, q.start, q.end)) |h| {
                const at = if (last) std.mem.lastIndexOf(u8, h.text, q.needle) else std.mem.indexOf(u8, h.text, q.needle);
                if (at) |i| return Value.of(@intCast(h.start + syntax.token.charCount(h.text[0..i])));
            }
            if (must) return ev.fail("Substring '{}' not found in '{}'", &.{ .{ .s = q.needle }, .{ .s = s } });
            return Value.of(-1);
        }
    }.call);
}

/// `startswith` and `endswith`: whether the range has the string, or one of the tuple of strings, at its start or end.
fn affix(comptime name: []const u8, comptime suffix: bool) Method {
    return method(name, struct {
        fn call(ev: *Eval, self: ?Value, args: Args) Error!Value {
            const param = if (suffix) "suffix" else "prefix";
            var out: [3]?Value = undefined;
            try args_.bind(ev, name, args, &.{ req(param), opt("start"), opt("end") }, &out);
            const given = out[0].?;
            const single = [_]Value{given};
            const wanted: []const Value = if (given == .tuple) given.tuple else &single;
            for (wanted) |w| if (w != .string) return args_.wrongType(ev, name, param, given, "string or tuple of string");
            const start = try optionalInt(ev, name, "start", out[1]);
            const end = try optionalInt(ev, name, "end", out[2]);
            const h = indices(self.?.string, start, end) orelse return Value.false;
            for (wanted) |w| {
                if (if (suffix) std.mem.endsWith(u8, h.text, w.string) else std.mem.startsWith(u8, h.text, w.string)) return Value.true;
            }
            return Value.false;
        }
    }.call);
}

// ---------------------------------------------------------------------------------------------------------------------------------
// Joining, replacing, partitioning and splitting.

/// `str.join(to_join)`: the strings of the iterable with this string between them.
fn strJoin(ev: *Eval, self: ?Value, args: Args) Error!Value {
    var out: [1]?Value = undefined;
    try args_.bind(ev, "join", args, &.{req("to_join")}, &out);
    const xs = try ops.items(ev, out[0].?, "join");
    var buf: std.ArrayList(u8) = .empty;
    for (xs, 0..) |x, i| {
        if (i != 0) try buf.appendSlice(ev.arena, self.?.string);
        try buf.appendSlice(ev.arena, try stringArg(ev, "join", "to_join", x));
    }
    return .{ .string = buf.items };
}

/// `str.replace(old, new, count=-1)`: the string with the first `count` occurrences of `old` (all, when `count` is negative) replaced; the
/// empty `old` matches at each character boundary.
fn strReplace(ev: *Eval, self: ?Value, args: Args) Error!Value {
    var out: [3]?Value = undefined;
    try args_.bind(ev, "replace", args, &.{ req("old"), req("new"), opt("count") }, &out);
    const s = self.?.string;
    const old = try stringArg(ev, "replace", "old", out[0].?);
    const new = try stringArg(ev, "replace", "new", out[1].?);
    const limit: i64 = if (out[2]) |c| try args_.int32(ev, "replace", "count", c, "int") else -1;
    var buf: std.ArrayList(u8) = .empty;
    var from: usize = 0;
    var copied: usize = 0;
    var n: i64 = 0;
    while (limit < 0 or n < limit) : (n += 1) {
        const at = if (old.len == 0)
            (if (from <= s.len) from else break)
        else
            std.mem.indexOfPos(u8, s, from, old) orelse break;
        try buf.appendSlice(ev.arena, s[copied..at]);
        try buf.appendSlice(ev.arena, new);
        copied = at + old.len;
        from = if (old.len != 0) copied else at + (if (at < s.len) charAt(s, at).len else 1);
    }
    try buf.appendSlice(ev.arena, s[copied..]);
    return .{ .string = buf.items };
}

fn triple(ev: *Eval, a: []const u8, b: []const u8, c: []const u8) Error!Value {
    const t = try ev.arena.alloc(Value, 3);
    t[0] = .{ .string = a };
    t[1] = .{ .string = b };
    t[2] = .{ .string = c };
    return .{ .tuple = t };
}

/// The separator of `partition` and `rpartition`.
fn separator(ev: *Eval, func: []const u8, args: Args) Error![]const u8 {
    var out: [1]?Value = undefined;
    try args_.bind(ev, func, args, &.{req("needle")}, &out);
    const needle = try stringArg(ev, func, "needle", out[0].?);
    if (needle.len == 0) return ev.fail("Empty separator cannot be used for partitioning", &.{});
    return needle;
}

/// `str.partition(needle)`: the text before the first `needle`, the needle and the text after it, or the string and two empty strings.
fn strPartition(ev: *Eval, self: ?Value, args: Args) Error!Value {
    const needle = try separator(ev, "partition", args);
    const s = self.?.string;
    const at = std.mem.indexOf(u8, s, needle) orelse return triple(ev, s, "", "");
    return triple(ev, s[0..at], needle, s[at + needle.len ..]);
}

/// `str.rpartition(needle)`: as `partition` at the last `needle`, or two empty strings and the string.
fn strRpartition(ev: *Eval, self: ?Value, args: Args) Error!Value {
    const needle = try separator(ev, "rpartition", args);
    const s = self.?.string;
    const at = std.mem.lastIndexOf(u8, s, needle) orelse return triple(ev, "", "", s);
    return triple(ev, s[0..at], needle, s[at + needle.len ..]);
}

/// `removeprefix(prefix)` and `removesuffix(suffix)`: the string without that prefix or suffix, which an empty one leaves as it is.
fn remover(comptime name: []const u8, comptime suffix: bool) Method {
    return method(name, struct {
        fn call(ev: *Eval, self: ?Value, args: Args) Error!Value {
            const param = if (suffix) "suffix" else "prefix";
            var out: [1]?Value = undefined;
            try args_.bind(ev, name, args, &.{req(param)}, &out);
            const s = self.?.string;
            const affix_text = try stringArg(ev, name, param, out[0].?);
            if (affix_text.len == 0) return .{ .string = s };
            if (suffix) {
                return .{ .string = if (std.mem.endsWith(u8, s, affix_text)) s[0 .. s.len - affix_text.len] else s };
            }
            return .{ .string = if (std.mem.startsWith(u8, s, affix_text)) s[affix_text.len..] else s };
        }
    }.call);
}

/// `split` and `rsplit(sep=None, maxsplit=None)`: the pieces between the separators, at most `maxsplit` splits (counted from the right for
/// `rsplit`; any number when negative or None); with no separator, the runs of non-whitespace.
fn splitter(comptime name: []const u8, comptime right: bool) Method {
    return method(name, struct {
        fn call(ev: *Eval, self: ?Value, args: Args) Error!Value {
            var out: [2]?Value = undefined;
            try args_.bind(ev, name, args, &.{ opt("sep"), opt("maxsplit") }, &out);
            const sep = try optionalString(ev, name, "sep", out[0]);
            const max = try optionalInt(ev, name, "maxsplit", out[1]);
            // The most pieces: `maxsplit` splits make one more piece.
            const pieces: usize = if (max) |m| (if (m < 0) std.math.maxInt(usize) else @as(usize, @intCast(m)) + 1) else std.math.maxInt(usize);
            if (sep) |p| if (p.len == 0) return ev.fail("Empty separator cannot be used for splitting", &.{});
            const l = try ops.newList(ev, 0);
            const s = self.?.string;
            if (sep) |p| {
                if (right) try splitFromRight(ev, l, s, p, pieces) else try splitFromLeft(ev, l, s, p, pieces);
            } else {
                if (right) try spaceFromRight(ev, l, s, pieces) else try spaceFromLeft(ev, l, s, pieces);
            }
            return .{ .list = l };
        }
    }.call);
}

fn push(ev: *Eval, l: *value.List, piece: []const u8) Error!void {
    try l.items.append(ev.arena, .{ .string = piece });
}

/// The pieces of `s` between the occurrences of `sep` (Rust's `splitn`), at most `limit`.
fn splitFromLeft(ev: *Eval, l: *value.List, s: []const u8, sep: []const u8, limit: usize) Error!void {
    var from: usize = 0;
    var pieces: usize = 1;
    while (pieces < limit) : (pieces += 1) {
        const at = std.mem.indexOfPos(u8, s, from, sep) orelse break;
        try push(ev, l, s[from..at]);
        from = at + sep.len;
    }
    try push(ev, l, s[from..]);
}

/// The pieces of `s` between the occurrences of `sep` found from the right (Rust's `rsplitn`, reversed), at most `limit`.
fn splitFromRight(ev: *Eval, l: *value.List, s: []const u8, sep: []const u8, limit: usize) Error!void {
    var end = s.len;
    var pieces: usize = 1;
    while (pieces < limit) : (pieces += 1) {
        const at = std.mem.lastIndexOf(u8, s[0..end], sep) orelse break;
        try push(ev, l, s[at + sep.len .. end]);
        end = at;
    }
    try push(ev, l, s[0..end]);
    std.mem.reverse(Value, l.items.items);
}

/// The runs of non-whitespace of `s`, at most `limit` of them; the last one is the rest of the string once `limit - 1` are cut (upstream's
/// `splitn_whitespace`).
fn spaceFromLeft(ev: *Eval, l: *value.List, s: []const u8, limit: usize) Error!void {
    var cut: usize = 1;
    var run: ?usize = null;
    var i: usize = 0;
    while (i < s.len) {
        const c = charAt(s, i);
        if (cut >= limit and run != null) {
            // The rest belongs to the last piece.
        } else if (isWhitespace(c.cp)) {
            if (run) |r| {
                try push(ev, l, s[r..i]);
                run = null;
                cut += 1;
            }
        } else if (run == null) {
            run = i;
        }
        i += c.len;
    }
    if (run) |r| try push(ev, l, s[r..]);
}

/// As `spaceFromLeft` from the right (upstream's `rsplitn_whitespace`).
fn spaceFromRight(ev: *Eval, l: *value.List, s: []const u8, limit: usize) Error!void {
    var cut: usize = 1;
    var run: ?usize = null;
    var i = s.len;
    while (i > 0) {
        const at = charBefore(s, i);
        const c = charAt(s[0..i], at);
        if (cut >= limit and run != null) {
            // The rest belongs to the last piece.
        } else if (isWhitespace(c.cp)) {
            if (run) |r| {
                try push(ev, l, s[i..r]);
                run = null;
                cut += 1;
            }
        } else if (run == null) {
            run = i;
        }
        i = at;
    }
    if (run) |r| try push(ev, l, s[0..r]);
    std.mem.reverse(Value, l.items.items);
}

/// `str.splitlines(keepends=False)`: the lines, split at `\n`, `\r\n` and `\r`, with their line ends when `keepends` is true. `keepends`
/// must be a bool, not any value with a truth (bool.star).
fn strSplitlines(ev: *Eval, self: ?Value, args: Args) Error!Value {
    var out: [1]?Value = undefined;
    try args_.bind(ev, "splitlines", args, &.{opt("keepends")}, &out);
    const keepends = if (out[0]) |k| (if (k == .bool) k.bool else return args_.wrongType(ev, "splitlines", "keepends", k, "bool")) else false;
    const s = self.?.string;
    const l = try ops.newList(ev, 0);
    var start: usize = 0;
    var i: usize = 0;
    while (i < s.len) {
        const c = s[i];
        if (c != '\n' and c != '\r') {
            i += 1;
            continue;
        }
        const end = i;
        i += if (c == '\r' and i + 1 < s.len and s[i + 1] == '\n') 2 else 1;
        try push(ev, l, s[start..if (keepends) i else end]);
        start = i;
    }
    if (start < s.len) try push(ev, l, s[start..]);
    return .{ .list = l };
}

/// `strip`, `lstrip` and `rstrip(chars=None)`: the string without the characters of `chars` (whitespace when not given) at its start
/// and, or, its end.
fn stripper(comptime name: []const u8, comptime left: bool, comptime right: bool) Method {
    return method(name, struct {
        fn call(ev: *Eval, self: ?Value, args: Args) Error!Value {
            var out: [1]?Value = undefined;
            try args_.bind(ev, name, args, &.{opt("chars")}, &out);
            const chars: ?[]const u8 = if (out[0]) |c| try stringArg(ev, name, "chars", c) else null;
            const s = self.?.string;
            var lo: usize = 0;
            var hi = s.len;
            if (left) {
                while (lo < hi) {
                    const c = charAt(s[0..hi], lo);
                    if (!stripped(chars, c.cp)) break;
                    lo += c.len;
                }
            }
            if (right) {
                while (hi > lo) {
                    const at = charBefore(s[0..hi], hi);
                    if (!stripped(chars, charAt(s[0..hi], at).cp)) break;
                    hi = at;
                }
            }
            return .{ .string = s[lo..hi] };
        }
    }.call);
}

/// Whether strip removes `cp`: it is whitespace, or one of `chars`.
fn stripped(chars: ?[]const u8, cp: u21) bool {
    const set = chars orelse return isWhitespace(cp);
    var it: Chars = .{ .s = set };
    while (it.next()) |c| if (c == cp) return true;
    return false;
}
