// SPDX-License-Identifier: Apache-2.0
//! A diagram: the text of a ```` ```diagram ```` fenced block, a small description of boxes on a grid and arrows between them, and the
//! inline SVG it is drawn as (render.zig puts it where the block was). The port of the diagrams of the tierstore site
//! (crates/tierstore/site/tools/diagram.ts): the same description, the same refusals with the same messages, and the same bytes out.
//! No script, no style attribute, no id; the look is CSS classes of the site's style sheet.
//!
//!     alt: <one sentence that says what the picture shows; it is the caption under the picture, which a screen reader reads>
//!     node <id> <column 0-2> <row, in halves> "<label>" "<second line>" [plain|main|hot|remote|ghost]
//!     edge <from> <to> "<label>" [both] [dashed]
//!
//! A node is a box on the grid (three columns, rows of any number of halves). An edge is an arrow from one box to another: sideways
//! between columns, up or down within a column; `both` has a head at each end, `dashed` marks what happens in the background (a copy, an
//! eviction). A line is split into words at white space, and "a quoted string" is one word. Blank lines are skipped.
//!
//! What is refused, each as `diagram: <name>: <why>`: a line that is none of the three; a second alt line, or none; a node with fewer than
//! six or more than seven words; a column that is not 0, 1 or 2; a row that is not a number of halves from 0, or is past row 100; a node
//! name that is not a lower-case word (`[a-z][a-z0-9-]*`) or is used twice; a kind not in the list; a label longer than 11 characters or
//! a second line longer than 15 (what fits the box at the size they are drawn); two nodes on one place; an edge with fewer than four
//! words, a flag other than `both` and `dashed`, a label longer than 10 characters (what fits between two columns), an end that names no
//! node, or both ends one node; no node at all; and text that is not UTF-8. A diagram that cannot be drawn is so an error of the page.
//!
//! Characters are counted as the TypeScript counts them, in UTF-16 units (a character outside the Basic Multilingual Plane is two), and
//! white space is JavaScript's (`\s`: ASCII's, no-break space, the Unicode space separators, the line and paragraph separators and the
//! byte order mark). Where this port is narrower than the TypeScript: the text must be UTF-8; a column and a row are decimal numbers,
//! `[0-9]+` or `[0-9]+.[0-9]+`, of an exact number of halves (JavaScript's `Number` also reads forms such as `0x1`, `0b1`, `0o7`, `1e0`,
//! `+1`, `-0`, `.5`, `5.`, `" 1"` and the empty word, and rounds digits such as `0.50000000000000000001` to a half); and a row is at most
//! 100. A picture whose boxes are all left out (an icon of ghosts) is as tall as one row; the TypeScript writes a height of `-Infinity`
//! there. Not ported: the TypeScript's `describeDiagram` (the raw copy of a page keeps the block as its text) and its `caption = false`
//! argument (only ever passed with the icon, where it has no effect).
//!
//! `theme`, `contrast` and `belowContrast`: the colour pairs a diagram's classes are to be drawn with, copied by hand from the tierstore
//! site's style sheet, and the 4.5:1 check they are held to. docsite's own style sheet, assets/site.css, draws the diagrams with these
//! colours (layout_test.zig holds each of them to it).
//!
//! Pure: no I/O, no clock, no map; the same text gives the same bytes. Numbers are written as JavaScript's `String(Math.round(n * 10) / 10)`
//! writes them, and the length of an arrow is V8's `Math.hypot`, so the bytes equal the TypeScript's.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;

/// The look of a box: a CSS class `dg-<kind>`.
pub const Kind = enum { plain, main, hot, remote, ghost };

pub const Node = struct {
    id: []const u8,
    /// 0 to `columns - 1`.
    col: u32,
    /// The row in halves: 3 is row 1.5.
    halves: u32,
    label: []const u8,
    sub: []const u8,
    kind: Kind,
};

pub const Edge = struct {
    from: []const u8,
    to: []const u8,
    label: []const u8,
    /// A head at each end.
    both: bool,
    /// Drawn dashed: what happens in the background.
    dashed: bool,
};

/// A description that can be drawn: every edge names two nodes, and no two nodes share a place.
pub const Diagram = struct {
    alt: []const u8,
    nodes: []const Node,
    edges: []const Edge,
};

