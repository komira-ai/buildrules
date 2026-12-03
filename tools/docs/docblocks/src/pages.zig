// SPDX-License-Identifier: Apache-2.0
//! What the manifest check reads in a page: its one H1 on line 1 (page-h1), no front matter (page-front-matter), no raw HTML but
//! comments, `details`, `summary`, `br` and `kbd` (page-raw-html); where a text is copied into it whole (`findCopy`, for summary-copy and
//! use-when-copy); whether it holds a block to run (`runnable`); how many lines it has.
//!
//! It reads Markdown as far as these checks need, line by line: a fenced code block (``` or ~~~, up to three spaces in, closed by a
//! fence of the same character at least as long) and an indented code block (four spaces or a tab in, where the line does not continue a
//! paragraph) are code, where nothing is checked; a code span (a run of backticks closed by a run of the same length on the same line) is
//! skipped; an HTML comment may run over lines; a backslash escapes the next character. A heading of level 1 is `# ` (up to three spaces
//! in, `#`, then a space, a tab or the end of the line) or a line of text underlined with `=`; a heading of any level ends a paragraph, so
//! `=` under one underlines nothing. A tag is `<`, a letter and a name, then white space, `>`, `/` or the end of the line, wherever it
//! stands in text (`1<n` is not a tag; `x<y z` is); a code span that runs over a line end, and a fence inside an HTML comment, are not
//! known as such.

const std = @import("std");
const schema = @import("schema.zig");
const Allocator = std.mem.Allocator;
const Found = schema.Found;

const Line = struct { text: []const u8, number: u32 };

/// The lines of a text, without their `\n` or `\r\n`. A text that ends in `\n` has no empty line after it.
const Lines = struct {
    rest: []const u8,
    number: u32 = 0,

    fn next(it: *Lines) ?Line {
        if (it.rest.len == 0) return null;
        it.number += 1;
        const end = std.mem.indexOfScalar(u8, it.rest, '\n') orelse it.rest.len;
        var text = it.rest[0..end];
        it.rest = it.rest[@min(end + 1, it.rest.len)..];
        if (std.mem.endsWith(u8, text, "\r")) text = text[0 .. text.len - 1];
        return .{ .text = text, .number = it.number };
    }
};

/// The lines of `text`: its `\n`, and one more when its last line has none.
pub fn lineCount(text: []const u8) usize {
    var it: Lines = .{ .rest = text };
    while (it.next()) |_| {}
    return it.number;
}

/// The width of the white space `s` starts with, a tab as four. `s` is not blank.
fn indent(s: []const u8) usize {
    const at = std.mem.indexOfNone(u8, s, " \t").?;
    return at + 3 * std.mem.count(u8, s[0..at], "\t");
}

fn blank(s: []const u8) bool {
    return std.mem.trim(u8, s, " \t").len == 0;
}

const Fence = struct { char: u8, len: usize };

const Open = struct { fence: Fence, lang: []const u8 };

/// The fence `s` opens and the language of its block (the first word of the info string), or null when `s` opens none.
fn opens(s: []const u8) ?Open {
    const at = std.mem.indexOfNone(u8, s, " ") orelse return null;
    if (at > 3) return null;
    const c = s[at];
    if (c != '`' and c != '~') return null;
    const run = (std.mem.indexOfNone(u8, s[at..], &.{c}) orelse s.len - at);
    if (run < 3) return null;
    const info = std.mem.trim(u8, s[at + run ..], " \t");
    if (c == '`' and std.mem.indexOfScalar(u8, info, '`') != null) return null;
    const lang_end = std.mem.indexOfAny(u8, info, " \t{") orelse info.len;
    return .{ .fence = .{ .char = c, .len = run }, .lang = info[0..lang_end] };
}

/// Whether `s` closes a block opened by `f`: up to three spaces, at least `f.len` of `f.char`, then only white space.
fn closes(s: []const u8, f: Fence) bool {
    const at = std.mem.indexOfNone(u8, s, " ") orelse return false;
    if (at > 3) return false;
    const run = std.mem.indexOfNone(u8, s[at..], &.{f.char}) orelse s.len - at;
    return run >= f.len and blank(s[at + run ..]);
}

/// How many spaces `s` starts with. `s` is not blank.
fn lead(s: []const u8) usize {
    return std.mem.indexOfNone(u8, s, " ").?;
}

