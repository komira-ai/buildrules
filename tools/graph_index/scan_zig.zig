//! Zig definitions: a declaration at the top level of the file (brace depth 0) that starts a statement, that is, follows a `;` or a `}` or is
//! the first token:
//!
//!   [pub] [extern "abi"|extern|export|inline|noinline|threadlocal]... fn NAME       a function
//!   [pub] const|var NAME ... = [packed|extern] struct|enum|union|opaque ...         a type
//!   [pub] const|var NAME ...                                                         a term
//!
//! A definition is public when it starts with `pub`. A name written `@"..."`, the name `_`, and everything inside a body are not found.

const std = @import("std");
const lexer = @import("scan.zig");
const Tok = lexer.Tok;
const Def = lexer.Def;
const Alloc = std.mem.Allocator;
const symbol_id = @import("symbol_id.zig");

pub const style: lexer.Style = .{ .slash_comments = true, .chars = .c_like, .line_strings = true };

fn startsStatement(toks: []const Tok, i: usize) bool {
    if (i == 0) return true;
    return toks[i - 1].is(";") or toks[i - 1].is("}");
}

fn isModifier(t: Tok) bool {
    return t.is("extern") or t.is("export") or t.is("inline") or t.is("noinline") or t.is("threadlocal");
}

/// Whether the value after the first `=` at or after `from` is a container: `struct`, `enum`, `union` or `opaque`, with `packed` or
/// `extern` before it.
fn declaresType(toks: []const Tok, from: usize) bool {
    var k = from;
    while (k < toks.len) : (k += 1) {
        const t = toks[k];
        if (t.depth != 0) continue;
        if (t.is(";")) return false;
        if (!t.is("=")) continue;
        k += 1;
        while (k < toks.len and (toks[k].is("packed") or toks[k].is("extern"))) k += 1;
        return k < toks.len and (toks[k].is("struct") or toks[k].is("enum") or toks[k].is("union") or toks[k].is("opaque"));
    }
    return false;
}

fn declaration(toks: []const Tok, start: usize) ?Def {
    var j = start;
    const public = toks[j].is("pub");
    if (public) j += 1;
    while (j < toks.len and isModifier(toks[j])) {
        j += if (toks[j].is("extern") and j + 1 < toks.len and toks[j + 1].kind == .string) 2 else 1;
    }
    if (j + 1 >= toks.len) return null;
    const keyword = toks[j];
    const name = toks[j + 1];
    if (!name.isIdent() or name.is("_")) return null;
    var kind: symbol_id.Kind = undefined;
    if (keyword.is("fn")) {
        kind = .function;
    } else if (keyword.is("const") or keyword.is("var")) {
        kind = if (declaresType(toks, j + 2)) .type else .term;
    } else {
        return null;
    }
    return .{ .name = name.text, .kind = kind, .public = public, .line = name.line, .col = name.col };
}

pub fn scan(a: Alloc, toks: []const Tok) Alloc.Error![]const Def {
    var defs: std.ArrayList(Def) = .empty;
    for (toks, 0..) |t, i| {
        if (t.depth != 0 or !t.isIdent() or !startsStatement(toks, i)) continue;
        if (declaration(toks, i)) |d| try defs.append(a, d);
    }
    return defs.items;
}