/// The most characters a box's label and second line may have: what fits the box at the size they are drawn.
pub const max_label = 11;
pub const max_sub = 15;
/// The most characters an arrow's label may have: what fits between two columns.
pub const max_edge_label = 10;
pub const columns = 3;
/// The last row a node may be on.
pub const max_row = 100;

/// A description read: the diagram, or why it cannot be drawn.
pub const Parsed = union(enum) { diagram: Diagram, refused: []const u8 };

fn refuse(alloc: Allocator, name: []const u8, comptime fmt: []const u8, args: anytype) Allocator.Error!Parsed {
    return .{ .refused = try std.fmt.allocPrint(alloc, "diagram: {s}: " ++ fmt, .{name} ++ args) };
}

/// `src` read, `name` (the page) in each refusal. What it returns, and what it holds, was allocated with `alloc` or points into `src`.
pub fn parse(alloc: Allocator, src: []const u8, name: []const u8) Allocator.Error!Parsed {
    if (!std.unicode.utf8ValidateSlice(src)) return refuse(alloc, name, "the text is not UTF-8", .{});
    var alt: ?[]const u8 = null;
    var nodes = std.ArrayList(Node).empty;
    var edges = std.ArrayList(Edge).empty;
    var lines = std.mem.splitScalar(u8, src, '\n');
    while (lines.next()) |raw| {
        const line = trim(raw);
        if (line.len == 0) continue;
        if (altText(line)) |caption| {
            if (alt != null) return refuse(alloc, name, "two alt lines", .{});
            alt = caption;
            continue;
        }
        var w = std.ArrayList([]const u8).empty;
        var it = Words{ .rest = line };
        while (it.next()) |word| try w.append(alloc, word);
        const words = w.items;
        if (std.mem.eql(u8, words[0], "node")) {
            if (words.len < 6 or words.len > 7) {
                return refuse(alloc, name, "a node is: node id column row \"label\" \"second line\" [kind], not \"{s}\"", .{line});
            }
            const id, const col, const row, const label, const sub = words[1..6].*;
            const kind_word = if (words.len == 7) words[6] else "plain";
            const c = halves(col);
            if (c == null or c.? % 2 != 0 or c.? / 2 >= columns) {
                return refuse(alloc, name, "node {s} is in column {s}, not 0 to {d}", .{ id, col, columns - 1 });
            }
            const r = halves(row) orelse return refuse(alloc, name, "node {s} is in row {s}, not a number of halves from 0", .{ id, row });
            if (r > max_row * 2) return refuse(alloc, name, "node {s} is in row {s}, past the last row, {d}", .{ id, row, max_row });
            if (!isId(id) or find(nodes.items, id) != null) {
                return refuse(alloc, name, "node name {s} is not a lower-case word or is used twice", .{id});
            }
            const kind = std.meta.stringToEnum(Kind, kind_word) orelse {
                return refuse(alloc, name, "node {s} is of kind {s}, not one of plain, main, hot, remote, ghost", .{ id, kind_word });
            };
            if (utf16Len(label) > max_label or utf16Len(sub) > max_sub) {
                return refuse(alloc, name, "node {s} has words too long for its box ({d} and {d} characters)", .{ id, max_label, max_sub });
            }
            for (nodes.items) |n| {
                if (n.col == c.? / 2 and n.halves == r) return refuse(alloc, name, "node {s} is on the place of another", .{id});
            }
            try nodes.append(alloc, .{ .id = id, .col = c.? / 2, .halves = r, .label = label, .sub = sub, .kind = kind });
        } else if (std.mem.eql(u8, words[0], "edge")) {
            if (words.len < 4) return refuse(alloc, name, "an edge is: edge from to \"label\" [both] [dashed], not \"{s}\"", .{line});
            var e = Edge{ .from = words[1], .to = words[2], .label = words[3], .both = false, .dashed = false };
            for (words[4..]) |f| {
                if (std.mem.eql(u8, f, "both")) {
                    e.both = true;
                } else if (std.mem.eql(u8, f, "dashed")) {
                    e.dashed = true;
                } else {
                    return refuse(alloc, name, "an edge flag is both or dashed, not {s}", .{f});
                }
            }
            if (utf16Len(e.label) > max_edge_label) {
                return refuse(alloc, name, "the label \"{s}\" is longer than {d} characters", .{ e.label, max_edge_label });
            }
            try edges.append(alloc, e);
        } else {
            return refuse(alloc, name, "cannot read \"{s}\"", .{line});
        }
    }
    const caption = alt orelse return refuse(alloc, name, "no alt line", .{});
    if (nodes.items.len == 0) return refuse(alloc, name, "no nodes", .{});
    for (edges.items) |e| {
        for ([_][]const u8{ e.from, e.to }) |end| {
            if (find(nodes.items, end) == null) return refuse(alloc, name, "an edge names {s}, which is no node", .{end});
        }
        if (std.mem.eql(u8, e.from, e.to)) return refuse(alloc, name, "an edge from {s} to itself", .{e.from});
    }
    return .{ .diagram = .{ .alt = caption, .nodes = nodes.items, .edges = edges.items } };
}

