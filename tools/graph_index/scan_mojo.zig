//! Mojo definitions: a declaration that starts in column 0 (a name inside a struct or a function is indented, so it is not found):
//!
//!   fn|def NAME                                a function
//!   struct|trait NAME                          a type
//!   alias|comptime NAME =|:|[ ...              a term (what follows the name tells a declaration from `comptime if`, `comptime for`, ...)
//!
//! A definition is public when its name does not start with `_`.

const std = @import("std");
const lexer = @import("scan.zig");
const symbol_id = @import("symbol_id.zig");
const Tok = lexer.Tok;
const Def = lexer.Def;
const Alloc = std.mem.Allocator;

pub const style: lexer.Style = .{ .hash_comments = true, .python_strings = true };

fn kindOf(toks: []const Tok, i: usize) ?symbol_id.Kind {
    const t = toks[i];
    if (t.is("fn") or t.is("def")) return .function;
    if (t.is("struct") or t.is("trait")) return .type;
    if (t.is("alias") or t.is("comptime")) {
        if (i + 2 < toks.len and (toks[i + 2].is("=") or toks[i + 2].is(":") or toks[i + 2].is("["))) return .term;
    }
    return null;
}

pub fn scan(a: Alloc, toks: []const Tok) Alloc.Error![]const Def {
    var defs: std.ArrayList(Def) = .empty;
    for (toks, 0..) |t, i| {
        if (t.col != 0 or !t.isIdent() or i + 1 >= toks.len) continue;
        const name = toks[i + 1];
        if (!name.isIdent() or name.line != t.line) continue;
        const kind = kindOf(toks, i) orelse continue;
        try defs.append(a, .{ .name = name.text, .kind = kind, .public = name.text[0] != '_', .line = name.line, .col = name.col });
    }
    return defs.items;
}
