// SPDX-License-Identifier: Apache-2.0
//! The fenced code blocks of a Markdown page, found where CommonMark finds them. Pure: no I/O.
//!
//! The site renders a page with cmark-gfm, so a block is code on the site exactly when this reader finds it: a block that runs and is
//! not shown, or is shown and does not run, is the defect the docs tools guard (fence_test.zig holds this reader to hand-written lists of
//! what cmark-gfm finds on a corpus of pages, and docsite's fences_cmark_test.zig to cmark-gfm itself). What a fence's info string means is info.zig's; page.zig puts the two together.
//!
//! Ported from the fence reader of the README examples tool of the project this repository grew out of (tools/build/markdown/
//! markdown.zig and tools/build/readme_examples/examples.zig there, Apache-2.0, as this file is): the same lines and the same fences,
//! with the container blocks that reader did not model (block quotes, list items) and the leaf blocks that hide a fence line
//! (HTML blocks, indented code) added, so a fence in a list or a quote is found and a fence line inside HTML is not.
//!
//! Lines. A page is split on its line endings, as CommonMark's: "\n", "\r\n" or a lone "\r". A final line ending ends the last line
//! rather than starting an empty one. Lines are numbered from 1, as an editor numbers them.
//!
//! Blocks, as CommonMark 0.29 (the version cmark-gfm follows) reads them, line by line:
//! - Containers. A block quote line starts with up to three spaces and `>` (and one optional space after it); a list item starts with
//!   up to three spaces, a bullet (`-`, `+`, `*`) or an ordered marker (one to nine digits, then `.` or `)`), and whitespace or the
//!   end of the line; its later lines belong to it while they are blank or indented as far as its text. A line that matches none of
//!   the open containers ends them, except that a paragraph's text continues into such a line (a lazy line). A list item that would
//!   interrupt a paragraph must not be empty, and an ordered one must start at 1.
//! - Fences. A run of three or more backticks or tildes, indented at most three spaces in its container, opens a block; only a run of
//!   the same character, at least as long, indented at most three spaces and followed by nothing but spaces and tabs, closes it. A
//!   backtick fence's info string may not hold a backtick (that line is no fence). A block ends without a closing fence when its
//!   container ends or the page does. Each line of the block loses at most as many columns of indentation as the opening fence had
//!   bytes of it, as cmark-gfm counts (blocks.c: the fence offset is `first_nonspace - offset`): the same number, but when a container
//!   took part of a tab, whose rest is then one byte however many columns it spans.
//! - HTML blocks (the seven kinds of CommonMark 0.29): a fence line inside one is HTML, not a fence.
//! - Indented code (four columns or more, not continuing a paragraph): never a fence either.
//! - Headings, thematic breaks and setext underlines end a paragraph, so that the rules above see it end where CommonMark does.
//! Tabs count to the next multiple of four columns; a tab that a prefix takes only part of leaves its other columns as spaces.
//!
//! Not modelled, as no fence depends on them on the pages of this repository: footnote definitions (a container of cmark-gfm),
//! link reference definitions (read as paragraph text), and the GFM table extension (a table ends at a block start, which a fence is).
//! The info string is the bytes the page holds: no backslash escape or entity is decoded (CommonMark decodes them).
//!
//! Every slice a function returns either points into its input or was allocated with the allocator it was given, and may be part of a
//! larger allocation: callers pass an arena.

const std = @import("std");
const Allocator = std.mem.Allocator;

/// A line of a block's text.
pub const Line = struct {
    /// Its line in the page, from 1.
    number: usize,
    /// The line without its container prefixes and without the indentation the opening fence had (a slice of the page, or allocated
    /// when a tab was taken only in part).
    text: []const u8,
};

pub const Fence = struct {
    /// The line of the opening fence in the page, from 1.
    line: usize,
    /// The line of the closing fence; null when the block ends without one (its container ends, or the page does).
    close_line: ?usize,
    /// '`' or '~'.
    char: u8,
    /// The length of the opening run.
    length: usize,
    /// The indentation before the opening fence inside its container, as cmark-gfm counts it: bytes of spaces and tabs, a tab a
    /// container took part of counting one. What each line of the text loses, in columns, at most.
    indent: usize,
    /// The info string: the bytes after the opening run without the whitespace around them, a slice of the page, never rewritten.
    info: []const u8,
    /// The lines between the fences.
    body: []const Line,
    /// The index (in the result) of the fence whose closing line is the last line before this one's opening line that is not blank
    /// (blank once its containers' prefixes are taken off), or null when another line is.
    after: ?usize,
};