/// The caption of an alt line (`^alt:\s*(.+)$`): what follows `alt:` and the white space after it, when that is not empty and holds no
/// line terminator; else null.
fn altText(line: []const u8) ?[]const u8 {
    if (!std.mem.startsWith(u8, line, "alt:")) return null;
    const rest = trim(line[4..]);
    if (rest.len == 0) return null;
    for ([_][]const u8{ "\r", "\u{2028}", "\u{2029}" }) |end| {
        if (std.mem.indexOf(u8, rest, end) != null) return null;
    }
    return rest;
}

/// The words of a line, each a run of characters that are not white space or "a quoted string" (without its quotes); a `"` with no
/// closing one is a character of a word.
const Words = struct {
    rest: []const u8,

    fn next(self: *Words) ?[]const u8 {
        const s = trim(self.rest);
        if (s.len == 0) return null;
        if (s[0] == '"') {
            if (std.mem.indexOfScalarPos(u8, s, 1, '"')) |close| {
                self.rest = s[close + 1 ..];
                return s[1..close];
            }
        }
        var end: usize = 0;
        while (end < s.len and !isSpace(decode(s, end).cp)) end += decode(s, end).len;
        self.rest = s[end..];
        return s[0..end];
    }
};

/// `s` as a count of halves, when it is `[0-9]+` or `[0-9]+.[0-9]+` and a whole number of halves; else null. A number too large for any
/// grid counts as 2,000,000 halves.
fn halves(s: []const u8) ?u32 {
    const dot = std.mem.indexOfScalar(u8, s, '.');
    const whole = s[0 .. dot orelse s.len];
    const frac = if (dot) |d| s[d + 1 ..] else "0";
    if (whole.len == 0 or frac.len == 0) return null;
    var v: u32 = 0;
    for (whole) |c| {
        if (!std.ascii.isDigit(c)) return null;
        v = @min(v *| 10 +| (c - '0'), 1_000_000);
    }
    for (frac) |c| {
        if (!std.ascii.isDigit(c)) return null;
    }
    const rest = std.mem.trimRight(u8, frac, "0");
    if (rest.len == 0) return v * 2;
    if (std.mem.eql(u8, rest, "5")) return v * 2 + 1;
    return null;
}

/// `[a-z][a-z0-9-]*`.
fn isId(s: []const u8) bool {
    if (s.len == 0) return false;
    switch (s[0]) {
        'a'...'z' => {},
        else => return false,
    }
    for (s[1..]) |c| switch (c) {
        'a'...'z', '0'...'9', '-' => {},
        else => return false,
    };
    return true;
}

fn find(nodes: []const Node, id: []const u8) ?Node {
    for (nodes) |n| {
        if (std.mem.eql(u8, n.id, id)) return n;
    }
    return null;
}

/// A code point of UTF-8 `s` that starts at `i`, and its length in bytes. `s` is valid UTF-8 (parse checked it).
fn decode(s: []const u8, i: usize) struct { cp: u21, len: u3 } {
    const b = s[i];
    if (b < 0x80) return .{ .cp = b, .len = 1 };
    if (b < 0xe0) return .{ .cp = @as(u21, b & 0x1f) << 6 | (s[i + 1] & 0x3f), .len = 2 };
    if (b < 0xf0) return .{ .cp = @as(u21, b & 0x0f) << 12 | @as(u21, s[i + 1] & 0x3f) << 6 | (s[i + 2] & 0x3f), .len = 3 };
    return .{ .cp = @as(u21, b & 0x07) << 18 | @as(u21, s[i + 1] & 0x3f) << 12 | @as(u21, s[i + 2] & 0x3f) << 6 | (s[i + 3] & 0x3f), .len = 4 };
}