/// The level of the ATX heading `s` is (up to three spaces, one to six `#`, then a space, a tab or the end of the line), or 0 when it is
/// none. `s` is not blank.
fn atxLevel(s: []const u8) usize {
    const at = lead(s);
    if (at > 3) return 0;
    const run = std.mem.indexOfNone(u8, s[at..], "#") orelse s.len - at;
    if (run > 6) return 0;
    if (at + run < s.len and s[at + run] != ' ' and s[at + run] != '\t') return 0;
    return run;
}

/// The underline of a heading of level 1: up to three spaces, `=` once or more, then only white space. `s` is not blank.
fn equalsLine(s: []const u8) bool {
    const at = lead(s);
    if (at > 3 or s[at] != '=') return false;
    const run = std.mem.indexOfNone(u8, s[at..], "=") orelse s.len - at;
    return blank(s[at + run ..]);
}

/// Where a page's lines stand: in a fenced block or not, and in a paragraph or not.
const State = struct {
    fence: ?Fence = null,
    /// The first line of the paragraph the lines before are in, for a `=` underline; null after a blank line, a heading or code.
    text: ?u32 = null,

    /// Whether `s`, the next line, is code (in, opening or closing a fenced block, or indented four spaces outside a paragraph) or blank.
    fn code(st: *State, s: []const u8) bool {
        if (st.fence) |f| {
            if (closes(s, f)) st.fence = null;
            return true;
        }
        if (opens(s)) |o| {
            st.fence = o.fence;
            st.text = null;
            return true;
        }
        if (blank(s)) {
            st.text = null;
            return true;
        }
        return indent(s) >= 4 and st.text == null;
    }
};

const allowed_html = [_][]const u8{ "details", "summary", "br", "kbd" };

/// The name of the HTML tag `rest` starts with, after its `<` (`div` of `div class="x">` and of `/div>`), or null when it starts none:
/// a letter, then letters, digits and `-`, then white space, `>`, `/` or the end of the line.
fn tagName(rest: []const u8) ?[]const u8 {
    const from: usize = if (rest.len > 0 and rest[0] == '/') 1 else 0;
    if (from == rest.len or !std.ascii.isAlphabetic(rest[from])) return null;
    var end = from + 1;
    while (end < rest.len and (std.ascii.isAlphanumeric(rest[end]) or rest[end] == '-')) end += 1;
    if (end < rest.len and std.mem.indexOfScalar(u8, " \t>/", rest[end]) == null) return null;
    return rest[from..end];
}

fn allowedTag(name: []const u8) bool {
    for (allowed_html) |a| {
        if (std.ascii.eqlIgnoreCase(name, a)) return true;
    }
    return false;
}

/// The checks of one page.
const Page = struct {
    f: *Found,
    path: []const u8,
    /// Inside an HTML comment that has not ended.
    comment: bool = false,

    /// A refusal for each tag of raw HTML on `line` outside code spans and comments.
    fn html(p: *Page, line: Line) Allocator.Error!void {
        const s = line.text;
        var i: usize = 0;
        while (i < s.len) {
            if (p.comment) {
                const end = std.mem.indexOfPos(u8, s, i, "-->") orelse return;
                p.comment = false;
                i = end + 3;
                continue;
            }
            switch (s[i]) {
                '\\' => i += 2,
                '`' => i = spanEnd(s, i),
                '<' => {
                    if (std.mem.startsWith(u8, s[i..], "<!--")) {
                        p.comment = true;
                        i += 4;
                        continue;
                    }
                    i += 1;
                    const name = tagName(s[i..]) orelse continue;
                    if (!allowedTag(name)) {
                        try p.f.add(p.path, line.number, .@"page-raw-html", std.fmt.allocPrint(p.f.arena, "raw HTML `<{s}>`; a page is Markdown, with no HTML but comments, " ++
                            "`details`, `summary`, `br` and `kbd`", .{name}));
                    }
                },
                else => i += 1,
            }
        }
    }
};

/// Where the code span that starts at `s[i]` (a run of backticks) ends: after the run of the same length that closes it, or after the
/// run itself when none on the line does.
fn spanEnd(s: []const u8, i: usize) usize {
    const n = (std.mem.indexOfNonePos(u8, s, i, "`") orelse s.len) - i;
    var j = i + n;
    while (std.mem.indexOfScalarPos(u8, s, j, '`')) |at| {
        const m = (std.mem.indexOfNonePos(u8, s, at, "`") orelse s.len) - at;
        if (m == n) return at + m;
        j = at + m;
    }
    return i + n;
}

