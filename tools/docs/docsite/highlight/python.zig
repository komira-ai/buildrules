// SPDX-License-Identifier: Apache-2.0
//! Python: comments; strings in either quote, the three-quote kinds over lines, with a backslash escaping in each (a raw string too: in
//! Python `r"\""` is one string) and a prefix (`r`, `b`, `f`, `u`, `rb`, `fr`, ... in either case) as part of the string; numbers; the
//! keywords, `True`, `False` and `None`, the built-in types and capitalised names; and a decorator (`@name.attr` starting a line) as
//! `meta`. An `@` elsewhere is the operator.
//!
//! mojo.zig reads Mojo with the same rules and its own words (`tokenizeWith`).

const std = @import("std");
const scan = @import("scan.zig");

const words = scan.Words{
    .keywords = &.{
        "and",    "as",      "assert", "async",    "await",  "break", "class",  "continue",
        "def",    "del",     "elif",   "else",     "except", "finally", "for",  "from",
        "global", "if",      "import", "in",       "is",     "lambda", "nonlocal", "not",
        "or",     "pass",    "raise",  "return",   "try",    "while", "with",   "yield",
    },
    .literals = &.{ "False", "None", "True" },
    .types = &types,
    .camel_types = true,
};

/// The built-in types of Python.
pub const types = [_][]const u8{
    "bool", "bytearray", "bytes", "complex", "dict", "float", "frozenset", "int", "list", "object", "set", "str", "tuple",
};

pub fn tokenize(s: *scan.Scanner) void {
    tokenizeWith(s, words);
}

/// Python's lexical rules with the words `w`.
pub fn tokenizeWith(s: *scan.Scanner, w: scan.Words) void {
    while (!s.done()) {
        const start = s.pos;
        const c = s.src[s.pos];
        if (c == '#') {
            s.lineEnd();
            s.emit(start, .comment);
        } else if (c == '"' or c == '\'') {
            s.string(c, true, true);
            s.emit(start, .string);
        } else if (std.ascii.isDigit(c)) {
            s.number();
            s.emit(start, .number);
        } else if (c == '@' and scan.isWordStart(s.at(1)) and s.lineStart(start)) {
            s.pos += 1;
            while (scan.isWord(s.at(0)) or (s.at(0) == '.' and scan.isWordStart(s.at(1)))) s.pos += 1;
            s.emit(start, .meta);
        } else if (scan.isWordStart(c)) {
            const word = s.word();
            const q = s.at(0);
            if ((q == '"' or q == '\'') and prefix(word)) {
                s.string(q, true, true);
                s.emit(start, .string);
            } else if (w.kind(word)) |k| {
                s.emit(start, k);
            }
        } else {
            s.pos += 1;
        }
    }
}

/// The string prefixes, in either case.
const prefixes = scan.Words{ .keywords = &.{ "b", "br", "f", "fr", "r", "rb", "rf", "u" }, .any_case = true };

/// `word` is a string prefix.
fn prefix(word: []const u8) bool {
    return prefixes.kind(word) != null;
}
