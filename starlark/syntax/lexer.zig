//! The Starlark lexer: a port of starlark-rust's `Lexer` (starlark_syntax/src/lexer.rs, facebook/starlark-rust commit
//! e275d8a166e664018e99ac8a1adaa2e7b2c51794), which the lexer goldens of starlark/conformance/data/syntax hold token by token.
//!
//! Upstream splits the work in two: a `logos` scanner (a longest-match automaton over the token patterns, the reserved words and
//! keywords taking precedence over identifiers of the same length) and a loop around it that tracks brackets, indentation and
//! f-strings and resolves string escapes. `rawNext` is the scanner and `next` the loop, written in the same order as upstream, so the
//! tokens come out in the same order with the same spans and the first error is the same one.
//!
//! Every dialect lexes alike (upstream ignores the dialect it is given); the parser refuses what a dialect leaves out (dialect.zig).
//! The source is UTF-8, as upstream's `&str` is.

const std = @import("std");
const Allocator = std.mem.Allocator;
const tok = @import("token.zig");
const Token = tok.Token;
const Keyword = tok.Keyword;
const Symbol = tok.Symbol;
const FStringQuote = tok.FStringQuote;
const charLen = tok.charLen;

/// A token and the byte offsets of its source text, `begin` inclusive and `end` exclusive.
pub const Spanned = struct {
    begin: usize,
    token: Token,
    end: usize,
};

pub const ErrorKind = enum {
    indentation,
    invalid_input,
    invalid_tab,
    unfinished_string_literal,
    invalid_escape_sequence,
    empty_escape_sequence,
    reserved_keyword,
    starts_zero,
    unfinished_fstring_expression,
};

/// A lexer error, the span it points at, and the text its message quotes (the input, escape, keyword or literal).
pub const Failure = struct {
    kind: ErrorKind,
    text: []const u8 = "",
    begin: usize,
    end: usize,

    /// The message, as upstream's `LexemeError` displays it.
    pub fn format(f: Failure, w: *std.Io.Writer) std.Io.Writer.Error!void {
        switch (f.kind) {
            .indentation => try w.writeAll("Parse error: incorrect indentation"),
            .invalid_input => try w.print("Parse error: invalid input `{s}`", .{f.text}),
            .invalid_tab => try w.writeAll("Parse error: tabs are not allowed"),
            .unfinished_string_literal => try w.writeAll("Parse error: unfinished string literal"),
            .invalid_escape_sequence => try w.print("Parse error: invalid string escape sequence `{s}`", .{f.text}),
            .empty_escape_sequence => try w.writeAll("Parse error: missing string escape sequence, only saw `\\`"),
            .reserved_keyword => try w.print("Parse error: cannot use reserved keyword `{s}`", .{f.text}),
            .starts_zero => try w.print("Parse error: integer cannot have leading 0, got `{s}`", .{f.text}),
            .unfinished_fstring_expression => try w.writeAll("Parse error: f-string expression is missing closing `}`"),
        }
    }
};

pub const Error = error{
    /// The source is not valid Starlark: `Lexer.failure` says why and where.
    Lex,
    OutOfMemory,
};

/// What the scanner found at the start of the remaining input (upstream's logos tokens).
const Raw = union(enum) {
    comment,
    tabs,
    newline,
    /// An opening quote, with its prefix (`r`, `f`, `fr`, `b`, `br`, `rb`); the span covers both.
    quote: struct { kind: QuoteKind, char: u8 },
    reserved,
    identifier,
    keyword: Keyword,
    dec_int,
    hex_int,
    bin_int,
    oct_int,
    float,
    symbol: Symbol,
    invalid,
};

const QuoteKind = enum { plain, fstring, bytes };

const Scan = struct { raw: Raw, len: usize };

const Item = union(enum) { token: Spanned, failure: Failure };

const FState = struct {
    quote: FStringQuote,
    raw: bool,
    /// 0 while lexing the f-string's text; 1 and more inside an expression (`{` nesting).
    brace_depth: usize = 0,
    paren_depth: usize = 0,
    bracket_depth: usize = 0,
};

