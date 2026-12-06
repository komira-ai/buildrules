// SPDX-License-Identifier: Apache-2.0
//! What each tokenizer of highlight/ is written with: the kinds of span, the scanner a tokenizer moves over a code block, and the
//! pieces every language has in some form (a word, a number, a string or comment that runs to its closing delimiter).
//!
//! A tokenizer is `fn (*Scanner) void`: it moves `pos` from the start of the block to its end and calls `emit` once for each span it
//! finds, each after the last and none empty. It allocates nothing and cannot fail; `collect` runs it twice, once to count the spans and
//! once, into memory of exactly that size, to write them. No regular expression and no table built at run time: each tokenizer is the
//! code of its language's few lexical rules, and a block that breaks them (a string never closed, a NUL, a line ending of CR LF, bytes
//! that are not UTF-8) is still read to its end, byte by byte, with every byte in at most one span.
//!
//! Bytes from 128 up are read as letters, so a span never starts or ends inside a UTF-8 sequence that is part of a word.

const std = @import("std");
const Allocator = std.mem.Allocator;

/// What a span is; its class on the site is `hl-` and the name (`hl-keyword`), and theme/*.css gives each a colour.
pub const Kind = enum {
    keyword,
    type,
    string,
    number,
    comment,
    literal,
    key,
    variable,
    meta,
};

/// The bytes `start` up to `end` of a block are one `kind`.
pub const Span = struct { start: usize, end: usize, kind: Kind };

/// The words of a language that are spans: its keywords, its literal values (`true`, `None`) and the names of its built-in types.
pub const Words = struct {
    keywords: []const []const u8 = &.{},
    literals: []const []const u8 = &.{},
    types: []const []const u8 = &.{},
    /// A word with an upper-case first letter and a lower-case letter after it (`HashMap`, not `MAX`) is a type too.
    camel_types: bool = false,
    /// Words are compared without regard to ASCII case (SQL).
    any_case: bool = false,

    /// The kind of `word`, or null for a word that is not a span.
    pub fn kind(self: Words, word: []const u8) ?Kind {
        if (self.has(self.keywords, word)) return .keyword;
        if (self.has(self.literals, word)) return .literal;
        if (self.has(self.types, word) or (self.camel_types and camel(word))) return .type;
        return null;
    }

    fn has(self: Words, list: []const []const u8, word: []const u8) bool {
        for (list) |w| {
            if (self.any_case and std.ascii.eqlIgnoreCase(w, word)) return true;
            if (std.mem.eql(u8, w, word)) return true;
        }
        return false;
    }
};

/// `word` (not empty) starts with an upper-case ASCII letter and has a lower-case one after it.
pub fn camel(word: []const u8) bool {
    if (!std.ascii.isUpper(word[0])) return false;
    for (word[1..]) |c| {
        if (std.ascii.isLower(c)) return true;
    }
    return false;
}

/// A byte a word starts with: an ASCII letter, `_`, or a byte of a UTF-8 sequence.
pub fn isWordStart(c: u8) bool {
    return std.ascii.isAlphabetic(c) or c == '_' or c >= 0x80;
}

/// A byte of a word after its first: those, and the digits.
pub fn isWord(c: u8) bool {
    return isWordStart(c) or std.ascii.isDigit(c);
}

/// How `Scanner.through` reads up to the closing delimiter.
pub const Close = struct {
    /// A backslash takes the byte after it, so an escaped delimiter does not close; when not multiline, it does not take a line
    /// ending, and the span stops before the line ending all the same.
    escapes: bool = true,
    /// A line ending does not end the span; without it, the span stops before the line ending.
    multiline: bool = false,
};

/// A tokenizer: moves the scanner over the whole block.
pub const Tokenizer = *const fn (*Scanner) void;

