//! The syntax tree of the Starlark parser (parser.zig): a port of starlark-rust's `ast.rs` (starlark_syntax/src/syntax/ast.rs at the commit
//! starlark/conformance/data/PINS.tsv pins), every node with its span (byte offsets into the source, `begin` inclusive, `end` exclusive).
//!
//! `format` writes a tree as upstream's `Display` does: an operator in parentheses, `(x,)` for a tuple of one, an f-string as its
//! desugared `"...".format(...)`, a statement per line with two spaces of indentation per block. Upstream's grammar tests compare that text
//! (starlark_syntax/src/syntax/grammar_tests.rs), and so do this port's (parse_test.zig).

const std = @import("std");
const Writer = std.Io.Writer;
const tok = @import("token.zig");

pub const Span = struct { begin: usize, end: usize };

/// A syntax error: its message (one line, without the `error: ` the renderer adds) and the span it points at.
pub const Failure = struct { message: []const u8, begin: usize, end: usize };

/// A name or a string value and where it is.
pub const Str = struct { text: []const u8, span: Span };

pub const BinOp = enum {
    @"or",
    @"and",
    equal,
    not_equal,
    less,
    greater,
    less_or_equal,
    greater_or_equal,
    in,
    not_in,
    subtract,
    add,
    multiply,
    percent,
    divide,
    floor_divide,
    bit_and,
    bit_or,
    bit_xor,
    left_shift,
    right_shift,

    /// The operator with the spaces around it, as upstream's `Display` writes it.
    pub fn text(op: BinOp) []const u8 {
        return switch (op) {
            .@"or" => " or ",
            .@"and" => " and ",
            .equal => " == ",
            .not_equal => " != ",
            .less => " < ",
            .greater => " > ",
            .less_or_equal => " <= ",
            .greater_or_equal => " >= ",
            .in => " in ",
            .not_in => " not in ",
            .subtract => " - ",
            .add => " + ",
            .multiply => " * ",
            .percent => " % ",
            .divide => " / ",
            .floor_divide => " // ",
            .bit_and => " & ",
            .bit_or => " | ",
            .bit_xor => " ^ ",
            .left_shift => " << ",
            .right_shift => " >> ",
        };
    }

    /// A comparison: not associative, so `a < b < c` is refused.
    pub fn isComparison(op: BinOp) bool {
        return switch (op) {
            .equal, .not_equal, .less, .greater, .less_or_equal, .greater_or_equal, .in, .not_in => true,
            else => false,
        };
    }
};

/// The operator of an augmented assignment (`x += 1`).
pub const AssignOp = enum {
    add,
    subtract,
    multiply,
    divide,
    floor_divide,
    percent,
    bit_and,
    bit_or,
    bit_xor,
    left_shift,
    right_shift,

    pub fn text(op: AssignOp) []const u8 {
        return switch (op) {
            .add => " += ",
            .subtract => " -= ",
            .multiply => " *= ",
            .divide => " /= ",
            .floor_divide => " //= ",
            .percent => " %= ",
            .bit_and => " &= ",
            .bit_or => " |= ",
            .bit_xor => " ^= ",
            .left_shift => " <<= ",
            .right_shift => " >>= ",
        };
    }
};

pub const Literal = union(enum) {
    int: tok.Int,
    float: f64,
    string: []const u8,
    bytes: []const u8,
    ellipsis,
};

