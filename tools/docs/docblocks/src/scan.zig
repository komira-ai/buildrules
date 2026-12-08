// SPDX-License-Identifier: Apache-2.0
//! The headings and the links of a Markdown page, outside code. Pure: no I/O.
//!
//! Lines are split as CommonMark splits them ("\n", "\r\n" or a lone "\r") and numbered from 1. A line is code, and nothing on it is
//! read, when it is in a fenced block as fence.zig finds them (in list items and block quotes too, from the opening fence to the
//! closing one), or when it is indented four columns past the list item it is in (or past the margin) and does not continue a
//! paragraph. An HTML comment is not read, over as many lines as it runs (a `<!--` inside a code span opens none).
//!
//! The other lines, each without its block quote markers (`>`), are read as blocks:
//! - An ATX heading: up to three spaces, one to six `#`, then a space, a tab or the end of the line; its text is the rest of the line
//!   without the closing run of `#` (one after a space, or the whole text) and the white space around it.
//! - A setext heading: a paragraph followed by a line of `=` or of `-` (up to three spaces in, white space after), at the same depth of
//!   block quotes; its text is the paragraph's lines, each trimmed, joined by a line ending. A paragraph that starts with a list item is
//!   no heading's: `---` under it is a thematic break.
//! - A thematic break (three or more of one of `-`, `*`, `_`, spaces between) ends a paragraph; so does a list item that holds text.
//! - A link reference definition (`[label]: dest "title"`, up to three spaces in, at the start of a paragraph): its destination is a link.
//!   A footnote (`[^label]:`) is not a link, nor is a definition whose destination is on the next line.
//! - Everything else is paragraph text, and a heading's text is read as text too: an inline link or image (`[text](dest)`,
//!   `![alt](src)`), an autolink (`<https://...>`) and a GFM bare link (`https://...`, `http://...` and `www.` after the start of the
//!   line, white space, `*`, `_`, `~` or `(`, with a domain that has a `.`; its end is the next white space or `<`, less trailing
//!   `?!.,:*_~'"`, a `)` that has no `(` in it, and a trailing character reference) are links. A code span is not read. Once a link forms,
//!   the `[` before it no longer opens one (links do not nest); a bare link is not read inside link text, nor after a `[` that is still
//!   open in its paragraph.
//!
//! What is not modelled: a heading on a list item's marker line (`- # x`, read as the item's text), a heading of a page whose first line
//! is front matter (the manifest check refuses that page), HTML blocks (their lines are read as paragraph text, so a link written in one
//! is checked though GitHub shows it as HTML), a reference definition in a list item, and the finer list rules (a tab after a list marker counts from
//! the marker's end; a list item is known at any indentation; an empty item keeps its content column past a blank line, so a line
//! indented four columns past it is read as text, not code).
//!
//! Every slice a function returns points into its input or was allocated with the allocator it was given.

const std = @import("std");
const fence = @import("fence.zig");
const md = @import("inline.zig");
const Allocator = std.mem.Allocator;

pub const Heading = struct {
    /// The line of the heading (of its text's first line, for a setext heading), from 1.
    line: u32,
    /// Its Markdown: the line without its `#` marks, or the lines of a setext heading joined by "\n".
    text: []const u8,
};

pub const Kind = enum {
    /// `[text](dest)`.
    inline_link,
    /// `![alt](src)`.
    image,
    /// `[label]: dest`.
    reference,
    /// `<scheme:...>`.
    autolink,
    /// A GFM bare `https://`, `http://` or `www.` link.
    bare,
};

pub const Link = struct {
    /// The line its destination starts on, from 1.
    line: u32,
    /// The destination with its backslash escapes taken off (the bare link as the page holds it).
    dest: []const u8,
    kind: Kind,
    /// The bytes of the page the destination is written in, `page[at..end]`: as written, its escapes kept (between the `<` and `>` of a
    /// bracketed one). A tool that rewrites a link's destination replaces these bytes.
    at: usize,
    end: usize,
};

pub const Page = struct { headings: []const Heading, links: []const Link };

