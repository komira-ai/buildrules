// SPDX-License-Identifier: Apache-2.0
//! The text skillbundle writes: a value of the front matter as YAML (`scalar`), a path as a link destination (`encodePath`), and the title
//! and first sentence of a page for the `## Reference` list (`title`, `firstSentence`). Pure: no I/O.

const std = @import("std");
const Allocator = std.mem.Allocator;

/// The words a YAML reader (1.1 or 1.2) takes as a boolean or null when they stand alone, in lower case.
const special = [_][]const u8{ "true", "false", "yes", "no", "on", "off", "y", "n", "null", "~" };

/// Whether `s` reads back as itself when written plain: not empty, no space at either end, no control character, a first byte that is
/// a letter or a byte of a UTF-8 character past ASCII (no indicator, digit or sign: so no number), no `: ` or ` #` in it, no `:` at its end,
/// and not one of `special`.
fn plain(s: []const u8) bool {
    if (s.len == 0) return false;
    if (!std.ascii.isAlphabetic(s[0]) and s[0] < 0x80) return false;
    if (s[s.len - 1] == ' ' or s[s.len - 1] == ':') return false;
    for (s) |c| {
        if (c < 0x20 or c == 0x7f) return false;
    }
    if (std.mem.indexOf(u8, s, ": ") != null or std.mem.indexOf(u8, s, " #") != null) return false;
    for (special) |w| {
        if (std.ascii.eqlIgnoreCase(s, w)) return false;
    }
    return true;
}

/// `s` as a YAML scalar on one line: plain when it reads back as itself (`plain`), else double-quoted with `\`, `"`, a newline and a tab
/// escaped (`\\`, `\"`, `\n`, `\t`), the escapes `skillbundle validate` reads (frontmatter.zig). Null when `s` holds any other control
/// character: no escape of those is read, and a control character is not written raw.
pub fn scalar(a: Allocator, s: []const u8) Allocator.Error!?[]const u8 {
    if (plain(s)) return s;
    var out: std.ArrayList(u8) = .empty;
    try out.append(a, '"');
    for (s) |c| {
        const escaped: ?u8 = switch (c) {
            '\\', '"' => c,
            '\n' => 'n',
            '\t' => 't',
            else => null,
        };
        if (escaped) |e| {
            try out.appendSlice(a, &[_]u8{ '\\', e });
        } else if (c < 0x20 or c == 0x7f) {
            return null;
        } else {
            try out.append(a, c);
        }
    }
    try out.append(a, '"');
    return out.items;
}

/// `path` as a link destination: each byte but an ASCII letter, a digit, `-`, `.`, `_`, `~` and `/` as `%XX`, so a space, a parenthesis
/// or a `#` in a file name stays part of the path.
pub fn encodePath(a: Allocator, path: []const u8) Allocator.Error![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (path) |c| {
        if (std.ascii.isAlphanumeric(c) or std.mem.indexOfScalar(u8, "-._~/", c) != null) {
            try out.append(a, c);
        } else {
            try out.print(a, "%{X:0>2}", .{c});
        }
    }
    return out.items;
}

/// `s` as the text of a link: each `\\`, `[` and `]` escaped, so the text ends where the link's does.
pub fn linkText(a: Allocator, s: []const u8) Allocator.Error![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (s) |c| {
        if (c == '\\' or c == '[' or c == ']') try out.append(a, '\\');
        try out.append(a, c);
    }
    return out.items;
}

/// The lines of `page`, a line ending ("\n" or "\r\n") taken off each.
fn lines(page: []const u8) std.mem.SplitIterator(u8, .scalar) {
    return std.mem.splitScalar(u8, page, '\n');
}

fn trimmed(line: []const u8) []const u8 {
    return std.mem.trim(u8, line, " \t\r");
}

/// The text of the page's H1 when its first line is one (`# Title`, its closing `#` marks taken off), or null.
pub fn title(page: []const u8) ?[]const u8 {
    var it = lines(page);
    const first = trimmed(it.first());
    if (!std.mem.startsWith(u8, first, "# ")) return null;
    // A closing run of `#` is no part of the title when it is all of it or follows a space or tab (CommonMark): `# C#` is `C#`.
    var text = std.mem.trim(u8, first[2..], " \t");
    const hashes = text.len - std.mem.trimRight(u8, text, "#").len;
    if (hashes == text.len) return null;
    if (hashes > 0 and (text[text.len - hashes - 1] == ' ' or text[text.len - hashes - 1] == '\t')) text = std.mem.trimRight(u8, text[0 .. text.len - hashes], " \t");
    return text;
}

