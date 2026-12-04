//! The checks of a parsed module that are not grammar, ported from starlark-rust (starlark_syntax/src/syntax at the commit
//! starlark/conformance/data/PINS.tsv pins): validate.rs `validate_module` (what a dialect leaves out, and where `break`, `continue`,
//! `return` and `load` may be), call.rs `CallArgsUnpack::unpack` (the order of a call's arguments), def.rs `DefParams::unpack` (the order
//! of a `def`'s or `lambda`'s parameters) and type_expr.rs `TypeExprUnpackP::unpack` (the forms a type annotation takes).
//!
//! Upstream collects every error and reports the first; these functions return the first. The tree is walked in upstream's order
//! (uniplate.rs `visit_children` and `visit_expr`), so it is the same one. Upstream's internal errors (a second `*args` reaching the
//! parameter check, an argument count mismatch) are left out: the checks before them make them unreachable, there as here.

const std = @import("std");
const ast = @import("ast.zig");
const Dialect = @import("dialect.zig").Dialect;

const Expr = ast.Expr;
const Stmt = ast.Stmt;
const Failure = ast.Failure;

fn fail(span: ast.Span, message: []const u8) Failure {
    return .{ .message = message, .begin = span.begin, .end = span.end };
}

/// The first error of `module` in `dialect` (validate.rs `validate_module`), or null.
pub fn module(m: Stmt, dialect: Dialect) ?Failure {
    var v: Validator = .{ .dialect = dialect };
    v.stmt(m, true, false, false);
    v.exprsOf(m);
    return v.first;
}

