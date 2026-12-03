//! An error with its location and source, as starlark-rust renders a diagnostic: starlark_syntax/src/span_display.rs cuts the
//! lines of the span out of the file and hands them, with one unlabelled primary annotation, to annotate-snippets 0.12.18's plain
//! renderer (`Renderer::plain()`, no folding). This is a port of that renderer for the one shape starlark-rust gives it:
//!
//!     error: <message>
//!      --> <file>:<line>:<column>
//!       |
//!     1 | <the source line>
//!       |     ^^^^
//!
//! A span over several lines draws them all, with a `/` or `_^` where it starts and `|_^` under its last character. Tabs show as
//! four spaces and control characters as their U+24xx pictures; a line wider than the 140-column terminal is cut to a window
//! around the span with `...` at the cuts. The column after the file name counts characters; carets count display columns, a
//! wide (East Asian or emoji) character two and a combining mark none, by the ranges in `wide` and `zero_width` (the common blocks
//! of Unicode's tables, not every code point of them). No newline follows the last line (the caller writes it).

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;

pub const Error = Writer.Error || Allocator.Error;

/// The terminal width of `Renderer::plain()`.
const term_width = 140;

/// Renders `message` (one line, or several) at the span `begin..end` of `src`, whose file is `filename`. The span is on
/// character boundaries and `begin <= end <= src.len`. Everything allocated lives in `gpa` (an arena is expected).
pub fn render(gpa: Allocator, w: *Writer, filename: []const u8, src: []const u8, begin: usize, end: usize, message: []const u8) Error!void {
    // span_display.rs: the source is the whole lines from the span's first to its last, with their newlines.
    const first = if (std.mem.lastIndexOfScalar(u8, src[0..begin], '\n')) |i| i + 1 else 0;
    const last = if (std.mem.indexOfScalarPos(u8, src, end, '\n')) |i| i + 1 else src.len;
    const source = src[first..last];
    const lines = try splitLines(gpa, source, std.mem.count(u8, src[0..begin], "\n") + 1);
    const start = begin - first;
    const stop = end - first;

    // The span's ends as a line, a character column and a display column (annotate-snippets source_map.rs).
    const ls = info(lines, start);
    var lo = loc(lines, ls, start);
    if (start - lines[ls].start > lines[ls].text.len) lo.char += 1;
    var hi = lo;
    if (start != stop) {
        const he = info(lines, stop);
        hi = loc(lines, he, stop);
        if (ls != he and stop > lines[he].end - lines[he].eol) {
            hi.char += 1;
            hi.display += 1;
        }
    }
    if (lo.display == hi.display and lo.line == hi.line) hi.display += 1;
    const single = lo.line == hi.line;

    const n = digits(lines[lines.len - 1].idx);
    const bar = n + 3;
    const code_offset = if (single) n + 3 else n + 5;
    const margin = Margin.of(lines, lo, hi, single, code_offset);

    // Each row is allocated with room for all it holds: the cells written below cannot fail.
    var rows: Rows = .{ .gpa = gpa };
    const title = try normalize(gpa, message);
    var pieces = std.mem.splitScalar(u21, title, '\n');
    const first_piece = pieces.first();
    var row = try rows.add(7 + first_piece.len);
    rows.puts(row, 0, &ascii("error: "));
    rows.puts(row, 7, first_piece);
    while (pieces.next()) |piece| {
        row = try rows.add(7 + piece.len);
        rows.puts(row, 0, &ascii("       "));
        rows.puts(row, 7, piece);
    }
    const location = try std.fmt.allocPrint(gpa, "--> {s}:{d}:{d}", .{ filename, lines[lo.line].idx, lo.char + 1 });
    // The file name is any text: its characters, each one cell (a byte that starts none is U+FFFD).
    const location_row = try rows.add(n + location.len);
    var location_chars = Chars{ .s = location };
    var col = n;
    while (location_chars.next()) |c| : (col += 1) rows.putc(location_row, col, c);
    rows.putc(try rows.add(n + 2), n + 1, '|');

    for (lines, 0..) |line, i| {
        const s = try normalize(gpa, line.text);
        const code_row = try rows.add(code_offset + s.len + 8);
        const left = drawLine(&rows, code_row, s, line.idx, n, code_offset, margin);
        // A caret or underline row ends at its last caret, before `code_offset` plus the greater display column; a cut adds at most two cells.
        const caret_cap = code_offset + @max(lo.display, hi.display) + 4;
        if (single) {
            const caret_row = try rows.add(caret_cap);
            rows.putc(caret_row, n + 1, '|');
            for (lo.display..hi.display) |p| rows.putc(caret_row, code_offset + (p -| left), '^');
            const span_width = hi.display - lo.display;
            const tw = term_width - code_offset;
            if (span_width > 2 * tw and span_width > 13) {
                const pad = @max(tw / 3, 5);
                const a = code_offset + ((lo.display + pad) -| left);
                const b = code_offset + ((hi.display -| pad) -| left);
                rows.splice(code_row, a, b);
                rows.splice(caret_row, a, b);
            }
        } else if (i == lo.line) {
            const short = for (s[0..@min(lo.display, s.len)]) |c| {
                if (!isWhitespace(c)) break false;
            } else true;
            if (short) {
                rows.putc(code_row, bar, '/');
            } else {
                const extra = try rows.add(caret_cap);
                rows.putc(extra, n + 1, '|');
                const caret = code_offset + (lo.display -| left);
                for (bar + 1..caret) |c| rows.putc(extra, c, '_');
                rows.putc(extra, caret, '^');
            }
        } else {
            rows.putc(code_row, bar, '|');
            if (i == hi.line) {
                const extra = try rows.add(caret_cap);
                rows.putc(extra, n + 1, '|');
                rows.putc(extra, bar, '|');
                const caret = code_offset + ((hi.display -| 1) -| left);
                for (bar + 1..caret) |c| rows.putc(extra, c, '_');
                rows.putc(extra, caret, '^');
            }
        }
    }
    try rows.write(w);
}