pub const Expr = struct {
    span: Span,
    node: Node,

    pub const Node = union(enum) {
        tuple: []const *Expr,
        dot: Dot,
        call: Call,
        index: Index,
        index2: Index2,
        slice: Slice,
        identifier: []const u8,
        lambda: Lambda,
        literal: Literal,
        not: *Expr,
        minus: *Expr,
        plus: *Expr,
        bit_not: *Expr,
        op: Op,
        /// `then if cond else otherwise`.
        @"if": If,
        list: []const *Expr,
        dict: []const Entry,
        list_comprehension: ListComprehension,
        dict_comprehension: DictComprehension,
        fstring: FString,
    };

    pub const Dot = struct { object: *Expr, field: Str };
    pub const Call = struct { callee: *Expr, args: []const Argument };
    pub const Index = struct { object: *Expr, index: *Expr };
    pub const Index2 = struct { object: *Expr, first: *Expr, second: *Expr };
    pub const Slice = struct { object: *Expr, start: ?*Expr, stop: ?*Expr, step: ?*Expr };
    pub const Lambda = struct { params: []const Parameter, body: *Expr };
    pub const Op = struct { lhs: *Expr, op: BinOp, rhs: *Expr };
    pub const If = struct { cond: *Expr, then: *Expr, otherwise: *Expr };
    pub const Entry = struct { key: *Expr, value: *Expr };
    pub const ListComprehension = struct { item: *Expr, first: ForClause, clauses: []const Clause };
    pub const DictComprehension = struct { key: *Expr, value: *Expr, first: ForClause, clauses: []const Clause };
    /// An f-string as upstream desugars it: a format string (`{}` per expression, `{!r}` for a `!r` conversion, braces of the text
    /// doubled) and the expressions.
    pub const FString = struct { format: Str, expressions: []const *Expr };

    pub fn format(e: Expr, w: *Writer) Writer.Error!void {
        switch (e.node) {
            .tuple => |xs| {
                try w.writeByte('(');
                try writeExprs(w, xs);
                if (xs.len == 1) try w.writeByte(',');
                try w.writeByte(')');
            },
            .dot => |d| {
                if (d.object.node == .literal and d.object.node.literal == .int) {
                    try w.print("({f}).{s}", .{ d.object.*, d.field.text });
                } else {
                    try writeReceiver(w, d.object.*);
                    try w.print(".{s}", .{d.field.text});
                }
            },
            .lambda => |l| {
                try w.writeAll("(lambda ");
                for (l.params, 0..) |p, i| {
                    if (i != 0) try w.writeAll(", ");
                    try p.format(w);
                }
                try w.print(": {f})", .{l.body.*});
            },
            .call => |c| {
                try writeReceiver(w, c.callee.*);
                try w.writeByte('(');
                for (c.args, 0..) |a, i| {
                    if (i != 0) try w.writeAll(", ");
                    try a.format(w);
                }
                try w.writeByte(')');
            },
            .index => |x| {
                try writeReceiver(w, x.object.*);
                try w.print("[{f}]", .{x.index.*});
            },
            .index2 => |x| {
                try writeReceiver(w, x.object.*);
                try w.print("[{f}, {f}]", .{ x.first.*, x.second.* });
            },
            .slice => |s| {
                try writeReceiver(w, s.object.*);
                try w.writeByte('[');
                if (s.start) |x| try x.format(w);
                try w.writeByte(':');
                if (s.stop) |x| try x.format(w);
                if (s.step) |x| try w.print(":{f}", .{x.*});
                try w.writeByte(']');
            },
            .identifier => |s| try w.writeAll(s),
            .not => |x| try w.print("(not {f})", .{x.*}),
            .minus => |x| try w.print("-{f}", .{x.*}),
            .plus => |x| try w.print("+{f}", .{x.*}),
            .bit_not => |x| try w.print("~{f}", .{x.*}),
            .op => |o| try w.print("({f}{s}{f})", .{ o.lhs.*, o.op.text(), o.rhs.* }),
            .@"if" => |x| try w.print("({f} if {f} else {f})", .{ x.then.*, x.cond.*, x.otherwise.* }),
            .list => |xs| {
                try w.writeByte('[');
                try writeExprs(w, xs);
                try w.writeByte(']');
            },
            .dict => |es| {
                try w.writeByte('{');
                for (es, 0..) |en, i| {
                    if (i != 0) try w.writeAll(", ");
                    try w.print("{f}: {f}", .{ en.key.*, en.value.* });
                }
                try w.writeByte('}');
            },
            .list_comprehension => |c| {
                try w.print("[{f}", .{c.item.*});
                try writeClauses(w, c.first, c.clauses);
                try w.writeByte(']');
            },
            .dict_comprehension => |c| {
                try w.print("{{{f}: {f}", .{ c.key.*, c.value.* });
                try writeClauses(w, c.first, c.clauses);
                try w.writeByte('}');
            },
            .literal => |l| try writeLiteral(w, l),
            .fstring => |f| {
                try writeString(w, f.format.text);
                try w.writeAll(".format(");
                try writeExprs(w, f.expressions);
                try w.writeByte(')');
            },
        }
    }
};

/// A comprehension's clause after its first `for`.
pub const Clause = union(enum) {
    @"for": ForClause,
    @"if": *Expr,
};

pub const ForClause = struct { variable: AssignTarget, over: *Expr };

pub const Argument = struct {
    span: Span,
    node: Node,

    pub const Node = union(enum) {
        positional: *Expr,
        named: struct { name: Str, value: *Expr },
        args: *Expr,
        kwargs: *Expr,
    };

    fn format(a: Argument, w: *Writer) Writer.Error!void {
        switch (a.node) {
            .positional => |e| try e.format(w),
            .named => |n| try w.print("{s} = {f}", .{ n.name.text, n.value.* }),
            .args => |e| try w.print("*{f}", .{e.*}),
            .kwargs => |e| try w.print("**{f}", .{e.*}),
        }
    }
};