const Validator = struct {
    dialect: Dialect,
    first: ?Failure = null,

    fn note(v: *Validator, f: ?Failure) void {
        if (v.first == null) v.first = f;
    }

    /// The statement checks: `top` at the top level of the module, `in_for` and `in_def` inside a loop's or a function's body.
    fn stmt(v: *Validator, s: Stmt, top: bool, in_for: bool, in_def: bool) void {
        switch (s.node) {
            .def => |d| {
                if (!v.dialect.enable_def) v.note(fail(s.span, "`def` is not allowed in this dialect"));
                v.note(params(d.params, v.dialect));
                v.stmt(d.body.*, false, false, true);
            },
            .@"for" => |f| {
                if (top and !v.dialect.enable_top_level_stmt) {
                    v.note(fail(s.span, "`for` cannot be used outside `def` in this dialect"));
                } else v.stmt(f.body.*, false, true, in_def);
            },
            .@"if" => |x| {
                if (top and !v.dialect.enable_top_level_stmt) {
                    v.note(fail(s.span, "`if` cannot be used outside `def` in this dialect"));
                } else v.stmt(x.body.*, false, in_for, in_def);
            },
            .if_else => |x| {
                if (top and !v.dialect.enable_top_level_stmt) {
                    v.note(fail(s.span, "`if` cannot be used outside `def` in this dialect"));
                } else {
                    v.stmt(x.then.*, false, in_for, in_def);
                    v.stmt(x.otherwise.*, false, in_for, in_def);
                }
            },
            .@"break" => if (!in_for) v.note(fail(s.span, "`break` cannot be used outside of a `for` loop")),
            .@"continue" => if (!in_for) v.note(fail(s.span, "`continue` cannot be used outside of a `for` loop")),
            .@"return" => if (!in_def) v.note(fail(s.span, "`return` cannot be used outside of a `def` function")),
            .load => {
                if (!top) v.note(fail(s.span, "`load` must only occur at the top of a module"));
                if (!v.dialect.enable_load) v.note(fail(s.span, "`load` is not allowed in this dialect"));
            },
            .statements => |xs| for (xs) |x| v.stmt(x, top, in_for, in_def),
            .pass, .expression, .assign, .assign_modify => {},
        }
    }

    /// The expression checks of every expression of `s` and of the statements in it, in upstream's order (`StmtP::visit_expr`).
    fn exprsOf(v: *Validator, s: Stmt) void {
        switch (s.node) {
            .statements => |xs| for (xs) |x| v.exprsOf(x),
            .@"if" => |x| {
                v.expr(x.cond);
                v.exprsOf(x.body.*);
            },
            .if_else => |x| {
                v.expr(x.cond);
                v.exprsOf(x.then.*);
                v.exprsOf(x.otherwise.*);
            },
            .def => |d| {
                v.paramExprs(d.params);
                if (d.return_type) |t| v.expr(t);
                v.exprsOf(d.body.*);
            },
            .@"for" => |f| {
                v.target(f.variable);
                v.expr(f.over);
                v.exprsOf(f.body.*);
            },
            .@"return" => |e| if (e) |x| v.expr(x),
            .expression => |e| v.expr(e),
            .assign => |a| {
                v.target(a.lhs);
                if (a.ty) |t| v.expr(t);
                v.expr(a.rhs);
            },
            .assign_modify => |a| {
                v.target(a.lhs);
                v.expr(a.rhs);
            },
            .@"break", .@"continue", .pass, .load => {},
        }
    }

    /// The expressions of a parameter list: each one's annotation, then its default value.
    fn paramExprs(v: *Validator, ps: []const ast.Parameter) void {
        for (ps) |p| if (p.named()) |n| {
            if (n.ty) |t| v.expr(t);
            if (n.default) |d| v.expr(d);
        };
    }

    /// The expressions of an assignment target: the objects and indexes in it.
    fn target(v: *Validator, t: ast.AssignTarget) void {
        switch (t.node) {
            .tuple => |xs| for (xs) |x| v.target(x),
            .dot => |d| v.expr(d.object),
            .index => |x| {
                v.expr(x.object);
                v.expr(x.index);
            },
            .identifier => {},
        }
    }

    fn forClause(v: *Validator, f: ast.ForClause) void {
        v.target(f.variable);
        v.expr(f.over);
    }

    /// The checks of one expression, then of the expressions in it (validate.rs `expr`, `ExprP::visit_expr`).
    fn expr(v: *Validator, e: *const Expr) void {
        switch (e.node) {
            .literal => |l| if (l == .ellipsis and v.dialect.enable_types == .disable) v.note(fail(e.span, "`...` is not allowed in this dialect")),
            .lambda => |l| {
                if (!v.dialect.enable_lambda) v.note(fail(e.span, "`lambda` is not allowed in this dialect"));
                v.note(params(l.params, v.dialect));
            },
            else => {},
        }
        switch (e.node) {
            .tuple, .list => |xs| for (xs) |x| v.expr(x),
            .dot => |d| v.expr(d.object),
            .call => |c| {
                v.expr(c.callee);
                for (c.args) |a| v.expr(switch (a.node) {
                    .positional, .args, .kwargs => |x| x,
                    .named => |n| n.value,
                });
            },
            .index => |x| {
                v.expr(x.object);
                v.expr(x.index);
            },
            .index2 => |x| {
                v.expr(x.object);
                v.expr(x.first);
                v.expr(x.second);
            },
            .slice => |x| {
                v.expr(x.object);
                for ([_]?*Expr{ x.start, x.stop, x.step }) |part| if (part) |y| v.expr(y);
            },
            .identifier, .literal => {},
            .lambda => |l| {
                v.paramExprs(l.params);
                v.expr(l.body);
            },
            .not, .minus, .plus, .bit_not => |x| v.expr(x),
            .op => |o| {
                v.expr(o.lhs);
                v.expr(o.rhs);
            },
            .@"if" => |x| {
                v.expr(x.cond);
                v.expr(x.then);
                v.expr(x.otherwise);
            },
            .dict => |es| for (es) |en| {
                v.expr(en.key);
                v.expr(en.value);
            },
            .list_comprehension => |c| {
                v.clauses(c.first, c.clauses);
                v.expr(c.item);
            },
            .dict_comprehension => |c| {
                v.clauses(c.first, c.clauses);
                v.expr(c.key);
                v.expr(c.value);
            },
            .fstring => |f| for (f.expressions) |x| v.expr(x),
        }
    }

    fn clauses(v: *Validator, first: ast.ForClause, rest: []const ast.Clause) void {
        v.forClause(first);
        for (rest) |c| switch (c) {
            .@"for" => |f| v.forClause(f),
            .@"if" => |x| v.expr(x),
        };
    }
};

