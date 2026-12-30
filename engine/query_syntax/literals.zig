//! The target literals of a parsed query, Buck2's `visit_literals` (app/buck2_query/src/query/syntax/simple/functions.rs at the commit
//! engine/query/query.zig names, `QueryFunctionsVisitLiterals`), which `buck2 cquery` reads through `extract_target_literals`
//! (app/buck2_query/src/query/syntax/simple/eval/literals.rs) and `attrs.query()` coercion through `visit_query_function_literals`
//! (app/buck2_interpreter_for_build/src/attrs/coerce/attr_type/query.rs).
//!
//! The visit. A string is a literal where a target expression is read: as the whole query, as an operand of `+`, `-` or `^`, and as the
//! argument of a function whose type is a target set or a target-or-file set (signatures.zig); a string argument of any other type (the
//! regex of `kind`, the attribute and value of `attrfilter`) is not one, and neither is an integer or `None`. The words of `set(...)` are
//! literals; those of `fileset(...)` are not. A function's arguments are visited in order, an argument that is a function or an operator
//! sequence whatever the type of its argument, so a captured expression (the third argument of `deps`) is visited too, its own strings
//! read by the types of the functions in it. A function name no signature has fails with Buck2's ``unknown function `x` ``, and an
//! argument past the last one a function takes with its `too many args` message (counted at that argument, so `got` is `max + 1`);
//! each is checked when the visit reaches it.
//!
//! A `Literal` is the text of the string or word, without its quotes, and its byte range in the query (Buck2 finds the range of the text
//! in the query by address, `substr_range`).
//!
//! The two readers differ in what they keep of the visits, which `visit` hands over one by one and `collect` returns whole, duplicates
//! included:
//!
//! - `extractTargetLiterals` (cquery): each text once, in the order first visited, except `%s`, the placeholder of a multi-query.
//! - `coercionSet`: each text once, sorted by text, with the range of its first visit, as the `BTreeMap` of the coercion of
//!   `attrs.query()` keeps them before the query is reprinted (engine/attrs/reprint.zig). Its coercion of each literal, and so the failure of one, happens at each visit, before the set is made.
//!
//! A failure of the visitor, or of the visit itself, is placed as Buck2 places the error of an item: the message of the visit reads
//! `<message>:` and the two lines that point at the expression it is about, a visitor's chain is put after `Error evaluating expression:`
//! and the two lines of the string or `set(...)` it was asked about, and each expression around it adds an `Error evaluating expression:`
//! with its two lines in front.

const std = @import("std");
const failures = @import("failure.zig");
const signatures = @import("signatures.zig");
const syntax = @import("syntax.zig");
const Allocator = std.mem.Allocator;
const Expr = syntax.Expr;
const Failure = failures.Failure;
const Error = failures.Error;

/// The placeholder of a multi-query (`%s`), which `extractTargetLiterals` leaves out.
pub const percent_s = "%s";

/// A target literal: its text, without quotes, and where it is in the query, `end` excluded.
pub const Literal = struct {
    text: []const u8,
    start: usize,
    end: usize,
};

/// What a visit hands each literal to. A refusal fills `failure` with the visitor's messages (the chain, as Buck2's error of a literal
/// reads) and answers `error.QueryFailed`.
pub const Visitor = struct {
    ptr: *anyopaque,
    pattern: *const fn (ptr: *anyopaque, a: Allocator, literal: Literal, failure: *Failure) Error!void,
};

/// Where a failure being placed stands: a message of the query language, an error of the visitor, or either one already placed.
const State = enum { query, env, spanned };

