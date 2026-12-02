//! The chunker (script.zig, `split`): where a script's chunks start and end, and what each holds.

const std = @import("std");
const t = std.testing;
const script = @import("script.zig");
const text = @import("text.zig");

fn chunksOf(a: std.mem.Allocator, bytes: []const u8, drops: []const []const u8) ![]script.Chunk {
    var d = text.Diag{};
    return script.split(a, "t.star", bytes, drops, &d);
}

fn expectChunk(c: script.Chunk, index: usize, start: usize, code: []const u8) !void {
    try t.expectEqual(index, c.index);
    try t.expectEqual(start, c.start);
    try t.expectEqualStrings(code, c.code);
}

test "chunker: only a line that is exactly --- ends a chunk; --- in a string literal, in a comment or with other text on its line is code" {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    // Line 6 is `---` and a space.
    const src = "x = \"---\"\n# --- not a separator\n---\ny = 1 # ---\n ---\n--- \n---\nz = '''\n---'''\n";
    const cs = try chunksOf(arena.allocator(), src, &.{});
    try t.expectEqual(@as(usize, 3), cs.len);
    try expectChunk(cs[0], 1, 1, "x = \"---\"\n# --- not a separator\n");
    try expectChunk(cs[1], 2, 4, "y = 1 # ---\n ---\n--- \n");
    try expectChunk(cs[2], 3, 8, "z = '''\n---'''\n");
    for (cs) |c| try t.expect(c.expect == null and c.tolerated == null);
}

test "chunker: lines are Rust's str::lines: a CRLF line loses its carriage return, the last line needs no newline and keeps a bare one" {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const cs = try chunksOf(arena.allocator(), "a = 1\r\n---\r\nb = 2\r", &.{});
    try t.expectEqual(@as(usize, 2), cs.len);
    try expectChunk(cs[0], 1, 1, "a = 1\n");
    try expectChunk(cs[1], 2, 3, "b = 2\r\n");
}

test "chunker: an empty script is one empty chunk, and a --- on the last line leaves an empty last chunk, as upstream's split of the lines does" {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const empty = try chunksOf(a, "", &.{});
    try t.expectEqual(@as(usize, 1), empty.len);
    try expectChunk(empty[0], 1, 1, "");
    const trailing = try chunksOf(a, "a\n---\n", &.{});
    try t.expectEqual(@as(usize, 2), trailing.len);
    try expectChunk(trailing[1], 2, 3, "");
    const blank = try chunksOf(a, "\n\n---\n\n", &.{});
    try expectChunk(blank[0], 1, 1, "\n\n");
    try expectChunk(blank[1], 2, 4, "\n");
}

test "chunker: a dropped line is gone before the split, and line numbers stay the script's own; a dropped --- line does not split" {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const cs = try chunksOf(arena.allocator(), "keep\ndrop me\n---\nkept too\n--- drop\n", &.{"drop"});
    try t.expectEqual(@as(usize, 2), cs.len);
    try expectChunk(cs[0], 1, 1, "keep\n");
    try expectChunk(cs[1], 2, 4, "kept too\n");
}

test "chunker: the pinned scripts split into the chunks upstream's harness runs (75 in all)" {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const kit = @import("testkit.zig");
    const want = [_]struct { []const u8, usize }{
        .{ "assign.star", 42 }, .{ "bool.star", 1 }, .{ "builtin.star", 5 }, .{ "control.star", 1 }, .{ "dict.star", 4 },
        .{ "float.star", 1 },   .{ "function.star", 10 }, .{ "misc.star", 9 }, .{ "set.star", 1 }, .{ "tuple.star", 1 },
    };
    var total: usize = 0;
    for (want) |w| {
        const path = try kit.staged(a, try std.fmt.allocPrint(a, "data/eval_go/{s}", .{w[0]}));
        const bytes = try std.fs.cwd().readFileAlloc(a, path, 1 << 20);
        const cs = try chunksOf(a, bytes, &.{});
        try t.expectEqual(w[1], cs.len);
        total += cs.len;
    }
    try t.expectEqual(@as(usize, 75), total);
}