/// The first error of a `def`'s or `lambda`'s parameters in `dialect` (validate.rs `validate_params`): a `*` where keyword-only
/// parameters are off, a `/` where positional-only parameters are off, then the order of the parameters (`defParams`).
pub fn params(ps: []const ast.Parameter, dialect: Dialect) ?Failure {
    if (!dialect.enable_keyword_only_arguments) {
        for (ps) |p| if (p.node == .no_args) return fail(p.span, "* keyword-only-arguments is not allowed in this dialect");
    }
    if (!dialect.enable_positional_only_arguments) {
        for (ps) |p| if (p.node == .slash) return fail(p.span, "/ positional-only-arguments is not allowed in this dialect");
    }
    return defParams(ps);
}

/// The first error in the order of parameters (def.rs `DefParams::unpack`): a name given twice, a parameter without a default after one
/// with a default, anything after `**kwargs`, a second `*` or `*args`, a misplaced or repeated `/`, a `*` last or followed by `*args` or
/// `**kwargs`.
fn defParams(ps: []const ast.Parameter) ?Failure {
    // Where the parameter list is: before a `/`, after it (or with none), after `*` or `*args`, after `**kwargs`.
    const State = enum(u2) { normal, seen_slash, seen_star, seen_star_star };
    var state: State = .seen_slash;
    for (ps, 0..) |p, i| {
        if (p.node == .slash) {
            if (i == 0) return fail(p.span, "`/` cannot be first parameter");
            state = .normal;
            break;
        }
    }
    var seen_optional = false;
    var index_of_star: ?usize = null;
    for (ps, 0..) |p, i| {
        if (p.named()) |n| {
            for (ps[0..i]) |q| if (q.named()) |m| {
                if (std.mem.eql(u8, m.name.text, n.name.text)) return fail(p.span, "duplicated parameter name");
            };
        }
        switch (p.node) {
            .normal => |n| {
                if (state == .seen_star_star) return fail(p.span, "Parameter after kwargs");
                if (n.default != null) {
                    seen_optional = true;
                } else if (seen_optional and @intFromEnum(state) < @intFromEnum(State.seen_star)) {
                    return fail(p.span, "positional parameter after non positional");
                }
            },
            .no_args, .args => {
                if (@intFromEnum(state) >= @intFromEnum(State.seen_star)) return fail(p.span, "Args parameter after another args or kwargs parameter");
                state = .seen_star;
                if (p.node == .no_args) index_of_star = i;
            },
            .slash => {
                if (state == .seen_slash) return fail(p.span, "Multiple `/` in parameters");
                if (state != .normal) return fail(p.span, "`/` must come before `*`, `*args` and `**kwargs`");
                state = .seen_slash;
            },
            .kwargs => {
                if (state == .seen_star_star) return fail(p.span, "Multiple kwargs dictionary in parameters");
                state = .seen_star_star;
            },
        }
    }
    if (index_of_star) |s| {
        if (s + 1 == ps.len) return fail(ps[s].span, "`*` parameter must not be last");
        if (ps[s + 1].node != .normal) return fail(ps[s + 1].span, "`*` must be followed by named parameter");
    }
    return null;
}

