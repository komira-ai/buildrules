//! The Starlark parser: a port of starlark-rust's recursive descent and Pratt parser (starlark_syntax/src/syntax/parser_rd.rs, with the
//! checks of grammar_util.rs, at the commit starlark/conformance/data/PINS.tsv pins), the parser `AstModule::parse` runs. The functions
//! keep upstream's names and order, so a construct is parsed, and a mistake reported, at the same token with the same message.
//!
//! `parse` reports one error, as upstream does: the first error that stops the parse (a token where the grammar has no place for it, an
//! error of the lexer, a malformed assignment target or type); else the first of the errors the parse notes and goes on (call arguments,
//! a `load` of nothing, an f-string in a dialect without them); else the first error of the module's validation (validate.zig).
//!
//! The lexer runs to the end (or its first error) before the parse starts; upstream lexes as it parses, but the parser reads the same
//! tokens either way and stops at the lexer's error where upstream would meet it. Comments are dropped, as upstream's parser drops them.

const std = @import("std");
const Allocator = std.mem.Allocator;
const ast = @import("ast.zig");
const tok = @import("token.zig");
const lexer = @import("lexer.zig");
const Dialect = @import("dialect.zig").Dialect;
const validate = @import("validate.zig");

const Token = tok.Token;
const Expr = ast.Expr;
const Stmt = ast.Stmt;
const Str = ast.Str;
const Failure = ast.Failure;

pub const Parsed = union(enum) {
    module: Stmt,
    failure: Failure,
};

/// Parses and validates `src` in `dialect`. Everything allocated, the tree and the error message included, lives in `arena`.
pub fn parse(arena: Allocator, src: []const u8, dialect: Dialect) Allocator.Error!Parsed {
    var p: Parser = .{ .arena = arena, .dialect = dialect };
    var lx = lexer.Lexer.init(arena, src);
    var tokens: std.ArrayList(lexer.Spanned) = .empty;
    while (lx.next()) |t| {
        const next = t orelse break;
        if (next.token != .comment) try tokens.append(arena, next);
    } else |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        // `next` sets `failure` with `error.Lex`.
        error.Lex => if (lx.failure) |f| {
            p.lex_failure = .{ .message = try std.fmt.allocPrint(arena, "{f}", .{f}), .begin = f.begin, .end = f.end };
        },
    }
    p.tokens = tokens.items;
    const module = p.parseModule() catch |e| return switch (e) {
        error.OutOfMemory => error.OutOfMemory,
        error.Parse => .{ .failure = p.failure },
    };
    if (p.noted) |f| return .{ .failure = f };
    if (validate.module(module, dialect)) |f| return .{ .failure = f };
    return .{ .module = module };
}

const Error = error{ Parse, OutOfMemory };

/// A keyword or symbol token, to compare the current token with.
fn kw(k: tok.Keyword) Token {
    return .{ .keyword = k };
}

fn sym(s: tok.Symbol) Token {
    return .{ .symbol = s };
}

/// Whether `t` is `want`, a token without a value or a keyword or symbol.
fn is(t: Token, want: Token) bool {
    if (std.meta.activeTag(t) != std.meta.activeTag(want)) return false;
    return switch (want) {
        .keyword => |k| t.keyword == k,
        .symbol => |s| t.symbol == s,
        else => true,
    };
}

/// An operator's tree node and binding powers (upstream's `infix_binding_power`): the lowest binding power is the lowest precedence;
/// `left < right` for the left-associative operators, and the comparisons, which are not associative, are refused in a chain instead.
const Infix = struct { op: ast.BinOp, left: u8, right: u8 };

fn infix(t: Token) ?Infix {
    return switch (t) {
        .keyword => |k| switch (k) {
            .@"or" => .{ .op = .@"or", .left = 1, .right = 2 },
            .@"and" => .{ .op = .@"and", .left = 3, .right = 4 },
            .in => .{ .op = .in, .left = 5, .right = 6 },
            // `not in`, two tokens: `continueInfix` reads the second.
            .not => .{ .op = .not_in, .left = 5, .right = 6 },
            else => null,
        },
        .symbol => |s| switch (s) {
            .equal_equal => .{ .op = .equal, .left = 5, .right = 6 },
            .bang_equal => .{ .op = .not_equal, .left = 5, .right = 6 },
            .less_than => .{ .op = .less, .left = 5, .right = 6 },
            .greater_than => .{ .op = .greater, .left = 5, .right = 6 },
            .less_equal => .{ .op = .less_or_equal, .left = 5, .right = 6 },
            .greater_equal => .{ .op = .greater_or_equal, .left = 5, .right = 6 },
            .pipe => .{ .op = .bit_or, .left = 7, .right = 8 },
            .caret => .{ .op = .bit_xor, .left = 9, .right = 10 },
            .ampersand => .{ .op = .bit_and, .left = 11, .right = 12 },
            .less_less => .{ .op = .left_shift, .left = 13, .right = 14 },
            .greater_greater => .{ .op = .right_shift, .left = 13, .right = 14 },
            .plus => .{ .op = .add, .left = 15, .right = 16 },
            .minus => .{ .op = .subtract, .left = 15, .right = 16 },
            .star => .{ .op = .multiply, .left = 17, .right = 18 },
            .percent => .{ .op = .percent, .left = 17, .right = 18 },
            .slash => .{ .op = .divide, .left = 17, .right = 18 },
            .slash_slash => .{ .op = .floor_divide, .left = 17, .right = 18 },
            else => null,
        },
        else => null,
    };
}

