//! A whole source lexed at once, and the token listing of a lexer golden: one line per token, `<token>  # <source text>`, the token
//! padded to the widest one, as starlark-rust's `lexer_golden_test` (starlark_syntax/src/lexer_tests.rs) writes it.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const lexer = @import("lexer.zig");
const token = @import("token.zig");

/// Every token of a source, or the first error.
pub const Lexed = union(enum) {
    tokens: []const lexer.Spanned,
    failure: lexer.Failure,
};

/// Lexes all of `src`. Everything allocated lives in `arena`.
pub fn lexAll(arena: Allocator, src: []const u8) Allocator.Error!Lexed {
    var lx = lexer.Lexer.init(arena, src);
    var list: std.ArrayList(lexer.Spanned) = .empty;
    while (true) {
        const t = lx.next() catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Lex => return .{ .failure = lx.failure.? },
        };
        try list.append(arena, t orelse break);
    }
    return .{ .tokens = list.items };
}

/// The listing of `tokens` (lexed from `src`): `<token>` padded with spaces to the width in characters of the widest, two spaces,
/// `# `, the token's source text with each newline written `\n`, then a newline.
pub fn writeListing(arena: Allocator, w: *Writer, src: []const u8, tokens: []const lexer.Spanned) (Allocator.Error || Writer.Error)!void {
    const texts = try arena.alloc([]const u8, tokens.len);
    var width: usize = 0;
    for (tokens, texts) |t, *text| {
        text.* = try std.fmt.allocPrint(arena, "{f}", .{t.token});
        width = @max(width, token.charCount(text.*));
    }
    for (tokens, texts) |t, text| {
        try t.token.format(w);
        try w.splatByteAll(' ', width - token.charCount(text));
        try w.writeAll("  # ");
        for (src[t.begin..t.end]) |c| {
            if (c == '\n') try w.writeAll("\\n") else try w.writeByte(c);
        }
        try w.writeByte('\n');
    }
}

/// `s` without the whitespace at its end (Rust's `trim_end`, for the ASCII whitespace a listing or an error can end with).
pub fn trimEnd(s: []const u8) []const u8 {
    return std.mem.trimRight(u8, s, " \t\n\r\x0b\x0c");
}