pub const Lexer = struct {
    /// Allocates the values of string, bytes and integer tokens and the lexer's own lists; an arena that outlives the tokens suits it.
    gpa: Allocator,
    src: []const u8,
    /// The end of the last scanned token (logos' `span().end`).
    pos: usize = 0,
    /// The start of the last scanned token (logos' `span().start`).
    tok_start: usize = 0,
    indent_levels: std.ArrayList(usize) = .empty,
    /// Tokens and errors found ahead of the one being returned (upstream's `buffer`).
    buffer: std.ArrayList(Item) = .empty,
    head: usize = 0,
    /// Open brackets minus closed ones: newlines inside brackets are not tokens.
    parens: i64 = 0,
    started: bool = false,
    done: bool = false,
    fstack: std.ArrayList(FState) = .empty,
    /// The error `next` last returned `error.Lex` for; every later call returns it again.
    failure: ?Failure = null,

    pub fn init(gpa: Allocator, src: []const u8) Lexer {
        return .{ .gpa = gpa, .src = src };
    }

    /// The next token, null at the end of the input, or `error.Lex` with `failure` set.
    pub fn next(self: *Lexer) Error!?Spanned {
        if (self.failure != null) return error.Lex;
        if (!self.started) {
            self.started = true;
            if (try self.calculateIndent()) |f| try self.push(.{ .failure = f });
        }
        while (true) {
            if (self.inFStringStringMode()) return try self.lexFStringContent();
            if (self.head < self.buffer.items.len) {
                const item = self.buffer.items[self.head];
                self.head += 1;
                switch (item) {
                    .token => |t| return t,
                    .failure => |f| return self.fail(f),
                }
            }
            if (self.done) return null;
            if (self.atFStringExprTopLevel()) {
                const rest = self.src[self.pos..];
                if (std.mem.startsWith(u8, rest, "!") and !std.mem.startsWith(u8, rest, "!=")) {
                    const at = self.pos;
                    self.pos += 1;
                    return .{ .begin = at, .token = .fstring_bang, .end = at + 1 };
                }
            }
            const raw = self.rawNext() orelse {
                self.done = true;
                for (self.indent_levels.items) |_| try self.push(.{ .token = .{ .begin = self.pos, .token = .dedent, .end = self.pos } });
                self.indent_levels.clearRetainingCapacity();
                return self.wrap(.newline);
            };
            switch (raw) {
                .tabs => {
                    try self.push(.{ .failure = .{ .kind = .invalid_tab, .begin = self.tok_start, .end = self.tok_start } });
                    continue;
                },
                .newline => {
                    if (self.parens == 0 and !self.inFStringExprMode()) {
                        const begin = self.tok_start;
                        const end = self.pos;
                        if (try self.calculateIndent()) |f| return self.fail(f);
                        return .{ .begin = begin, .token = .newline, .end = end };
                    }
                    continue;
                },
                .comment => return self.wrap(.{ .comment = self.slice()[1..] }),
                .identifier => return self.wrap(.{ .identifier = self.slice() }),
                .keyword => |k| return self.wrap(.{ .keyword = k }),
                .reserved => return self.failNow(.reserved_keyword),
                .invalid => return self.failNow(.invalid_input),
                .dec_int => {
                    const s = self.slice();
                    if (s.len > 1 and s[0] == '0') return self.failNow(.starts_zero);
                    return self.wrap(.{ .int = try intValue(self.gpa, s, 10) });
                },
                .hex_int => return self.wrap(.{ .int = try intValue(self.gpa, self.slice()[2..], 16) }),
                .bin_int => return self.wrap(.{ .int = try intValue(self.gpa, self.slice()[2..], 2) }),
                .oct_int => return self.wrap(.{ .int = try intValue(self.gpa, self.slice()[2..], 8) }),
                .float => {
                    // The scanner only gives text `parseFloat` reads (digits, one point, an exponent); a value past f64's range is inf.
                    const f = std.fmt.parseFloat(f64, self.slice()) catch unreachable;
                    return self.wrap(.{ .float = f });
                },
                .quote => |q| {
                    const prefix = self.pos - self.tok_start - 1;
                    switch (q.kind) {
                        .plain => return try self.quoted(q.char, prefix == 1, .string),
                        .bytes => return try self.quoted(q.char, prefix == 2, .bytes),
                        .fstring => return try self.startFString(q.char, prefix == 2),
                    }
                },
                .symbol => |s| switch (s) {
                    .opening_curly => {
                        self.parens += 1;
                        if (self.inFStringExprMode()) self.topF().brace_depth += 1;
                        return self.wrap(.{ .symbol = s });
                    },
                    .opening_round => {
                        self.parens += 1;
                        if (self.inFStringExprMode()) self.topF().paren_depth += 1;
                        return self.wrap(.{ .symbol = s });
                    },
                    .opening_square => {
                        self.parens += 1;
                        if (self.inFStringExprMode()) self.topF().bracket_depth += 1;
                        return self.wrap(.{ .symbol = s });
                    },
                    .closing_curly => {
                        if (self.atFStringExprTopLevel()) {
                            self.topF().brace_depth = 0;
                            return self.wrap(.fstring_expr_end);
                        }
                        if (self.inFStringExprMode()) self.topF().brace_depth -= 1;
                        self.parens -= 1;
                        return self.wrap(.{ .symbol = s });
                    },
                    .closing_round => {
                        self.parens -= 1;
                        if (self.inFStringExprMode()) self.topF().paren_depth -|= 1;
                        return self.wrap(.{ .symbol = s });
                    },
                    .closing_square => {
                        self.parens -= 1;
                        if (self.inFStringExprMode()) self.topF().bracket_depth -|= 1;
                        return self.wrap(.{ .symbol = s });
                    },
                    else => return self.wrap(.{ .symbol = s }),
                },
            }
        }
    }

    fn push(self: *Lexer, item: Item) Allocator.Error!void {
        try self.buffer.append(self.gpa, item);
    }

    fn fail(self: *Lexer, f: Failure) error{Lex} {
        self.failure = f;
        return error.Lex;
    }

    /// An error of `kind` quoting the token just scanned, at its span.
    fn failNow(self: *Lexer, kind: ErrorKind) error{Lex} {
        return self.fail(.{ .kind = kind, .text = self.slice(), .begin = self.tok_start, .end = self.pos });
    }

    fn slice(self: *const Lexer) []const u8 {
        return self.src[self.tok_start..self.pos];
    }

    fn wrap(self: *const Lexer, t: Token) Spanned {
        return .{ .begin = self.tok_start, .token = t, .end = self.pos };
    }

    fn topF(self: *Lexer) *FState {
        return &self.fstack.items[self.fstack.items.len - 1];
    }

    fn inFStringStringMode(self: *const Lexer) bool {
        const s = self.fstack.getLastOrNull() orelse return false;
        return s.brace_depth == 0;
    }

    fn inFStringExprMode(self: *const Lexer) bool {
        const s = self.fstack.getLastOrNull() orelse return false;
        return s.brace_depth > 0;
    }

    fn atFStringExprTopLevel(self: *const Lexer) bool {
        const s = self.fstack.getLastOrNull() orelse return false;
        return s.brace_depth == 1 and s.paren_depth == 0 and s.bracket_depth == 0;
    }

    /// After a newline (or at the start): the comment lines and blank space before the next line of code, and the indentation of that
    /// line, which opens a block (`indent`), closes blocks (`dedent`, one per block) or neither. A tab in the indentation is an error,
    /// as is a dedent to a column no open block starts at. Upstream's `calculate_indent`.
    fn calculateIndent(self: *Lexer) Allocator.Error!?Failure {
        const s = self.src;
        var i = self.pos;
        var spaces: usize = 0;
        var tabs: usize = 0;
        var indent_start = self.pos;
        while (true) {
            if (i == s.len) {
                self.pos = i;
                return null;
            }
            const c = s[i];
            i += 1;
            switch (c) {
                ' ' => spaces += 1,
                '\t' => tabs += 1,
                // A blank line: its newline is the next token.
                '\n' => {
                    self.pos = i - 1;
                    return null;
                },
                '\r' => {},
                // A line of only a comment gives the comment and no newline.
                '#' => {
                    spaces = 0;
                    tabs = 0;
                    const start = i - 1;
                    while (i < s.len and s[i] != '\n') i += 1;
                    try self.pushComment(start, i);
                    if (i == s.len) {
                        self.pos = i;
                        return null;
                    }
                    i += 1;
                    indent_start = i;
                },
                else => break,
            }
        }
        self.pos = i - 1;
        if (tabs > 0) return .{ .kind = .invalid_tab, .begin = self.tok_start, .end = self.tok_start };
        const indent = spaces;
        const now = self.indent_levels.getLastOrNull() orelse 0;
        if (indent > now) {
            try self.indent_levels.append(self.gpa, indent);
            try self.push(.{ .token = .{ .begin = indent_start, .token = .indent, .end = self.pos } });
        } else if (indent < now) {
            var dedents: usize = 1;
            _ = self.indent_levels.pop();
            while (true) {
                const level = self.indent_levels.getLastOrNull() orelse 0;
                if (level == indent) break;
                if (level < indent) return .{ .kind = .indentation, .begin = self.tok_start, .end = self.pos };
                dedents += 1;
                _ = self.indent_levels.pop();
            }
            for (0..dedents) |_| try self.push(.{ .token = .{ .begin = indent_start, .token = .dedent, .end = indent_start } });
        }
        return null;
    }

    /// The comment `#...` at `start..end`, less a final `\r`.
    fn pushComment(self: *Lexer, start: usize, end: usize) Allocator.Error!void {
        const e = if (end > start + 1 and self.src[end - 1] == '\r') end - 1 else end;
        try self.push(.{ .token = .{ .begin = start, .token = .{ .comment = self.src[start + 1 .. e] }, .end = e } });
    }

    /// A string or bytes literal whose opening quote `q` (after its prefix) was just scanned: upstream's `string` and `bytes_string`.
    /// Text without escapes is returned as a slice of the source; with escapes, `\r` or a line continuation it is copied and resolved.
    /// `raw` keeps backslashes (a backslash before a quote still keeps the quote in the literal).
    fn quoted(self: *Lexer, q: u8, raw: bool, kind: StrKind) Error!Spanned {
        const rest = self.src[self.pos..];
        const triple = std.mem.startsWith(u8, rest, &.{ q, q });
        const string_start = self.tok_start;
        var string_end = self.pos;
        var stop: Stop = .{ .q = q, .triple = triple };
        var i: usize = if (triple) 2 else 0;
        const contents_start = i;
        while (true) {
            if (i == rest.len) {
                const in_expr = kind == .string and self.inFStringExprMode();
                return self.fail(.{ .kind = if (in_expr) .unfinished_fstring_expression else .unfinished_string_literal, .begin = string_start, .end = string_end + i });
            }
            const c = rest[i];
            i += 1;
            if (stop.at(c)) {
                self.pos += i;
                const contents = rest[contents_start .. i - @as(usize, if (triple) 3 else 1)];
                return .{ .begin = string_start, .token = literal(kind, contents), .end = string_end + i };
            }
            if (c == '\\' or c == '\r' or (c == '\n' and !triple)) break;
        }
        var res: std.ArrayList(u8) = .empty;
        i -= 1;
        try res.appendSlice(self.gpa, rest[contents_start..i]);
        while (i < rest.len) {
            const c = rest[i];
            i += 1;
            if (stop.at(c)) {
                self.pos += i;
                if (triple) res.shrinkRetainingCapacity(res.items.len - 2);
                return .{ .begin = string_start, .token = literal(kind, res.items), .end = string_end + i };
            }
            switch (c) {
                '\n' => if (triple) try res.append(self.gpa, c) else {
                    // Unfinished: the span stops before the newline.
                    string_end -|= 1;
                    break;
                },
                '\r' => {},
                '\\' => if (raw) {
                    if (i == rest.len) break;
                    const n = charLen(rest[i..]);
                    if (rest[i] != '\'' and rest[i] != '"') try res.append(self.gpa, '\\');
                    try res.appendSlice(self.gpa, rest[i .. i + n]);
                    i += n;
                } else {
                    const at = i;
                    if (!try escape(self.gpa, rest, &i, &res, kind)) {
                        const bad = rest[at..i];
                        return self.fail(.{
                            .kind = if (bad.len == 0) .empty_escape_sequence else .invalid_escape_sequence,
                            .text = bad,
                            .begin = string_end + at - 1,
                            .end = string_end + i,
                        });
                    }
                },
                else => try res.append(self.gpa, c),
            }
        }
        return self.fail(.{ .kind = .unfinished_string_literal, .begin = string_start, .end = string_end + i });
    }

    /// `f"` or `f'` (or `fr`) was just scanned: an f-string opens (with `"""` or `'''` for a triple-quoted one).
    fn startFString(self: *Lexer, q: u8, raw: bool) Error!Spanned {
        const triple = std.mem.startsWith(u8, self.src[self.pos..], &.{ q, q });
        if (triple) self.pos += 2;
        const quote: FStringQuote = if (q == '"')
            (if (triple) .triple_double else .double)
        else
            (if (triple) .triple_single else .single);
        try self.fstack.append(self.gpa, .{ .quote = quote, .raw = raw });
        return self.wrap(.{ .fstring_start = quote });
    }

    /// Inside an f-string, outside its expressions: the text up to the next expression (`{`) or the closing quote, then the token that
    /// starts there (queued behind the text). `{{` and `}}` are a literal brace; a lone `}` is an error. Upstream's `lex_fstring_content`.
    fn lexFStringContent(self: *Lexer) Error!Spanned {
        const st = self.topF().*;
        const qc = st.quote.char();
        const triple = st.quote.isTriple();
        const start = self.pos;
        const rest = self.src[start..];
        var text: std.ArrayList(u8) = .empty;
        var quotes: usize = 0;
        var i: usize = 0;
        while (true) {
            if (i == rest.len) return self.fail(.{ .kind = .unfinished_string_literal, .begin = start, .end = start + i });
            const c = rest[i];
            i += 1;
            if (c == '{') {
                if (i < rest.len and rest[i] == '{') {
                    i += 1;
                    try text.append(self.gpa, '{');
                    quotes = 0;
                    continue;
                }
                const brace = start + i - 1;
                self.topF().brace_depth = 1;
                self.pos = brace + 1;
                return self.textThen(start, text.items, .{ .begin = brace, .token = .fstring_expr_start, .end = brace + 1 });
            }
            if (c == '}') {
                if (i < rest.len and rest[i] == '}') {
                    i += 1;
                    try text.append(self.gpa, '}');
                    quotes = 0;
                    continue;
                }
                return self.fail(.{ .kind = .invalid_input, .text = "}", .begin = start + i - 1, .end = start + i });
            }
            if (c == qc) {
                quotes += 1;
                if (!triple or quotes == 3) {
                    if (triple) text.shrinkRetainingCapacity(text.items.len - 2);
                    self.pos = start + i;
                    _ = self.fstack.pop();
                    const len: usize = if (triple) 3 else 1;
                    return self.textThen(start, text.items, .{ .begin = self.pos - len, .token = .fstring_end, .end = self.pos });
                }
                try text.append(self.gpa, c);
                continue;
            }
            quotes = 0;
            switch (c) {
                '\\' => if (st.raw) {
                    // A backslash stays, except before the f-string's own quote.
                    if (i == rest.len) {
                        try text.append(self.gpa, '\\');
                    } else {
                        const n = charLen(rest[i..]);
                        if (rest[i] != qc) try text.append(self.gpa, '\\');
                        try text.appendSlice(self.gpa, rest[i .. i + n]);
                        i += n;
                    }
                } else if (!try escape(self.gpa, rest, &i, &text, .string)) {
                    return self.fail(.{ .kind = .invalid_escape_sequence, .text = "\\", .begin = start + i - 1, .end = start + i });
                },
                '\n' => if (triple) try text.append(self.gpa, c) else {
                    return self.fail(.{ .kind = .unfinished_string_literal, .begin = start, .end = start + i });
                },
                '\r' => {},
                else => try text.append(self.gpa, c),
            }
        }
    }

    /// `then`, preceded by an f-string text token for `text` (from `start` to where `then` begins) when there is text.
    fn textThen(self: *Lexer, start: usize, text: []const u8, then: Spanned) Allocator.Error!Spanned {
        if (text.len == 0) return then;
        try self.push(.{ .token = then });
        return .{ .begin = start, .token = .{ .fstring_text = text }, .end = then.begin };
    }

    /// The scanner: skips spaces and escaped newlines, then scans the longest token at the start of what is left. Null at the end.
    fn rawNext(self: *Lexer) ?Raw {
        const s = self.src;
        var p = self.pos;
        while (p < s.len) {
            if (s[p] == ' ') {
                p += 1;
            } else if (std.mem.startsWith(u8, s[p..], "\\\n")) {
                p += 2;
            } else if (std.mem.startsWith(u8, s[p..], "\\\r\n")) {
                p += 3;
            } else break;
        }
        self.tok_start = p;
        self.pos = p;
        if (p == s.len) return null;
        const found = scan(s, p);
        self.pos = p + found.len;
        return found.raw;
    }
};