/// Adds to `f` the refusals of the page `path`, whose bytes are `text`: page-front-matter, page-h1 and page-raw-html. A page with front
/// matter is refused for that alone: the first H1 after it is taken as the page's.
pub fn check(f: *Found, path: []const u8, text: []const u8) Allocator.Error!void {
    var p: Page = .{ .f = f, .path = path };
    var st: State = .{};
    var it: Lines = .{ .rest = text };
    var front: ?[]const u8 = null;
    var fronted = false;
    var has_h1 = false;
    while (it.next()) |line| {
        if (front) |delimiter| {
            if (std.mem.eql(u8, line.text, delimiter)) front = null;
            continue;
        }
        if (line.number == 1 and (std.mem.eql(u8, line.text, "---") or std.mem.eql(u8, line.text, "+++"))) {
            try f.add(path, 1, .@"page-front-matter", std.fmt.allocPrint(f.arena, "the page starts with front matter (`{s}`); what a page says about itself is in " ++
                "docs.toml", .{line.text}));
            front = line.text;
            fronted = true;
            continue;
        }
        if (p.comment) {
            try p.html(line);
            continue;
        }
        if (st.code(line.text)) continue;
        const level = atxLevel(line.text);
        if (level == 1) {
            if (line.number == 1 or (fronted and !has_h1)) {
                has_h1 = true;
            } else {
                try f.add(path, line.number, .@"page-h1", std.fmt.allocPrint(f.arena, "an H1 after line 1; a page has one H1, on line 1", .{}));
            }
            st.text = null;
        } else if (level > 1) {
            st.text = null;
        } else if (st.text != null and equalsLine(line.text)) {
            try f.add(path, st.text.?, .@"page-h1", std.fmt.allocPrint(f.arena, "an H1 underlined with `=`; a page has one H1, `# ` on line 1", .{}));
            // Underlined on line 1, the title is refused once, for the underline.
            if (st.text.? == 1) has_h1 = true;
            st.text = null;
            continue;
        } else if (st.text == null) {
            st.text = line.number;
        }
        try p.html(line);
    }
    if (!has_h1 and !fronted) try f.add(path, 1, .@"page-h1", std.fmt.allocPrint(f.arena, "line 1 is not an H1 (`# ` and the title); a page starts with its one H1", .{}));
}

/// Whether `text` holds a fenced block whose language is one that runs: any but none, `text`, `output`, `message` and `diagram`.
pub fn runnable(text: []const u8) bool {
    var st: State = .{};
    var it: Lines = .{ .rest = text };
    while (it.next()) |line| {
        if (st.fence == null) {
            if (opens(line.text)) |o| {
                if (o.lang.len > 0 and !inertLang(o.lang)) return true;
            }
        }
        _ = st.code(line.text);
    }
    return false;
}

fn inertLang(lang: []const u8) bool {
    for ([_][]const u8{ "text", "output", "message", "diagram" }) |l| {
        if (std.mem.eql(u8, lang, l)) return true;
    }
    return false;
}

fn space(c: u8) bool {
    return c == ' ' or c == '\t' or c == '\n' or c == '\r';
}

/// `s` with each run of white space (space, tab, line ends) made one space and none at either end, with the line of each byte in
/// `lines` when it is given.
fn collapse(arena: Allocator, s: []const u8, lines: bool) Allocator.Error!struct { text: []u8, lines: []u32 } {
    const out = try arena.alloc(u8, s.len);
    const at = try arena.alloc(u32, if (lines) s.len else 0);
    var n: usize = 0;
    var line: u32 = 1;
    var gap = false;
    for (s) |c| {
        if (space(c)) {
            gap = n > 0;
        } else {
            if (gap) {
                out[n] = ' ';
                if (lines) at[n] = line;
                n += 1;
                gap = false;
            }
            out[n] = c;
            if (lines) at[n] = line;
            n += 1;
        }
        if (c == '\n') line += 1;
    }
    return .{ .text = out[0..n], .lines = at[0..@min(n, at.len)] };
}

/// The line of `text` on which a copy of `needle` starts, white space compared as one space (a sentence wrapped over lines is still a
/// copy); null when `text` holds none. `needle` is not empty.
pub fn findCopy(arena: Allocator, text: []const u8, needle: []const u8) Allocator.Error!?u32 {
    const want = try collapse(arena, needle, false);
    const page = try collapse(arena, text, true);
    const at = std.mem.indexOf(u8, page.text, want.text) orelse return null;
    return page.lines[at];
}
