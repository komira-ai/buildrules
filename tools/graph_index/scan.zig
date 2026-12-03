//! The syntactic scanner: the definitions of a source file, found without parsing the language.
//!
//! `lex` turns the text into tokens (identifiers, strings, one-byte punctuation, and for C the `#define` lines), skipping comments and the
//! inside of string and character literals, and gives each token the depth of the braces around it. A language's scanner (scan_zig.zig,
//! scan_rust.zig, scan_mojo.zig, scan_c.zig) reads the tokens for its definitions. `scan` runs the one for a language.
//!
//! What is found is what a name's own declaration looks like at the top level of the file; nothing inside a body is. The rules of each language
//! are at the head of its file and in README.md.

const std = @import("std");
const common = @import("common.zig");
const symbol_id = @import("symbol_id.zig");
const Alloc = common.Alloc;

pub const Language = enum {
    zig,
    rust,
    mojo,
    c,

    pub fn parse(name: []const u8) ?Language {
        return std.meta.stringToEnum(Language, name);
    }

    /// The extensions (with the dot) of the files that are sources of the language.
    pub fn extensions(l: Language) []const []const u8 {
        return switch (l) {
            .zig => &.{".zig"},
            .rust => &.{".rs"},
            .mojo => &.{".mojo"},
            .c => &.{ ".c", ".h", ".cc", ".cpp", ".cxx", ".hh", ".hpp", ".hxx" },
        };
    }
};

/// A definition: the name, what kind it is, whether the source makes it public, and where the name is (0-based line and byte column).
pub const Def = struct {
    name: []const u8,
    kind: symbol_id.Kind,
    public: bool,
    line: u32,
    col: u32,
};

pub const Kind = enum { ident, string, punct, define };

pub const Tok = struct {
    kind: Kind,
    /// For a string, the text with its quotes; for a `define`, the name of the macro.
    text: []const u8,
    line: u32,
    col: u32,
    /// The braces open around the token (for `{` the depth before it, for `}` the depth after it).
    depth: u32,

    pub fn is(t: Tok, text: []const u8) bool {
        return t.kind != .string and std.mem.eql(u8, t.text, text);
    }

    pub fn isIdent(t: Tok) bool {
        return t.kind == .ident;
    }

    /// Whether the token is one of `words`.
    pub fn isAny(t: Tok, words: []const []const u8) bool {
        for (words) |w| {
            if (t.is(w)) return true;
        }
        return false;
    }
};

pub const CharMode = enum { none, c_like, rust_like };

/// What a language's text looks like to the lexer.
pub const Style = struct {
    /// `//` to the end of the line and `/* */`.
    slash_comments: bool = false,
    /// `#` to the end of the line.
    hash_comments: bool = false,
    /// `/* */` that nest.
    nested_block: bool = false,
    /// `r"..."`, `r#"..."#`, a string that can hold a newline, and `'a` that is a lifetime and not a character.
    rust_strings: bool = false,
    chars: CharMode = .none,
    /// `"""` and `'''` strings, and `'` that starts a string.
    python_strings: bool = false,
    /// A line whose text after optional blanks starts with `\\` is a string to the end of the line.
    line_strings: bool = false,
    /// A `#` that starts a line is a directive: `#define NAME` makes a `define` token, the rest of the directive (and its `\` continuations) is skipped.
    directives: bool = false,
    /// `extern "..." {` does not open a depth.
    transparent_extern: bool = false,
};

fn identStart(c: u8) bool {
    return std.ascii.isAlphabetic(c) or c == '_' or c == '$' or c >= 0x80;
}

fn identChar(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '_' or c == '$' or c >= 0x80;
}