/// The longest token at `s[p..]` (not empty, not at a space).
fn scan(s: []const u8, p: usize) Scan {
    const rest = s[p..];
    return switch (rest[0]) {
        '#' => .{ .raw = .comment, .len = 1 + countWhile(rest[1..], notLineEnd) },
        '\t' => .{ .raw = .tabs, .len = countWhile(rest, isTab) },
        '\n' => .{ .raw = .newline, .len = 1 },
        '\r' => if (std.mem.startsWith(u8, rest, "\r\n")) .{ .raw = .newline, .len = 2 } else .{ .raw = .invalid, .len = 1 },
        '\'', '"' => .{ .raw = .{ .quote = .{ .kind = .plain, .char = rest[0] } }, .len = 1 },
        'a'...'z', 'A'...'Z', '_' => word(rest),
        '0'...'9' => number(rest),
        '.' => if (rest.len > 1 and isDigit(rest[1])) .{ .raw = .float, .len = exponentEnd(rest, 1 + countWhile(rest[1..], isDigit)) } else symbol(rest),
        else => symbol(rest),
    };
}

fn word(rest: []const u8) Scan {
    const n = 1 + countWhile(rest[1..], isWordChar);
    const w = rest[0..n];
    if (n < rest.len and (rest[n] == '\'' or rest[n] == '"')) {
        const kind: ?QuoteKind = if (eql(w, "r"))
            .plain
        else if (eql(w, "f") or eql(w, "fr"))
            .fstring
        else if (eql(w, "b") or eql(w, "br") or eql(w, "rb"))
            .bytes
        else
            null;
        if (kind) |k| return .{ .raw = .{ .quote = .{ .kind = k, .char = rest[n] } }, .len = n + 1 };
    }
    if (std.meta.stringToEnum(Keyword, w)) |k| return .{ .raw = .{ .keyword = k }, .len = n };
    for (tok.reserved) |r| {
        if (eql(w, r)) return .{ .raw = .reserved, .len = n };
    }
    return .{ .raw = .identifier, .len = n };
}

