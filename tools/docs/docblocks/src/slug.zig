// SPDX-License-Identifier: Apache-2.0
//! The anchor GitHub gives a heading. Pure: no I/O.
//!
//! GitHub renders a heading and takes its text (`text`): the characters a reader sees, with the Markdown gone. Then it makes the slug
//! (`slug`) as github-slugger does: the text in lower case; every character dropped but letters, marks, decimal digits, letter numbers,
//! `_` (and the other connector punctuation), `-` and the space; each space then `-`. A heading whose slug an earlier heading of the page
//! already has gets `-1`, then `-2`, and so on (`Slugger`): the first number that gives a slug no heading has yet.
//!
//! The text of a heading, as cmark-gfm renders it:
//! - a code span gives its text (backticks gone, a line ending a space, one space off each end when both have one);
//! - a backslash escape gives the character it escapes;
//! - a link `[text](dest)` or `[text][label]` gives its text, and an image (`![alt](src)`) nothing (its alt is an attribute, not text);
//! - an autolink gives its URL; an HTML tag or comment nothing;
//! - a numeric character reference (`&#233;`, `&#xE9;`) gives its character; a named one (`&amp;`) nothing, as the characters these
//!   stand for in headings are punctuation the slug drops anyway (a named reference to a letter, `&eacute;`, is the one case read wrong);
//! - `*` and `~` stay in the text (the slug drops them); a run of `_` is emphasis where CommonMark's delimiter rules make it so (it opens
//!   when left-flanking and not after a letter or digit, closes when right-flanking and not before one, and pairs by the rule of 3),
//!   and the underscores that are not emphasis stay;
//! - the lines of a setext heading are joined by a line ending, which the slug drops.
//!
//! The case and the categories. Zig's standard library has no Unicode tables, so this file holds the part of them the pages need:
//! lower case for Latin (Basic, Latin-1, Extended-A and -B, Extended Additional), Greek (with the final sigma JavaScript gives), Cyrillic,
//! Armenian, Georgian and the full-width Latin letters, `İ` as `i` and U+0307 as JavaScript lowers it; and the punctuation and symbols of
//! Latin-1, the Greek, Armenian, Hebrew, Arabic, Devanagari and Thai punctuation, the general punctuation, super- and subscripts,
//! currency, letterlike and number forms, arrows to miscellaneous symbols, CJK punctuation, the full-width forms, the private use area,
//! the specials and the emoji planes. A character outside these tables is kept and not lowered: a capital of another script (Cherokee,
//! Deseret, Greek Extended) would give an anchor GitHub does not, and is refused as a dead anchor, never accepted wrongly.

const std = @import("std");
const md = @import("inline.zig");
const Allocator = std.mem.Allocator;

/// A run of `_`: how many there are, how many are left once emphasis took its share, and what it can do.
const Delim = struct { n: usize, left: usize, open: bool, close: bool };

const Tok = union(enum) { lit: []const u8, under: Delim };

/// What a character next to a run of `_` is, for the flanking rules: the start and the end of the text count as white space.
const Class = enum { space, punct, other };

fn class(c: ?u8) Class {
    const b = c orelse return .space;
    if (md.isSpace(b)) return .space;
    return if (md.isPunct(b)) .punct else .other;
}

/// The run of `_` at `s[i..i+n]` as a delimiter, with CommonMark's flanking rules for `_`.
fn delim(s: []const u8, i: usize, n: usize) Delim {
    const before = class(if (i == 0) null else s[i - 1]);
    const after = class(if (i + n < s.len) s[i + n] else null);
    const left = after != .space and (after != .punct or before != .other);
    const right = before != .space and (before != .punct or after != .other);
    return .{
        .n = n,
        .left = n,
        .open = left and (!right or before == .punct),
        .close = right and (!left or after == .punct),
    };
}

/// The index of the `]` that closes the `[` at `s[i]` (escapes and code spans skipped, brackets nested), or null.
fn closeBracket(s: []const u8, i: usize, to: usize) ?usize {
    var depth: usize = 0;
    var k = i;
    while (k < to) {
        switch (s[k]) {
            '\\' => k += 2,
            '`' => k = @min(md.spanEnd(s, k), to),
            '[' => {
                depth += 1;
                k += 1;
            },
            ']' => {
                depth -= 1;
                if (depth == 0) return k;
                k += 1;
            },
            else => k += 1,
        }
    }
    return null;
}

