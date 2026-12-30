//! The grammar of a query, Buck2's (app/buck2_query_parser/src/lib.rs at the commit engine/query/query.zig names), read into an `Expr`
//! that keeps the span of every expression so that a failure can point at it:
//!
//!   EXPR     ::= SINGLE ( OP SINGLE )*             spaces allowed around it
//!   SINGLE   ::= '(' EXPR ')' | 'set(' WORD* ')' | 'fileset(' WORD* ')' | NAME '(' EXPR ( ',' EXPR )* ')' | INTEGER | WORD
//!   OP       ::= '-' | '^' | '+' (spaces optional) | 'except' | 'intersect' | 'union' (spaces required on both sides)
//!   WORD     ::= '\'' not-' * '\'' | '"' not-" * '"' | [a-zA-Z0-9*/@._:$#%-]+        (may start with a digit; unquoted `None` is the value None)
//!   INTEGER  ::= '0' | [1-9][0-9]*                    (not followed by a byte of an unquoted word, else the text is a WORD; a leading 0 or more than a u64 holds fails the parse)
//!   NAME     ::= [a-zA-Z_][a-zA-Z0-9_]*                (not `None`)
//!
//! The words of `set(...)` are separated by spaces, the arguments of a function by `,` and optional spaces; `f( )` with only spaces
//! inside fails, as in Buck2. The operators have one precedence and group from the left, so `a + b - c` is `(a + b) - c`.
//!
//! Spans follow Buck2's: an expression spans its text without the spaces around it, parentheses included; the operands of an operator
//! sequence span their own text, a parenthesized operand its text inside the parentheses.
//!
//! A text that does not parse fails with class `syntax`, the byte offset it stopped at, and the two lines that point at it. Buck2's
//! message for it is nom's verbose error, which this does not reproduce word for word.

const std = @import("std");
const failures = @import("failure.zig");
const Allocator = std.mem.Allocator;
const Span = failures.Span;

pub const BinaryOp = enum { intersect, except, @"union" };

pub const Word = struct { text: []const u8, span: Span };

pub const Operand = struct { op: BinaryOp, expr: Expr };

pub const Expr = struct {
    span: Span,
    kind: Kind,

    pub const Kind = union(enum) {
        none,
        string: []const u8,
        integer: u64,
        function: Function,
        ops: Ops,
        set: []const Word,
        fileset: []const Word,
    };

    pub const Function = struct { name: []const u8, args: []const Expr };

    pub const Ops = struct { first: *const Expr, rest: []const Operand };
};

/// The text of the two lines Buck2 prints under a message about `span` of `query` (`Spanned::get_err_context`): a newline, four spaces
/// and the query; a newline, four spaces and a pointer under the span (`^` for a span shorter than three bytes, else `^-…-^`); a newline.
/// The span's text is cut to 80 bytes as Buck2's `truncate` cuts it, its middle replaced by `<<omitted>>`.
pub fn context(a: Allocator, query: []const u8, span: Span) Allocator.Error![]const u8 {
    const start = query[0..span.start];
    const inner = try truncate(a, query[span.start..span.end], 80);
    const end = query[span.end..];
    const pad = try a.alloc(u8, start.len);
    @memset(pad, ' ');
    const pointer = if (inner.len < 3) try std.mem.concat(a, u8, &.{ pad, "^" }) else blk: {
        const dashes = try a.alloc(u8, inner.len - 2);
        @memset(dashes, '-');
        break :blk try std.mem.concat(a, u8, &.{ pad, "^", dashes, "^" });
    };
    return std.mem.concat(a, u8, &.{ "\n    ", start, inner, end, "\n    ", pointer, "\n" });
}

/// Buck2's `truncate`: the text, or its first and last bytes around `<<omitted>>` so that the whole is `max` bytes, cut on character
/// boundaries (the head rounded up, the tail rounded down).
fn truncate(a: Allocator, s: []const u8, max: usize) Allocator.Error![]const u8 {
    if (s.len <= max) return s;
    const omitted = "<<omitted>>";
    const half = (max - omitted.len) / 2;
    // The span of an expression starts and ends with an ASCII byte, so neither walk leaves it.
    var head = half;
    while (isContinuation(s[head])) head += 1;
    var tail = s.len - half;
    while (isContinuation(s[tail])) tail -= 1;
    return std.mem.concat(a, u8, &.{ s[0..head], omitted, s[tail..] });
}

fn isContinuation(b: u8) bool {
    return b & 0xC0 == 0x80;
}