/// A tokenizer's position in a block, and where its spans go.
pub const Scanner = struct {
    src: []const u8,
    pos: usize = 0,
    /// Where `emit` writes; null counts the spans only.
    out: ?[]Span = null,
    count: usize = 0,

    /// The position is at the end of the block.
    pub fn done(s: *const Scanner) bool {
        return s.pos >= s.src.len;
    }

    /// The byte `ahead` bytes past the position, or 0 past the end (a NUL of the block reads as 0 too; no tokenizer gives 0 a meaning).
    pub fn at(s: *const Scanner, ahead: usize) u8 {
        const i = s.pos + ahead;
        return if (i < s.src.len) s.src[i] else 0;
    }

    /// The block at the position starts with `text`.
    pub fn startsWith(s: *const Scanner, text: []const u8) bool {
        return std.mem.startsWith(u8, s.src[s.pos..], text);
    }

    /// Moves `n` bytes on, or to the end.
    pub fn skip(s: *Scanner, n: usize) void {
        s.pos = @min(s.pos + n, s.src.len);
    }

    /// The bytes from `start` to the position are a span of `kind`.
    pub fn emit(s: *Scanner, start: usize, kind: Kind) void {
        if (s.out) |out| out[s.count] = .{ .start = start, .end = s.pos, .kind = kind };
        s.count += 1;
    }

    /// Moves to the line ending (not past it), or to the end.
    pub fn lineEnd(s: *Scanner) void {
        while (!s.done() and s.src[s.pos] != '\n') s.pos += 1;
    }

    /// Moves past the bytes of a word.
    pub fn word(s: *Scanner) []const u8 {
        const start = s.pos;
        while (!s.done() and isWord(s.src[s.pos])) s.pos += 1;
        return s.src[start..s.pos];
    }

    /// Moves past a word (the position is at its first byte) and emits it when `words` gives it a kind.
    pub fn known(s: *Scanner, words: Words) void {
        const start = s.pos;
        if (words.kind(s.word())) |k| s.emit(start, k);
    }

    /// Moves past the first `close`, read as `how` says; to the line ending when the line ends first and `how` is not multiline; or to
    /// the end of the block.
    pub fn through(s: *Scanner, close: []const u8, how: Close) void {
        while (!s.done()) {
            if (how.escapes and s.src[s.pos] == '\\') {
                s.skip(if (!how.multiline and s.at(1) == '\n') 1 else 2);
            } else if (s.startsWith(close)) {
                s.pos += close.len;
                return;
            } else if (!how.multiline and s.src[s.pos] == '\n') {
                return;
            } else {
                s.pos += 1;
            }
        }
    }

    /// A string at the quote `q`: three of them open a string that runs, over lines, to the next three (when `triple`), else one runs to
    /// the next `q` on its line. A backslash escapes when `escapes`.
    pub fn string(s: *Scanner, q: u8, triple: bool, escapes: bool) void {
        const three = [3]u8{ q, q, q };
        if (triple and s.startsWith(&three)) {
            s.pos += 3;
            s.through(&three, .{ .escapes = escapes, .multiline = true });
        } else {
            s.pos += 1;
            s.through(&.{q}, .{ .escapes = escapes });
        }
    }

    /// Moves past a number (the position is at its first digit): letters, digits and `_` (a base prefix, a suffix such as `u32` or `n`,
    /// hex digits), a `.` with a digit after it (not the `..` of a range), and a sign after the exponent mark (`e`, or `p` in a hex number)
    /// with a digit after it.
    pub fn number(s: *Scanner) void {
        const hex = s.startsWith("0x") or s.startsWith("0X");
        while (!s.done()) {
            const c = s.src[s.pos];
            if (std.ascii.isAlphanumeric(c) or c == '_') {
                s.pos += 1;
            } else if (c == '.' and std.ascii.isDigit(s.at(1))) {
                s.pos += 1;
            } else if ((c == '+' or c == '-') and exponent(s.src[s.pos - 1], hex) and std.ascii.isDigit(s.at(1))) {
                s.pos += 1;
            } else {
                return;
            }
        }
    }

    /// Only spaces and tabs are between the start of the line and `start`.
    pub fn lineStart(s: *const Scanner, start: usize) bool {
        var i = start;
        while (i > 0) {
            i -= 1;
            switch (s.src[i]) {
                '\n' => return true,
                ' ', '\t' => {},
                else => return false,
            }
        }
        return true;
    }

    /// The first byte at or after the position that is not a space, a tab or a line ending, or 0 at the end.
    pub fn nextSolid(s: *const Scanner) u8 {
        var i = s.pos;
        while (i < s.src.len and std.ascii.isWhitespace(s.src[i])) i += 1;
        return if (i < s.src.len) s.src[i] else 0;
    }
};

fn exponent(c: u8, hex: bool) bool {
    return if (hex) c == 'p' or c == 'P' else c == 'e' or c == 'E';
}

/// The spans `tokenize` finds in `src`, in order, in memory of `alloc`'s that the caller frees.
pub fn collect(alloc: Allocator, src: []const u8, tokenize: Tokenizer) Allocator.Error![]Span {
    var counting = Scanner{ .src = src };
    tokenize(&counting);
    const out = try alloc.alloc(Span, counting.count);
    var writing = Scanner{ .src = src, .out = out };
    tokenize(&writing);
    return out;
}