/// A parameter of a `def` or a `lambda`.
pub const Parameter = struct {
    span: Span,
    node: Node,

    pub const Node = union(enum) {
        /// `/`: the parameters before it are positional-only.
        slash,
        /// `*`: the parameters after it are keyword-only.
        no_args,
        normal: Named,
        args: Named,
        kwargs: Named,
    };

    /// A named parameter: its name, its type annotation and (`normal` only) its default value.
    pub const Named = struct { name: Str, ty: ?*Expr = null, default: ?*Expr = null };

    /// The name and the annotation of a named parameter.
    pub fn named(p: Parameter) ?Named {
        return switch (p.node) {
            .slash, .no_args => null,
            .normal, .args, .kwargs => |n| n,
        };
    }

    fn format(p: Parameter, w: *Writer) Writer.Error!void {
        const prefix: []const u8, const n: Named = switch (p.node) {
            .slash => return w.writeByte('/'),
            .no_args => return w.writeByte('*'),
            .normal => |x| .{ "", x },
            .args => |x| .{ "*", x },
            .kwargs => |x| .{ "**", x },
        };
        try w.print("{s}{s}", .{ prefix, n.name.text });
        if (n.ty) |t| try w.print(": {f}", .{t.*});
        if (n.default) |d| try w.print(" = {f}", .{d.*});
    }
};

/// The left-hand side of an assignment, and the variables of a `for`.
pub const AssignTarget = struct {
    span: Span,
    node: Node,

    pub const Node = union(enum) {
        tuple: []const AssignTarget,
        dot: Expr.Dot,
        index: Expr.Index,
        identifier: []const u8,
    };

    pub fn format(t: AssignTarget, w: *Writer) Writer.Error!void {
        switch (t.node) {
            .tuple => |xs| {
                try w.writeByte('(');
                for (xs, 0..) |x, i| {
                    if (i != 0) try w.writeAll(", ");
                    try x.format(w);
                }
                if (xs.len == 1) try w.writeByte(',');
                try w.writeByte(')');
            },
            .dot => |d| try (Expr{ .span = t.span, .node = .{ .dot = d } }).format(w),
            .index => |x| try (Expr{ .span = t.span, .node = .{ .index = x } }).format(w),
            .identifier => |s| try w.writeAll(s),
        }
    }
};

/// A symbol of a `load`: the name it is bound to here (`local`) and its name in the loaded module (`their`).
pub const LoadArg = struct { local: Str, their: Str };

pub const Stmt = struct {
    span: Span,
    node: Node,

    pub const Node = union(enum) {
        @"break",
        @"continue",
        pass,
        @"return": ?*Expr,
        expression: *Expr,
        assign: Assign,
        assign_modify: AssignModify,
        statements: []const Stmt,
        @"if": If,
        if_else: IfElse,
        @"for": For,
        def: Def,
        load: Load,
    };

    pub const Assign = struct { lhs: AssignTarget, ty: ?*Expr, rhs: *Expr };
    pub const AssignModify = struct { lhs: AssignTarget, op: AssignOp, rhs: *Expr };
    pub const If = struct { cond: *Expr, body: *Stmt };
    pub const IfElse = struct { cond: *Expr, then: *Stmt, otherwise: *Stmt };
    pub const For = struct { variable: AssignTarget, over: *Expr, body: *Stmt };
    pub const Def = struct { name: Str, params: []const Parameter, return_type: ?*Expr, body: *Stmt };
    pub const Load = struct { module: Str, args: []const LoadArg };

    /// The statement and the statements in it, a line each (upstream's `Display for Stmt`).
    pub fn format(s: Stmt, w: *Writer) Writer.Error!void {
        try s.writeAt(w, 0);
    }

    fn writeAt(s: Stmt, w: *Writer, depth: usize) Writer.Error!void {
        const tab = depth * 2;
        // A list of statements writes no indentation of its own: each of its statements does.
        try w.splatByteAll(' ', tab * @intFromBool(s.node != .statements));
        switch (s.node) {
            .statements => |xs| for (xs) |x| try x.writeAt(w, depth),
            .@"break" => try w.writeAll("break\n"),
            .@"continue" => try w.writeAll("continue\n"),
            .pass => try w.writeAll("pass\n"),
            .@"return" => |e| if (e) |x| try w.print("return {f}\n", .{x.*}) else try w.writeAll("return\n"),
            .expression => |e| try w.print("{f}\n", .{e.*}),
            .assign => |a| {
                try w.print("{f} ", .{a.lhs});
                if (a.ty) |t| try w.print(": {f} ", .{t.*});
                try w.print("= {f}\n", .{a.rhs.*});
            },
            .assign_modify => |a| try w.print("{f}{s}{f}\n", .{ a.lhs, a.op.text(), a.rhs.* }),
            .@"if" => |x| {
                try w.print("if {f}:\n", .{x.cond.*});
                try x.body.writeAt(w, depth + 1);
            },
            .if_else => |x| {
                try w.print("if {f}:\n", .{x.cond.*});
                try x.then.writeAt(w, depth + 1);
                try w.splatByteAll(' ', tab);
                try w.writeAll("else:\n");
                try x.otherwise.writeAt(w, depth + 1);
            },
            .@"for" => |x| {
                try w.print("for {f} in {f}:\n", .{ x.variable, x.over.* });
                try x.body.writeAt(w, depth + 1);
            },
            .def => |d| {
                try w.print("def {s}(", .{d.name.text});
                for (d.params, 0..) |p, i| {
                    if (i != 0) try w.writeAll(", ");
                    try p.format(w);
                }
                try w.writeByte(')');
                if (d.return_type) |t| try w.print(" -> {f}", .{t.*});
                try w.writeAll(":\n");
                try d.body.writeAt(w, depth + 1);
            },
            .load => |l| {
                try w.writeAll("load(");
                try writeString(w, l.module.text);
                try w.writeAll(", ");
                for (l.args, 0..) |a, i| {
                    if (i != 0) try w.writeAll(", ");
                    if (!std.mem.eql(u8, a.local.text, a.their.text)) try w.print("{s} = ", .{a.local.text});
                    try writeString(w, a.their.text);
                }
                try w.writeAll(")\n");
            },
        }
    }
};