/// The longest of the integer and float patterns at `rest` (which starts with a digit).
fn number(rest: []const u8) Scan {
    const digits = countWhile(rest, isDigit);
    var best: Scan = .{ .raw = .dec_int, .len = digits };
    if (rest[0] == '0' and rest.len > 2) {
        const prefixed: ?Scan = switch (rest[1]) {
            'x', 'X' => .{ .raw = .hex_int, .len = 2 + countWhile(rest[2..], std.ascii.isHex) },
            'b', 'B' => .{ .raw = .bin_int, .len = 2 + countWhile(rest[2..], isBin) },
            'o', 'O' => .{ .raw = .oct_int, .len = 2 + countWhile(rest[2..], isOct) },
            else => null,
        };
        if (prefixed) |pf| {
            if (pf.len > 2) best = pf;
        }
    }
    const float_end = if (digits < rest.len and rest[digits] == '.')
        exponentEnd(rest, digits + 1 + countWhile(rest[digits + 1 ..], isDigit))
    else
        exponentEnd(rest, digits);
    if (float_end > digits and float_end > best.len) best = .{ .raw = .float, .len = float_end };
    return best;
}

/// Past an exponent (`[eE][-+]?[0-9]+`) at `rest[at..]`, or `at` when there is none.
fn exponentEnd(rest: []const u8, at: usize) usize {
    if (at >= rest.len or (rest[at] != 'e' and rest[at] != 'E')) return at;
    var q = at + 1;
    if (q < rest.len and (rest[q] == '+' or rest[q] == '-')) q += 1;
    const n = countWhile(rest[q..], isDigit);
    return if (n > 0) q + n else at;
}