/// The lines of `page`, split as CommonMark splits them.
fn split(arena: Allocator, page: []const u8) Allocator.Error![]const []const u8 {
    var lines: std.ArrayList([]const u8) = .empty;
    var k: usize = 0;
    while (k < page.len) {
        const end = std.mem.indexOfAnyPos(u8, page, k, "\r\n") orelse page.len;
        try lines.append(arena, page[k..end]);
        k = end + 1;
        if (end + 1 < page.len and page[end] == '\r' and page[end + 1] == '\n') k += 1;
    }
    return lines.items;
}

/// The columns of the spaces and tabs `s` starts with, a tab to the next multiple of four; and the index of the first other byte.
const Lead = struct { cols: usize, at: usize };

fn lead(s: []const u8) Lead {
    var cols: usize = 0;
    var at: usize = 0;
    while (at < s.len and (s[at] == ' ' or s[at] == '\t')) : (at += 1) {
        cols += if (s[at] == '\t') 4 - cols % 4 else 1;
    }
    return .{ .cols = cols, .at = at };
}

fn blank(s: []const u8) bool {
    return lead(s).at == s.len;
}

/// `s` without its block quote markers: each `>` up to three spaces in, and the one space after it; and how many there were.
const Unquoted = struct { text: []const u8, depth: usize };

fn unquote(s: []const u8) Unquoted {
    var rest = s;
    var depth: usize = 0;
    while (true) {
        const l = lead(rest);
        if (l.cols > 3 or l.at == rest.len or rest[l.at] != '>') break;
        rest = rest[l.at + 1 ..];
        if (rest.len > 0 and rest[0] == ' ') rest = rest[1..];
        depth += 1;
    }
    return .{ .text = rest, .depth = depth };
}

/// The text of the ATX heading `s` is, or null when it is none.
fn atx(s: []const u8) ?[]const u8 {
    const l = lead(s);
    if (l.cols > 3) return null;
    const n = md.run(s, l.at, '#');
    if (n == 0 or n > 6) return null;
    const rest = s[l.at + n ..];
    if (rest.len > 0 and rest[0] != ' ' and rest[0] != '\t') return null;
    var t = std.mem.trim(u8, rest, " \t");
    const hashes = t.len - (std.mem.trimRight(u8, t, "#").len);
    if (hashes == t.len) return "";
    if (hashes > 0 and (t[t.len - hashes - 1] == ' ' or t[t.len - hashes - 1] == '\t')) t = std.mem.trimRight(u8, t[0 .. t.len - hashes], " \t");
    return t;
}

/// Whether `s` is a setext underline: up to three spaces, a run of `=` or of `-`, then only white space. `s` is not blank (as for every
/// block test below: `read` takes blank lines first).
fn underline(s: []const u8) bool {
    const l = lead(s);
    if (l.cols > 3 or (s[l.at] != '=' and s[l.at] != '-')) return false;
    return blank(s[l.at + md.run(s, l.at, s[l.at]) ..]);
}

/// Whether `s` is a thematic break: up to three spaces, then three or more of one of `-`, `*`, `_`, with spaces and tabs between.
fn thematic(s: []const u8) bool {
    const l = lead(s);
    if (l.cols > 3) return false;
    const c = s[l.at];
    if (c != '-' and c != '*' and c != '_') return false;
    var n: usize = 0;
    for (s[l.at..]) |b| {
        if (b == c) {
            n += 1;
        } else if (b != ' ' and b != '\t') {
            return false;
        }
    }
    return n >= 3;
}

/// A list item: the column its content starts at (from the start of `s`), whether it holds text, and whether it may start a list in the
/// middle of a paragraph (a bullet, or an ordered item numbered 1, that holds text).
const Item = struct { col: usize, text: bool, interrupts: bool = false };

/// The list item `s` starts, or null: a bullet (`-`, `+`, `*`) or one to nine digits and `.` or `)`, then white space or the end.
fn item(s: []const u8) ?Item {
    const l = lead(s);
    var k = l.at;
    var one = true;
    if (s[k] == '-' or s[k] == '+' or s[k] == '*') {
        k += 1;
    } else {
        const digits = std.mem.indexOfNonePos(u8, s, k, "0123456789") orelse s.len;
        if (digits == k or digits - k > 9 or digits == s.len or (s[digits] != '.' and s[digits] != ')')) return null;
        one = std.mem.eql(u8, std.mem.trimLeft(u8, s[k..digits], "0"), "1");
        k = digits + 1;
    }
    if (k < s.len and s[k] != ' ' and s[k] != '\t') return null;
    const marker = l.cols + (k - l.at);
    const after = lead(s[k..]);
    if (after.at == s[k..].len) return .{ .col = marker + 1, .text = false };
    return .{ .col = marker + if (after.cols > 4) 1 else after.cols, .text = true, .interrupts = one };
}

