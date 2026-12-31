//! The value of `attrs.query()` and of the query of a query macro: the parsed expression, shown as its canonical reprint (Buck2 at
//! facebook/buck2 commit 5b3b13d3eacefe325bf971369197e33c5f4b3968: app/buck2_node/src/attrs/attr_type/query.rs, `QueryExprRef::reprint`, with
//! `Display for Expr` and `is_unquoted_word` of app/buck2_query_parser/src/lib.rs). Buck2 stores the expression, not the text, and every
//! reader of the value (its text, its equality, its hash, its configured form, the query an analysis evaluates) reads the reprint, so
//! the engine's value holds the reprint as its text, with the target literals as spans of it.
//!
//! The reprint of each expression:
//!
//! - `None` is `None`; an integer its decimal digits.
//! - A word or string whose text is a target literal of the query (the text of any literal the coercion read, wherever it stands, and
//!   each time it stands) is the label it reads as, in full (`root//pkg:name`, `root//pkg:name[sub]`), bare when that is an unquoted word
//!   (`is_unquoted_word`: ASCII letters and digits and `*/@.-_:$#%`) and else in quotes; its span (the label's bytes, quotes left out)
//!   is a literal of the value. So a label with a sub-target, or a target name with a `+`, is quoted.
//! - Any other string is in quotes, always, and a word of `set(...)` or `fileset(...)` is bare when it is an unquoted word, else in
//!   quotes. The quote is `'`, or `"` when the text holds a `'`: the grammar has no escapes, so a text holds at most one kind.
//! - A function is its name, `(`, its arguments joined by `, `, and `)`.
//! - An operator sequence of n operators is n `(`, a space, its first operand, then for each operator a space, `^`, `-` or `+`, a space,
//!   the operand and `)`: `a + b - c` is `(( a + b) - c)`. A parenthesized operand is its expression, so the parentheses of the source
//!   are gone.
//! - `set(` and `fileset(`, the words joined by a space, and `)`.

const std = @import("std");
const Allocator = std.mem.Allocator;
const syntax = @import("query_syntax").syntax;
const node_value = @import("node_value.zig");
const LabelValue = node_value.LabelValue;
const QueryLiteral = node_value.QueryLiteral;

/// The label each target literal text of the query reads as.
pub const Targets = std.StringHashMapUnmanaged(LabelValue);

/// The value of the query `top` (parsed from the text the coercion read), whose literals read as `targets`: the reprint, and each
/// label in it, in the order it stands.
pub fn query(a: Allocator, top: *const syntax.Expr, targets: *const Targets) Allocator.Error!*const node_value.Query {
    var p: Printer = .{ .a = a, .targets = targets };
    try p.expr(top);
    const out = try a.create(node_value.Query);
    out.* = .{ .text = p.out.items, .literals = p.lits.items };
    return out;
}

const Printer = struct {
    a: Allocator,
    targets: *const Targets,
    out: std.ArrayList(u8) = .empty,
    lits: std.ArrayList(QueryLiteral) = .empty,

    fn expr(p: *Printer, e: *const syntax.Expr) Allocator.Error!void {
        switch (e.kind) {
            .none => try p.out.appendSlice(p.a, "None"),
            .string => |s| try p.text(s, false),
            .integer => |v| try p.out.print(p.a, "{d}", .{v}),
            .function => |f| {
                try p.out.appendSlice(p.a, f.name);
                try p.out.append(p.a, '(');
                for (f.args, 0..) |*arg, i| {
                    if (i != 0) try p.out.appendSlice(p.a, ", ");
                    try p.expr(arg);
                }
                try p.out.append(p.a, ')');
            },
            .ops => |o| {
                try p.out.appendNTimes(p.a, '(', o.rest.len);
                try p.out.append(p.a, ' ');
                try p.expr(o.first);
                for (o.rest) |*operand| {
                    try p.out.appendSlice(p.a, switch (operand.op) {
                        .intersect => " ^ ",
                        .except => " - ",
                        .@"union" => " + ",
                    });
                    try p.expr(&operand.expr);
                    try p.out.append(p.a, ')');
                }
            },
            .set => |ws| try p.wordList("set(", ws),
            .fileset => |ws| try p.wordList("fileset(", ws),
        }
    }

    fn wordList(p: *Printer, prefix: []const u8, ws: []const syntax.Word) Allocator.Error!void {
        try p.out.appendSlice(p.a, prefix);
        for (ws, 0..) |w, i| {
            if (i != 0) try p.out.append(p.a, ' ');
            try p.text(w.text, true);
        }
        try p.out.append(p.a, ')');
    }

    /// The word or string `s`: its label when it is a target literal, else bare when `bare_ok` and an unquoted word, else quoted.
    fn text(p: *Printer, s: []const u8, bare_ok: bool) Allocator.Error!void {
        if (p.targets.get(s)) |target| {
            const start = try p.put(target.text, !syntax.isUnquotedWord(target.text));
            try p.lits.append(p.a, .{ .start = start, .end = start + target.text.len, .target = target });
        } else _ = try p.put(s, !(bare_ok and syntax.isUnquotedWord(s)));
    }

    /// Appends `s`, in quotes when `quote`; the offset `s` starts at.
    fn put(p: *Printer, s: []const u8, quote: bool) Allocator.Error!usize {
        const q: u8 = if (std.mem.indexOfScalar(u8, s, '\'') != null) '"' else '\'';
        if (quote) try p.out.append(p.a, q);
        const start = p.out.items.len;
        try p.out.appendSlice(p.a, s);
        if (quote) try p.out.append(p.a, q);
        return start;
    }
};