/// What follows the `]` at `s[close]` when it makes a link: the index after it, or null when it does not (`(dest)` or `[label]`).
fn linkTail(s: []const u8, close: usize, to: usize) ?usize {
    const k = close + 1;
    if (k < to and s[k] == '(') {
        const d = md.destination(s[0..to], k + 1) orelse return null;
        return d.end;
    }
    if (k < to and s[k] == '[') {
        const end = std.mem.indexOfScalarPos(u8, s[0..to], k, ']') orelse return null;
        return end + 1;
    }
    return null;
}

/// The end of the HTML tag or comment at `s[i]` (a `<`), or null when none starts there.
fn htmlEnd(s: []const u8, i: usize, to: usize) ?usize {
    const rest = s[i + 1 .. to];
    if (std.mem.startsWith(u8, rest, "!--")) {
        const end = std.mem.indexOf(u8, rest, "-->") orelse return null;
        return i + 1 + end + 3;
    }
    const from: usize = if (rest.len > 0 and rest[0] == '/') 1 else 0;
    if (from == rest.len or !std.ascii.isAlphabetic(rest[from])) return null;
    const end = std.mem.indexOfScalar(u8, rest, '>') orelse return null;
    return i + 1 + end + 1;
}

/// The character reference at `s[i]` (a `&`): the bytes it gives and where it ends, or null when none starts there.
fn entity(arena: Allocator, s: []const u8, i: usize, to: usize) Allocator.Error!?struct { text: []const u8, end: usize } {
    const semi = std.mem.indexOfScalarPos(u8, s[0..to], i, ';') orelse return null;
    const body = s[i + 1 .. semi];
    if (body.len >= 2 and body[0] == '#') {
        const hex = body[1] == 'x' or body[1] == 'X';
        const digits = body[if (hex) 2 else 1..];
        if (digits.len == 0 or digits.len > 7) return null;
        const cp = std.fmt.parseInt(u21, digits, if (hex) 16 else 10) catch return null;
        var buf: [4]u8 = undefined;
        const n = std.unicode.utf8Encode(if (cp == 0) 0xFFFD else cp, &buf) catch return null;
        return .{ .text = try arena.dupe(u8, buf[0..n]), .end = semi + 1 };
    }
    if (body.len == 0 or body.len > 32) return null;
    for (body) |c| {
        if (!std.ascii.isAlphanumeric(c)) return null;
    }
    return .{ .text = "", .end = semi + 1 };
}

/// The tokens of `s[from..to]`: literal text, and runs of `_` that may be emphasis.
fn tokens(arena: Allocator, s: []const u8, from: usize, to: usize, out: *std.ArrayList(Tok)) Allocator.Error!void {
    var i = from;
    var lit = from;
    while (i < to) {
        const c = s[i];
        const special = switch (c) {
            '\\', '`', '<', '!', '[', '&', '_' => true,
            else => false,
        };
        if (!special) {
            i += 1;
            continue;
        }
        if (lit < i) try out.append(arena, .{ .lit = s[lit..i] });
        switch (c) {
            '\\' => {
                if (i + 1 < to and md.isPunct(s[i + 1])) {
                    try out.append(arena, .{ .lit = s[i + 1 .. i + 2] });
                    i += 2;
                } else {
                    try out.append(arena, .{ .lit = "\\" });
                    i += 1;
                }
            },
            '`' => {
                if (md.span(s[0..to], i)) |sp| {
                    try out.append(arena, .{ .lit = try md.spanText(arena, s[sp.from..sp.to]) });
                    i = sp.end;
                } else {
                    const n = md.run(s[0..to], i, '`');
                    try out.append(arena, .{ .lit = s[i .. i + n] });
                    i += n;
                }
            },
            '<' => {
                if (md.autolink(s[0..to], i)) |a| {
                    try out.append(arena, .{ .lit = a.url });
                    i = a.end;
                } else if (htmlEnd(s, i, to)) |end| {
                    i = end;
                } else {
                    try out.append(arena, .{ .lit = "<" });
                    i += 1;
                }
            },
            '!', '[' => {
                const open = if (c == '!') i + 1 else i;
                const close = if (open < to and s[open] == '[') closeBracket(s, open, to) else null;
                const end = if (close) |k| linkTail(s, k, to) else null;
                if (end) |e| {
                    if (c == '[') try tokens(arena, s, open + 1, close.?, out);
                    i = e;
                } else {
                    try out.append(arena, .{ .lit = s[i .. i + 1] });
                    i += 1;
                }
            },
            '&' => {
                if (try entity(arena, s, i, to)) |e| {
                    try out.append(arena, .{ .lit = e.text });
                    i = e.end;
                } else {
                    try out.append(arena, .{ .lit = "&" });
                    i += 1;
                }
            },
            else => {
                const n = md.run(s[0..to], i, '_');
                try out.append(arena, .{ .under = delim(s, i, n) });
                i += n;
            },
        }
        lit = i;
    }
    if (lit < to) try out.append(arena, .{ .lit = s[lit..to] });
}