/// The first error in the order of a call's arguments (call.rs `CallArgsUnpack::unpack`): positional, then named (each name once), then
/// `*args`, then `**kwargs`.
pub fn callArgs(args: []const ast.Argument) ?Failure {
    const Stage = enum(u2) { positional, named, args, kwargs };
    var stage: Stage = .positional;
    for (args, 0..) |a, i| switch (a.node) {
        .positional => if (stage != .positional) return fail(a.span, "positional argument after non positional"),
        .named => |n| {
            if (@intFromEnum(stage) > @intFromEnum(Stage.named)) return fail(a.span, "named argument after *args or **kwargs");
            for (args[0..i]) |b| switch (b.node) {
                .named => |m| if (std.mem.eql(u8, m.name.text, n.name.text)) return fail(n.name.span, "repeated named argument"),
                else => {},
            };
            stage = .named;
        },
        .args => {
            if (@intFromEnum(stage) > @intFromEnum(Stage.named)) return fail(a.span, "Args array after another args or kwargs");
            stage = .args;
        },
        .kwargs => {
            if (stage == .kwargs) return fail(a.span, "Multiple kwargs dictionary in arguments");
            stage = .kwargs;
        },
    };
    return null;
}

/// The first error of a type annotation's form (type_expr.rs `TypeExprUnpackP::unpack`): a path (`a`, `a.b.c`), a path indexed by types
/// (`list[int]`, `dict[str, int]`), a union (`a | b`, `[a, b]`), a tuple of types or `...`.
pub const TypeError = struct {
    failure: Failure,
    /// For a path ending in `.type` (`a.b.type`), the path before it (`a.b`): its message names the path, and the caller writes it.
    dot_type: ?*const Expr = null,
};

pub fn typeExpr(e: *const Expr) ?TypeError {
    return switch (e.node) {
        .tuple => |xs| typeExprs(xs),
        .dot, .identifier => typePath(e),
        .index => |x| typePath(x.object) orelse typeExpr(x.index),
        .index2 => |x| typePath(x.object) orelse typeArgument(x.first) orelse typeArgument(x.second),
        .op => |o| if (o.op == .bit_or) typeExpr(o.lhs) orelse typeExpr(o.rhs) else notType(e, "bin op except `|`"),
        .list => |xs| switch (xs.len) {
            0 => .{ .failure = fail(e.span, "Empty list is not allowed in type expression") },
            1 => notType(e, "list of 1 element"),
            else => typeExprs(xs),
        },
        .literal => |l| switch (l) {
            .ellipsis => null,
            .string => notType(e, "string literal"),
            .int => notType(e, "int"),
            .float => notType(e, "float"),
            .bytes => notType(e, "bytes literal"),
        },
        .call => notType(e, "call"),
        .slice => notType(e, "slice"),
        .lambda => notType(e, "lambda"),
        .not => notType(e, "not"),
        .minus => notType(e, "minus"),
        .plus => notType(e, "plus"),
        .bit_not => notType(e, "bit not"),
        .@"if" => notType(e, "if"),
        .dict => notType(e, "dict"),
        .list_comprehension => notType(e, "list comprehension"),
        .dict_comprehension => notType(e, "dict comprehension"),
        .fstring => notType(e, "f-string"),
    };
}

fn notType(e: *const Expr, comptime what: []const u8) TypeError {
    return .{ .failure = fail(e.span, what ++ " expression is not allowed in type expression") };
}

fn typeExprs(xs: []const *Expr) ?TypeError {
    for (xs) |x| if (typeExpr(x)) |f| return f;
    return null;
}

/// An argument of an indexed type: a list of types (`[a, b]`, each checked as an argument), or a type.
fn typeArgument(e: *const Expr) ?TypeError {
    if (e.node != .list) return typeExpr(e);
    for (e.node.list) |x| if (typeArgument(x)) |f| return f;
    return null;
}

/// A path: a name, or names joined by dots, not ending in `.type`.
fn typePath(e: *const Expr) ?TypeError {
    var base = e;
    while (base.node == .dot) base = base.node.dot.object;
    if (base == e) return if (e.node == .identifier) null else .{ .failure = fail(e.span, "Expecting path like `a.b.c`") };
    if (base.node != .identifier) return .{ .failure = fail(base.span, "Only dot expression of form `ident.ident` is allowed in type expression") };
    const d = e.node.dot;
    if (!std.mem.eql(u8, d.field.text, "type")) return null;
    return .{ .failure = fail(base.span, ""), .dot_type = d.object };
}