/// JavaScript's white space and line terminators, what `\s` and `trim` take.
fn isSpace(cp: u21) bool {
    return switch (cp) {
        0x09...0x0d, 0x20, 0xa0, 0x1680, 0x2000...0x200a, 0x2028, 0x2029, 0x202f, 0x205f, 0x3000, 0xfeff => true,
        else => false,
    };
}

/// `s` without the white space at either end.
fn trim(s: []const u8) []const u8 {
    var start: ?usize = null;
    var end: usize = 0;
    var i: usize = 0;
    while (i < s.len) {
        const c = decode(s, i);
        if (!isSpace(c.cp)) {
            if (start == null) start = i;
            end = i + c.len;
        }
        i += c.len;
    }
    const b = start orelse return "";
    return s[b..end];
}

/// The length of `s` in UTF-16 units, JavaScript's `length`.
fn utf16Len(s: []const u8) usize {
    var n: usize = 0;
    var i: usize = 0;
    while (i < s.len) {
        const len = decode(s, i).len;
        n += if (len == 4) 2 else 1;
        i += len;
    }
    return n;
}

/// How the picture is drawn: `page`, in a figure of its own with the caption under it; `icon`, the small form for a card, with the boxes
/// and arrows and no words and no ghost boxes (the card's title and text say what they are).
pub const Form = enum { page, icon };

// The grid, in the units of the viewBox.
const box_w = 128;
const box_h = 62;
const col_gap = 92;
const row_gap = 44;
const pad = 8;
/// Room right of the last column for the label of a vertical edge there ("miss/write").
const right_label = 72;
const head_len = 8;
/// Between a box and the end of an arrow.
const gap = 2;

/// Whether `n` is drawn in `form`.
fn kept(n: Node, form: Form) bool {
    return form == .page or n.kind != .ghost;
}

/// The node `id` when it is drawn in `form`.
fn drawn(d: Diagram, id: []const u8, form: Form) ?Node {
    const n = find(d.nodes, id).?;
    return if (kept(n, form)) n else null;
}

/// The top left corner of a node's box.
fn corner(n: Node) struct { x: f64, y: f64 } {
    return .{ .x = @floatFromInt(pad + n.col * (box_w + col_gap)), .y = @floatFromInt(pad + n.halves * ((box_h + row_gap) / 2)) };
}

/// An arrow from the side of one box to the side of another.
const Arrow = struct {
    x1: f64,
    y1: f64,
    x2: f64,
    y2: f64,
    vertical: bool,

    fn between(a: Node, b: Node) Arrow {
        const pa = corner(a);
        const pb = corner(b);
        if (a.col == b.col) {
            const down = b.halves > a.halves;
            return .{
                .x1 = pa.x + box_w / 2,
                .x2 = pa.x + box_w / 2,
                .y1 = if (down) pa.y + box_h else pa.y,
                .y2 = if (down) pb.y else pb.y + box_h,
                .vertical = true,
            };
        }
        const right = b.col > a.col;
        return .{
            .x1 = if (right) pa.x + box_w else pa.x,
            .x2 = if (right) pb.x else pb.x + box_w,
            .y1 = pa.y + box_h / 2,
            .y2 = pb.y + box_h / 2,
            .vertical = false,
        };
    }
};

/// V8's `Math.hypot(a, b)` for finite `a` and `b`, not both 0: the sum of the squares scaled by the larger, with Kahan's compensation.
fn hypot(a: f64, b: f64) f64 {
    const max = @max(@abs(a), @abs(b));
    var sum: f64 = 0;
    var compensation: f64 = 0;
    for ([_]f64{ @abs(a), @abs(b) }) |v| {
        const n = v / max;
        const summand = n * n - compensation;
        const preliminary = sum + summand;
        compensation = (preliminary - sum) - summand;
        sum = preliminary;
    }
    return @sqrt(sum) * max;
}

/// `x` as JavaScript's `String(Math.round(x * 10) / 10)` writes it, for an `x` from 0 (every point of the picture is).
fn num(w: *Writer, x: f64) Writer.Error!void {
    const t = x * 10;
    const f = @floor(t);
    // Math.round: the nearest whole number, a half up.
    const k: u64 = @intFromFloat(if (t - f >= 0.5) f + 1 else f);
    try w.print("{d}", .{k / 10});
    if (k % 10 != 0) try w.print(".{d}", .{k % 10});
}