/// An HTML comment block (CommonMark's HTML block of kind 2): it starts on a line whose text, after its containers and up to three
/// spaces, starts with `<!--`, and ends on the first line from there that holds `-->`. Its lines are what a hidden-lines comment of a
/// Mojo block is read from (hidden.zig).
pub const Comment = struct {
    /// The line it starts on, from 1.
    line: usize,
    /// The line that holds its `-->`; null when its container or the page ends first.
    close_line: ?usize,
    /// Its lines without their container prefixes: the first from its `<!--` on, the others whole.
    lines: []const Line,
};

/// The fenced blocks and the HTML comment blocks of a page, each in page order.
pub const Found = struct { fences: []Fence, comments: []Comment };

/// CommonMark's whitespace: space, tab, line feed, line tabulation, form feed, carriage return.
pub fn isSpace(c: u8) bool {
    return c == ' ' or (c >= 9 and c <= 13);
}

/// `s` without leading and trailing whitespace.
pub fn strip(s: []const u8) []const u8 {
    var a: usize = 0;
    while (a < s.len and isSpace(s[a])) a += 1;
    var z = s.len;
    while (z > a and isSpace(s[z - 1])) z -= 1;
    return s[a..z];
}

/// A position in a line: its byte and its column.
const Cur = struct {
    s: []const u8,
    i: usize = 0,
    col: usize = 0,
    /// s[i] is a tab that a prefix took only part of.
    mid: bool = false,

    fn at(c: Cur, j: usize) u8 {
        return if (j < c.s.len) c.s[j] else 0;
    }

    /// The first byte from `i` on that is not a space or a tab (s.len when there is none).
    fn first(c: Cur) usize {
        var j = c.i;
        while (j < c.s.len and (c.s[j] == ' ' or c.s[j] == '\t')) j += 1;
        return j;
    }

    fn blank(c: Cur) bool {
        return c.first() == c.s.len;
    }

    /// The columns of the spaces and tabs from `i` to `first`.
    fn indent(c: Cur) usize {
        var col = c.col;
        for (c.s[c.i..c.first()]) |b| col += if (b == '\t') 4 - col % 4 else 1;
        return col - c.col;
    }

    /// Takes `n` columns of spaces and tabs; there are at least that many (`indent`).
    fn skip(c: *Cur, n: usize) void {
        var left = n;
        while (left > 0) {
            if (c.s[c.i] == ' ') {
                c.i += 1;
                c.col += 1;
                left -= 1;
                continue;
            }
            const w = 4 - c.col % 4;
            if (w > left) {
                c.col += left;
                c.mid = true;
                return;
            }
            c.i += 1;
            c.col += w;
            c.mid = false;
            left -= w;
        }
    }

    /// Takes `n` bytes that are not whitespace.
    fn advance(c: *Cur, n: usize) void {
        c.i += n;
        c.col += n;
    }

    /// The rest of the line; a tab taken in part gives its other columns as spaces.
    fn rest(c: Cur, alloc: Allocator) Allocator.Error![]const u8 {
        if (!c.mid) return c.s[c.i..];
        const pad = "   "[0 .. 4 - c.col % 4];
        return std.mem.concat(alloc, u8, &.{ pad, c.s[c.i + 1 ..] });
    }
};

/// A block quote marker at `c`: takes it (and one space after it) and says so.
fn quote(c: *Cur) bool {
    if (c.indent() > 3 or c.at(c.first()) != '>') return false;
    c.skip(c.indent());
    c.advance(1);
    const n = c.at(c.i);
    if (n == ' ' or n == '\t') c.skip(1);
    return true;
}

const Box = struct {
    kind: enum { quote, item },
    /// A list item: the columns its later lines are indented by.
    width: usize = 0,
    /// A list item whose first line held only its marker, and nothing since: a blank line ends it.
    empty: bool = false,
};