/// CommonMark's process of emphasis, for `_` alone: each closer, in order, takes the nearest opener before it that the rule of 3 allows;
/// two underscores of each when both have two, else one; the runs between them can no longer pair.
fn emphasis(toks: []Tok) void {
    for (toks, 0..) |*ct, c| {
        if (ct.* != .under or !ct.under.close) continue;
        while (ct.under.left > 0) {
            var found: ?usize = null;
            var o = c;
            while (o > 0) {
                o -= 1;
                if (toks[o] != .under) continue;
                const od = toks[o].under;
                if (od.left == 0 or !od.open) continue;
                const both = od.close or ct.under.open;
                // The rule of 3; with the sum a multiple of 3, `od.n` is one exactly when `ct.under.n` is.
                if (both and (od.n + ct.under.n) % 3 == 0 and od.n % 3 != 0) continue;
                found = o;
                break;
            }
            const op = found orelse break;
            const use: usize = if (toks[op].under.left >= 2 and ct.under.left >= 2) 2 else 1;
            toks[op].under.left -= use;
            ct.under.left -= use;
            for (toks[op + 1 .. c]) |*between| {
                if (between.* == .under) {
                    between.under.open = false;
                    between.under.close = false;
                }
            }
        }
    }
}

/// The text GitHub renders for the heading whose Markdown is `heading`.
pub fn text(arena: Allocator, heading: []const u8) Allocator.Error![]const u8 {
    var toks: std.ArrayList(Tok) = .empty;
    try tokens(arena, heading, 0, heading.len, &toks);
    emphasis(toks.items);
    var out: std.ArrayList(u8) = .empty;
    for (toks.items) |tok| {
        switch (tok) {
            .lit => |l| try out.appendSlice(arena, l),
            .under => |u| try out.appendNTimes(arena, '_', u.left),
        }
    }
    return out.items;
}

/// A range of code points and what lower case does to it: adds `delta` to each, or (with `step` 2) to every other one from `lo`.
const Fold = struct { lo: u21, hi: u21, delta: i32, step: u2 = 1 };