/// `s` with `&`, `<`, `>` and `"` written as entities.
fn text(w: *Writer, s: []const u8) Writer.Error!void {
    for (s) |c| switch (c) {
        '&' => try w.writeAll("&amp;"),
        '<' => try w.writeAll("&lt;"),
        '>' => try w.writeAll("&gt;"),
        '"' => try w.writeAll("&quot;"),
        else => try w.writeByte(c),
    };
}

/// An arrowhead whose tip is at (x, y) and that points along (dx, dy), a unit vector.
fn head(w: *Writer, x: f64, y: f64, dx: f64, dy: f64) Writer.Error!void {
    const bx = x - dx * head_len;
    const by = y - dy * head_len;
    const px = -dy * (head_len / 2);
    const py = dx * (head_len / 2);
    try w.writeAll("<polygon class=\"dg-head\" points=\"");
    for ([_][2]f64{ .{ x, y }, .{ bx + px, by + py }, .{ bx - px, by - py } }, 0..) |p, i| {
        if (i > 0) try w.writeByte(' ');
        try num(w, p[0]);
        try w.writeByte(',');
        try num(w, p[1]);
    }
    try w.writeAll("\"></polygon>");
}

/// The picture of `d` as HTML: a `<figure>` holding the SVG, written to `w`. Its last byte is the `>` of `</figure>`.
pub fn write(w: *Writer, d: Diagram, form: Form) Writer.Error!void {
    var halves_max: u32 = 0;
    for (d.nodes) |n| {
        if (kept(n, form)) halves_max = @max(halves_max, n.halves);
    }
    try w.writeAll(switch (form) {
        .page => "<figure class=\"diagram\">\n<div class=\"diagram-scroll\" role=\"group\" aria-label=\"Diagram; on a narrow screen it " ++
            "scrolls sideways\" tabindex=\"0\">\n",
        .icon => "<figure class=\"diagram diagram-icon\">\n",
    });
    try w.print("<svg class=\"diagram-svg\" viewBox=\"0 0 {d} {d}\" aria-hidden=\"true\" focusable=\"false\">\n", .{
        pad * 2 + right_label + columns * box_w + (columns - 1) * col_gap,
        pad * 2 + box_h + halves_max * ((box_h + row_gap) / 2),
    });
    // The arrows, then the boxes over their ends, then the labels of the arrows over both.
    for (d.edges) |e| {
        const a = drawn(d, e.from, form) orelse continue;
        const b = drawn(d, e.to, form) orelse continue;
        const l = Arrow.between(a, b);
        const len = hypot(l.x2 - l.x1, l.y2 - l.y1);
        const dx = (l.x2 - l.x1) / len;
        const dy = (l.y2 - l.y1) / len;
        // The line stops where the head starts, so the line does not show through it.
        const start: f64 = if (e.both) head_len + gap else gap;
        try w.writeAll(if (e.dashed) "<g class=\"dg-edge dg-edge-dashed\"><path class=\"dg-line dg-dashed\" d=\"M" else "<g class=\"dg-edge\"><path class=\"dg-line\" d=\"M");
        try num(w, l.x1 + dx * start);
        try w.writeByte(' ');
        try num(w, l.y1 + dy * start);
        try w.writeAll(" L");
        try num(w, l.x2 - dx * (head_len + gap));
        try w.writeByte(' ');
        try num(w, l.y2 - dy * (head_len + gap));
        try w.writeAll("\"></path>");
        try head(w, l.x2 - dx * gap, l.y2 - dy * gap, dx, dy);
        if (e.both) try head(w, l.x1 + dx * gap, l.y1 + dy * gap, -dx, -dy);
        try w.writeAll("</g>\n");
    }
    for (d.nodes) |n| {
        if (!kept(n, form)) continue;
        const p = corner(n);
        try w.print("<g class=\"dg-node dg-{s}\"><rect x=\"", .{@tagName(n.kind)});
        try num(w, p.x);
        try w.writeAll("\" y=\"");
        try num(w, p.y);
        try w.print("\" width=\"{d}\" height=\"{d}\" rx=\"4\"></rect>", .{ box_w, box_h });
        if (form == .page) {
            for ([_]struct { []const u8, []const u8, f64 }{ .{ "dg-name", n.label, 27 }, .{ "dg-sub", n.sub, 47 } }) |line| {
                try w.print("<text class=\"{s}\" x=\"", .{line[0]});
                try num(w, p.x + box_w / 2);
                try w.writeAll("\" y=\"");
                try num(w, p.y + line[2]);
                try w.writeAll("\" text-anchor=\"middle\">");
                try text(w, line[1]);
                try w.writeAll("</text>");
            }
        }
        try w.writeAll("</g>\n");
    }
    if (form == .page) {
        for (d.edges) |e| {
            const l = Arrow.between(find(d.nodes, e.from).?, find(d.nodes, e.to).?);
            const mx = (l.x1 + l.x2) / 2;
            const my = (l.y1 + l.y2) / 2;
            try w.writeAll("<text class=\"dg-edge-label\" x=\"");
            if (l.vertical) {
                try num(w, mx + 9);
                try w.writeAll("\" y=\"");
                try num(w, my + 5);
                try w.writeAll("\">");
            } else {
                try num(w, mx);
                try w.writeAll("\" y=\"");
                try num(w, my - 7);
                try w.writeAll("\" text-anchor=\"middle\">");
            }
            try text(w, e.label);
            try w.writeAll("</text>\n");
        }
    }
    try w.writeAll("</svg>\n");
    switch (form) {
        .page => {
            try w.writeAll("</div>\n<p class=\"diagram-hint\">Swipe sideways to see the whole picture.</p>\n<figcaption>");
            try text(w, d.alt);
            try w.writeAll("</figcaption>\n</figure>");
        },
        .icon => try w.writeAll("</figure>"),
    }
}