/// A list item marker at `c`, after at most three columns of indentation: takes it and the spaces after it (one, when five or more
/// follow) and returns the item, or null. `interrupt`: the item would interrupt a paragraph.
fn listItem(c: *Cur, interrupt: bool) ?Box {
    var d = c.*;
    const base = d.col;
    d.skip(d.indent());
    const r = d.s[d.i..];
    var n: usize = 0;
    var start: u32 = 1;
    if (r[0] == '-' or r[0] == '+' or r[0] == '*') {
        n = 1;
    } else {
        start = 0;
        while (n < r.len and n < 9 and std.ascii.isDigit(r[n])) : (n += 1) start = start * 10 + (r[n] - '0');
        if (n == 0 or (d.at(d.i + n) != '.' and d.at(d.i + n) != ')')) return null;
        n += 1;
    }
    // The end of the line, or a space or tab (a NUL byte is text, as any other).
    const after = d.at(d.i + n);
    if (d.i + n < d.s.len and after != ' ' and after != '\t') return null;
    d.advance(n);
    const blank = d.blank();
    if (interrupt and (blank or start != 1)) return null;
    const sp = d.indent();
    var width: usize = undefined;
    if (blank or sp >= 5) {
        width = d.col + 1 - base;
        if (!blank) d.skip(1);
    } else {
        d.skip(sp);
        width = d.col - base;
    }
    c.* = d;
    return .{ .kind = .item, .width = width, .empty = blank };
}

const Opening = struct { char: u8, length: usize, info: []const u8 };

/// The opening fence `r` (a line from its first byte that is not whitespace) is, or null.
fn opening(r: []const u8) ?Opening {
    const ch = r[0];
    if (ch != '`' and ch != '~') return null;
    var n: usize = 0;
    while (n < r.len and r[n] == ch) n += 1;
    if (n < 3) return null;
    const info = strip(r[n..]);
    if (ch == '`' and std.mem.indexOfScalar(u8, info, '`') != null) return null;
    return .{ .char = ch, .length = n, .info = info };
}

/// Whether `r` closes a block that a run of `length` `char`s opened.
fn closes(r: []const u8, char: u8, length: usize) bool {
    var n: usize = 0;
    while (n < r.len and r[n] == char) n += 1;
    if (n < length) return false;
    for (r[n..]) |b| {
        if (b != ' ' and b != '\t') return false;
    }
    return true;
}

/// How many times `r` holds `ch`, when it holds nothing else but spaces and tabs (between them only when `spaced`, after them always);
/// null when it holds another byte.
fn runOf(r: []const u8, ch: u8, spaced: bool) ?usize {
    var n: usize = 0;
    for (std.mem.trimEnd(u8, r, " \t")) |b| {
        if (b == ch) {
            n += 1;
        } else if (!spaced or (b != ' ' and b != '\t')) {
            return null;
        }
    }
    return n;
}

/// Whether `set` holds `b`.
fn in(set: []const u8, b: u8) bool {
    for (set) |x| {
        if (x == b) return true;
    }
    return false;
}

/// A thematic break: three or more `*`, `-` or `_`, spaces and tabs between them allowed.
fn thematic(r: []const u8) bool {
    return (r[0] == '*' or r[0] == '-' or r[0] == '_') and (runOf(r, r[0], true) orelse 0) >= 3;
}

/// A setext heading underline: `=`s or `-`s alone.
fn setext(r: []const u8) bool {
    return (r[0] == '=' or r[0] == '-') and runOf(r, r[0], false) != null;
}

/// An ATX heading: one to six `#`, then whitespace or the end of the line.
fn atx(r: []const u8) bool {
    var n: usize = 0;
    while (n < r.len and r[n] == '#') n += 1;
    return n >= 1 and n <= 6 and (n == r.len or r[n] == ' ' or r[n] == '\t');
}

