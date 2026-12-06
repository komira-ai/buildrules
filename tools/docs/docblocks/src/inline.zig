// SPDX-License-Identifier: Apache-2.0
//! The inline Markdown that the link check reads, as CommonMark 0.29 (cmark-gfm) reads it: code spans, backslash escapes, the destination
//! of an inline link, an autolink, a URI scheme, and percent-decoding. Pure: no I/O. scan.zig finds the links of a page with these, and
//! slug.zig the text of a heading.
//!
//! - A code span is a run of backticks closed by the next run of the same length; a run with no such closer is literal backticks.
//! - A backslash before an ASCII punctuation character makes it literal; before any other character it is a backslash.
//! - An inline link's destination follows `](`: white space (at most one line ending), then `<...>` (no line ending, no unescaped `<` or
//!   `>`) or a run of characters that are not white space or control characters, its parentheses balanced, then optionally white space
//!   and a title in `"`, `'` or parentheses, then white space and `)`.
//! - An autolink is `<`, a scheme (a letter, then 1 to 31 letters, digits, `+`, `.` or `-`), `:`, then characters that are not white
//!   space, control characters, `<` or `>`, and `>`. An email autolink (`<a@b.c>`) is not a link to check and is not read as one.
//!
//! Every slice a function returns points into its input or was allocated with the allocator it was given.

const std = @import("std");
const Allocator = std.mem.Allocator;

/// ASCII punctuation, the characters a backslash escapes.
pub fn isPunct(c: u8) bool {
    return switch (c) {
        '!'...'/', ':'...'@', '['...'`', '{'...'~' => true,
        else => false,
    };
}

/// Space, tab, line feed, line tabulation, form feed or carriage return.
pub fn isSpace(c: u8) bool {
    return c == ' ' or (c >= 9 and c <= 13);
}

/// The length of the run of `c` at `s[i]`.
pub fn run(s: []const u8, i: usize, c: u8) usize {
    var j = i;
    while (j < s.len and s[j] == c) j += 1;
    return j - i;
}

/// A code span: where its text is in `s`, and where the span ends.
pub const Span = struct { from: usize, to: usize, end: usize };

/// The code span opened by the run of backticks at `s[i]`, or null when no run of the same length closes it.
pub fn span(s: []const u8, i: usize) ?Span {
    const n = run(s, i, '`');
    var j = i + n;
    while (std.mem.indexOfScalarPos(u8, s, j, '`')) |at| {
        const m = run(s, at, '`');
        if (m == n) return .{ .from = i + n, .to = at, .end = at + m };
        j = at + m;
    }
    return null;
}

/// Where the code span that starts at `s[i]` ends: after its closing run, or after the opening run when it has none (the run is text).
pub fn spanEnd(s: []const u8, i: usize) usize {
    if (span(s, i)) |sp| return sp.end;
    return i + run(s, i, '`');
}

/// The text of a code span as CommonMark gives it: each line ending a space, then one space taken off each end when both ends have one and
/// the text is not all spaces.
pub fn spanText(arena: Allocator, raw: []const u8) Allocator.Error![]const u8 {
    var text: []const u8 = raw;
    if (std.mem.indexOfAny(u8, raw, "\r\n") != null) {
        const out = try arena.dupe(u8, raw);
        std.mem.replaceScalar(u8, out, '\n', ' ');
        std.mem.replaceScalar(u8, out, '\r', ' ');
        text = out;
    }
    if (text.len >= 2 and text[0] == ' ' and text[text.len - 1] == ' ' and std.mem.indexOfNone(u8, text, " ") != null) {
        return text[1 .. text.len - 1];
    }
    return text;
}

/// The destination of an inline link: its text as the page holds it (escapes not yet taken off), where that starts in `s`, and where the
/// link ends (after its `)`).
pub const Dest = struct { raw: []const u8, at: usize, end: usize };

/// Skips spaces and tabs from `j`, and at most one line ending among them.
fn gap(s: []const u8, j: usize) usize {
    var k = j;
    var ended = false;
    while (k < s.len) : (k += 1) {
        switch (s[k]) {
            ' ', '\t' => {},
            '\n' => {
                if (ended) break;
                ended = true;
            },
            else => break,
        }
    }
    return k;
}

