// SPDX-License-Identifier: Apache-2.0
//! Mojo: Python's lexical rules (python.zig) with Mojo's words: Python's keywords and those Mojo adds (`fn`, `struct`, `trait`, `var`,
//! `alias`, the argument conventions `mut`, `owned`, `out`, `read`, `ref`, `inout`, `borrowed`, and `raises`, `comptime`), and Python's
//! types with `SIMD` and the capitalised names (`Int`, `String`, `DType`).

const scan = @import("scan.zig");
const python = @import("python.zig");

const words = scan.Words{
    .keywords = &.{
        "alias",  "and",      "as",     "assert",   "async",  "await",  "borrowed", "break",
        "class",  "comptime", "continue", "def",    "del",    "elif",   "else",     "except",
        "finally", "fn",      "for",    "from",     "global", "if",     "import",   "in",
        "inout",  "is",       "lambda", "mut",      "nonlocal", "not",  "or",       "out",
        "owned",  "pass",     "raise",  "raises",   "read",   "ref",    "return",   "struct",
        "trait",  "try",      "var",    "while",    "with",   "yield",
    },
    .literals = &.{ "False", "None", "True" },
    .types = &(python.types ++ [_][]const u8{"SIMD"}),
    .camel_types = true,
};

pub fn tokenize(s: *scan.Scanner) void {
    python.tokenizeWith(s, words);
}
