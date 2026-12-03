//! C and C++ definitions: the statements at the top level of the file (brace depth 0; the braces of `extern "C" {` do not count) and the
//! `#define` lines. A statement ends at a `;`, and at the `}` of a function body (a `{` that follows `)`) or of a `namespace`.
//!
//!   #define NAME                                         a macro
//!   typedef ... NAME;                                    a type (the name of a function type or a function pointer too)
//!   struct|union|enum|class [class|struct] NAME {|;|:    a type
//!   ... NAME ( ...                                       a function: a declaration or a definition with something before the name, the
//!                                                        first `(` of the statement before any `=`, and a name that is not a type keyword
//!
//! Variables are not found. In a header (`.h .hh .hpp .hxx`) a definition is public unless its statement says `static`; a `#define` is
//! always public in a header. Nothing in a source file is public.

const std = @import("std");
const lexer = @import("scan.zig");
const symbol_id = @import("symbol_id.zig");
const Tok = lexer.Tok;
const Def = lexer.Def;
const Alloc = std.mem.Allocator;

pub const style: lexer.Style = .{ .slash_comments = true, .chars = .c_like, .directives = true, .transparent_extern = true };

/// Words that stand before a `(` that is not the name of a function.
const not_names = [_][]const u8{
    "int",      "char",      "void",        "long",           "short",   "unsigned", "signed",    "float",   "double",
    "const",    "volatile",  "struct",      "enum",           "union",   "sizeof",   "if",        "while",   "for",
    "switch",   "return",    "typeof",      "__typeof__",     "alignas", "_Alignas", "decltype",  "__attribute__",
    "__declspec", "_Static_assert", "static_assert", "asm", "__asm__", "noexcept", "_Bool",
};

fn isNotName(t: Tok) bool {
    for (not_names) |w| {
        if (t.is(w)) return true;
    }
    return false;
}

fn mentions(stmt: []const Tok, word: []const u8) bool {
    for (stmt) |t| {
        if (t.is(word)) return true;
    }
    return false;
}

/// The name a `typedef` statement declares: `(*NAME)` of a function pointer, the word before the first `(` of a function type, else the last
/// identifier.
fn typedefName(stmt: []const Tok) ?Tok {
    for (stmt, 0..) |t, p| {
        if (!t.is("(")) continue;
        if (p + 2 < stmt.len and stmt[p + 1].is("*") and stmt[p + 2].isIdent()) return stmt[p + 2];
        if (p >= 2 and stmt[p - 1].isIdent()) return stmt[p - 1];
        return null;
    }
    var k = stmt.len;
    while (k > 1) {
        k -= 1;
        if (stmt[k].isIdent()) return stmt[k];
    }
    return null;
}

fn def(name: Tok, kind: symbol_id.Kind, public: bool) Def {
    return .{ .name = name.text, .kind = kind, .public = public, .line = name.line, .col = name.col };
}

/// The definition a statement makes, if it makes one.
fn classify(stmt: []const Tok, header: bool) ?Def {
    if (stmt.len == 0) return null;
    const public = header and !mentions(stmt, "static");
    if (stmt[0].is("typedef")) {
        const name = typedefName(stmt) orelse return null;
        return def(name, .type, public);
    }
    var first: usize = 0;
    while (first < stmt.len and stmt[first].isAny(&.{ "static", "extern", "inline" })) first += 1;
    if (first < stmt.len and stmt[first].isAny(&.{ "struct", "union", "enum", "class" })) {
        var j = first + 1;
        if (j < stmt.len and stmt[j].isAny(&.{ "class", "struct" })) j += 1;
        if (j + 1 < stmt.len and stmt[j].isIdent() and stmt[j + 1].isAny(&.{ "{", ";", ":" })) return def(stmt[j], .type, public);
    }
    for (stmt, 0..) |t, p| {
        if (t.is("=")) return null;
        if (!t.is("(")) continue;
        if (p < 2 or !stmt[p - 1].isIdent() or isNotName(stmt[p - 1])) return null;
        return def(stmt[p - 1], .function, public);
    }
    return null;
}

/// Adds the definition that the statement `stmt` makes, if it makes one.
fn flush(a: Alloc, defs: *std.ArrayList(Def), stmt: []const Tok, header: bool) Alloc.Error!void {
    if (classify(stmt, header)) |d| try defs.append(a, d);
}

pub fn scan(a: Alloc, toks: []const Tok, header: bool) Alloc.Error![]const Def {
    var defs: std.ArrayList(Def) = .empty;
    var stmt: std.ArrayList(Tok) = .empty;
    // The statement ends at the `}` that closes its first body.
    var ends_at_close = false;
    for (toks) |t| {
        if (t.depth != 0) continue;
        if (t.kind == .define) {
            try defs.append(a, def(t, .macro, header));
            continue;
        }
        // `extern "C"` is a linkage, whether it has braces (the lexer dropped them) or not: the declaration after it is the statement.
        if (t.kind == .string and stmt.items.len == 1 and stmt.items[0].is("extern")) {
            stmt.clearRetainingCapacity();
            continue;
        }
        if (t.is("{") and stmt.items.len > 0) {
            const last = stmt.items[stmt.items.len - 1];
            ends_at_close = last.is(")") or stmt.items[0].is("namespace");
        }
        try stmt.append(a, t);
        const ends = t.is(";") or (ends_at_close and t.is("}"));
        if (!ends) continue;
        try flush(a, &defs, stmt.items, header);
        stmt.clearRetainingCapacity();
        ends_at_close = false;
    }
    try flush(a, &defs, stmt.items, header);
    return defs.items;
}
