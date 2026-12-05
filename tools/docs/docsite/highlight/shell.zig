// SPDX-License-Identifier: Apache-2.0
//! sh: a `#` that starts a word starts a comment (a `#` inside a word does not); strings in `'...'` (no escape) and `"..."` (a backslash
//! escapes), each over lines; `$name`, `${...}` and the special parameters (`$1`, `$?`, `$@`, ...) are `variable`; a word that is all
//! digits is a `number`; the reserved words and the builtins that shape a script (`export`, `local`, `return`, ...) are `keyword`. A
//! backslash outside a string takes the byte after it, so `\"` opens no string.
//!
//! A word is a run of bytes up to a blank, a quote, `$`, a backslash, a backquote or one of `; & | ( ) < >`; a keyword is a whole word,
//! so `--if-exists` and `done.txt` are none.

const std = @import("std");
const scan = @import("scan.zig");

const words = scan.Words{ .keywords = &.{
    "case",     "do",       "done",   "elif",   "else", "esac",  "exit",
    "export",   "fi",       "for",    "function", "if", "in",    "local",
    "readonly", "return",   "select", "then",   "until", "while",
} };

pub fn tokenize(s: *scan.Scanner) void {
    while (!s.done()) {
        const start = s.pos;
        const c = s.src[s.pos];
        if (c == '#' and wordStart(s, start)) {
            s.lineEnd();
            s.emit(start, .comment);
        } else if (c == '\'' or c == '"') {
            s.pos += 1;
            s.through(&.{c}, .{ .escapes = c == '"', .multiline = true });
            s.emit(start, .string);
        } else if (c == '$') {
            if (variable(s)) s.emit(start, .variable);
        } else if (c == '\\') {
            s.skip(2);
        } else if (inWord(c)) {
            while (!s.done() and inWord(s.src[s.pos])) s.pos += 1;
            const w = s.src[start..s.pos];
            if (digits(w)) {
                s.emit(start, .number);
            } else if (words.kind(w)) |k| {
                s.emit(start, k);
            }
        } else {
            s.pos += 1;
        }
    }
}

/// A byte of a word.
fn inWord(c: u8) bool {
    return switch (c) {
        ' ', '\t', '\n', '\r', '\'', '"', '`', '$', '\\', ';', '&', '|', '(', ')', '<', '>' => false,
        else => true,
    };
}

/// `start` begins a word: it is the first byte of the block or comes after one that is not of a word.
fn wordStart(s: *const scan.Scanner, start: usize) bool {
    return start == 0 or !inWord(s.src[start - 1]);
}

/// Moves past the `$` at the position and the parameter it names, if it names one.
fn variable(s: *scan.Scanner) bool {
    const c = s.at(1);
    if (c == '{') {
        s.pos += 2;
        s.through("}", .{ .escapes = false });
    } else if (scan.isWordStart(c)) {
        s.pos += 1;
        _ = s.word();
    } else if (std.mem.indexOfScalar(u8, "@*#?$!-0123456789", c) != null) {
        s.pos += 2;
    } else {
        s.pos += 1;
        return false;
    }
    return true;
}

fn digits(w: []const u8) bool {
    for (w) |c| {
        if (!std.ascii.isDigit(c)) return false;
    }
    return true;
}
