// SPDX-License-Identifier: Apache-2.0
//! Zig: `//` comments (`///` and `//!` too); strings and characters on one line, a backslash escaping; a line of a multiline string
//! (`\\` to the line ending) as a `string`; a builtin (`@import`) as `meta`, and an identifier in `@"..."` as no span; numbers; the
//! keywords, `true`, `false`, `null` and `undefined`, the primitive types, the integer types of any width (`u7`, `i64`) and
//! capitalised names.

const std = @import("std");
const scan = @import("scan.zig");

const words = scan.Words{
    .keywords = &.{
        "addrspace", "align",     "allowzero",  "and",       "anyframe",    "anytype",  "asm",      "break",
        "callconv",  "catch",     "comptime",   "const",     "continue",    "defer",    "else",     "enum",
        "errdefer",  "error",     "export",     "extern",    "fn",          "for",      "if",       "inline",
        "linksection", "noalias", "noinline",   "nosuspend", "opaque",      "or",       "orelse",   "packed",
        "pub",       "resume",    "return",     "struct",    "suspend",     "switch",   "test",     "threadlocal",
        "try",       "union",     "unreachable", "usingnamespace", "var",   "volatile", "while",
    },
    .literals = &.{ "false", "null", "true", "undefined" },
    .types = &.{
        "anyerror",       "anyopaque",     "bool",       "c_char",     "c_int",      "c_long",   "c_longdouble",
        "c_longlong",     "c_short",       "c_uint",     "c_ulong",    "c_ulonglong", "c_ushort", "comptime_float",
        "comptime_int",   "f128",          "f16",        "f32",        "f64",        "f80",      "isize",
        "noreturn",       "type",          "usize",      "void",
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
        } else if (s.startsWith("\\\\")) {
            s.lineEnd();
            s.emit(start, .string);
        } else if (c == '"' or c == '\'') {
            s.pos += 1;
            s.through(&.{c}, .{});
            s.emit(start, .string);
        } else if (c == '@' and s.at(1) == '"') {
            s.pos += 2;
            s.through("\"", .{});
        } else if (c == '@' and scan.isWordStart(s.at(1))) {
            s.pos += 1;
            _ = s.word();
            s.emit(start, .meta);
        } else if (std.ascii.isDigit(c)) {
            s.number();
            s.emit(start, .number);
        } else if (scan.isWordStart(c)) {
            const w = s.word();
            if (words.kind(w)) |k| {
                s.emit(start, k);
            } else if (integer(w)) {
                s.emit(start, .type);
            }
        } else {
            s.pos += 1;
        }
    }
}

/// `w` names an integer type: `u` or `i` and a width in digits.
fn integer(w: []const u8) bool {
    if (w.len < 2 or (w[0] != 'u' and w[0] != 'i')) return false;
    for (w[1..]) |c| {
        if (!std.ascii.isDigit(c)) return false;
    }
    return true;
}