/// The destination of the link reference definition `s` is, or null when it is none (or a footnote, or one with its destination on the
/// next line); `at` is where the destination starts in `s`.
fn definition(s: []const u8) ?struct { raw: []const u8, at: usize } {
    const l = lead(s);
    if (l.cols > 3 or s[l.at] != '[') return null;
    var k = l.at + 1;
    if (k < s.len and s[k] == '^') return null;
    while (k < s.len and s[k] != ']') : (k += 1) {
        if (s[k] == '[') return null;
        if (s[k] == '\\') k += 1;
    }
    if (k >= s.len or k == l.at + 1 or k + 1 >= s.len or s[k + 1] != ':') return null;
    k = lead(s[k + 2 ..]).at + k + 2;
    if (k == s.len) return null;
    if (s[k] == '<') {
        const close = std.mem.indexOfScalarPos(u8, s, k, '>') orelse return null;
        if (!blankOrTitle(s[close + 1 ..])) return null;
        return .{ .raw = s[k + 1 .. close], .at = k };
    }
    const end = std.mem.indexOfAnyPos(u8, s, k, " \t") orelse s.len;
    if (!blankOrTitle(s[end..])) return null;
    return .{ .raw = s[k..end], .at = k };
}

/// Whether what follows a definition's destination is nothing, or white space and a title.
fn blankOrTitle(s: []const u8) bool {
    if (blank(s)) return true;
    const l = lead(s);
    if (l.at == 0) return false;
    const t = std.mem.trimRight(u8, s[l.at..], " \t");
    const open = t[0];
    const close: u8 = if (open == '(') ')' else open;
    return (open == '"' or open == '\'' or open == '(') and t.len >= 2 and t[t.len - 1] == close;
}

/// The reader of one page: what it found so far.
const Reader = struct {
    arena: Allocator,
    headings: std.ArrayList(Heading) = .empty,
    links: std.ArrayList(Link) = .empty,

    /// The link whose destination is `raw`, on page line `line`, written at the page offset `at`.
    fn link(r: *Reader, line: usize, raw: []const u8, kind: Kind, at: usize) Allocator.Error!void {
        // CommonMark takes no backslash escape off an autolink, nor GFM off a bare link.
        const dest = if (kind == .bare or kind == .autolink) raw else try md.unescape(r.arena, raw);
        try r.links.append(r.arena, .{ .line = @intCast(line), .dest = dest, .kind = kind, .at = at, .end = at + raw.len });
    }

    /// The link whose destination `raw` is a slice of `s` (see `text`).
    fn found(r: *Reader, s: []const u8, first: usize, origins: []const usize, raw: []const u8, kind: Kind) Allocator.Error!void {
        const i = @intFromPtr(raw.ptr) - @intFromPtr(s.ptr);
        const nl = std.mem.count(u8, s[0..i], "\n");
        const line_start = if (std.mem.lastIndexOfScalar(u8, s[0..i], '\n')) |p| p + 1 else 0;
        const col = i - line_start;
        try r.link(first + nl, raw, kind, origins[nl] + col);
    }

    /// The links of `s`, a paragraph or a heading's text whose first line is `first`. `s` is lines joined by "\n"; `origins` holds the
    /// page offset of the first byte of each.
    fn text(r: *Reader, s: []const u8, first: usize, origins: []const usize) Allocator.Error!void {
        var openers: std.ArrayList(usize) = .empty;
        var i: usize = 0;
        while (i < s.len) {
            switch (s[i]) {
                '\\' => i += 2,
                '`' => i = md.spanEnd(s, i),
                '<' => {
                    if (md.autolink(s, i)) |a| {
                        try r.found(s, first, origins, a.url, .autolink);
                        i = a.end;
                    } else {
                        i += 1;
                    }
                },
                '[' => {
                    try openers.append(r.arena, i);
                    i += 1;
                },
                ']' => {
                    const open = openers.pop();
                    const d = if (open != null and i + 1 < s.len and s[i + 1] == '(') md.destination(s, i + 2) else null;
                    if (d) |dest| {
                        const image = open.? > 0 and s[open.? - 1] == '!';
                        if (dest.raw.len > 0) try r.found(s, first, origins, dest.raw, if (image) .image else .inline_link);
                        if (!image) openers.clearRetainingCapacity();
                        i = dest.end;
                    } else {
                        i += 1;
                    }
                },
                else => {
                    if (openers.items.len == 0) {
                        if (bare(s, i)) |end| {
                            try r.found(s, first, origins, s[i..end], .bare);
                            i = end;
                            continue;
                        }
                    }
                    i += 1;
                },
            }
        }
    }
};

