// SPDX-License-Identifier: Apache-2.0
//! TypeScript: `//` and `/* */` comments; strings in either quote on one line, and a template string over lines to the next backquote
//! (`${...}` and all), a backslash escaping in each; numbers (`0xff`, `1_000n`); a decorator (`@name`) as `meta`; the keywords,
//! `true`, `false`, `null` and `undefined`, the primitive types and capitalised names. A `$` is a letter of a name (`$el`). A regular
//! expression literal is not told from a division: its text is read as code.

const std = @import("std");
const scan = @import("scan.zig");

const words = scan.Words{
    .keywords = &.{
        "abstract", "as",         "async",     "await",     "break",     "case",      "catch",    "class",
        "const",    "constructor", "continue", "debugger",  "declare",   "default",   "delete",   "do",
        "else",     "enum",       "export",    "extends",   "finally",   "for",       "from",     "function",
        "get",      "if",         "implements", "import",   "in",        "instanceof", "interface", "is",
        "keyof",    "let",        "module",    "namespace", "new",       "of",        "private",  "protected",
        "public",   "readonly",   "return",    "satisfies", "set",       "static",    "super",    "switch",
        "this",     "throw",      "try",       "type",      "typeof",    "var",       "void",     "while",
        "with",     "yield",
    },
    .literals = &.{ "false", "null", "true", "undefined" },
    .types = &.{ "any", "bigint", "boolean", "never", "number", "object", "string", "symbol", "unknown" },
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
            s.pos += 2;
            s.through("*/", .{ .escapes = false, .multiline = true });
            s.emit(start, .comment);
        } else if (c == '"' or c == '\'' or c == '`') {
            s.pos += 1;
            s.through(&.{c}, .{ .multiline = c == '`' });
            s.emit(start, .string);
        } else if (c == '@' and name(s.at(1))) {
            s.pos += 1;
            _ = word(s);
            s.emit(start, .meta);
        } else if (std.ascii.isDigit(c)) {
            s.number();
            s.emit(start, .number);
        } else if (name(c)) {
            if (words.kind(word(s))) |k| s.emit(start, k);
        } else {
            s.pos += 1;
        }
    }
}

/// A byte a name starts with: a letter of a word, or `$`.
fn name(c: u8) bool {
    return scan.isWordStart(c) or c == '$';
}

/// Moves past a name (letters of a word, digits and `$`).
fn word(s: *scan.Scanner) []const u8 {
    const start = s.pos;
    while (!s.done() and (scan.isWord(s.src[s.pos]) or s.src[s.pos] == '$')) s.pos += 1;
    return s.src[start..s.pos];
}