const folds = [_]Fold{
    .{ .lo = 'A', .hi = 'Z', .delta = 32 },
    .{ .lo = 0xC0, .hi = 0xD6, .delta = 32 },
    .{ .lo = 0xD8, .hi = 0xDE, .delta = 32 },
    .{ .lo = 0x100, .hi = 0x12F, .delta = 1, .step = 2 },
    .{ .lo = 0x132, .hi = 0x137, .delta = 1, .step = 2 },
    .{ .lo = 0x139, .hi = 0x148, .delta = 1, .step = 2 },
    .{ .lo = 0x14A, .hi = 0x177, .delta = 1, .step = 2 },
    .{ .lo = 0x178, .hi = 0x178, .delta = 0xFF - 0x178 },
    .{ .lo = 0x179, .hi = 0x17E, .delta = 1, .step = 2 },
    .{ .lo = 0x1CD, .hi = 0x1DC, .delta = 1, .step = 2 },
    .{ .lo = 0x1DE, .hi = 0x1EF, .delta = 1, .step = 2 },
    .{ .lo = 0x1F8, .hi = 0x21F, .delta = 1, .step = 2 },
    .{ .lo = 0x222, .hi = 0x233, .delta = 1, .step = 2 },
    .{ .lo = 0x386, .hi = 0x386, .delta = 0x3AC - 0x386 },
    .{ .lo = 0x388, .hi = 0x38A, .delta = 37 },
    .{ .lo = 0x38C, .hi = 0x38C, .delta = 64 },
    .{ .lo = 0x38E, .hi = 0x38F, .delta = 63 },
    .{ .lo = 0x391, .hi = 0x3A1, .delta = 32 },
    .{ .lo = 0x3A4, .hi = 0x3AB, .delta = 32 },
    .{ .lo = 0x400, .hi = 0x40F, .delta = 80 },
    .{ .lo = 0x410, .hi = 0x42F, .delta = 32 },
    .{ .lo = 0x460, .hi = 0x481, .delta = 1, .step = 2 },
    .{ .lo = 0x48A, .hi = 0x4BF, .delta = 1, .step = 2 },
    .{ .lo = 0x4C0, .hi = 0x4C0, .delta = 15 },
    .{ .lo = 0x4C1, .hi = 0x4CE, .delta = 1, .step = 2 },
    .{ .lo = 0x4D0, .hi = 0x52F, .delta = 1, .step = 2 },
    .{ .lo = 0x531, .hi = 0x556, .delta = 48 },
    .{ .lo = 0x10A0, .hi = 0x10C5, .delta = 0x2D00 - 0x10A0 },
    .{ .lo = 0x1E00, .hi = 0x1E95, .delta = 1, .step = 2 },
    .{ .lo = 0x1E9E, .hi = 0x1E9E, .delta = 0xDF - 0x1E9E },
    .{ .lo = 0x1EA0, .hi = 0x1EFF, .delta = 1, .step = 2 },
    .{ .lo = 0xFF21, .hi = 0xFF3A, .delta = 32 },
};

/// `cp` in lower case, as far as `folds` holds it (Σ and İ are the caller's).
fn lower(cp: u21) u21 {
    for (folds) |f| {
        if (cp >= f.lo and cp <= f.hi and (cp - f.lo) % f.step == 0) return @intCast(@as(i32, cp) + f.delta);
    }
    return cp;
}

const Range = struct { lo: u21, hi: u21 };