/// The end of the GFM bare link that starts at `s[i]`, or null when none does.
fn bare(s: []const u8, i: usize) ?usize {
    if (i > 0 and std.mem.indexOfScalar(u8, " \t\n*_~(", s[i - 1]) == null) return null;
    const rest = s[i..];
    const prefix: usize = for ([_][]const u8{ "https://", "http://", "www." }) |p| {
        if (rest.len >= p.len and std.ascii.eqlIgnoreCase(rest[0..p.len], p)) break p.len;
    } else return null;
    var end = std.mem.indexOfAnyPos(u8, s, i, " \t\n<") orelse s.len;
    // The trailing characters that are not part of it.
    while (end > i + prefix) {
        const c = s[end - 1];
        if (std.mem.indexOfScalar(u8, "?!.,:*_~'\"", c) != null) {
            end -= 1;
        } else if (c == ')' and std.mem.count(u8, s[i..end], "(") < std.mem.count(u8, s[i..end], ")")) {
            end -= 1;
        } else if (c == ';') {
            const amp = std.mem.lastIndexOfScalar(u8, s[i..end], '&') orelse break;
            const name = s[i + amp + 1 .. end - 1];
            if (name.len == 0) break;
            for (name) |b| {
                if (!std.ascii.isAlphanumeric(b)) break;
            } else {
                end = i + amp;
                continue;
            }
            break;
        } else {
            break;
        }
    }
    const domain_end = std.mem.indexOfAnyPos(u8, s[0..end], i + prefix, "/?#") orelse end;
    const domain = s[i + prefix .. domain_end];
    if (std.mem.indexOfScalar(u8, domain, '.') == null) return null;
    for (domain) |c| {
        if (!std.ascii.isAlphanumeric(c) and c != '.' and c != '-' and c != '_' and c < 0x80) return null;
    }
    return end;
}

/// Where a page's lines stand.
const State = struct {
    /// The lines of the paragraph being read: the index of the first, and their text without block quote markers.
    first: usize = 0,
    para: std.ArrayList([]const u8) = .empty,
    /// The page offset of the first byte of each line of `para`.
    origins: std.ArrayList(usize) = .empty,
    /// The paragraph starts with a list item: no setext heading is made of it.
    listy: bool = false,
    /// The depth of block quotes of the paragraph's first line.
    depth: usize = 0,
    /// The content column of the list item the lines are in, or 0 outside one.
    list: usize = 0,
};

/// `lines` with each HTML comment made spaces, over as many lines as it runs; a code span on one line is skipped, so a `<!--` in it opens
/// none. A line of code (`code`) is left as it is.
fn uncomment(arena: Allocator, lines: []const []const u8, code: []const bool) Allocator.Error![]const []const u8 {
    const out = try arena.dupe([]const u8, lines);
    var open = false;
    for (out, code) |*line, c| {
        if (c) continue;
        const s = line.*;
        var copy: ?[]u8 = null;
        var i: usize = 0;
        while (i < s.len) {
            var to = i;
            if (open) {
                to = if (std.mem.indexOfPos(u8, s, i, "-->")) |e| e + 3 else s.len;
                open = to == s.len and !std.mem.endsWith(u8, s, "-->");
            } else if (s[i] == '`') {
                i = md.spanEnd(s, i);
                continue;
            } else if (std.mem.startsWith(u8, s[i..], "<!--")) {
                open = true;
                to = i + 4;
            } else {
                i += 1;
                continue;
            }
            if (copy == null) copy = try arena.dupe(u8, s);
            @memset(copy.?[i..to], ' ');
            i = to;
        }
        if (copy) |x| line.* = x;
    }
    return out;
}

