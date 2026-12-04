//! The tokens of the Starlark lexer (lexer.zig) and the text each prints as: the same words as starlark-rust's
//! `impl Display for Token` (starlark_syntax/src/lexer.rs), which the lexer goldens of starlark/conformance/data/syntax hold.

const std = @import("std");
const Writer = std.Io.Writer;

pub const Keyword = enum {
    @"and",
    @"break",
    @"continue",
    def,
    elif,
    @"else",
    @"for",
    @"if",
    in,
    lambda,
    load,
    not,
    @"or",
    pass,
    @"return",
};

/// Python keywords Starlark reserves: an identifier with one of these names is a lexer error.
pub const reserved = [_][]const u8{
    "as",
    "assert",
    "async",
    "await",
    "class",
    "del",
    "except",
    "finally",
    "from",
    "global",
    "import",
    "is",
    "nonlocal",
    "raise",
    "try",
    "while",
    "with",
    "yield",
};

pub const Symbol = enum {
    comma,
    semicolon,
    colon,
    plus_equal,
    minus_equal,
    star_equal,
    slash_equal,
    slash_slash_equal,
    percent_equal,
    equal_equal,
    bang_equal,
    less_equal,
    greater_equal,
    star_star,
    minus_greater,
    equal,
    less_than,
    greater_than,
    minus,
    plus,
    star,
    percent,
    slash,
    slash_slash,
    dot,
    ampersand,
    pipe,
    caret,
    less_less,
    greater_greater,
    tilde,
    ampersand_equal,
    pipe_equal,
    caret_equal,
    less_less_equal,
    greater_greater_equal,
    ellipsis,
    opening_square,
    opening_curly,
    opening_round,
    closing_square,
    closing_curly,
    closing_round,

    /// The source text of the symbol.
    pub fn text(s: Symbol) []const u8 {
        return symbol_texts[@intFromEnum(s)];
    }
};

/// The text of each `Symbol`, in the order of the enum.
pub const symbol_texts = [_][]const u8{
    ",",  ";",  ":",  "+=", "-=", "*=", "/=", "//=", "%=", "==", "!=", "<=", ">=", "**", "->",  "=",   "<",   ">", "-", "+", "*", "%",
    "/",  "//", ".",  "&",  "|",  "^",  "<<", ">>",  "~",  "&=", "|=", "^=", "<<=", ">>=", "...", "[", "{", "(", "]", "}", ")",
};

comptime {
    std.debug.assert(symbol_texts.len == @typeInfo(Symbol).@"enum".fields.len);
}

/// An integer literal's value: `small` when it fits an i32 (starlark-rust's `TokenInt::I32`), otherwise its decimal digits (`TokenInt::BigInt`;
/// a literal has no sign).
pub const Int = union(enum) {
    small: i32,
    big: []const u8,
};

/// The quotes of an f-string.
pub const FStringQuote = enum {
    single,
    double,
    triple_single,
    triple_double,

    pub fn char(q: FStringQuote) u8 {
        return switch (q) {
            .single, .triple_single => '\'',
            .double, .triple_double => '"',
        };
    }

    pub fn isTriple(q: FStringQuote) bool {
        return q == .triple_single or q == .triple_double;
    }
};

pub const Token = union(enum) {
    /// A new indentation block starts.
    indent,
    /// An indentation block ends.
    dedent,
    /// A line ends (outside brackets), or the input does.
    newline,
    /// A comment: the text after `#`, without a final `\r`.
    comment: []const u8,
    identifier: []const u8,
    keyword: Keyword,
    symbol: Symbol,
    int: Int,
    float: f64,
    /// A string literal's value, its escapes resolved.
    string: []const u8,
    /// A bytes literal's value (`b'...'`).
    bytes: []const u8,
    fstring_start: FStringQuote,
    /// Text of an f-string between its expressions, its escapes resolved.
    fstring_text: []const u8,
    fstring_expr_start,
    fstring_expr_end,
    /// The `!` of a conversion (`{x!r}`) at the top level of an f-string expression.
    fstring_bang,
    fstring_end,

    /// The text starlark-rust's `Display` gives the token.
    pub fn format(t: Token, w: *Writer) Writer.Error!void {
        switch (t) {
            .indent => try w.writeAll("new indentation block"),
            .dedent => try w.writeAll("end of indentation block"),
            .newline => try w.writeAll("new line"),
            .comment => |c| try w.print("comment '{s}'", .{c}),
            .identifier => |s| try w.print("identifier '{s}'", .{s}),
            .keyword => |k| try w.print("keyword '{s}'", .{@tagName(k)}),
            .symbol => |s| try w.print("symbol '{s}'", .{s.text()}),
            .int => |i| switch (i) {
                .small => |v| try w.print("integer literal '{d}'", .{v}),
                .big => |v| try w.print("integer literal '{s}'", .{v}),
            },
            .float => |f| {
                try w.writeAll("float literal '");
                try writeFloat(w, f);
                try w.writeAll("'");
            },
            .string => |s| {
                try w.writeAll("string literal ");
                try writeDebugStr(w, s);
            },
            .bytes => |b| try w.print("bytes literal ({d} bytes)", .{b.len}),
            .fstring_start => try w.writeAll("f-string start"),
            .fstring_text => |s| {
                try w.writeAll("f-string text ");
                try writeDebugStr(w, s);
            },
            .fstring_expr_start => try w.writeAll("f-string expression start '{'"),
            .fstring_expr_end => try w.writeAll("f-string expression end '}'"),
            .fstring_bang => try w.writeAll("f-string bang '!'"),
            .fstring_end => try w.writeAll("f-string end"),
        }
    }
};

