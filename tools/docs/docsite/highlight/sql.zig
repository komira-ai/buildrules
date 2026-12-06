// SPDX-License-Identifier: Apache-2.0
//! SQL (DuckDB's dialect and the standard's): `--` and `/* */` comments; strings in `'...'` over lines, `''` being a quote inside one
//! (no backslash escape); an identifier in `"..."` as no span; numbers; and, in any case, the keywords, `TRUE`, `FALSE` and `NULL`, and
//! the type names.

const std = @import("std");
const scan = @import("scan.zig");

const words = scan.Words{
    .keywords = &.{
        "ADD",      "ALL",      "ALTER",     "ANALYZE",   "AND",        "ANY",       "AS",       "ASC",
        "ATTACH",   "BETWEEN",  "BY",        "CASE",      "CAST",       "CHECK",     "COLUMN",   "CONSTRAINT",
        "COPY",     "CREATE",   "CROSS",     "DEFAULT",   "DELETE",     "DESC",      "DESCRIBE", "DISTINCT",
        "DROP",     "ELSE",     "END",       "EXCEPT",    "EXISTS",     "EXPLAIN",   "FILTER",   "FOREIGN",
        "FROM",     "FULL",     "GROUP",     "HAVING",    "IF",         "IN",        "INDEX",    "INNER",
        "INSERT",   "INSTALL",  "INTERSECT", "INTO",      "IS",         "JOIN",      "KEY",      "LATERAL",
        "LEFT",     "LIKE",     "LIMIT",     "LOAD",      "NATURAL",    "NOT",       "OFFSET",   "ON",
        "OR",       "ORDER",    "OUTER",     "OVER",      "PARTITION",  "PRAGMA",    "PRIMARY",  "QUALIFY",
        "RANGE",    "RECURSIVE", "REFERENCES", "REPLACE", "RETURNING",  "RIGHT",     "ROWS",     "SELECT",
        "SET",      "SOME",     "TABLE",     "TEMP",      "TEMPORARY",  "THEN",      "TO",       "UNION",
        "UNIQUE",   "UPDATE",   "USING",     "VALUES",    "VIEW",       "WHEN",      "WHERE",    "WINDOW",
        "WITH",
    },
    .literals = &.{ "FALSE", "NULL", "TRUE" },
    .types = &.{
        "BIGINT",   "BLOB",     "BOOL",      "BOOLEAN",   "CHAR",       "DATE",      "DECIMAL",  "DOUBLE",
        "FLOAT",    "HUGEINT",  "INT",       "INTEGER",   "INTERVAL",   "JSON",      "NUMERIC",  "REAL",
        "SMALLINT", "TEXT",     "TIME",      "TIMESTAMP", "TINYINT",    "UUID",      "VARCHAR",
    },
    .any_case = true,
};

pub fn tokenize(s: *scan.Scanner) void {
    while (!s.done()) {
        const start = s.pos;
        const c = s.src[s.pos];
        if (s.startsWith("--")) {
            s.lineEnd();
            s.emit(start, .comment);
        } else if (s.startsWith("/*")) {
            s.pos += 2;
            s.through("*/", .{ .escapes = false, .multiline = true });
            s.emit(start, .comment);
        } else if (c == '\'' or c == '"') {
            doubled(s, c);
            if (c == '\'') s.emit(start, .string);
        } else if (std.ascii.isDigit(c)) {
            s.number();
            s.emit(start, .number);
        } else if (scan.isWordStart(c)) {
            s.known(words);
        } else {
            s.pos += 1;
        }
    }
}

/// Moves past the text quoted with `q` at the position, over lines; two `q` in a row are one inside it.
fn doubled(s: *scan.Scanner, q: u8) void {
    s.pos += 1;
    while (true) {
        s.through(&.{q}, .{ .escapes = false, .multiline = true });
        if (s.at(0) != q) return;
        s.pos += 1;
    }
}