/// A line of the source: its text without the newline, its 1-based number, and its byte range with the newline (`eol` bytes).
const Line = struct { text: []const u8, idx: usize, start: usize, end: usize, eol: usize };

/// The lines of `source` (a final newline starts no line; an empty source is one empty line); `\r\n` ends a line as `\n` does.
fn splitLines(gpa: Allocator, source: []const u8, line_start: usize) Allocator.Error![]const Line {
    var out: std.ArrayList(Line) = .empty;
    if (source.len == 0) {
        try out.append(gpa, .{ .text = "", .idx = line_start, .start = 0, .end = 0, .eol = 0 });
        return out.items;
    }
    var at: usize = 0;
    while (at < source.len) {
        var text = source[at..];
        var eol: usize = 0;
        if (std.mem.indexOfScalar(u8, text, '\n')) |x| {
            eol = 1;
            text = text[0..x];
            if (x > 0 and text[x - 1] == '\r') {
                eol = 2;
                text = text[0 .. x - 1];
            }
        }
        try out.append(gpa, .{ .text = text, .idx = line_start + out.items.len, .start = at, .end = at + text.len + eol, .eol = eol });
        at += text.len + eol;
    }
    return out.items;
}

/// The index of the line holding byte `pos` of the source, or of the last line.
fn info(lines: []const Line, pos: usize) usize {
    for (lines, 0..) |line, i| {
        if (pos < line.end) return i; // the lines before it end at or before `pos`
    }
    return lines.len - 1;
}

const Loc = struct { line: usize, char: usize, display: usize };

/// Byte `pos` as a position on line `li`: the characters and display columns of the line's text before it.
fn loc(lines: []const Line, li: usize, pos: usize) Loc {
    const line = lines[li];
    const pre = line.text[0..@min(pos - line.start, line.text.len)];
    var it = Chars{ .s = pre };
    var r: Loc = .{ .line = li, .char = 0, .display = 0 };
    while (it.next()) |c| {
        r.char += 1;
        r.display += width(c);
    }
    return r;
}

/// The window of display columns each line shows (annotate-snippets margin.rs): all of a line that fits the terminal, else a
/// window around the span, cut at `left` (from the indentation of the least indented line, when that is deep) and `right`.
const Margin = struct {
    left: usize,
    right: usize,
    tw: usize,

    fn of(lines: []const Line, lo: Loc, hi: Loc, single: bool, code_offset: usize) Margin {
        var indent: ?usize = null;
        var widest: usize = 0;
        for (lines) |line| {
            var it = Chars{ .s = line.text };
            var lead: usize = 0;
            var all_space = true;
            var line_width: usize = 0;
            while (it.next()) |c| {
                line_width += width(c);
                if (all_space and isWhitespace(c)) {
                    lead += if (c == '\t') 4 else 1;
                } else all_space = false;
            }
            if (!all_space) indent = @min(indent orelse lead, lead);
            widest = @max(widest, line_width);
        }
        const span_left = if (single) lo.display else @min(lo.display, hi.display -| 1);
        const span_right = if (single) hi.display else @max(lo.display + 1, hi.display);
        const tw = term_width - code_offset;
        const whitespace_left = @min(indent orelse 0, span_left) -| 6;
        const left_of_span = span_left -| 6;
        const right_of_span = span_right + 6;
        var m: Margin = .{ .left = if (whitespace_left > 20) whitespace_left - 16 else 0, .right = 0, .tw = tw };
        m.right = @max(widest, m.left);
        if (m.right - m.left > tw) {
            if (right_of_span - whitespace_left <= tw) {
                m.left = whitespace_left;
            } else if (right_of_span - left_of_span <= tw) {
                m.left = left_of_span -| (tw -| (right_of_span -| left_of_span)) / 2;
            } else {
                m.left = left_of_span;
                m.right = right_of_span;
                return m;
            }
            m.right = m.left + tw;
        }
        return m;
    }

    fn leftOf(m: Margin, len: usize) usize {
        return @min(m.left, len);
    }

    fn rightOf(m: Margin, len: usize) usize {
        return if (len -| m.left <= m.tw) len else @min(len, m.right);
    }
};