/// The code points above ASCII that the slug drops: punctuation, symbols, separators, other numbers and format, private-use and special
/// characters, in the blocks named at the top of this file. Sorted, not overlapping.
const dropped = [_]Range{
    .{ .lo = 0x80, .hi = 0xA9 },
    .{ .lo = 0xAB, .hi = 0xB4 },
    .{ .lo = 0xB6, .hi = 0xB9 },
    .{ .lo = 0xBB, .hi = 0xBF },
    .{ .lo = 0xD7, .hi = 0xD7 },
    .{ .lo = 0xF7, .hi = 0xF7 },
    .{ .lo = 0x2C2, .hi = 0x2C5 },
    .{ .lo = 0x2D2, .hi = 0x2DF },
    .{ .lo = 0x2E5, .hi = 0x2EB },
    .{ .lo = 0x2ED, .hi = 0x2ED },
    .{ .lo = 0x2EF, .hi = 0x2FF },
    .{ .lo = 0x375, .hi = 0x375 },
    .{ .lo = 0x37E, .hi = 0x37E },
    .{ .lo = 0x384, .hi = 0x385 },
    .{ .lo = 0x387, .hi = 0x387 },
    .{ .lo = 0x3F6, .hi = 0x3F6 },
    .{ .lo = 0x482, .hi = 0x482 },
    .{ .lo = 0x55A, .hi = 0x55F },
    .{ .lo = 0x589, .hi = 0x58A },
    .{ .lo = 0x58D, .hi = 0x58F },
    .{ .lo = 0x5BE, .hi = 0x5BE },
    .{ .lo = 0x5C0, .hi = 0x5C0 },
    .{ .lo = 0x5C3, .hi = 0x5C3 },
    .{ .lo = 0x5C6, .hi = 0x5C6 },
    .{ .lo = 0x5F3, .hi = 0x5F4 },
    .{ .lo = 0x600, .hi = 0x60F },
    .{ .lo = 0x61B, .hi = 0x61B },
    .{ .lo = 0x61D, .hi = 0x61F },
    .{ .lo = 0x66A, .hi = 0x66D },
    .{ .lo = 0x6D4, .hi = 0x6D4 },
    .{ .lo = 0x6DD, .hi = 0x6DE },
    .{ .lo = 0x6E9, .hi = 0x6E9 },
    .{ .lo = 0x6FD, .hi = 0x6FE },
    .{ .lo = 0x964, .hi = 0x965 },
    .{ .lo = 0x970, .hi = 0x970 },
    .{ .lo = 0xE3F, .hi = 0xE3F },
    .{ .lo = 0xE4F, .hi = 0xE4F },
    .{ .lo = 0xE5A, .hi = 0xE5B },
    .{ .lo = 0x2000, .hi = 0x203E },
    .{ .lo = 0x2041, .hi = 0x2053 },
    .{ .lo = 0x2055, .hi = 0x2070 },
    .{ .lo = 0x2074, .hi = 0x207E },
    .{ .lo = 0x2080, .hi = 0x208E },
    .{ .lo = 0x20A0, .hi = 0x20CF },
    .{ .lo = 0x2100, .hi = 0x2101 },
    .{ .lo = 0x2103, .hi = 0x2106 },
    .{ .lo = 0x2108, .hi = 0x2109 },
    .{ .lo = 0x2114, .hi = 0x2114 },
    .{ .lo = 0x2116, .hi = 0x2118 },
    .{ .lo = 0x211E, .hi = 0x2123 },
    .{ .lo = 0x2125, .hi = 0x2125 },
    .{ .lo = 0x2127, .hi = 0x2127 },
    .{ .lo = 0x2129, .hi = 0x2129 },
    .{ .lo = 0x212E, .hi = 0x212E },
    .{ .lo = 0x213A, .hi = 0x213B },
    .{ .lo = 0x2140, .hi = 0x2144 },
    .{ .lo = 0x214A, .hi = 0x214D },
    .{ .lo = 0x214F, .hi = 0x215F },
    .{ .lo = 0x2189, .hi = 0x2BFF },
    .{ .lo = 0x2CF9, .hi = 0x2CFC },
    .{ .lo = 0x2CFE, .hi = 0x2CFF },
    .{ .lo = 0x2E00, .hi = 0x2FFF },
    .{ .lo = 0x3000, .hi = 0x3004 },
    .{ .lo = 0x3008, .hi = 0x3020 },
    .{ .lo = 0x3030, .hi = 0x3030 },
    .{ .lo = 0x3036, .hi = 0x3037 },
    .{ .lo = 0x303D, .hi = 0x303F },
    .{ .lo = 0x309B, .hi = 0x309C },
    .{ .lo = 0x30A0, .hi = 0x30A0 },
    .{ .lo = 0x30FB, .hi = 0x30FB },
    .{ .lo = 0x3190, .hi = 0x319F },
    .{ .lo = 0x3200, .hi = 0x33FF },
    .{ .lo = 0xE000, .hi = 0xF8FF },
    .{ .lo = 0xFE10, .hi = 0xFE19 },
    .{ .lo = 0xFE30, .hi = 0xFE32 },
    .{ .lo = 0xFE35, .hi = 0xFE4C },
    .{ .lo = 0xFE50, .hi = 0xFE6B },
    .{ .lo = 0xFEFF, .hi = 0xFEFF },
    .{ .lo = 0xFF01, .hi = 0xFF0F },
    .{ .lo = 0xFF1A, .hi = 0xFF20 },
    .{ .lo = 0xFF3B, .hi = 0xFF3E },
    .{ .lo = 0xFF40, .hi = 0xFF40 },
    .{ .lo = 0xFF5B, .hi = 0xFF65 },
    .{ .lo = 0xFFE0, .hi = 0xFFFF },
    .{ .lo = 0x1F000, .hi = 0x1FAFF },
    .{ .lo = 0xE0000, .hi = 0xE007F },
};

/// Whether the slug keeps the code point `cp` (already in lower case).
fn kept(cp: u21) bool {
    if (cp < 0x80) return std.ascii.isLower(@intCast(cp)) or std.ascii.isDigit(@intCast(cp)) or cp == '_' or cp == '-' or cp == ' ';
    for (dropped) |r| {
        if (cp >= r.lo and cp <= r.hi) return false;
    }
    return true;
}