/// The destination of the inline link whose `(` is just before `s[j]`, or null when what follows is not one.
pub fn destination(s: []const u8, j: usize) ?Dest {
    var k = gap(s, j);
    const at = k;
    var raw: []const u8 = undefined;
    if (k < s.len and s[k] == '<') {
        k += 1;
        while (k < s.len and s[k] != '>') : (k += 1) {
            if (s[k] == '\n' or s[k] == '<') return null;
            if (s[k] == '\\' and k + 1 < s.len and isPunct(s[k + 1])) k += 1;
        }
        if (k == s.len) return null;
        raw = s[at + 1 .. k];
        k += 1;
    } else {
        var depth: usize = 0;
        while (k < s.len) : (k += 1) {
            const c = s[k];
            if (c == '\\' and k + 1 < s.len and isPunct(s[k + 1])) {
                k += 1;
                continue;
            }
            if (c <= ' ' or c == 0x7f) break;
            if (c == '(') depth += 1;
            if (c == ')') {
                if (depth == 0) break;
                depth -= 1;
            }
        }
        if (depth != 0) return null;
        raw = s[at..k];
    }
    const dest_end = k;
    const after = gap(s, k);
    k = after;
    if (after > dest_end and k < s.len and (s[k] == '"' or s[k] == '\'' or s[k] == '(')) {
        const close: u8 = if (s[k] == '(') ')' else s[k];
        k += 1;
        while (k < s.len and s[k] != close) : (k += 1) {
            if (s[k] == '\\' and k + 1 < s.len) k += 1;
        }
        if (k >= s.len) return null;
        k = gap(s, k + 1);
    }
    if (k >= s.len or s[k] != ')') return null;
    return .{ .raw = raw, .at = at, .end = k + 1 };
}

/// The scheme `s` starts with (`https` of `https://x`), or null when it starts with none: a letter, then 1 to 31 letters, digits, `+`,
/// `.` or `-`, then `:`.
pub fn scheme(s: []const u8) ?[]const u8 {
    if (s.len == 0 or !std.ascii.isAlphabetic(s[0])) return null;
    var k: usize = 1;
    while (k < s.len and k <= 32) : (k += 1) {
        const c = s[k];
        if (c == ':') return if (k >= 2) s[0..k] else null;
        if (!std.ascii.isAlphanumeric(c) and c != '+' and c != '.' and c != '-') return null;
    }
    return null;
}

/// An autolink: the URL between its brackets, and where it ends (after its `>`).
pub const Auto = struct { url: []const u8, end: usize };

/// The autolink that starts at `s[i]` (a `<`), or null when there is none there.
pub fn autolink(s: []const u8, i: usize) ?Auto {
    const rest = s[i + 1 ..];
    const name = scheme(rest) orelse return null;
    var k = name.len + 1;
    while (k < rest.len) : (k += 1) {
        const c = rest[k];
        if (c == '>') return .{ .url = rest[0..k], .end = i + 1 + k + 1 };
        if (c <= ' ' or c == 0x7f or c == '<') return null;
    }
    return null;
}

/// `raw` with each backslash escape taken off (`\(` is `(`); a backslash before anything but ASCII punctuation stays.
pub fn unescape(arena: Allocator, raw: []const u8) Allocator.Error![]const u8 {
    if (std.mem.indexOfScalar(u8, raw, '\\') == null) return raw;
    var out: std.ArrayList(u8) = .empty;
    var k: usize = 0;
    while (k < raw.len) : (k += 1) {
        if (raw[k] == '\\' and k + 1 < raw.len and isPunct(raw[k + 1])) k += 1;
        try out.append(arena, raw[k]);
    }
    return out.items;
}

fn hexValue(c: u8) ?u8 {
    return std.fmt.charToDigit(c, 16) catch null;
}

/// `raw` with each `%XX` (two hex digits) made the byte it stands for; a `%` not followed by two hex digits stays as it is.
pub fn percentDecode(arena: Allocator, raw: []const u8) Allocator.Error![]const u8 {
    if (std.mem.indexOfScalar(u8, raw, '%') == null) return raw;
    var out: std.ArrayList(u8) = .empty;
    var k: usize = 0;
    while (k < raw.len) : (k += 1) {
        if (raw[k] == '%' and k + 2 < raw.len) {
            if (hexValue(raw[k + 1])) |hi| {
                if (hexValue(raw[k + 2])) |lo| {
                    try out.append(arena, hi * 16 + lo);
                    k += 2;
                    continue;
                }
            }
        }
        try out.append(arena, raw[k]);
    }
    return out.items;
}

/// `s` as UTF-8 for a message: each byte that does not start a valid character is U+FFFD.
pub fn shown(arena: Allocator, s: []const u8) Allocator.Error![]const u8 {
    if (std.unicode.utf8ValidateSlice(s)) return s;
    var out: std.ArrayList(u8) = .empty;
    var k: usize = 0;
    while (k < s.len) {
        const n = std.unicode.utf8ByteSequenceLength(s[k]) catch 0;
        if (n > 0 and k + n <= s.len and std.unicode.utf8ValidateSlice(s[k .. k + n])) {
            try out.appendSlice(arena, s[k .. k + n]);
            k += n;
        } else {
            try out.appendSlice(arena, "\u{FFFD}");
            k += 1;
        }
    }
    return out.items;
}