const Lexer = struct {
    a: Alloc,
    style: Style,
    text: []const u8,
    at: usize = 0,
    line: u32 = 0,
    line_start: usize = 0,
    depth: u32 = 0,
    /// Nothing but blanks since the start of the line.
    bol: bool = true,
    toks: std.ArrayList(Tok) = .empty,
    /// An allocation failed: the lexer reads on without keeping what it finds, and `lex` reports the failure at the end.
    failed: bool = false,
    /// One entry for each open `{`: whether it counts in `depth`.
    braces: std.ArrayList(bool) = .empty,
    /// The number of tokens when the last brace that `extern "C"` made transparent was read: the same two tokens do not make a second one.
    extern_used: usize = std.math.maxInt(usize),

    fn peek(l: *Lexer, k: usize) u8 {
        return if (l.at + k < l.text.len) l.text[l.at + k] else 0;
    }

    fn startsWith(l: *Lexer, s: []const u8) bool {
        return std.mem.startsWith(u8, l.text[l.at..], s);
    }

    fn newline(l: *Lexer) void {
        l.line += 1;
        l.line_start = l.at + 1;
        l.bol = true;
    }

    fn pushTok(l: *Lexer, tok: Tok) void {
        l.toks.append(l.a, tok) catch {
            l.failed = true;
        };
    }

    fn push(l: *Lexer, kind: Kind, start: usize, end: usize) void {
        l.pushTok(.{ .kind = kind, .text = l.text[start..end], .line = l.line, .col = @intCast(start - l.line_start), .depth = l.depth });
    }

    fn pushBrace(l: *Lexer, counted: bool) void {
        l.braces.append(l.a, counted) catch {
            l.failed = true;
        };
    }

    /// Skips to the end of the line (the newline is not consumed).
    fn toLineEnd(l: *Lexer) void {
        while (l.at < l.text.len and l.text[l.at] != '\n') l.at += 1;
    }

    /// Skips a block comment that starts at the cursor.
    fn blockComment(l: *Lexer) void {
        l.at += 2;
        var nest: u32 = 1;
        while (l.at < l.text.len) {
            if (l.startsWith("*/")) {
                l.at += 2;
                nest -= 1;
                if (nest == 0) return;
            } else if (l.style.nested_block and l.startsWith("/*")) {
                l.at += 2;
                nest += 1;
            } else {
                if (l.text[l.at] == '\n') l.newline();
                l.at += 1;
            }
        }
    }

    /// Skips a string whose opening quote `q` is at the cursor; a string ends at its closing quote, at the end of the file, and, unless the
    /// language lets a string hold a newline, at the end of the line.
    fn quoted(l: *Lexer, q: u8, multiline: bool) void {
        l.at += 1;
        while (l.at < l.text.len) {
            const c = l.text[l.at];
            if (c == q) {
                l.at += 1;
                return;
            }
            if (c == '\n') {
                if (!multiline) return;
                l.newline();
            }
            if (c == '\\' and l.at + 1 < l.text.len) {
                l.at += 1;
                if (l.text[l.at] == '\n') l.newline();
            }
            l.at += 1;
        }
    }

    /// Skips a string that ends with `ending`, the cursor being at its first byte after the opening.
    fn untilClose(l: *Lexer, ending: []const u8) void {
        while (l.at < l.text.len) {
            if (l.startsWith(ending)) {
                l.at += ending.len;
                return;
            }
            if (l.text[l.at] == '\n') l.newline();
            l.at += 1;
        }
    }

    /// A raw string `r"..."` or `r#"..."#` (and `br`) whose `r` is at the cursor: whether there was one (the cursor is then after it).
    fn rawString(l: *Lexer) bool {
        var k: usize = 1;
        if (l.peek(0) == 'b') {
            if (l.peek(1) != 'r') return false;
            k = 2;
        }
        var hashes: usize = 0;
        while (l.peek(k + hashes) == '#') hashes += 1;
        if (l.peek(k + hashes) != '"') return false;
        l.at += k + hashes + 1;
        while (l.at < l.text.len) {
            if (l.text[l.at] == '"') {
                var h: usize = 0;
                while (h < hashes and l.peek(1 + h) == '#') h += 1;
                if (h == hashes) {
                    l.at += 1 + hashes;
                    return true;
                }
            }
            if (l.text[l.at] == '\n') l.newline();
            l.at += 1;
        }
        return true;
    }

    /// The length in bytes of the UTF-8 sequence that starts with `c`.
    fn seqLen(c: u8) usize {
        if (c < 0xC0) return 1;
        if (c < 0xE0) return 2;
        if (c < 0xF0) return 3;
        return 4;
    }

    /// A `'` at the cursor: a character literal (skipped), a lifetime or a digit separator (only the quote is skipped).
    fn quote(l: *Lexer) void {
        switch (l.style.chars) {
            .none => l.at += 1,
            .c_like => {
                if (l.at > 0 and std.ascii.isAlphanumeric(l.text[l.at - 1])) {
                    l.at += 1;
                } else {
                    l.quoted('\'', false);
                }
            },
            .rust_like => {
                if (l.peek(1) == '\\') {
                    l.quoted('\'', false);
                } else if (l.at + 1 < l.text.len and l.peek(1 + seqLen(l.peek(1))) == '\'') {
                    l.at += 2 + seqLen(l.peek(1));
                } else {
                    l.at += 1;
                }
            },
        }
    }

    /// The end of the directive line that starts at the cursor, `\` continuations included.
    fn directive(l: *Lexer) void {
        l.at += 1;
        while (l.peek(0) == ' ' or l.peek(0) == '\t') l.at += 1;
        const word = l.at;
        while (identChar(l.peek(0))) l.at += 1;
        if (std.mem.eql(u8, l.text[word..l.at], "define")) {
            while (l.peek(0) == ' ' or l.peek(0) == '\t') l.at += 1;
            if (identStart(l.peek(0))) {
                const start = l.at;
                while (identChar(l.peek(0))) l.at += 1;
                l.push(.define, start, l.at);
            }
        }
        while (l.at < l.text.len and l.text[l.at] != '\n') {
            if (l.text[l.at] == '\\' and l.peek(1) == '\n') {
                l.at += 1;
                l.newline();
            } else if (l.text[l.at] == '\\' and l.peek(1) == '\r' and l.peek(2) == '\n') {
                l.at += 2;
                l.newline();
            }
            l.at += 1;
        }
    }

    fn open(l: *Lexer) void {
        const n = l.toks.items.len;
        const transparent = l.style.transparent_extern and n >= 2 and n != l.extern_used and l.toks.items[n - 1].kind == .string and l.toks.items[n - 2].is("extern");
        if (transparent) {
            l.extern_used = n;
            l.pushBrace(false);
        } else {
            l.push(.punct, l.at, l.at + 1);
            l.depth += 1;
            l.pushBrace(true);
        }
        l.at += 1;
    }

    fn close(l: *Lexer) void {
        if (l.braces.pop()) |counted| {
            if (counted) {
                l.depth -= 1;
                l.push(.punct, l.at, l.at + 1);
            }
        } else {
            l.push(.punct, l.at, l.at + 1);
        }
        l.at += 1;
    }

    fn run(l: *Lexer) void {
        while (l.at < l.text.len) {
            const c = l.text[l.at];
            if (c == '\n') {
                l.newline();
                l.at += 1;
                continue;
            }
            if (c == ' ' or c == '\t' or c == '\r' or c == 0x0b or c == 0x0c) {
                l.at += 1;
                continue;
            }
            const first = l.bol;
            l.bol = false;
            if (l.style.slash_comments and c == '/' and l.peek(1) == '/') {
                l.toLineEnd();
            } else if (l.style.slash_comments and c == '/' and l.peek(1) == '*') {
                l.blockComment();
            } else if (c == '#' and l.style.directives and first) {
                l.directive();
            } else if (c == '#' and l.style.hash_comments) {
                l.toLineEnd();
            } else if (c == '\\' and l.style.line_strings and l.peek(1) == '\\') {
                l.toLineEnd();
            } else if (l.style.python_strings and (l.startsWith("\"\"\"") or l.startsWith("'''"))) {
                const q = l.text[l.at];
                l.at += 3;
                l.untilClose(&.{ q, q, q });
            } else if (c == '"' or (c == '\'' and l.style.python_strings)) {
                const start = l.at;
                const start_line = l.line;
                const start_col = start - l.line_start;
                l.quoted(c, l.style.rust_strings);
                l.pushTok(.{ .kind = .string, .text = l.text[start..l.at], .line = start_line, .col = @intCast(start_col), .depth = l.depth });
            } else if (c == '\'') {
                l.quote();
            } else if (l.style.rust_strings and (c == 'r' or c == 'b') and l.rawString()) {
                // skipped as a string
            } else if (identStart(c)) {
                const start = l.at;
                while (l.at < l.text.len and identChar(l.text[l.at])) l.at += 1;
                l.push(.ident, start, l.at);
            } else if (std.ascii.isDigit(c)) {
                const start = l.at;
                while (l.at < l.text.len and identChar(l.text[l.at])) l.at += 1;
                l.push(.punct, start, l.at);
            } else if (c == '{') {
                l.open();
            } else if (c == '}') {
                l.close();
            } else {
                l.push(.punct, l.at, l.at + 1);
                l.at += 1;
            }
        }
    }
};

/// The tokens of `text` as `style` reads it.
pub fn lex(a: Alloc, style: Style, text: []const u8) Alloc.Error![]const Tok {
    var l = Lexer{ .a = a, .style = style, .text = text };
    l.run();
    if (l.failed) return error.OutOfMemory;
    return l.toks.items;
}

/// The definitions of `text`, the source named `name`, in `language`, in the order they are written.
const scan_zig = @import("scan_zig.zig");
const scan_rust = @import("scan_rust.zig");
const scan_mojo = @import("scan_mojo.zig");
const scan_c = @import("scan_c.zig");

/// The definitions of `text`, the source named `name`, in `language`, in the order they are written.
pub fn scan(a: Alloc, language: Language, name: []const u8, text: []const u8) Alloc.Error![]const Def {
    return switch (language) {
        .zig => scan_zig.scan(a, try lex(a, scan_zig.style, text)),
        .rust => scan_rust.scan(a, try lex(a, scan_rust.style, text)),
        .mojo => scan_mojo.scan(a, try lex(a, scan_mojo.style, text)),
        .c => scan_c.scan(a, try lex(a, scan_c.style, text), common.hasExt(name, &.{ ".h", ".hh", ".hpp", ".hxx" })),
    };
}