/// Parses `query`. The tree and its words are allocated from `a` (an arena) or are slices of `query`.
pub fn parse(a: Allocator, query: []const u8, failure: *failures.Failure) failures.Error!Expr {
    var p: Parser = .{ .a = a, .s = query, .failure = failure };
    const e = p.expr() catch |err| return p.refuse(err);
    if (p.i != query.len) return p.refuse(error.Syntax);
    return e;
}

const ParseError = Allocator.Error || error{Syntax};

const Parser = struct {
    a: Allocator,
    s: []const u8,
    i: usize = 0,
    /// Where the parse stopped, for the failure, and what it expected there.
    at: usize = 0,
    expected: []const u8 = "an expression",
    failure: *failures.Failure,

    fn refuse(p: *Parser, err: ParseError) failures.Error {
        if (err == error.OutOfMemory) return error.OutOfMemory;
        const ctx = try context(p.a, p.s, .{ .start = p.at, .end = p.at });
        const n = try std.fmt.allocPrint(p.a, "{d}", .{p.at});
        const e = failures.fail(p.a, p.failure, .syntax, &.{ "cannot parse the query at byte ", n, ": expected ", p.expected, ":", ctx });
        p.failure.span = .{ .start = p.at, .end = p.at };
        return e;
    }

    /// Notes that the parse stopped at `at` expecting `what`.
    fn stop(p: *Parser, at: usize, what: []const u8) void {
        p.at = at;
        p.expected = what;
    }

    fn peek(p: *Parser) ?u8 {
        return if (p.i < p.s.len) p.s[p.i] else null;
    }

    fn spaces(p: *Parser) usize {
        const start = p.i;
        while (p.peek()) |c| {
            if (c != ' ' and c != '\t' and c != '\r' and c != '\n') break;
            p.i += 1;
        }
        return p.i - start;
    }

    fn eat(p: *Parser, c: u8) bool {
        if (p.peek() != c) return false;
        p.i += 1;
        return true;
    }

    /// Spaces, one expression and its operator sequence, spaces.
    fn expr(p: *Parser) ParseError!Expr {
        _ = p.spaces();
        const start = p.i;
        const first = try p.single();
        var rest: std.ArrayList(Operand) = .empty;
        while (p.binaryOp()) |op| {
            const operand = try p.single();
            try rest.append(p.a, .{ .op = op, .expr = operand });
        }
        const span: Span = .{ .start = start, .end = p.i };
        _ = p.spaces();
        if (rest.items.len == 0) return .{ .span = span, .kind = first.kind };
        const boxed = try p.a.create(Expr);
        boxed.* = first;
        return .{ .span = span, .kind = .{ .ops = .{ .first = boxed, .rest = rest.items } } };
    }

    /// An operator and the spaces around it; null, with nothing consumed, when there is none.
    fn binaryOp(p: *Parser) ?BinaryOp {
        const start = p.i;
        const before = p.spaces();
        const ops = [_]struct { []const u8, []const u8, BinaryOp }{
            .{ "-", "except", .except },
            .{ "^", "intersect", .intersect },
            .{ "+", "union", .@"union" },
        };
        for (ops) |o| {
            if (std.mem.startsWith(u8, p.s[p.i..], o[0])) {
                p.i += 1;
                _ = p.spaces();
                return o[2];
            }
            if (before > 0 and std.mem.startsWith(u8, p.s[p.i..], o[1])) {
                p.i += o[1].len;
                if (p.spaces() > 0) return o[2];
                p.i -= o[1].len;
            }
        }
        p.stop(p.i, "an operator or the end of the expression");
        p.i = start;
        return null;
    }

    fn single(p: *Parser) ParseError!Expr {
        const start = p.i;
        if (p.eat('(')) {
            const inner = try p.expr();
            if (!p.eat(')')) {
                p.stop(p.i, "`)`");
                return error.Syntax;
            }
            return inner;
        }
        if (std.mem.startsWith(u8, p.s[p.i..], "set(")) {
            const set = try p.words("set(".len);
            return .{ .span = .{ .start = start, .end = p.i }, .kind = .{ .set = set } };
        }
        if (std.mem.startsWith(u8, p.s[p.i..], "fileset(")) {
            const set = try p.words("fileset(".len);
            return .{ .span = .{ .start = start, .end = p.i }, .kind = .{ .fileset = set } };
        }
        if (try p.function()) |f| return f;
        if (try p.integer()) |n| return n;
        const w = try p.word();
        const quoted = p.s[start] == '\'' or p.s[start] == '"';
        const kind: Expr.Kind = if (!quoted and std.mem.eql(u8, w.text, "None")) .none else .{ .string = w.text };
        return .{ .span = w.span, .kind = kind };
    }

    /// After `set(` or `fileset(` (`open` bytes, already seen): words separated by spaces, then `)`.
    fn words(p: *Parser, open: usize) ParseError![]const Word {
        p.i += open;
        var list: std.ArrayList(Word) = .empty;
        while (true) {
            const before = p.i;
            const gap = p.spaces();
            if (!p.wordStarts() or (list.items.len > 0 and gap == 0)) {
                p.i = before;
                break;
            }
            try list.append(p.a, try p.word());
        }
        _ = p.spaces();
        if (!p.eat(')')) {
            p.stop(p.i, "a word or `)`");
            return error.Syntax;
        }
        return list.items;
    }

    /// `name(` and the arguments; null, with nothing consumed, when the text is not a name and `(`.
    fn function(p: *Parser) ParseError!?Expr {
        const start = p.i;
        if (p.peek()) |c| {
            if (!std.ascii.isAlphabetic(c) and c != '_') return null;
        } else return null;
        var j = p.i;
        while (j < p.s.len and (std.ascii.isAlphanumeric(p.s[j]) or p.s[j] == '_')) j += 1;
        const name = p.s[start..j];
        if (std.mem.eql(u8, name, "None") or j == p.s.len or p.s[j] != '(') return null;
        p.i = j + 1;
        var args: std.ArrayList(Expr) = .empty;
        if (p.exprStarts()) {
            try args.append(p.a, try p.expr());
            while (p.peek() == ',') {
                const comma = p.i;
                p.i += 1;
                _ = p.spaces();
                if (!p.exprStarts()) {
                    p.i = comma;
                    break;
                }
                try args.append(p.a, try p.expr());
            }
        }
        if (!p.eat(')')) {
            p.stop(p.i, "`,` or `)`");
            return error.Syntax;
        }
        return .{ .span = .{ .start = start, .end = p.i }, .kind = .{ .function = .{ .name = name, .args = args.items } } };
    }

    /// Whether an expression starts here, after any spaces: the first byte of one of its forms.
    fn exprStarts(p: *Parser) bool {
        var j = p.i;
        while (j < p.s.len and std.mem.indexOfScalar(u8, " \t\r\n", p.s[j]) != null) j += 1;
        if (j == p.s.len) return false;
        return p.s[j] == '(' or p.s[j] == '\'' or p.s[j] == '"' or isWordByte(p.s[j]);
    }

    fn wordStarts(p: *Parser) bool {
        const c = p.peek() orelse return false;
        return c == '\'' or c == '"' or isWordByte(c);
    }

    fn integer(p: *Parser) ParseError!?Expr {
        const start = p.i;
        var j = p.i;
        while (j < p.s.len and std.ascii.isDigit(p.s[j])) j += 1;
        if (j == start) return null;
        if (j < p.s.len and isWordByte(p.s[j])) return null;
        const digits = p.s[start..j];
        if (digits.len > 1 and digits[0] == '0') {
            p.stop(start, "an integer without a leading 0");
            return error.Syntax;
        }
        const n = std.fmt.parseInt(u64, digits, 10) catch {
            p.stop(start, "an integer of at most 64 bits");
            return error.Syntax;
        };
        p.i = j;
        return .{ .span = .{ .start = start, .end = j }, .kind = .{ .integer = n } };
    }

    fn word(p: *Parser) ParseError!Word {
        const start = p.i;
        const c = p.peek() orelse {
            p.stop(p.i, "an expression");
            return error.Syntax;
        };
        if (c == '\'' or c == '"') {
            const close = std.mem.indexOfScalarPos(u8, p.s, start + 1, c) orelse {
                p.stop(p.s.len, if (c == '"') "`\"`" else "`'`");
                return error.Syntax;
            };
            p.i = close + 1;
            return .{ .text = p.s[start + 1 .. close], .span = .{ .start = start, .end = p.i } };
        }
        while (p.peek()) |b| {
            if (!isWordByte(b)) break;
            p.i += 1;
        }
        if (p.i == start) {
            p.stop(start, "an expression");
            return error.Syntax;
        }
        return .{ .text = p.s[start..p.i], .span = .{ .start = start, .end = p.i } };
    }
};

/// A byte of an unquoted word: an ASCII letter or digit, or one of `*/@._:$#%-`.
fn isWordByte(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or std.mem.indexOfScalar(u8, "*/@._:$#%-", c) != null;
}

/// Whether `s` reads back as itself with no quotes (Buck2's `is_unquoted_word`): one or more bytes of an unquoted word. Text that does not
/// is to be quoted when it is printed into a query.
pub fn isUnquotedWord(s: []const u8) bool {
    if (s.len == 0) return false;
    for (s) |c| {
        if (!isWordByte(c)) return false;
    }
    return true;
}