/// The longest symbol at `rest`, or one invalid character.
fn symbol(rest: []const u8) Scan {
    var best: ?Symbol = null;
    var best_len: usize = 0;
    for (tok.symbol_texts, 0..) |t, i| {
        if (t.len > best_len and std.mem.startsWith(u8, rest, t)) {
            best = @enumFromInt(i);
            best_len = t.len;
        }
    }
    if (best) |b| return .{ .raw = .{ .symbol = b }, .len = best_len };
    return .{ .raw = .invalid, .len = charLen(rest) };
}

fn countWhile(s: []const u8, comptime pred: fn (u8) bool) usize {
    var n: usize = 0;
    while (n < s.len and pred(s[n])) n += 1;
    return n;
}

fn notLineEnd(c: u8) bool {
    return c != '\n' and c != '\r';
}

fn isTab(c: u8) bool {
    return c == '\t';
}

fn isDigit(c: u8) bool {
    return c >= '0' and c <= '9';
}

fn isBin(c: u8) bool {
    return c == '0' or c == '1';
}

fn isOct(c: u8) bool {
    return c >= '0' and c <= '7';
}

fn isWordChar(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '_';
}

fn eql(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

/// The value of an integer literal's digits in `radix` (no prefix, no sign): an i32 when it fits, else its decimal digits.
pub fn intValue(gpa: Allocator, digits: []const u8, radix: u8) Allocator.Error!tok.Int {
    if (std.fmt.parseInt(u64, digits, radix)) |v| {
        if (v <= std.math.maxInt(i32)) return .{ .small = @intCast(v) };
        return .{ .big = try std.fmt.allocPrint(gpa, "{d}", .{v}) };
    } else |_| {}
    // Past u64: base 10^9 limbs, least significant first; each digit adds at most one limb.
    const base = 1_000_000_000;
    var limbs = try std.ArrayList(u32).initCapacity(gpa, digits.len + 1);
    defer limbs.deinit(gpa);
    limbs.appendAssumeCapacity(0);
    for (digits) |d| {
        // The scanner gives only digits of `radix`.
        var carry: u64 = if (d <= '9') d - '0' else (d | 0x20) - 'a' + 10;
        for (limbs.items) |*l| {
            const v = @as(u64, l.*) * radix + carry;
            l.* = @intCast(v % base);
            carry = v / base;
        }
        if (carry > 0) limbs.appendAssumeCapacity(@intCast(carry));
    }
    // The top limb without leading zeros, then nine digits for each limb below it.
    const out = try gpa.alloc(u8, 9 * limbs.items.len);
    var n: usize = 0;
    var top = limbs.items[limbs.items.len - 1];
    var top_digits: [9]u8 = undefined;
    var k: usize = 0;
    while (top > 0) : (top /= 10) {
        top_digits[k] = '0' + @as(u8, @intCast(top % 10));
        k += 1;
    }
    while (k > 0) {
        k -= 1;
        out[n] = top_digits[k];
        n += 1;
    }
    var i = limbs.items.len - 1;
    while (i > 0) {
        i -= 1;
        var limb = limbs.items[i];
        var j: usize = 9;
        while (j > 0) : (limb /= 10) {
            j -= 1;
            out[n + j] = '0' + @as(u8, @intCast(limb % 10));
        }
        n += 9;
    }
    return .{ .big = out[0..n] };
}


const StrKind = enum { string, bytes };

fn literal(kind: StrKind, value: []const u8) Token {
    return switch (kind) {
        .string => .{ .string = value },
        .bytes => .{ .bytes = value },
    };
}

/// Where a literal ends: its quote, or the third of three quotes in a row for a triple-quoted one.
const Stop = struct {
    q: u8,
    triple: bool,
    seen: usize = 0,

    fn at(self: *Stop, c: u8) bool {
        if (!self.triple) return c == self.q;
        if (c != self.q) {
            self.seen = 0;
            return false;
        }
        self.seen += 1;
        return self.seen == 3;
    }
};

/// The escape after a backslash at `rest[i.*..]`, appended to `res` resolved; `i` moves past what it read. False when it is not a valid
/// escape (then `rest[start..i]` is what was read). Upstream's `escape` (strings: `\x`, octal and `\u` give a character, written as
/// UTF-8) and `escape_bytes` (bytes: `\x` and octal give one byte, octal above 255 is an error). An unknown escape keeps its backslash.
fn escape(gpa: Allocator, rest: []const u8, i: *usize, res: *std.ArrayList(u8), kind: StrKind) Allocator.Error!bool {
    if (i.* == rest.len) return false;
    const n = charLen(rest[i.*..]);
    const c = rest[i.*];
    i.* += n;
    const simple: ?u8 = switch (c) {
        'n' => '\n',
        'r' => '\r',
        't' => '\t',
        'a' => 0x07,
        'b' => 0x08,
        'f' => 0x0c,
        'v' => 0x0b,
        '"', '\'', '\\' => c,
        else => null,
    };
    if (simple) |s| {
        try res.append(gpa, s);
        return true;
    }
    switch (c) {
        // A line continuation.
        '\n' => return true,
        '\r' => {
            // Only before `\n`; whatever follows is read either way.
            const ok = i.* < rest.len and rest[i.*] == '\n';
            if (i.* < rest.len) i.* += charLen(rest[i.*..]);
            return ok;
        },
        'x', 'u', 'U', '0'...'7' => {
            const digits: usize, const radix: u8 = switch (c) {
                'x' => .{ 2, 16 },
                'u' => .{ 4, 16 },
                'U' => .{ 8, 16 },
                else => .{ 3, 8 },
            };
            if (radix == 8) i.* -= 1;
            const min = if (radix == 8) 1 else digits;
            const v = escapeValue(rest, i, min, digits, radix) orelse return false;
            if (kind == .bytes and c != 'u' and c != 'U') {
                if (v > 0xff) return false;
                try res.append(gpa, @intCast(v));
                return true;
            }
            try res.print(gpa, "{u}", .{v});
            return true;
        },
        else => {
            try res.append(gpa, '\\');
            try res.appendSlice(gpa, rest[i.* - n .. i.*]);
            return true;
        },
    }
}

/// `min` to `max` digits of `radix` at `rest[i.*..]` as a Unicode scalar value (upstream's `escape_char`): null when fewer than `min`
/// digits come (the character that is not one is read) or the value is no character (a surrogate, or above U+10FFFF).
fn escapeValue(rest: []const u8, i: *usize, min: usize, max: usize, radix: u8) ?u21 {
    var value: u32 = 0;
    var count: usize = 0;
    while (count < max) {
        if (i.* == rest.len) {
            if (count >= min) break;
            return null;
        }
        const d = std.fmt.charToDigit(rest[i.*], radix) catch {
            if (count >= min) break;
            i.* += charLen(rest[i.*..]);
            return null;
        };
        i.* += 1;
        count += 1;
        value = value * radix + d;
    }
    if (value > 0x10ffff or (value >= 0xd800 and value <= 0xdfff)) return null;
    return @intCast(value);
}