const KIND1 = [_][]const u8{ "script", "pre", "style" };
const BLOCK_TAGS = [_][]const u8{
    "address",  "article",  "aside",      "base",     "basefont", "blockquote", "body",     "caption",  "center",
    "col",      "colgroup", "dd",         "details",  "dialog",   "dir",        "div",      "dl",       "dt",
    "fieldset", "figcaption", "figure",   "footer",   "form",     "frame",      "frameset", "h1",       "h2",
    "h3",       "h4",       "h5",         "h6",       "head",     "header",     "hr",       "html",     "iframe",
    "legend",   "li",       "link",       "main",     "menu",     "menuitem",   "nav",      "noframes", "ol",
    "optgroup", "option",   "p",          "param",    "section",  "source",     "summary",  "table",    "tbody",
    "td",       "tfoot",    "th",         "thead",    "title",    "tr",         "track",    "ul",
};

/// `t` starts with one of `names` (any case), followed by the end, whitespace, `>` or (with `slash`) `/>`.
fn tagIn(t: []const u8, names: []const []const u8, slash: bool) bool {
    for (names) |name| {
        if (!std.ascii.startsWithIgnoreCase(t, name)) continue;
        const r = t[name.len..];
        if (r.len == 0 or r[0] == ' ' or r[0] == '\t' or r[0] == '>') return true;
        if (slash and std.mem.startsWith(u8, r, "/>")) return true;
    }
    return false;
}

/// A complete HTML tag (CommonMark's open tag or closing tag) and nothing after it but spaces and tabs.
const Tag = struct {
    s: []const u8,
    i: usize = 1,

    fn eat(p: *Tag, ch: u8) bool {
        if (p.i < p.s.len and p.s[p.i] == ch) {
            p.i += 1;
            return true;
        }
        return false;
    }

    fn spaces(p: *Tag) usize {
        const from = p.i;
        while (p.i < p.s.len and isSpace(p.s[p.i])) p.i += 1;
        return p.i - from;
    }

    /// A first byte from `head`, then any from `tail` (letters always; digits too in `tail`).
    fn word(p: *Tag, head: []const u8, tail: []const u8) bool {
        if (p.i >= p.s.len or !(std.ascii.isAlphabetic(p.s[p.i]) or in(head, p.s[p.i]))) return false;
        p.i += 1;
        while (p.i < p.s.len and (std.ascii.isAlphanumeric(p.s[p.i]) or in(tail, p.s[p.i]))) p.i += 1;
        return true;
    }

    fn value(p: *Tag) bool {
        const q = p.s[p.i];
        if (q == '"' or q == '\'') {
            const end = std.mem.indexOfScalarPos(u8, p.s, p.i + 1, q) orelse return false;
            p.i = end + 1;
            return true;
        }
        const from = p.i;
        while (p.i < p.s.len and !isSpace(p.s[p.i]) and std.mem.indexOfScalar(u8, "\"'=<>`", p.s[p.i]) == null) p.i += 1;
        return p.i > from;
    }

    /// Whitespace, an attribute name, and `= value` when one follows; or nothing taken and false.
    fn attribute(p: *Tag) bool {
        const save = p.i;
        if (p.spaces() == 0 or !p.word("_:", "_.:-")) {
            p.i = save;
            return false;
        }
        const named = p.i;
        _ = p.spaces();
        if (!p.eat('=')) {
            p.i = named;
            return true;
        }
        _ = p.spaces();
        if (p.i >= p.s.len or !p.value()) p.i = named;
        return true;
    }

    fn complete(r: []const u8) bool {
        var p = Tag{ .s = r };
        const closing = p.eat('/');
        if (!p.word("", "-")) return false;
        if (!closing) {
            while (p.attribute()) {}
        }
        _ = p.spaces();
        if (!closing) _ = p.eat('/');
        if (!p.eat('>')) return false;
        _ = p.spaces();
        return p.i == r.len;
    }
};

/// The kind (1 to 7) of the HTML block `r` starts, or null; kind 7 only when not `in_paragraph`.
fn htmlStart(r: []const u8, in_paragraph: bool) ?u8 {
    if (r[0] != '<') return null;
    const t = r[1..];
    if (tagIn(t, &KIND1, false)) return 1;
    if (std.mem.startsWith(u8, t, "!--")) return 2;
    if (std.mem.startsWith(u8, t, "?")) return 3;
    if (t.len >= 2 and t[0] == '!' and std.ascii.isUpper(t[1])) return 4;
    if (std.mem.startsWith(u8, t, "![CDATA[")) return 5;
    if (tagIn(if (std.mem.startsWith(u8, t, "/")) t[1..] else t, &BLOCK_TAGS, true)) return 6;
    if (!in_paragraph and Tag.complete(r)) return 7;
    return null;
}