const Walker = struct {
    a: Allocator,
    query: []const u8,
    visitor: Visitor,
    failure: *Failure,
    state: State = .query,

    /// Buck2's `visit_literals_item`: the expression `x`, whose failure is placed at its span.
    fn item(w: *Walker, x: *const Expr, is_target: bool) Error!void {
        w.expr(x, is_target) catch |err| {
            if (err == error.QueryFailed) try w.place(x.span);
            return err;
        };
    }

    fn expr(w: *Walker, x: *const Expr, is_target: bool) Error!void {
        switch (x.kind) {
            .string => |s| if (is_target) try w.pattern(s),
            .none, .integer, .fileset => {},
            .function => |f| try w.function(f),
            .ops => |o| {
                // All binary operators are on target sets.
                try w.item(o.first, true);
                for (o.rest) |*operand| try w.item(&operand.expr, true);
            },
            .set => |words| for (words) |word| try w.pattern(word.text),
        }
    }

    fn function(w: *Walker, f: Expr.Function) Error!void {
        const sig = signatures.find(f.name) orelse
            return w.fail(.unknown_function, &.{ "unknown function `", f.name, "`" });
        for (f.args, 0..) |*arg, i| {
            if (i >= sig.args.len) {
                const max = try std.fmt.allocPrint(w.a, "{d}", .{sig.args.len});
                const got = try std.fmt.allocPrint(w.a, "{d}", .{i + 1});
                return w.fail(.arguments, &.{ "too many args. function `", f.name, "` accepts maximum ", max, " args, got ", got });
            }
            try w.item(arg, sig.args[i].type.takesTargets());
        }
    }

    fn pattern(w: *Walker, text: []const u8) Error!void {
        const start = @intFromPtr(text.ptr) - @intFromPtr(w.query.ptr);
        const literal: Literal = .{ .text = text, .start = start, .end = start + text.len };
        w.visitor.pattern(w.visitor.ptr, w.a, literal, w.failure) catch |err| {
            if (err == error.QueryFailed) w.state = .env;
            return err;
        };
    }

    fn fail(w: *Walker, class: failures.Class, parts: []const []const u8) Error {
        w.state = .query;
        return failures.fail(w.a, w.failure, class, parts);
    }

    /// Puts the failure at the expression of `span`, as the evaluator of engine/query does.
    fn place(w: *Walker, span: failures.Span) Allocator.Error!void {
        const ctx = try syntax.context(w.a, w.query, span);
        const chain = w.failure.chain;
        switch (w.state) {
            .query => {
                const out = try w.a.dupe([]const u8, chain);
                out[0] = try std.mem.concat(w.a, u8, &.{ chain[0], ":", ctx });
                w.failure.chain = out;
            },
            .env, .spanned => {
                const out = try w.a.alloc([]const u8, chain.len + 1);
                out[0] = try std.mem.concat(w.a, u8, &.{ "Error evaluating expression:", ctx });
                @memcpy(out[1..], chain);
                w.failure.chain = out;
            },
        }
        if (w.failure.span == null) w.failure.span = span;
        w.state = .spanned;
    }
};

/// Visits the literals of `top`, the parse of `query`, in Buck2's order, each handed to `visitor`; duplicates are visited each time. A
/// failure fills `failure` and answers `error.QueryFailed`.
pub fn visit(a: Allocator, query: []const u8, top: *const Expr, visitor: Visitor, failure: *Failure) Error!void {
    var w: Walker = .{ .a = a, .query = query, .visitor = visitor, .failure = failure };
    try w.item(top, true);
}

const Collector = struct {
    list: std.ArrayList(Literal) = .empty,

    fn pattern(ptr: *anyopaque, a: Allocator, literal: Literal, failure: *Failure) Error!void {
        _ = failure;
        const c: *Collector = @ptrCast(@alignCast(ptr));
        try c.list.append(a, literal);
    }
};

/// Every literal of `top` in the order of the visit, duplicates and `%s` included.
pub fn collect(a: Allocator, query: []const u8, top: *const Expr, failure: *Failure) Error![]const Literal {
    var c: Collector = .{};
    try visit(a, query, top, .{ .ptr = &c, .pattern = Collector.pattern }, failure);
    return c.list.items;
}

/// `extract_target_literals`: parses `query` and answers its literals, each text once in the order first visited, `%s` left out.
pub fn extractTargetLiterals(a: Allocator, query: []const u8, failure: *Failure) Error![]const Literal {
    const top = try syntax.parse(a, query, failure);
    const all = try collect(a, query, &top, failure);
    return unique(a, all, true);
}

/// The literals the coercion of `attrs.query()` keeps of `visited` before the reprint: each text once, sorted by text, with the range of its first visit.
pub fn coercionSet(a: Allocator, visited: []const Literal) Allocator.Error![]const Literal {
    const out = try unique(a, visited, false);
    std.mem.sort(Literal, out, {}, textLess);
    return out;
}

fn textLess(_: void, l: Literal, r: Literal) bool {
    return std.mem.lessThan(u8, l.text, r.text);
}

/// `all` with the later visits of a text dropped, and with `skip_placeholder` the placeholder `%s`.
fn unique(a: Allocator, all: []const Literal, skip_placeholder: bool) Allocator.Error![]Literal {
    var seen: std.StringHashMapUnmanaged(void) = .empty;
    var out: std.ArrayList(Literal) = .empty;
    for (all) |l| {
        if (skip_placeholder and std.mem.eql(u8, l.text, percent_s)) continue;
        const slot = try seen.getOrPut(a, l.text);
        if (slot.found_existing) continue;
        try out.append(a, l);
    }
    return out.items;
}