/// A colour, `0xrrggbb`.
pub const Rgb = u24;

/// Words of one colour drawn on another, and what they are.
pub const Pair = struct { what: []const u8, fg: Rgb, bg: Rgb };

/// The least contrast a pair may have: WCAG's AA for text.
pub const min_contrast = 4.5;

/// The colour pairs of a diagram in the site's light theme (the colours of the tierstore site, where these diagrams were first drawn):
/// the words of each kind of box on its fill, an arrow's label and a dashed arrow on the page.
pub const theme = [_]Pair{
    .{ .what = "name on a plain box", .fg = 0x0b0b0a, .bg = 0xffffff },
    .{ .what = "second line on a plain box", .fg = 0x566a7f, .bg = 0xffffff },
    .{ .what = "name on the main box", .fg = 0xe8eef4, .bg = 0x14283a },
    .{ .what = "second line on the main box", .fg = 0x9fb2c6, .bg = 0x14283a },
    .{ .what = "name on the hot box", .fg = 0x0b0b0a, .bg = 0xfff1e6 },
    .{ .what = "second line on the hot box", .fg = 0x566a7f, .bg = 0xfff1e6 },
    .{ .what = "second line on the remote box", .fg = 0x566a7f, .bg = 0xf1f5f8 },
    .{ .what = "second line on a ghost box (freed space)", .fg = 0x566a7f, .bg = 0xfbfcfd },
    .{ .what = "an arrow label", .fg = 0x26323f, .bg = 0xfbfcfd },
    .{ .what = "a dashed arrow on the page", .fg = 0xb93a12, .bg = 0xfbfcfd },
};

/// WCAG's relative luminance of `c`.
fn luminance(c: Rgb) f64 {
    var sum: f64 = 0;
    for ([_]f64{ 0.2126, 0.7152, 0.0722 }, [_]u5{ 16, 8, 0 }) |weight, shift| {
        const v = @as(f64, @floatFromInt((c >> shift) & 0xff)) / 255;
        sum += weight * (if (v <= 0.03928) v / 12.92 else std.math.pow(f64, (v + 0.055) / 1.055, 2.4));
    }
    return sum;
}

/// WCAG's contrast ratio of two colours, from 1 to 21.
pub fn contrast(a: Rgb, b: Rgb) f64 {
    const la = luminance(a);
    const lb = luminance(b);
    return (@max(la, lb) + 0.05) / (@min(la, lb) + 0.05);
}

/// The first of `pairs` under `min_contrast`, which is refused; null when every pair is at least that.
pub fn belowContrast(pairs: []const Pair) ?Pair {
    for (pairs) |p| {
        if (contrast(p.fg, p.bg) < min_contrast) return p;
    }
    return null;
}