/// The first sentence of the page's first paragraph after its H1: the paragraph's lines joined by a space, up to and with the first `.`,
/// `?` or `!` that ends it or is followed by a space. Null when the page has no H1 on its first line, no block after it, or the block may
/// be no paragraph: it is indented, or its first character could start another block (`#`, `` ` ``, `~`, `|`, `>`, `-`, `*`, `+`, `<` or
/// a digit). A paragraph that starts so is passed over rather than guessed at. Each inline link and image of the paragraph is written as
/// its text alone (`withoutLinks`) before the sentence is cut, so a `.` in a destination ends nothing.
pub fn firstSentence(a: Allocator, page: []const u8) Allocator.Error!?[]const u8 {
    if (title(page) == null) return null;
    var it = lines(page);
    _ = it.first();
    var para: std.ArrayList(u8) = .empty;
    while (it.next()) |raw| {
        const line = trimmed(raw);
        if (line.len == 0) {
            if (para.items.len > 0) break;
            continue;
        }
        if (para.items.len == 0) {
            if (std.mem.startsWith(u8, raw, "    ") or std.mem.startsWith(u8, raw, "\t")) return null;
            if (std.mem.indexOfScalar(u8, "#`~|>-*+<", line[0]) != null or std.ascii.isDigit(line[0])) return null;
        } else {
            try para.append(a, ' ');
        }
        try para.appendSlice(a, line);
    }
    if (para.items.len == 0) return null;
    const p = try withoutLinks(a, para.items);
    for (p, 0..) |c, i| {
        if ((c == '.' or c == '?' or c == '!') and (i + 1 == p.len or p[i + 1] == ' ')) return p[0 .. i + 1];
    }
    return p;
}

/// `s` with each inline link and image, `[text](dest)` and `![text](dest)`, written as its text alone (itself without links), and each
/// code span and `\`-escaped byte kept as it is. The first sentence of a reference page goes into SKILL.md's `## Reference`, where a
/// link written relative to that page would point nowhere, and `skillbundle validate` would refuse it.
fn withoutLinks(a: Allocator, s: []const u8) Allocator.Error![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < s.len) {
        const c = s[i];
        if (c == '\\' and i + 1 < s.len) {
            try out.appendSlice(a, s[i .. i + 2]);
            i += 2;
            continue;
        }
        if (c == '`') {
            var run: usize = 1;
            while (i + run < s.len and s[i + run] == '`') run += 1;
            const end = if (std.mem.indexOfPos(u8, s, i + run, s[i .. i + run])) |close| close + run else i + run;
            try out.appendSlice(a, s[i..end]);
            i = end;
            continue;
        }
        const open: ?usize = if (c == '[') i else if (c == '!' and i + 1 < s.len and s[i + 1] == '[') i + 1 else null;
        if (open) |o| {
            if (inlineLink(s, o)) |l| {
                try out.appendSlice(a, try withoutLinks(a, l.text));
                i = l.end;
                continue;
            }
        }
        try out.append(a, c);
        i += 1;
    }
    return out.items;
}

const Inline = struct { text: []const u8, end: usize };

/// The text of the inline link whose `[` is at `open`, and the index past its `)`; null when `[` is not one.
fn inlineLink(s: []const u8, open: usize) ?Inline {
    const close = matching(s, open, '[', ']') orelse return null;
    if (close + 1 == s.len or s[close + 1] != '(') return null;
    const end = matching(s, close + 1, '(', ')') orelse return null;
    return .{ .text = s[open + 1 .. close], .end = end + 1 };
}

/// The index of the `right` that closes the `left` at `at`, nested pairs and `\`-escaped bytes passed over; null when none does.
fn matching(s: []const u8, at: usize, left: u8, right: u8) ?usize {
    var depth: usize = 0;
    var i = at;
    while (i < s.len) : (i += 1) {
        if (s[i] == '\\') {
            i += 1;
        } else if (s[i] == left) {
            depth += 1;
        } else if (s[i] == right) {
            depth -= 1;
            if (depth == 0) return i;
        }
    }
    return null;
}
