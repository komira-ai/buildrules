//! What the tests of each tokenizer compare: a block with its spans marked in it, `«kind:text»`, written by hand for each case. The
//! marked text holds every byte of the block, so a span that starts or ends one byte off, or is missing, or is one too many, differs.

const std = @import("std");
const scan = @import("scan.zig");
const t = std.testing;

/// `src` with each span of `spans` as `«kind:text»`.
pub fn render(alloc: std.mem.Allocator, src: []const u8, spans: []const scan.Span) ![]u8 {
    var out = std.ArrayList(u8).empty;
    var at: usize = 0;
    for (spans) |sp| {
        try out.appendSlice(alloc, src[at..sp.start]);
        try out.print(alloc, "«{s}:{s}»", .{ @tagName(sp.kind), src[sp.start..sp.end] });
        at = sp.end;
    }
    try out.appendSlice(alloc, src[at..]);
    return out.toOwnedSlice(alloc);
}

/// `tokenize` finds in `src` the spans `want` marks, and they are in order, none empty, inside the block.
pub fn expect(tokenize: scan.Tokenizer, src: []const u8, want: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const spans = try scan.collect(a, src, tokenize);
    try ordered(src, spans);
    t.expectEqualStrings(want, try render(a, src, spans)) catch |e| {
        std.debug.print("block: {s}\n", .{src});
        return e;
    };
}

/// Each span is after the one before it, not empty, and inside `src`.
pub fn ordered(src: []const u8, spans: []const scan.Span) !void {
    var at: usize = 0;
    for (spans) |sp| {
        try t.expect(sp.start >= at);
        try t.expect(sp.end > sp.start);
        try t.expect(sp.end <= src.len);
        at = sp.end;
    }
}

test "render marks each span and keeps the bytes between" {
    const a = t.allocator;
    const got = try render(a, "fn a() 1", &.{
        .{ .start = 0, .end = 2, .kind = .keyword },
        .{ .start = 7, .end = 8, .kind = .number },
    });
    defer a.free(got);
    try t.expectEqualStrings("«keyword:fn» a() «number:1»", got);
}