/// Draws a line on row `row` (annotate-snippets `draw_line`): its number `idx`, the bar, and the window of its text `s` (normalized)
/// with `...` where it is cut. Returns the display column the window starts at.
fn drawLine(rows: *Rows, row: usize, s: []const u21, idx: usize, n: usize, code_offset: usize, margin: Margin) usize {
    var line_width: usize = 0;
    for (s) |c| line_width += width(c);
    var left = margin.leftOf(line_width);
    const right = margin.rightOf(line_width);
    var skipped: usize = 0;
    var from: usize = 0;
    while (from < s.len and skipped < left) : (from += 1) skipped += width(s[from]);
    var to = from;
    var taken: usize = 0;
    while (to < s.len) : (to += 1) {
        taken += width(s[to]);
        if (taken > right - left) break;
    }
    const code = s[from..to];
    left = @max(left, skipped);
    var cut_width: usize = 0;
    var cut: usize = 0;
    if (margin.left > 0) {
        rows.puts(row, code_offset, &ascii("..."));
        while (cut < code.len and cut_width < 3) : (cut += 1) cut_width += width(code[cut]);
    }
    rows.puts(row, code_offset + cut_width, code[cut..]);
    if (line_width > right) {
        // A line cut on the right shows a window of the terminal's width, so `code` is far wider than the three columns taken back.
        var tail_width: usize = 0;
        var tail: usize = 0;
        while (tail_width < 3) : (tail += 1) tail_width += width(code[code.len - 1 - tail]);
        rows.puts(row, (code_offset + cut_width + code.len - cut) -| tail, &ascii("..."));
    }
    var number = idx;
    var col = n;
    while (col > 0) : (number /= 10) {
        col -= 1;
        rows.putc(row, col, if (number > 0) '0' + @as(u21, @intCast(number % 10)) else ' '); // `idx` is at least 1
    }
    rows.putc(row, n + 1, '|');
    return left;
}

/// The rows of the output as cells of one character each; writing past a row's end fills the gap with spaces, within the capacity
/// the row was added with.
const Rows = struct {
    gpa: Allocator,
    rows: std.ArrayList(std.ArrayList(u21)) = .empty,

    fn add(r: *Rows, capacity: usize) Allocator.Error!usize {
        try r.rows.append(r.gpa, try std.ArrayList(u21).initCapacity(r.gpa, capacity));
        return r.rows.items.len - 1;
    }

    fn puts(r: *Rows, row: usize, col: usize, cells: []const u21) void {
        if (cells.len == 0) return; // as annotate-snippets: nothing written, no spaces before it
        const line = &r.rows.items[row];
        if (line.items.len < col + cells.len) line.appendNTimesAssumeCapacity(' ', col + cells.len - line.items.len);
        @memcpy(line.items[col..][0..cells.len], cells);
    }

    fn putc(r: *Rows, row: usize, col: usize, c: u21) void {
        r.puts(row, col, &.{c});
    }

    /// Cells `a..b` of `row` (`a < b`) replaced with `...`, when the row reaches `b`.
    fn splice(r: *Rows, row: usize, a: usize, b: usize) void {
        const line = &r.rows.items[row];
        if (b <= line.items.len) line.replaceRangeAssumeCapacity(a, b -| a, &ascii("..."));
    }

    fn write(r: *Rows, w: *Writer) Writer.Error!void {
        for (r.rows.items, 0..) |line, i| {
            if (i > 0) try w.writeByte('\n');
            for (line.items) |c| try w.print("{u}", .{c});
        }
    }
};