const Parser = struct {
    arena: Allocator,
    dialect: Dialect,
    tokens: []const lexer.Spanned = &.{},
    /// The index of the current token; `tokens.len` at the end of the tokens.
    i: usize = 0,
    /// The lexer's error, met when the parser reads past the last token (upstream's `pending_error`).
    lex_failure: ?Failure = null,
    /// The end of the last token consumed: where an error at the end of the input points.
    last_end: usize = 0,
    /// The error `error.Parse` stands for.
    failure: Failure = .{ .message = "", .begin = 0, .end = 0 },
    /// The first error noted while the parse goes on (upstream's `ParserState::errors`).
    noted: ?Failure = null,

    fn cur(p: *const Parser) ?lexer.Spanned {
        return if (p.i < p.tokens.len) p.tokens[p.i] else null;
    }

    /// The name of the current token when it is an identifier.
    fn peekIdentifier(p: *const Parser) ?[]const u8 {
        const c = p.cur() orelse return null;
        return if (c.token == .identifier) c.token.identifier else null;
    }

    fn peekIs(p: *const Parser, want: Token) bool {
        const c = p.cur() orelse return false;
        return is(c.token, want);
    }

    /// Where the current token starts, or the end of the last one at the end of the tokens.
    fn pos(p: *const Parser) usize {
        return if (p.cur()) |c| c.begin else p.last_end;
    }

    /// Consumes the current token (the caller knows there is one).
    fn advance(p: *Parser) void {
        p.last_end = p.tokens[p.i].end;
        p.i += 1;
    }

    fn eat(p: *Parser, want: Token) bool {
        if (!p.peekIs(want)) return false;
        p.advance();
        return true;
    }

    fn expect(p: *Parser, want: Token) Error!void {
        if (p.eat(want)) return;
        return p.expected(try std.fmt.allocPrint(p.arena, "{f}", .{want}));
    }

    fn skipNewlines(p: *Parser) void {
        while (p.eat(.newline)) {}
    }

    /// The error at the current token: `unexpected <token>, expected <what>`, or the lexer's error, or the end of the file.
    fn expected(p: *Parser, what: []const u8) Error {
        if (p.cur()) |c| {
            return p.failAt(c.begin, c.end, try std.fmt.allocPrint(p.arena, "Parse error: unexpected {f}, expected {s}", .{ c.token, what }));
        }
        if (p.lex_failure) |f| {
            p.failure = f;
            return error.Parse;
        }
        return p.failAt(p.last_end, p.last_end, try std.fmt.allocPrint(p.arena, "Parse error: unexpected end of file, expected {s}", .{what}));
    }

    fn failAt(p: *Parser, begin: usize, end: usize, message: []const u8) Error {
        p.failure = .{ .message = message, .begin = begin, .end = end };
        return error.Parse;
    }

    /// Notes an error and goes on; only the first is kept.
    fn note(p: *Parser, f: Failure) void {
        if (p.noted == null) p.noted = f;
    }

    fn expr(p: *Parser, begin: usize, end: usize, node: Expr.Node) Error!*Expr {
        const e = try p.arena.create(Expr);
        e.* = .{ .span = .{ .begin = begin, .end = end }, .node = node };
        return e;
    }

    fn stmt(p: *Parser, s: Stmt) Error!*Stmt {
        const x = try p.arena.create(Stmt);
        x.* = s;
        return x;
    }

    // ==================== Top level ====================

    fn parseModule(p: *Parser) Error!Stmt {
        p.skipNewlines();
        const l = p.pos();
        var stmts: std.ArrayList(Stmt) = .empty;
        while (p.cur() != null) {
            try stmts.append(p.arena, try p.parseStmt());
            p.skipNewlines();
        }
        const r = p.last_end;
        if (p.lex_failure) |f| {
            p.failure = f;
            return error.Parse;
        }
        return statements(stmts.items, l, r);
    }

    // ==================== Statements ====================

    fn parseStmt(p: *Parser) Error!Stmt {
        if (p.peekIs(kw(.def))) return p.parseDefStmt();
        if (p.peekIs(kw(.@"if"))) {
            const l = p.pos();
            p.advance();
            return p.parseIfBody(l);
        }
        if (p.peekIs(kw(.@"for"))) return p.parseForStmt();
        return p.parseSimpleStmt();
    }

    fn parseDefStmt(p: *Parser) Error!Stmt {
        const l = p.pos();
        p.advance();
        const name = try p.parseIdentifier();
        try p.expect(sym(.opening_round));
        const params = try p.parseParams(sym(.closing_round), true);
        try p.expect(sym(.closing_round));
        const return_type = if (p.eat(sym(.minus_greater))) try p.parseTypeExpr() else null;
        try p.expect(sym(.colon));
        const body = try p.stmt(try p.parseSuite());
        return .{ .span = .{ .begin = l, .end = p.last_end }, .node = .{ .def = .{
            .name = name,
            .params = params,
            .return_type = return_type,
            .body = body,
        } } };
    }

    /// The rest of an `if` or `elif` that starts at `l`, after its keyword.
    fn parseIfBody(p: *Parser, l: usize) Error!Stmt {
        const cond = try p.parseTest();
        try p.expect(sym(.colon));
        const suite = try p.stmt(try p.parseSuite());
        const r = p.last_end;
        if (p.peekIs(kw(.elif))) {
            const el_l = p.pos();
            p.advance();
            const otherwise = try p.stmt(try p.parseIfBody(el_l));
            return .{ .span = .{ .begin = l, .end = otherwise.span.end }, .node = .{ .if_else = .{ .cond = cond, .then = suite, .otherwise = otherwise } } };
        }
        if (p.eat(kw(.@"else"))) {
            try p.expect(sym(.colon));
            const otherwise = try p.stmt(try p.parseSuite());
            return .{ .span = .{ .begin = l, .end = p.last_end }, .node = .{ .if_else = .{ .cond = cond, .then = suite, .otherwise = otherwise } } };
        }
        return .{ .span = .{ .begin = l, .end = r }, .node = .{ .@"if" = .{ .cond = cond, .body = suite } } };
    }

    fn parseForStmt(p: *Parser) Error!Stmt {
        const l = p.pos();
        p.advance();
        const var_expr = try p.parseExprList();
        try p.expect(kw(.in));
        const over = try p.parseTest();
        try p.expect(sym(.colon));
        const body = try p.stmt(try p.parseSuite());
        const r = p.last_end;
        const variable = try p.checkAssign(var_expr);
        return .{ .span = .{ .begin = l, .end = r }, .node = .{ .@"for" = .{ .variable = variable, .over = over, .body = body } } };
    }

    fn parseSuite(p: *Parser) Error!Stmt {
        if (!p.peekIs(.newline)) return p.parseSimpleStmt(); // a suite on the line of its header
        p.skipNewlines();
        try p.expect(.indent);
        p.skipNewlines();
        const l = p.pos();
        var stmts: std.ArrayList(Stmt) = .empty;
        while (true) {
            try stmts.append(p.arena, try p.parseStmt());
            p.skipNewlines();
            if (p.cur() == null or p.peekIs(.dedent)) break;
        }
        const r = p.last_end;
        _ = p.eat(.dedent);
        return statements(stmts.items, l, r);
    }

    fn parseSimpleStmt(p: *Parser) Error!Stmt {
        const l = p.pos();
        var stmts: std.ArrayList(Stmt) = .empty;
        try stmts.append(p.arena, try p.parseSmallStmt());
        while (p.eat(sym(.semicolon))) {
            if (p.cur() == null or p.peekIs(.newline)) break;
            try stmts.append(p.arena, try p.parseSmallStmt());
        }
        try p.expect(.newline);
        return statements(stmts.items, l, p.last_end);
    }

    fn parseSmallStmt(p: *Parser) Error!Stmt {
        const c = p.cur() orelse return p.parseAssignOrExprStmt();
        const l = c.begin;
        const node: Stmt.Node = switch (c.token) {
            .keyword => |k| switch (k) {
                .@"return" => blk: {
                    p.advance();
                    if (p.cur() == null or p.peekIs(.newline) or p.peekIs(sym(.semicolon))) break :blk .{ .@"return" = null };
                    break :blk .{ .@"return" = try p.parseTestList(false) };
                },
                .@"break" => blk: {
                    p.advance();
                    break :blk .@"break";
                },
                .@"continue" => blk: {
                    p.advance();
                    break :blk .@"continue";
                },
                .pass => blk: {
                    p.advance();
                    break :blk .pass;
                },
                .load => return p.parseLoadStmt(),
                else => return p.parseAssignOrExprStmt(),
            },
            else => return p.parseAssignOrExprStmt(),
        };
        return .{ .span = .{ .begin = l, .end = p.last_end }, .node = node };
    }

    fn parseAssignOrExprStmt(p: *Parser) Error!Stmt {
        const l = p.pos();
        const first = try p.parseTest();
        const lhs_is_list = p.peekIs(sym(.comma));
        const lhs = if (lhs_is_list) try p.parseTestListTail(l, first, false) else first;
        const ty = if (p.eat(sym(.colon))) try p.parseTypeExpr() else null;
        if (p.parseAssignOp()) |a| {
            const rhs = try p.parseTestList(false);
            const r = p.last_end;
            return .{ .span = .{ .begin = l, .end = r }, .node = try p.checkAssignment(lhs, ty, a.op, rhs) };
        }
        if (lhs_is_list or ty != null) return p.expected("assignment operator");
        return .{ .span = .{ .begin = l, .end = p.last_end }, .node = .{ .expression = lhs } };
    }

    /// `=` (no operator) or an augmented assignment's operator, consumed; null when the current token is neither.
    fn parseAssignOp(p: *Parser) ?struct { op: ?ast.AssignOp } {
        const c = p.cur() orelse return null;
        if (c.token != .symbol) return null;
        const op: ?ast.AssignOp = switch (c.token.symbol) {
            .equal => null,
            .plus_equal => .add,
            .minus_equal => .subtract,
            .star_equal => .multiply,
            .slash_equal => .divide,
            .slash_slash_equal => .floor_divide,
            .percent_equal => .percent,
            .ampersand_equal => .bit_and,
            .pipe_equal => .bit_or,
            .caret_equal => .bit_xor,
            .less_less_equal => .left_shift,
            .greater_greater_equal => .right_shift,
            else => return null,
        };
        p.advance();
        return .{ .op = op };
    }

    fn parseLoadStmt(p: *Parser) Error!Stmt {
        const l = p.pos();
        p.advance();
        try p.expect(sym(.opening_round));
        const module = try p.parseStringLiteral();
        var args: std.ArrayList(ast.LoadArg) = .empty;
        if (!p.eat(sym(.closing_round))) {
            try p.expect(sym(.comma));
            while (!p.peekIs(sym(.closing_round))) {
                try args.append(p.arena, try p.parseLoadSymbol());
                if (!p.eat(sym(.comma))) break;
            }
            try p.expect(sym(.closing_round));
        }
        // grammar_util.rs `check_load_0`: noted, and the parse goes on.
        if (args.items.len == 0) p.note(.{ .message = "`load` statement requires at least two arguments", .begin = module.span.begin, .end = module.span.end });
        return .{ .span = .{ .begin = l, .end = p.last_end }, .node = .{ .load = .{ .module = module, .args = args.items } } };
    }

    /// `"name"` or `local = "name"`.
    fn parseLoadSymbol(p: *Parser) Error!ast.LoadArg {
        const c = p.cur() orelse return p.expected("string literal or identifier");
        switch (c.token) {
            .identifier => |name| {
                p.advance();
                const local: Str = .{ .text = name, .span = .{ .begin = c.begin, .end = c.end } };
                if (!p.eat(sym(.equal))) return p.failAt(c.begin, c.end, "Parse error: expected string literal in load statement");
                return .{ .local = local, .their = try p.parseStringLiteral() };
            },
            .string => |s| {
                p.advance();
                const str: Str = .{ .text = s, .span = .{ .begin = c.begin, .end = c.end } };
                return .{ .local = str, .their = str };
            },
            else => return p.expected("string literal or identifier"),
        }
    }

    // ==================== Expressions ====================

    /// Tests separated by commas: one test, or a tuple. Without `allow_trailing_comma` (an assignment's right side, a `return`) a tuple
    /// ending in a comma is refused, as upstream's grammar refuses it there.
    fn parseTestList(p: *Parser, allow_trailing_comma: bool) Error!*Expr {
        const l = p.pos();
        const first = try p.parseTest();
        if (!p.peekIs(sym(.comma))) return first;
        return p.parseTestListTail(l, first, allow_trailing_comma);
    }

    /// The rest of a tuple after its first item, at a comma.
    fn parseTestListTail(p: *Parser, l: usize, first: *Expr, allow_trailing_comma: bool) Error!*Expr {
        var items: std.ArrayList(*Expr) = .empty;
        try items.append(p.arena, first);
        var trailing_comma = false;
        while (p.eat(sym(.comma))) {
            trailing_comma = !p.isTestStart();
            if (trailing_comma) break;
            try items.append(p.arena, try p.parseTest());
        }
        return p.tuple(l, items.items, trailing_comma and !allow_trailing_comma);
    }

    /// The variables of a `for`: expressions of the precedence of `|` (no comparison, `and`, `or` or `not`) separated by commas, never
    /// ending in a comma.
    fn parseExprList(p: *Parser) Error!*Expr {
        const l = p.pos();
        const first = try p.parseBitOrExpr();
        if (!p.peekIs(sym(.comma))) return first;
        var items: std.ArrayList(*Expr) = .empty;
        try items.append(p.arena, first);
        var trailing_comma = false;
        while (p.eat(sym(.comma))) {
            trailing_comma = !p.isExprStart();
            if (trailing_comma) break;
            try items.append(p.arena, try p.parseBitOrExpr());
        }
        return p.tuple(l, items.items, trailing_comma);
    }

    /// The tuple of `items` from `l` to the last token, or the error of a trailing comma (grammar_util.rs
    /// `reject_unparenthesized_tuple_trailing_comma`).
    fn tuple(p: *Parser, l: usize, items: []const *Expr, refused: bool) Error!*Expr {
        if (refused) return p.failAt(l, p.last_end, "unparenthesized tuple with trailing comma");
        return p.expr(l, p.last_end, .{ .tuple = items });
    }

    fn parseBitOrExpr(p: *Parser) Error!*Expr {
        return p.continueInfix(try p.parseUnary(), 7);
    }

    fn isTestStart(p: *const Parser) bool {
        return p.isExprStart() or p.peekIs(kw(.lambda));
    }

    fn isExprStart(p: *const Parser) bool {
        const c = p.cur() orelse return false;
        return switch (c.token) {
            .identifier, .int, .float, .string, .bytes, .fstring_start => true,
            .symbol => |s| switch (s) {
                .opening_round, .opening_square, .opening_curly, .plus, .minus, .tilde, .ellipsis => true,
                else => false,
            },
            .keyword => |k| k == .not,
            else => false,
        };
    }

    /// A test: a conditional expression, or a lambda.
    fn parseTest(p: *Parser) Error!*Expr {
        if (p.peekIs(kw(.lambda))) return p.parseLambda();
        return p.continueTernary(try p.parseExpr(0));
    }

    fn parseLambda(p: *Parser) Error!*Expr {
        const l = p.pos();
        p.advance();
        const params = try p.parseParams(sym(.colon), false);
        try p.expect(sym(.colon));
        const body = try p.parseTest();
        return p.expr(l, p.last_end, .{ .lambda = .{ .params = params, .body = body } });
    }

    /// An expression of binding power at least `min_bp`. `not` is a prefix at the level of the comparisons, so `not x in y` is
    /// `not (x in y)`.
    fn parseExpr(p: *Parser, min_bp: u8) Error!*Expr {
        const lhs = if (min_bp <= 5 and p.peekIs(kw(.not))) blk: {
            const l = p.pos();
            p.advance();
            const e = try p.parseExpr(5);
            break :blk try p.expr(l, p.last_end, .{ .not = e });
        } else try p.parseUnary();
        return p.continueInfix(lhs, min_bp);
    }

    /// Refuses a comparison right after another: comparisons are not associative in Starlark (`a < b < c`).
    fn rejectChainedComparison(p: *Parser) Error!void {
        const c = p.cur() orelse return;
        const next = infix(c.token) orelse return;
        if (next.op.isComparison()) return p.expected("end of expression (comparisons are not associative in Starlark)");
    }

    fn parseUnary(p: *Parser) Error!*Expr {
        const c = p.cur() orelse return p.parsePrimary();
        if (c.token != .symbol) return p.parsePrimary();
        switch (c.token.symbol) {
            .plus, .minus, .tilde => |s| {
                p.advance();
                const e = try p.parseUnary();
                return p.expr(c.begin, p.last_end, switch (s) {
                    .plus => .{ .plus = e },
                    .minus => .{ .minus = e },
                    else => .{ .bit_not = e },
                });
            },
            else => return p.parsePrimary(),
        }
    }

    fn parsePrimary(p: *Parser) Error!*Expr {
        return p.continuePrimary(try p.parseAtom());
    }

    fn parseIndexOrSlice(p: *Parser, object: *Expr, l: usize) Error!*Expr {
        if (p.eat(sym(.colon))) return p.parseSliceRest(object, null, l);
        const first = try p.parseTest();
        if (p.eat(sym(.colon))) return p.parseSliceRest(object, first, l);
        if (p.eat(sym(.comma))) {
            const second = try p.parseTest();
            try p.expect(sym(.closing_square));
            return p.expr(l, p.last_end, .{ .index2 = .{ .object = object, .first = first, .second = second } });
        }
        try p.expect(sym(.closing_square));
        return p.expr(l, p.last_end, .{ .index = .{ .object = object, .index = first } });
    }

    /// A slice after its first `:`.
    fn parseSliceRest(p: *Parser, object: *Expr, start: ?*Expr, l: usize) Error!*Expr {
        const stop = if (!p.peekIs(sym(.closing_square)) and !p.peekIs(sym(.colon))) try p.parseTest() else null;
        const step = if (p.eat(sym(.colon)) and !p.peekIs(sym(.closing_square))) try p.parseTest() else null;
        try p.expect(sym(.closing_square));
        return p.expr(l, p.last_end, .{ .slice = .{ .object = object, .start = start, .stop = stop, .step = step } });
    }

    fn parseAtom(p: *Parser) Error!*Expr {
        const c = p.cur() orelse return p.expected("expression");
        const literal: ast.Literal = switch (c.token) {
            .identifier => |s| {
                p.advance();
                return p.expr(c.begin, c.end, .{ .identifier = s });
            },
            .int => |v| .{ .int = v },
            .float => |v| .{ .float = v },
            .string => |v| .{ .string = v },
            .bytes => |v| .{ .bytes = v },
            .fstring_start => return p.parseFString(),
            .symbol => |s| switch (s) {
                .ellipsis => .ellipsis,
                .opening_round => {
                    p.advance();
                    if (p.eat(sym(.closing_round))) return p.expr(c.begin, p.last_end, .{ .tuple = &.{} });
                    // A parenthesized expression is the expression: its span leaves out the parentheses, as upstream's does.
                    const e = try p.parseTestList(true);
                    try p.expect(sym(.closing_round));
                    return e;
                },
                .opening_square => return p.parseListOrComprehension(),
                .opening_curly => return p.parseDictOrComprehension(),
                else => return p.expected("expression"),
            },
            else => return p.expected("expression"),
        };
        p.advance();
        return p.expr(c.begin, c.end, .{ .literal = literal });
    }

    /// An f-string, as upstream's grammar_util.rs `fstring_from_parts` desugars it: a format string and its expressions.
    fn parseFString(p: *Parser) Error!*Expr {
        const l = p.pos();
        p.advance();
        var format: std.ArrayList(u8) = .empty;
        var expressions: std.ArrayList(*Expr) = .empty;
        while (p.cur()) |c| {
            switch (c.token) {
                .fstring_text => |text| {
                    p.advance();
                    // A brace of the text is doubled in the format string, so the text takes at most twice its length.
                    try format.ensureUnusedCapacity(p.arena, 2 * text.len);
                    for (text) |b| switch (b) {
                        '{', '}' => format.appendSliceAssumeCapacity(&.{ b, b }),
                        else => format.appendAssumeCapacity(b),
                    };
                },
                .fstring_expr_start => {
                    p.advance();
                    try expressions.append(p.arena, try p.parseTest());
                    try format.appendSlice(p.arena, if (try p.parseConversion()) "{!r}" else "{}");
                    try p.expect(.fstring_expr_end);
                },
                else => break,
            }
        }
        try p.expect(.fstring_end);
        const r = p.last_end;
        if (!p.dialect.enable_f_strings) p.note(.{ .message = "Your Starlark dialect must enable f-strings to use them", .begin = l, .end = r });
        return p.expr(l, r, .{ .fstring = .{ .format = .{ .text = format.items, .span = .{ .begin = l, .end = r } }, .expressions = expressions.items } });
    }

    /// An f-string expression's conversion: `!r` (true), `!s` or none (false).
    fn parseConversion(p: *Parser) Error!bool {
        if (!p.peekIs(.fstring_bang)) return false;
        const bang = p.pos();
        p.advance();
        // The error spans the `!` and the name after it, or the `!` up to the token after it.
        var end = p.pos();
        if (p.peekIdentifier()) |name| {
            p.advance();
            if (std.mem.eql(u8, name, "r")) return true;
            if (std.mem.eql(u8, name, "s")) return false;
            end = p.last_end;
        }
        return p.failAt(bang, end, "invalid f-string conversion specifier, expected 's' or 'r'");
    }

    fn parseListOrComprehension(p: *Parser) Error!*Expr {
        const l = p.pos();
        p.advance();
        var items: std.ArrayList(*Expr) = .empty;
        if (!p.eat(sym(.closing_square))) {
            const first = try p.parseTest();
            if (p.peekIs(kw(.@"for"))) {
                const clauses = try p.parseCompClauses();
                try p.expect(sym(.closing_square));
                return p.expr(l, p.last_end, .{ .list_comprehension = .{ .item = first, .first = clauses.first, .clauses = clauses.rest } });
            }
            try items.append(p.arena, first);
            while (p.eat(sym(.comma)) and !p.peekIs(sym(.closing_square))) try items.append(p.arena, try p.parseTest());
            try p.expect(sym(.closing_square));
        }
        return p.expr(l, p.last_end, .{ .list = items.items });
    }

    fn parseDictOrComprehension(p: *Parser) Error!*Expr {
        const l = p.pos();
        p.advance();
        var entries: std.ArrayList(Expr.Entry) = .empty;
        if (!p.eat(sym(.closing_curly))) {
            const first = try p.parseDictEntry();
            if (p.peekIs(kw(.@"for"))) {
                const clauses = try p.parseCompClauses();
                try p.expect(sym(.closing_curly));
                return p.expr(l, p.last_end, .{ .dict_comprehension = .{ .key = first.key, .value = first.value, .first = clauses.first, .clauses = clauses.rest } });
            }
            try entries.append(p.arena, first);
            while (p.eat(sym(.comma)) and !p.peekIs(sym(.closing_curly))) try entries.append(p.arena, try p.parseDictEntry());
            try p.expect(sym(.closing_curly));
        }
        return p.expr(l, p.last_end, .{ .dict = entries.items });
    }

    fn parseDictEntry(p: *Parser) Error!Expr.Entry {
        const key = try p.parseTest();
        try p.expect(sym(.colon));
        return .{ .key = key, .value = try p.parseTest() };
    }

    /// The clauses of a comprehension, at its first `for`.
    fn parseCompClauses(p: *Parser) Error!struct { first: ast.ForClause, rest: []const ast.Clause } {
        const first = try p.parseForClause();
        var rest: std.ArrayList(ast.Clause) = .empty;
        while (true) {
            if (p.peekIs(kw(.@"for"))) {
                try rest.append(p.arena, .{ .@"for" = try p.parseForClause() });
            } else if (p.eat(kw(.@"if"))) {
                try rest.append(p.arena, .{ .@"if" = try p.parseExpr(0) });
            } else break;
        }
        return .{ .first = first, .rest = rest.items };
    }

    /// `for <variables> in <or-test>`, at its `for`.
    fn parseForClause(p: *Parser) Error!ast.ForClause {
        p.advance();
        const var_expr = try p.parseExprList();
        try p.expect(kw(.in));
        const over = try p.parseExpr(0);
        return .{ .variable = try p.checkAssign(var_expr), .over = over };
    }

    // ==================== Helpers ====================

    fn parseIdentifier(p: *Parser) Error!Str {
        const c = p.cur() orelse return p.expected("identifier");
        if (c.token != .identifier) return p.expected("identifier");
        p.advance();
        return .{ .text = c.token.identifier, .span = .{ .begin = c.begin, .end = c.end } };
    }

    fn parseStringLiteral(p: *Parser) Error!Str {
        const c = p.cur() orelse return p.expected("string literal");
        if (c.token != .string) return p.expected("string literal");
        p.advance();
        return .{ .text = c.token.string, .span = .{ .begin = c.begin, .end = c.end } };
    }

    /// A type annotation: an expression, refused in a dialect without types and when it is not of the forms a type takes
    /// (grammar_util.rs `dialect_check_type`).
    fn parseTypeExpr(p: *Parser) Error!*Expr {
        const e = try p.parseTest();
        if (p.dialect.enable_types == .disable) return p.failAt(e.span.begin, e.span.end, "type annotations are not allowed in this dialect");
        const t = validate.typeExpr(e) orelse return e;
        p.failure = t.failure;
        if (t.dot_type) |path| p.failure.message = try std.fmt.allocPrint(p.arena, "`{f}.type` is not allowed in type expression, use `{f}` instead", .{ path.*, path.* });
        return error.Parse;
    }

    // ==================== Parameters ====================

    /// The parameters of a `def` (`typed`: with annotations) or a `lambda`, up to `close` (`)` or `:`), which is not consumed.
    fn parseParams(p: *Parser, close: Token, typed: bool) Error![]const ast.Parameter {
        var params: std.ArrayList(ast.Parameter) = .empty;
        if (p.peekIs(close)) return params.items;
        while (true) {
            try params.append(p.arena, try p.parseParam(typed));
            if (!p.eat(sym(.comma)) or p.peekIs(close)) break;
        }
        return params.items;
    }

    fn parseParam(p: *Parser, typed: bool) Error!ast.Parameter {
        const l = p.pos();
        const node: ast.Parameter.Node = if (p.eat(sym(.slash)))
            .slash
        else if (p.eat(sym(.star_star)))
            .{ .kwargs = try p.parseNamedParam(typed, false) }
        else if (p.eat(sym(.star)))
            if (p.peekIdentifier() != null) .{ .args = try p.parseNamedParam(typed, false) } else .no_args
        else
            .{ .normal = try p.parseNamedParam(typed, true) };
        return .{ .span = .{ .begin = l, .end = p.last_end }, .node = node };
    }

    /// A parameter's name, its annotation (`typed`) and its default value (`with_default`).
    fn parseNamedParam(p: *Parser, typed: bool, with_default: bool) Error!ast.Parameter.Named {
        const name = try p.parseIdentifier();
        const ty = if (typed and p.eat(sym(.colon))) try p.parseTypeExpr() else null;
        const default = if (with_default and p.eat(sym(.equal))) try p.parseTest() else null;
        return .{ .name = name, .ty = ty, .default = default };
    }

    // ==================== Arguments ====================

    fn parseArgs(p: *Parser) Error![]const ast.Argument {
        var args: std.ArrayList(ast.Argument) = .empty;
        if (p.peekIs(sym(.closing_round))) return args.items;
        while (true) {
            try args.append(p.arena, try p.parseArgument());
            if (!p.eat(sym(.comma)) or p.peekIs(sym(.closing_round))) break;
        }
        return args.items;
    }

    fn parseArgument(p: *Parser) Error!ast.Argument {
        const l = p.pos();
        const c = p.cur() orelse return p.positional(l, try p.parseTest());
        switch (c.token) {
            .symbol => |s| switch (s) {
                .star_star, .star => {
                    p.advance();
                    const e = try p.parseTest();
                    return .{ .span = .{ .begin = l, .end = p.last_end }, .node = if (s == .star) .{ .args = e } else .{ .kwargs = e } };
                },
                else => {},
            },
            .identifier => |name| {
                p.advance();
                if (p.eat(sym(.equal))) {
                    const value = try p.parseTest();
                    return .{ .span = .{ .begin = l, .end = p.last_end }, .node = .{ .named = .{ .name = .{ .text = name, .span = .{ .begin = c.begin, .end = c.end } }, .value = value } } };
                }
                // A positional argument that starts with a name: the rest of the expression after it.
                const e = try p.continuePrimary(try p.expr(c.begin, c.end, .{ .identifier = name }));
                return p.positional(l, try p.continueTernary(try p.continueInfix(e, 0)));
            },
            else => {},
        }
        return p.positional(l, try p.parseTest());
    }

    fn positional(p: *Parser, l: usize, e: *Expr) ast.Argument {
        return .{ .span = .{ .begin = l, .end = p.last_end }, .node = .{ .positional = e } };
    }

    /// The `.name`, `[index]` and `(call)` after an expression.
    fn continuePrimary(p: *Parser, first: *Expr) Error!*Expr {
        var lhs = first;
        while (true) {
            const l = lhs.span.begin;
            if (p.eat(sym(.dot))) {
                const field = try p.parseIdentifier();
                lhs = try p.expr(l, p.last_end, .{ .dot = .{ .object = lhs, .field = field } });
            } else if (p.eat(sym(.opening_round))) {
                const args = try p.parseArgs();
                try p.expect(sym(.closing_round));
                // call.rs `CallArgsUnpack::unpack`, from ast.rs `check_call`: noted, and the parse goes on.
                if (validate.callArgs(args)) |f| p.note(f);
                lhs = try p.expr(l, p.last_end, .{ .call = .{ .callee = lhs, .args = args } });
            } else if (p.eat(sym(.opening_square))) {
                lhs = try p.parseIndexOrSlice(lhs, l);
            } else return lhs;
        }
    }

    /// The binary operators after `first` whose binding power is at least `min_bp`.
    fn continueInfix(p: *Parser, first: *Expr, min_bp: u8) Error!*Expr {
        var lhs = first;
        while (p.cur()) |c| {
            const op = infix(c.token) orelse break;
            if (op.left < min_bp) break;
            p.advance();
            if (op.op == .not_in and !p.eat(kw(.in))) return p.expected("'in' after 'not'");
            const rhs = try p.parseExpr(op.right);
            lhs = try p.expr(lhs.span.begin, rhs.span.end, .{ .op = .{ .lhs = lhs, .op = op.op, .rhs = rhs } });
            if (op.op.isComparison()) try p.rejectChainedComparison();
        }
        return lhs;
    }

    /// `then if cond else otherwise`, after its first expression.
    fn continueTernary(p: *Parser, then: *Expr) Error!*Expr {
        if (!p.eat(kw(.@"if"))) return then;
        const cond = try p.parseExpr(0);
        try p.expect(kw(.@"else"));
        const otherwise = try p.parseTest();
        return p.expr(then.span.begin, p.last_end, .{ .@"if" = .{ .cond = cond, .then = then, .otherwise = otherwise } });
    }

    // ==================== Assignment targets (grammar_util.rs) ====================

    fn checkAssign(p: *Parser, e: *Expr) Error!ast.AssignTarget {
        const node: ast.AssignTarget.Node = switch (e.node) {
            .tuple, .list => |xs| blk: {
                const targets = try p.arena.alloc(ast.AssignTarget, xs.len);
                for (xs, targets) |x, *t| t.* = try p.checkAssign(x);
                break :blk .{ .tuple = targets };
            },
            .dot => |d| .{ .dot = d },
            .index => |x| .{ .index = x },
            .identifier => |s| .{ .identifier = s },
            else => return p.failAt(e.span.begin, e.span.end, "left-hand-side of assignment must take the form `a`, `a.b` or `a[b]`"),
        };
        return .{ .span = e.span, .node = node };
    }

    fn checkAssignment(p: *Parser, lhs: *Expr, ty: ?*Expr, op: ?ast.AssignOp, rhs: *Expr) Error!Stmt.Node {
        if (op != null and (lhs.node == .tuple or lhs.node == .list)) {
            return p.failAt(lhs.span.begin, lhs.span.end, "left-hand-side of modifying assignment cannot be a list or tuple");
        }
        const target = try p.checkAssign(lhs);
        if (ty) |t| {
            if (op != null) return p.failAt(t.span.begin, t.span.end, "type annotations not allowed on augmented assignments");
            if (target.node == .tuple) return p.failAt(t.span.begin, t.span.end, "type annotations not allowed on multiple assignments");
        }
        if (op) |o| return .{ .assign_modify = .{ .lhs = target, .op = o, .rhs = rhs } };
        return .{ .assign = .{ .lhs = target, .ty = ty, .rhs = rhs } };
    }
};

/// One statement, or a list of them from `begin` to `end` (grammar_util.rs `statements`).
fn statements(xs: []const Stmt, begin: usize, end: usize) Stmt {
    if (xs.len == 1) return xs[0];
    return .{ .span = .{ .begin = begin, .end = end }, .node = .{ .statements = xs } };
}