fn writeExprs(w: *Writer, xs: []const *Expr) Writer.Error!void {
    for (xs, 0..) |x, i| {
        if (i != 0) try w.writeAll(", ");
        try x.format(w);
    }
}

fn writeClauses(w: *Writer, first: ForClause, clauses: []const Clause) Writer.Error!void {
    try w.print(" for {f} in {f}", .{ first.variable, first.over.* });
    for (clauses) |c| switch (c) {
        .@"for" => |f| try w.print(" for {f} in {f}", .{ f.variable, f.over.* }),
        .@"if" => |e| try w.print(" if {f}", .{e.*}),
    };
}

/// The object of `.x`, a call, an index or a slice: in parentheses when it is a unary `-`, `+` or `~`.
fn writeReceiver(w: *Writer, e: Expr) Writer.Error!void {
    switch (e.node) {
        .minus, .plus, .bit_not => try w.print("({f})", .{e}),
        else => try e.format(w),
    }
}

fn writeLiteral(w: *Writer, l: Literal) Writer.Error!void {
    switch (l) {
        .int => |i| switch (i) {
            .small => |v| try w.print("{d}", .{v}),
            .big => |v| try w.writeAll(v),
        },
        // A literal is never negative: the lexer reads no sign.
        .float => |f| if (std.math.isInf(f)) try w.writeAll("1e400") else try writeFloatDebug(w, f),
        .string => |s| try writeString(w, s),
        .bytes => |b| {
            try w.writeAll("b\"");
            for (b) |c| switch (c) {
                '"' => try w.writeAll("\\\""),
                '\\' => try w.writeAll("\\\\"),
                '\n' => try w.writeAll("\\n"),
                '\r' => try w.writeAll("\\r"),
                '\t' => try w.writeAll("\\t"),
                0x20...0x21, 0x23...0x5b, 0x5d...0x7e => try w.writeByte(c),
                else => try w.print("\\x{x:0>2}", .{c}),
            };
            try w.writeByte('"');
        },
        .ellipsis => try w.writeAll("..."),
    }
}

/// A string in double quotes with `\n \t \r \x00 \" \\` escaped (upstream's `fmt_string_literal`).
fn writeString(w: *Writer, s: []const u8) Writer.Error!void {
    try w.writeByte('"');
    for (s) |c| switch (c) {
        '\n' => try w.writeAll("\\n"),
        '\t' => try w.writeAll("\\t"),
        '\r' => try w.writeAll("\\r"),
        0 => try w.writeAll("\\x00"),
        '"' => try w.writeAll("\\\""),
        '\\' => try w.writeAll("\\\\"),
        else => try w.writeByte(c),
    };
    try w.writeByte('"');
}

/// A finite, non-negative float as Rust's `{:?}` writes an f64: positional with at least one fractional digit (`1.0`, `0.5`) when it is 0 or
/// in [1e-4, 1e16), else the shortest digits in scientific form (`1e16`, `1.5e-7`).
pub fn writeFloatDebug(w: *Writer, f: f64) Writer.Error!void {
    if (f != 0 and (f < 1e-4 or f >= 1e16)) {
        // Zig's `{e}` is Rust's `{:e}`, but for the `+` Zig never writes and Rust neither.
        return w.print("{e}", .{f});
    }
    // `writeFloat` writes a whole number without a fraction, and any other number with one.
    try tok.writeFloat(w, f);
    if (@floor(f) == f) try w.writeAll(".0");
}