fn ascii(comptime s: []const u8) [s.len]u21 {
    var out: [s.len]u21 = undefined;
    for (s, 0..) |c, i| out[i] = c;
    return out;
}

/// The characters of UTF-8 text; a byte that starts no valid sequence is U+FFFD (the lexer's input may be any bytes).
const Chars = struct {
    s: []const u8,
    i: usize = 0,

    fn next(it: *Chars) ?u21 {
        if (it.i == it.s.len) return null;
        const len = std.unicode.utf8ByteSequenceLength(it.s[it.i]) catch 0;
        if (len > 0 and it.i + len <= it.s.len) {
            if (std.unicode.utf8Decode(it.s[it.i..][0..len])) |c| {
                it.i += len;
                return c;
            } else |_| {}
        }
        it.i += 1;
        return 0xfffd;
    }
};

/// `text` as annotate-snippets shows it: a tab as four spaces, a control character as its U+24xx picture (DEL as U+2421), the
/// bidirectional controls as U+FFFD, and no zero width joiner. A newline stays.
fn normalize(gpa: Allocator, text: []const u8) Allocator.Error![]const u21 {
    // At most four cells (a tab) for each byte.
    var out = try std.ArrayList(u21).initCapacity(gpa, 4 * text.len);
    var it = Chars{ .s = text };
    while (it.next()) |c| switch (c) {
        '\t' => out.appendNTimesAssumeCapacity(' ', 4),
        0...8, 0xb...0x1f => out.appendAssumeCapacity(0x2400 + c),
        0x7f => out.appendAssumeCapacity(0x2421),
        0x200d => {},
        0x202a...0x202e, 0x2066...0x2069 => out.appendAssumeCapacity(0xfffd),
        else => out.appendAssumeCapacity(c),
    };
    return out.items;
}

/// Rust's `char::is_whitespace`.
fn isWhitespace(c: u21) bool {
    return inRanges(c, &.{ .{ 0x9, 0xd }, .{ 0x20, 0x20 }, .{ 0x85, 0x85 }, .{ 0xa0, 0xa0 }, .{ 0x1680, 0x1680 }, .{ 0x2000, 0x200a }, .{ 0x2028, 0x2029 }, .{ 0x202f, 0x202f }, .{ 0x205f, 0x205f }, .{ 0x3000, 0x3000 } });
}

/// Combining marks, zero-width spaces and joiners, variation selectors, the soft hyphen and the byte order mark.
const zero_width = [_][2]u21{
    .{ 0xad, 0xad },       .{ 0x300, 0x36f },     .{ 0x483, 0x489 },   .{ 0x591, 0x5bd },   .{ 0x610, 0x61a },   .{ 0x64b, 0x65f },
    .{ 0x1ab0, 0x1aff },   .{ 0x1dc0, 0x1dff },   .{ 0x200b, 0x200f }, .{ 0x2060, 0x2064 }, .{ 0x20d0, 0x20ff }, .{ 0xfe00, 0xfe0f },
    .{ 0xfe20, 0xfe2f },   .{ 0xfeff, 0xfeff },   .{ 0xe0100, 0xe01ef },
};

/// East Asian wide and fullwidth characters, and emoji.
const wide = [_][2]u21{
    .{ 0x1100, 0x115f },   .{ 0x2e80, 0x303e },   .{ 0x3041, 0x33ff },   .{ 0x3400, 0x4dbf },   .{ 0x4e00, 0x9fff },
    .{ 0xa000, 0xa4cf },   .{ 0xac00, 0xd7a3 },   .{ 0xf900, 0xfaff },   .{ 0xfe30, 0xfe4f },   .{ 0xff00, 0xff60 },
    .{ 0xffe0, 0xffe6 },   .{ 0x1f300, 0x1f64f }, .{ 0x1f680, 0x1f6ff }, .{ 0x1f900, 0x1f9ff }, .{ 0x20000, 0x3fffd },
};

/// The display columns of `c` (annotate-snippets `char_width`): a tab four, a control character one, else by the tables.
fn width(c: u21) usize {
    if (c == '\t') return 4;
    if (inRanges(c, &zero_width)) return 0;
    if (inRanges(c, &wide)) return 2;
    return 1;
}

fn inRanges(c: u21, ranges: []const [2]u21) bool {
    for (ranges) |r| {
        if (r[0] <= c and c <= r[1]) return true;
    }
    return false;
}

fn digits(n: usize) usize {
    var d: usize = 1;
    var v = n;
    while (v >= 10) : (v /= 10) d += 1;
    return d;
}
