//! Rust definitions: an item at the top level of the file (brace depth 0) that starts a statement, that is, follows a `;`, a `}` or a `]` (the
//! end of an attribute) or is the first token:
//!
//!   [pub] [const] [async] [unsafe] [extern "abi"] fn NAME                      a function
//!   [pub] struct|enum|trait|union|type NAME                                     a type
//!   [pub] const|static [mut] NAME                                               a term
//!   [pub] mod NAME                                                              a module
//!   macro_rules ! NAME                                                          a macro
//!
//! An item is public when it starts with exactly `pub`: `pub(crate)` and the other restricted forms are private, and so is every item
//! without `pub`. A `macro_rules!` is public when `#[macro_export]` is among the attributes before it. What is inside a body (the methods of an
//! `impl`, the items of an inline `mod`) is not found. The name `_` is not found.

const std = @import("std");
const lexer = @import("scan.zig");
const symbol_id = @import("symbol_id.zig");
const Tok = lexer.Tok;
const Def = lexer.Def;
const Alloc = std.mem.Allocator;

pub const style: lexer.Style = .{ .slash_comments = true, .nested_block = true, .rust_strings = true, .chars = .rust_like };

fn startsStatement(toks: []const Tok, i: usize) bool {
    if (i == 0) return true;
    return toks[i - 1].is(";") or toks[i - 1].is("}") or toks[i - 1].is("]");
}

fn isOneOf(t: Tok, words: []const []const u8) bool {
    for (words) |w| {
        if (t.is(w)) return true;
    }
    return false;
}

/// The index after the group of parentheses that opens at `open`.
fn skipParens(toks: []const Tok, open: usize) usize {
    var depth: usize = 0;
    var k = open;
    while (k < toks.len) : (k += 1) {
        if (toks[k].is("(")) depth += 1;
        if (toks[k].is(")")) {
            depth -= 1;
            if (depth == 0) return k + 1;
        }
    }
    return k;
}

fn item(toks: []const Tok, start: usize, exported: bool) ?Def {
    var j = start;
    var public = toks[j].is("pub");
    if (public) {
        j += 1;
        if (j < toks.len and toks[j].is("(")) {
            public = false;
            j = skipParens(toks, j);
        }
    }
    while (j + 1 < toks.len) {
        const t = toks[j];
        if (t.is("extern") and toks[j + 1].kind == .string) {
            j += 2;
        } else if (isOneOf(t, &.{ "async", "unsafe", "extern" }) or (t.is("const") and isOneOf(toks[j + 1], &.{ "fn", "async", "unsafe", "extern" }))) {
            j += 1;
        } else {
            break;
        }
    }
    if (j + 1 >= toks.len) return null;
    const keyword = toks[j];
    var name = toks[j + 1];
    var kind: symbol_id.Kind = undefined;
    if (keyword.is("fn")) {
        kind = .function;
    } else if (isOneOf(keyword, &.{ "struct", "enum", "trait", "union", "type" })) {
        kind = .type;
    } else if (keyword.is("const") or keyword.is("static")) {
        kind = .term;
        if (name.is("mut")) {
            if (j + 2 >= toks.len) return null;
            name = toks[j + 2];
        }
    } else if (keyword.is("mod")) {
        kind = .module;
    } else if (keyword.is("macro_rules") and name.is("!") and j + 2 < toks.len) {
        name = toks[j + 2];
        kind = .macro;
        public = exported;
    } else {
        return null;
    }
    if (!name.isIdent() or name.is("_")) return null;
    return .{ .name = name.text, .kind = kind, .public = public, .line = name.line, .col = name.col };
}

pub fn scan(a: Alloc, toks: []const Tok) Alloc.Error![]const Def {
    var defs: std.ArrayList(Def) = .empty;
    var exported = false;
    for (toks, 0..) |t, i| {
        if (t.depth != 0 or !t.isIdent()) continue;
        if (t.is("macro_export")) exported = true;
        if (!startsStatement(toks, i)) continue;
        if (item(toks, i, exported)) |d| try defs.append(a, d);
        exported = false;
    }
    return defs.items;
}
