// SPDX-License-Identifier: Apache-2.0
//! TOML: comments; a table header (`[a.b]`, `[[a]]` at the start of a line, outside any bracket) and every key are `key`; strings, the
//! three-quote kinds over lines (up to two quotes of their own may come before the three that close them); numbers, dates and times, `inf` and `nan` are `number`; `true` and `false`.
//!
//! A key is where a line starts (outside an array, whose values may go over lines), after the `{` of an inline table and after a `,`
//! in one; it lasts up to the `=`, so each part of a dotted key is a span. Which bracket is innermost is kept for 64 levels; deeper, each
//! level reads as an array.

const std = @import("std");
const scan = @import("scan.zig");

const words = scan.Words{ .literals = &.{ "false", "true" } };

/// The open brackets, innermost in the lowest bit: 1 for `{`, 0 for `[`.
const Brackets = struct {
    bits: u64 = 0,
    depth: usize = 0,

    fn push(b: *Brackets, table: bool) void {
        if (b.depth < 64) b.bits = (b.bits << 1) | @intFromBool(table);
        b.depth += 1;
    }

    fn pop(b: *Brackets) void {
        if (b.depth == 0) return;
        b.depth -= 1;
        if (b.depth < 64) b.bits >>= 1;
    }

    /// The innermost bracket is the `{` of an inline table.
    fn inTable(b: Brackets) bool {
        return b.depth > 0 and b.depth <= 64 and b.bits & 1 == 1;
    }

    /// The innermost bracket is a `[` (or one deeper than 64 levels).
    fn inArray(b: Brackets) bool {
        return b.depth > 0 and !b.inTable();
    }
};

pub fn tokenize(s: *scan.Scanner) void {
    var open = Brackets{};
    var key = true;
    while (!s.done()) {
        const start = s.pos;
        const c = s.src[s.pos];
        switch (c) {
            '#' => {
                s.lineEnd();
                s.emit(start, .comment);
            },
            '"', '\'' => {
                const triple = s.startsWith(&[3]u8{ c, c, c });
                s.string(c, true, c == '"');
                var extra: usize = 0;
                while (triple and extra < 2 and s.at(0) == c) : (extra += 1) s.pos += 1;
                s.emit(start, if (key) .key else .string);
            },
            '\n' => {
                s.pos += 1;
                key = !open.inArray();
            },
            '{' => {
                s.pos += 1;
                open.push(true);
                key = true;
            },
            ',' => {
                s.pos += 1;
                key = open.inTable();
            },
            '[' => if (key and open.depth == 0 and s.lineStart(start)) {
                header(s);
                s.emit(start, .key);
            } else {
                s.pos += 1;
                open.push(false);
                key = false;
            },
            ']', '}' => {
                s.pos += 1;
                open.pop();
                key = false;
            },
            '=' => {
                s.pos += 1;
                key = false;
            },
            else => if (key and bare(c)) {
                while (!s.done() and bare(s.src[s.pos])) s.pos += 1;
                s.emit(start, .key);
            } else if (!key and (std.ascii.isDigit(c) or ((c == '+' or c == '-') and std.ascii.isAlphanumeric(s.at(1))))) {
                s.pos += 1;
                value(s);
                s.emit(start, .number);
            } else if (!key and scan.isWordStart(c)) {
                const w = s.word();
                if (std.mem.eql(u8, w, "inf") or std.mem.eql(u8, w, "nan")) {
                    s.emit(start, .number);
                } else if (words.kind(w)) |k| {
                    s.emit(start, k);
                }
            } else {
                s.pos += 1;
            },
        }
    }
}

/// A byte of a bare key.
fn bare(c: u8) bool {
    return switch (c) {
        'a'...'z', 'A'...'Z', '0'...'9', '_', '-' => true,
        else => false,
    };
}

/// Moves past a table header: to its first `]` on the line and the `]` after it of `[[a]]`, or to the line ending.
fn header(s: *scan.Scanner) void {
    while (!s.done() and s.src[s.pos] != '\n' and s.src[s.pos] != ']') s.pos += 1;
    while (s.at(0) == ']') s.pos += 1;
}

/// Moves past the rest of a number, date or time: letters, digits and `_ . : + -`.
fn value(s: *scan.Scanner) void {
    while (!s.done()) {
        switch (s.src[s.pos]) {
            'a'...'z', 'A'...'Z', '0'...'9', '_', '.', ':', '+', '-' => s.pos += 1,
            else => return,
        }
    }
}
