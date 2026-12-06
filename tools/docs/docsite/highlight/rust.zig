// SPDX-License-Identifier: Apache-2.0
//! Rust: `//` comments and `/* */` comments, which nest; strings (over lines, a backslash escaping), byte and C strings (`b"..."`,
//! `c"..."`), raw strings to the quote and as many `#` as opened them (`r#"..."#`, `br"..."`, `cr##"..."##`); a character or byte
//! (`'a'`, `'\n'`, `'é'`, `b'a'`) is a `string` and a lifetime (`'a`, `'static`) is `meta`; numbers; the keywords, `true` and `false`,
//! the primitive types and capitalised names; and as `meta` a macro's name with its `!` (`println!`, not `a != b`) and the opening of
//! an attribute with its path (`#[derive`, `#![allow`).

const std = @import("std");
const scan = @import("scan.zig");

const words = scan.Words{
    .keywords = &.{
        "as",    "async", "await",  "break",  "const", "continue", "crate", "dyn",   "else",  "enum",
        "extern", "fn",   "for",    "if",     "impl",  "in",       "let",   "loop",  "match", "mod",
        "move",  "mut",   "pub",    "ref",    "return", "self",    "Self",  "static", "struct", "super",
        "trait", "type",  "unsafe", "use",    "where", "while",
    },
    .literals = &.{ "false", "true" },
    .types = &.{
        "bool", "char", "f32", "f64", "i128", "i16", "i32", "i64", "i8", "isize",
        "str",  "u128", "u16", "u32", "u64",  "u8",  "usize",
    },
    .camel_types = true,
};

pub fn tokenize(s: *scan.Scanner) void {
    while (!s.done()) {
        const start = s.pos;
        const c = s.src[s.pos];
        if (s.startsWith("//")) {
            s.lineEnd();
            s.emit(start, .comment);
        } else if (s.startsWith("/*")) {
            comment(s);
            s.emit(start, .comment);
        } else if (c == '"') {
            s.pos += 1;
            s.through("\"", .{ .multiline = true });
            s.emit(start, .string);
        } else if (c == '\'') {
            quote(s, start);
        } else if (std.ascii.isDigit(c)) {
            s.number();
            s.emit(start, .number);
        } else if (s.startsWith("#[") or s.startsWith("#![")) {
            s.pos += if (s.at(1) == '!') 3 else 2;
            path(s);
            s.emit(start, .meta);
        } else if (scan.isWordStart(c)) {
            word(s, start);
        } else {
            s.pos += 1;
        }
    }
}

/// A `/* */` comment at the position, with the comments nested in it; to the end when one is not closed.
fn comment(s: *scan.Scanner) void {
    var depth: usize = 0;
    while (!s.done()) {
        if (s.startsWith("/*")) {
            depth += 1;
            s.pos += 2;
        } else if (s.startsWith("*/")) {
            s.pos += 2;
            depth -= 1;
            if (depth == 0) return;
        } else {
            s.pos += 1;
        }
    }
}

/// At a `'`: a character (`'a'`, `'\''`, `'é'`) is a string, a lifetime (`'a`) is meta, anything else is the quote alone.
fn quote(s: *scan.Scanner, start: usize) void {
    const len: usize = std.unicode.utf8ByteSequenceLength(s.at(1)) catch 1;
    if (s.at(1) == '\\') {
        s.pos += 1;
        s.through("'", .{});
        s.emit(start, .string);
    } else if (s.at(1 + len) == '\'') {
        s.pos += 2 + len;
        s.emit(start, .string);
    } else if (scan.isWordStart(s.at(1))) {
        s.pos += 1;
        _ = s.word();
        s.emit(start, .meta);
    } else {
        s.pos += 1;
    }
}

/// An attribute's path: words and `::`.
fn path(s: *scan.Scanner) void {
    while (true) {
        if (s.startsWith("::")) {
            s.pos += 2;
        } else if (scan.isWord(s.at(0))) {
            s.pos += 1;
        } else {
            return;
        }
    }
}

/// A word at `start`: the prefix of a string or character, a macro's name, or a word that `words` knows.
fn word(s: *scan.Scanner, start: usize) void {
    const w = s.word();
    const q = s.at(0);
    if (raw(w) and (q == '"' or q == '#') and rawString(s)) {
        s.emit(start, .string);
    } else if ((eql(w, "b") or eql(w, "c")) and q == '"') {
        s.pos += 1;
        s.through("\"", .{ .multiline = true });
        s.emit(start, .string);
    } else if (eql(w, "b") and q == '\'') {
        s.pos += 1;
        s.through("'", .{});
        s.emit(start, .string);
    } else if (q == '!' and s.at(1) != '=') {
        s.pos += 1;
        s.emit(start, .meta);
    } else if (words.kind(w)) |k| {
        s.emit(start, k);
    }
}

fn eql(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

/// `w` is the prefix of a raw string.
fn raw(w: []const u8) bool {
    return eql(w, "r") or eql(w, "br") or eql(w, "cr");
}

/// After the prefix of a raw string: moves past the string when `#`s and a quote follow, to its quote and as many `#`; else (a raw
/// identifier, `r#type`) does not move.
fn rawString(s: *scan.Scanner) bool {
    const n = hashes(s, s.pos);
    if (s.at(n) != '"') return false;
    s.pos += n + 1;
    while (!s.done()) {
        if (s.src[s.pos] == '"' and hashes(s, s.pos + 1) >= n) {
            s.pos += 1 + n;
            return true;
        }
        s.pos += 1;
    }
    return true;
}

/// How many `#` there are from `i` on.
fn hashes(s: *const scan.Scanner, i: usize) usize {
    var j = i;
    while (j < s.src.len and s.src[j] == '#') j += 1;
    return j - i;
}