/// A float as Rust's `Display` for f64 writes it: the shortest digits that read back as the same value, in positional notation
/// (never an exponent), with no fraction for a whole number (`0`, `10000000000`, `0.0000000001`) and `inf` for infinity. A literal is
/// never negative or NaN.
pub fn writeFloat(w: *Writer, f: f64) Writer.Error!void {
    if (std.math.isInf(f)) return w.writeAll("inf");
    // Zig's `{e}` gives the shortest round-trip digits in scientific form: `d[.ddd]e[-]x`.
    var buf: [64]u8 = undefined;
    const sci = std.fmt.bufPrint(&buf, "{e}", .{f}) catch unreachable;
    const e_at = std.mem.indexOfScalar(u8, sci, 'e').?;
    var digits_buf: [32]u8 = undefined;
    var n: usize = 0;
    for (sci[0..e_at]) |c| {
        if (c == '.') continue;
        digits_buf[n] = c;
        n += 1;
    }
    const digits = digits_buf[0..n];
    // The exponent: an optional `-` and decimal digits.
    const negative = sci[e_at + 1] == '-';
    var exp: i32 = 0;
    for (sci[e_at + 1 + @intFromBool(negative) ..]) |c| exp = exp * 10 + (c - '0');
    if (negative) exp = -exp;
    // The number of digits before the decimal point.
    const point = exp + 1;
    if (point <= 0) {
        try w.writeAll("0.");
        try w.splatByteAll('0', @intCast(-point));
        try w.writeAll(digits);
    } else if (point >= n) {
        try w.writeAll(digits);
        try w.splatByteAll('0', @as(usize, @intCast(point)) - n);
    } else {
        const p: usize = @intCast(point);
        try w.writeAll(digits[0..p]);
        try w.writeAll(".");
        try w.writeAll(digits[p..]);
    }
}

/// A string as Rust's `{:?}` writes a `str`: in double quotes, with `\0 \t \r \n \\ \"` escaped, and `\u{hex}` for a control character
/// and for the other characters Rust does not print as themselves. `s` is UTF-8.
///
/// Rust decides the last group from Unicode tables (`is_printable`, `is_grapheme_extended`). This port escapes the characters of
/// `escaped_ranges` and prints every other character as itself, so a non-ASCII character outside those ranges that Rust escapes
/// (an unassigned code point, a rarer format or combining character) prints differently here.
pub fn writeDebugStr(w: *Writer, s: []const u8) Writer.Error!void {
    try w.writeByte('"');
    var i: usize = 0;
    while (i < s.len) {
        const n = charLen(s[i..]);
        const cp = decode(s[i .. i + n]);
        switch (cp) {
            0 => try w.writeAll("\\0"),
            '\t' => try w.writeAll("\\t"),
            '\r' => try w.writeAll("\\r"),
            '\n' => try w.writeAll("\\n"),
            '\\' => try w.writeAll("\\\\"),
            '"' => try w.writeAll("\\\""),
            else => if (isEscaped(cp)) try w.print("\\u{{{x}}}", .{cp}) else try w.writeAll(s[i .. i + n]),
        }
        i += n;
    }
    try w.writeByte('"');
}

/// Code points `writeDebugStr` writes as `\u{...}`: the C0 and C1 controls and DEL, the soft hyphen, combining diacritical marks
/// (grapheme extenders), zero-width and bidirectional format characters, line and paragraph separators, the byte order mark,
/// private-use characters and the interlinear annotation characters.
const escaped_ranges = [_][2]u21{
    .{ 0x00, 0x1f },     .{ 0x7f, 0x9f },     .{ 0xad, 0xad },     .{ 0x300, 0x36f },   .{ 0x200b, 0x200f },
    .{ 0x2028, 0x202e }, .{ 0x2060, 0x206f }, .{ 0xd800, 0xf8ff }, .{ 0xfeff, 0xfeff }, .{ 0xfff9, 0xfffb },
};

fn isEscaped(cp: u21) bool {
    for (escaped_ranges) |r| {
        if (cp >= r[0] and cp <= r[1]) return true;
    }
    return false;
}

/// The length of the UTF-8 character `s` starts with (1 for a byte that does not start one), at most `s.len`.
pub fn charLen(s: []const u8) usize {
    const b = s[0];
    const n: usize = if (b < 0xc0) 1 else if (b < 0xe0) 2 else if (b < 0xf0) 3 else 4;
    return @min(n, s.len);
}

/// The code point of one UTF-8 character (as `charLen` delimits it).
fn decode(c: []const u8) u21 {
    if (c.len == 1) return c[0];
    var cp: u21 = c[0] & (@as(u8, 0x7f) >> @intCast(c.len));
    for (c[1..]) |b| cp = (cp << 6) | (b & 0x3f);
    return cp;
}

/// The number of characters of UTF-8 text: the width Rust's `{:<width$}` pads to.
pub fn charCount(s: []const u8) usize {
    var n: usize = 0;
    for (s) |b| {
        if (b & 0xc0 != 0x80) n += 1;
    }
    return n;
}