/// The page offset of `x`, a slice of `line`; `line` is a line of the page whose first byte is at `base`, or a copy of it of one length
/// (an HTML comment made spaces). Wrapping arithmetic: the empty text of a heading of `#` marks alone is no slice of the line, and nothing
/// is read at its offset.
fn offset(base: usize, line: []const u8, x: []const u8) usize {
    return base +% (@intFromPtr(x.ptr) -% @intFromPtr(line.ptr));
}

/// The headings and links of `page`.
pub fn read(arena: Allocator, page: []const u8) Allocator.Error!Page {
    const raw = try split(arena, page);
    const base = try arena.alloc(usize, raw.len);
    for (raw, base) |l, *b| b.* = @intFromPtr(l.ptr) - @intFromPtr(page.ptr);
    const code = try arena.alloc(bool, raw.len);
    @memset(code, false);
    for (try fence.find(arena, page)) |f| {
        var last = f.close_line orelse f.line;
        if (f.body.len > 0) last = @max(last, f.body[f.body.len - 1].number);
        for (f.line - 1..last) |k| code[k] = true;
    }
    const lines = try uncomment(arena, raw, code);
    var r: Reader = .{ .arena = arena };
    var st: State = .{};
    for (lines, 0..) |line, k| {
        const number = k + 1;
        const q = unquote(line);
        const s = q.text;
        const l = lead(s);
        if (code[k] or blank(s)) {
            try flush(&r, &st);
            continue;
        }
        if (st.para.items.len == 0) {
            // A line that is not indented as far as the list item's content ends the item; one indented four columns past it is code.
            if (l.cols < st.list) st.list = 0;
            if (l.cols >= st.list + 4) continue;
        }
        if (st.para.items.len > 0 and !st.listy and q.depth == st.depth and underline(s)) {
            const joined = try std.mem.join(arena, "\n", st.para.items);
            try r.headings.append(arena, .{ .line = @intCast(st.first), .text = joined });
            try flush(&r, &st);
            continue;
        }
        if (atx(s)) |h| {
            try flush(&r, &st);
            try r.headings.append(arena, .{ .line = @intCast(number), .text = h });
            const origin = [_]usize{offset(base[k], line, h)};
            try r.text(h, number, &origin);
            continue;
        }
        if (thematic(s)) {
            try flush(&r, &st);
            continue;
        }
        // An item starts a list in the middle of a paragraph only when CommonMark lets it (`2. x` or an empty `-` is paragraph text
        // there); inside a list, any item is the next one.
        if (item(s)) |it| {
            if (st.para.items.len == 0 or st.listy or it.interrupts) {
                try flush(&r, &st);
                st.list = it.col;
                if (it.text) try start(arena, &st, number, std.mem.trim(u8, s, " \t"), q.depth, true, base[k], line);
                continue;
            }
        }
        if (st.para.items.len == 0) {
            if (definition(s)) |d| {
                try r.link(number, d.raw, .reference, offset(base[k], line, d.raw));
                continue;
            }
            try start(arena, &st, number, std.mem.trim(u8, s, " \t"), q.depth, false, base[k], line);
            continue;
        }
        const more = std.mem.trim(u8, s, " \t");
        try st.para.append(arena, more);
        try st.origins.append(arena, offset(base[k], line, more));
    }
    try flush(&r, &st);
    return .{ .headings = r.headings.items, .links = r.links.items };
}

/// Starts the paragraph `s`, a slice of `line` (page line `number`, whose first byte is at `base`).
fn start(arena: Allocator, st: *State, number: usize, s: []const u8, depth: usize, listy: bool, base: usize, line: []const u8) Allocator.Error!void {
    st.first = number;
    st.listy = listy;
    st.depth = depth;
    try st.para.append(arena, s);
    try st.origins.append(arena, offset(base, line, s));
}

/// Reads the links of the paragraph `st` holds, if any, and empties it.
fn flush(r: *Reader, st: *State) Allocator.Error!void {
    if (st.para.items.len == 0) return;
    try r.text(try std.mem.join(r.arena, "\n", st.para.items), st.first, st.origins.items);
    st.para.clearRetainingCapacity();
    st.origins.clearRetainingCapacity();
}