/// Whether line `r` ends an HTML block of kind 1 to 5.
fn htmlEnds(kind: u8, r: []const u8) bool {
    if (kind == 1) {
        inline for (KIND1) |name| {
            if (std.ascii.indexOfIgnoreCase(r, "</" ++ name ++ ">") != null) return true;
        }
        return false;
    }
    const end = [_][]const u8{ "-->", "?>", ">", "]]>" };
    return std.mem.indexOf(u8, r, end[kind - 2]) != null;
}

const Leaf = union(enum) { none, paragraph, code, html: u8, fence: usize };

const Scan = struct {
    alloc: Allocator,
    boxes: std.ArrayList(Box) = .empty,
    leaf: Leaf = .none,
    out: std.ArrayList(Fence) = .empty,
    /// The lines of the open fence.
    body: std.ArrayList(Line) = .empty,
    /// The fence whose closing line is the last line that was not blank, if one is.
    last_close: ?usize = null,
    comments: std.ArrayList(Comment) = .empty,
    /// The lines of the open comment.
    comment_lines: std.ArrayList(Line) = .empty,

    /// Ends the open comment: `close` is the line of its `-->`, null when it ends without one.
    fn endComment(self: *Scan, close: ?usize) void {
        const k = &self.comments.items[self.comments.items.len - 1];
        k.close_line = close;
        k.lines = self.comment_lines.items;
        self.comment_lines = .empty;
        self.leaf = .none;
    }

    fn endFence(self: *Scan, fi: usize) void {
        self.out.items[fi].body = self.body.items;
        self.body = .empty;
        self.leaf = .none;
    }

    /// The number of open containers `c`'s line continues, taking their prefixes.
    fn match(self: *Scan, c: *Cur) usize {
        for (self.boxes.items, 0..) |b, k| {
            switch (b.kind) {
                .quote => if (!quote(c)) return k,
                .item => {
                    // An item whose first line held only its marker ends at a blank line (it begins with one blank line at most);
                    // otherwise a blank line continues it, as does a line indented as far as its text. CommonMark tests the
                    // indentation first, so a blank line keeps the whitespace past the item's width.
                    if (b.empty and c.blank()) return k;
                    if (c.indent() >= b.width) {
                        c.skip(b.width);
                    } else if (c.blank()) {
                        c.skip(c.indent());
                    } else return k;
                },
            }
        }
        return self.boxes.items.len;
    }

    /// Opens container `b` inside the innermost one, which then holds something.
    fn push(self: *Scan, b: Box) Allocator.Error!void {
        if (self.boxes.items.len > 0) self.boxes.items[self.boxes.items.len - 1].empty = false;
        try self.boxes.append(self.alloc, b);
    }

    /// Ends the containers the line did not continue, and the leaf block, once per line.
    fn close(self: *Scan, matched: usize, closed: *bool) void {
        if (closed.*) return;
        self.boxes.shrinkRetainingCapacity(matched);
        self.leaf = .none;
        closed.* = true;
    }

    fn line(self: *Scan, number: usize, s: []const u8) Allocator.Error!void {
        var c = Cur{ .s = s };
        const matched = self.match(&c);
        const all = matched == self.boxes.items.len;
        const prev = self.last_close;
        if (!c.blank()) self.last_close = null;
        switch (self.leaf) {
            .fence => |fi| {
                if (all) return self.fenceLine(fi, number, &c);
                self.endFence(fi);
            },
            .html => |kind| {
                if (all and !(kind >= 6 and c.blank())) {
                    const ends = kind <= 5 and htmlEnds(kind, c.s[c.i..]);
                    if (kind == 2) {
                        try self.comment_lines.append(self.alloc, .{ .number = number, .text = try c.rest(self.alloc) });
                        if (ends) self.endComment(number);
                    } else if (ends) self.leaf = .none;
                    return;
                }
                if (kind == 2) self.endComment(null) else self.leaf = .none;
            },
            .code => {
                if (all and (c.blank() or c.indent() >= 4)) return;
                self.leaf = .none;
            },
            .none, .paragraph => {},
        }
        try self.open(&c, number, matched, all, prev);
        if (!c.blank() and self.boxes.items.len > 0) self.boxes.items[self.boxes.items.len - 1].empty = false;
    }

    fn fenceLine(self: *Scan, fi: usize, number: usize, c: *Cur) Allocator.Error!void {
        const f = &self.out.items[fi];
        if (c.indent() < 4 and closes(c.s[c.first()..], f.char, f.length)) {
            f.close_line = number;
            self.last_close = fi;
            self.endFence(fi);
            return;
        }
        c.skip(@min(c.indent(), f.indent));
        try self.body.append(self.alloc, .{ .number = number, .text = try c.rest(self.alloc) });
    }

    /// The blocks that start on the line, after the containers it continues.
    fn open(self: *Scan, c: *Cur, number: usize, matched: usize, all: bool, prev: ?usize) Allocator.Error!void {
        var closed = false;
        while (true) {
            const ind = c.indent();
            const r = c.s[c.first()..];
            if (r.len == 0 or ind >= 4) break;
            const interrupt = self.leaf == .paragraph and all;
            if (r[0] == '>') {
                self.close(matched, &closed);
                _ = quote(c);
                try self.push(.{ .kind = .quote });
                continue;
            }
            if (opening(r)) |o| {
                self.close(matched, &closed);
                try self.out.append(self.alloc, .{
                    .line = number,
                    .close_line = null,
                    .char = o.char,
                    .length = o.length,
                    .indent = c.first() - c.i,
                    .info = o.info,
                    .body = &.{},
                    .after = prev,
                });
                self.leaf = .{ .fence = self.out.items.len - 1 };
                return;
            }
            // Kind 7 cannot interrupt a paragraph, nor start on a paragraph's lazy line.
            if (htmlStart(r, self.leaf == .paragraph)) |kind| {
                self.close(matched, &closed);
                const ends = kind <= 5 and htmlEnds(kind, r);
                if (!ends) self.leaf = .{ .html = kind };
                if (kind == 2) {
                    try self.comments.append(self.alloc, .{ .line = number, .close_line = null, .lines = &.{} });
                    try self.comment_lines.append(self.alloc, .{ .number = number, .text = r });
                    if (ends) self.endComment(number);
                }
                return;
            }
            if (interrupt and setext(r)) {
                self.leaf = .none;
                return;
            }
            if (atx(r) or thematic(r)) {
                self.close(matched, &closed);
                return;
            }
            if (listItem(c, interrupt)) |box| {
                self.close(matched, &closed);
                try self.push(box);
                continue;
            }
            break;
        }
        if (c.blank()) return self.close(matched, &closed);
        // Text: a paragraph's next line (lazy when containers were left unmatched), or a new paragraph or indented code.
        if (self.leaf == .paragraph) return;
        const indented = c.indent() >= 4;
        self.close(matched, &closed);
        self.leaf = if (indented) .code else .paragraph;
    }
};

/// Every fenced block of `page`, in page order.
pub fn find(alloc: Allocator, page: []const u8) Allocator.Error![]Fence {
    return (try findAll(alloc, page)).fences;
}

/// Every fenced block and every HTML comment block of `page`, in page order.
pub fn findAll(alloc: Allocator, page: []const u8) Allocator.Error!Found {
    var scan = Scan{ .alloc = alloc };
    var start: usize = 0;
    var number: usize = 1;
    var i: usize = 0;
    while (i < page.len) : (i += 1) {
        const ch = page[i];
        if (ch != '\n' and ch != '\r') continue;
        try scan.line(number, page[start..i]);
        number += 1;
        if (ch == '\r' and i + 1 < page.len and page[i + 1] == '\n') i += 1;
        start = i + 1;
    }
    if (start < page.len) try scan.line(number, page[start..]);
    switch (scan.leaf) {
        .fence => |fi| scan.endFence(fi),
        .html => |kind| if (kind == 2) scan.endComment(null),
        else => {},
    }
    return .{ .fences = scan.out.items, .comments = scan.comments.items };
}