/// A code point of UTF-8 text and its length in bytes.
const Cp = struct { cp: u21, n: usize };

/// The code point at `s[k]`, or null when `s` ends there or what is there is not UTF-8.
fn decodeAt(s: []const u8, k: usize) ?Cp {
    if (k >= s.len) return null;
    const n = std.unicode.utf8ByteSequenceLength(s[k]) catch return null;
    if (k + n > s.len) return null;
    const cp = std.unicode.utf8Decode(s[k .. k + n]) catch return null;
    return .{ .cp = cp, .n = n };
}

/// `cp` as UTF-8 in `buf`; its length. `cp` is a code point `decodeAt` gave, or one `lower` made of it: never a surrogate.
fn encode(cp: u21, buf: *[4]u8) usize {
    if (cp < 0x80) {
        buf[0] = @intCast(cp);
        return 1;
    }
    if (cp < 0x800) {
        buf[0] = @intCast(0xC0 | (cp >> 6));
        buf[1] = @intCast(0x80 | (cp & 0x3F));
        return 2;
    }
    if (cp < 0x10000) {
        buf[0] = @intCast(0xE0 | (cp >> 12));
        buf[1] = @intCast(0x80 | ((cp >> 6) & 0x3F));
        buf[2] = @intCast(0x80 | (cp & 0x3F));
        return 3;
    }
    buf[0] = @intCast(0xF0 | (cp >> 18));
    buf[1] = @intCast(0x80 | ((cp >> 12) & 0x3F));
    buf[2] = @intCast(0x80 | ((cp >> 6) & 0x3F));
    buf[3] = @intCast(0x80 | (cp & 0x3F));
    return 4;
}

/// Whether `cp` is a letter for the final-sigma rule: a character the slug keeps that is not an ASCII digit, `_`, `-` or a space.
fn letter(cp: u21) bool {
    if (cp < 0x80 and (std.ascii.isDigit(@intCast(cp)) or cp == '_' or cp == '-' or cp == ' ')) return false;
    return kept(lower(cp));
}

/// The slug of the heading text `plain`, without the number a repeat gets. A byte that is not UTF-8 is dropped.
pub fn slug(arena: Allocator, plain: []const u8) Allocator.Error![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var k: usize = 0;
    var prev_letter = false;
    while (k < plain.len) {
        const d = decodeAt(plain, k) orelse {
            prev_letter = false;
            k += 1;
            continue;
        };
        var buf: [4]u8 = undefined;
        if (d.cp == 0x130) {
            // JavaScript lowers İ to i and a combining dot above.
            try out.appendSlice(arena, "i\u{307}");
        } else if (d.cp == 0x3A3) {
            const next = decodeAt(plain, k + d.n);
            const final = prev_letter and !(if (next) |x| letter(x.cp) else false);
            try out.appendSlice(arena, buf[0..encode(if (final) 0x3C2 else 0x3C3, &buf)]);
        } else {
            const l = lower(d.cp);
            if (kept(l)) try out.appendSlice(arena, buf[0..encode(if (l == ' ') '-' else l, &buf)]);
        }
        prev_letter = letter(d.cp);
        k += d.n;
    }
    return out.items;
}

/// The slugs of one page's headings, in order: each repeat gets the first `-N` that no heading has yet, as github-slugger gives it.
pub const Slugger = struct {
    /// For each slug given: how many repeats of it have been numbered. Used for lookups only, never walked.
    seen: std.StringHashMapUnmanaged(u32) = .empty,

    /// The anchor of the next heading of the page, whose Markdown is `heading`.
    pub fn next(g: *Slugger, arena: Allocator, heading: []const u8) Allocator.Error![]const u8 {
        const base = try slug(arena, try text(arena, heading));
        var result = base;
        while (g.seen.getPtr(result) != null) {
            const count = g.seen.getPtr(base).?;
            count.* += 1;
            result = try std.fmt.allocPrint(arena, "{s}-{d}", .{ base, count.* });
        }
        try g.seen.put(arena, result, 0);
        return result;
    }
};
