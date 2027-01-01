//! The `.buckconfig` reader (buckconfig.zig): sections, keys, comments, continued lines, includes, and the lines it refuses.
const std = @import("std");
const bc = @import("buckconfig.zig");
const kit = @import("kit_test.zig");
const t = std.testing;

fn parsed(a: std.mem.Allocator, src: []const u8) !bc.Config {
    return switch (try kit.sweep(a, bc.parse, .{src})) {
        .config => |c| c,
        .fault => |f| {
            std.debug.print("line {d}: {s}\n", .{ f.line, f.message });
            return error.TestUnexpectedResult;
        },
    };
}

test "buckconfig: sections and keys with their lines; comments, blank lines, indentation and carriage returns are dropped" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const c = try parsed(ar.allocator(), "# a comment\n; another\n\n[cells]\n  root = .   \n\tprelude=prelude\n  # indented comment\n[ parser ]\n  spec = a b\r\n[empty]");
    try t.expectEqual(@as(usize, 3), c.sections.len);
    try t.expectEqualStrings("cells", c.sections[0].name);
    try t.expectEqual(@as(u32, 4), c.sections[0].line);
    try t.expectEqualStrings(".", c.get("cells", "root").?.value);
    try t.expectEqual(@as(u32, 5), c.get("cells", "root").?.line);
    try t.expectEqualStrings("prelude", c.get("cells", "prelude").?.value);
    try t.expectEqualStrings("a b", c.get("parser", "spec").?.value);
    try t.expectEqual(@as(usize, 0), c.section("empty").?.keys.len);
    try t.expect(c.get("cells", "none") == null);
    try t.expect(c.get("nope", "x") == null);
}

test "buckconfig: a section opened twice is one; a key set twice keeps its first place and its last value and line (defect: the first value wins, unlike Buck2)" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const c = try parsed(ar.allocator(), "[a]\nx = 1\ny = 2\n[b]\nz = 3\n[a]\nx = 4\n");
    try t.expectEqual(@as(usize, 2), c.sections.len);
    const s = c.section("a").?;
    try t.expectEqual(@as(usize, 2), s.keys.len);
    try t.expectEqualStrings("x", s.keys[0].name);
    try t.expectEqualStrings("4", s.keys[0].value);
    try t.expectEqual(@as(u32, 7), s.keys[0].line);
}

test "buckconfig: a value ending in a backslash goes on on the next lines, each less its leading blanks; the key keeps the line it starts on" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const c = try parsed(ar.allocator(), "[p]\nspec = a \\\n    b \\\n  c  \nafter = 1\nlast = x \\");
    try t.expectEqualStrings("a b c", c.get("p", "spec").?.value);
    try t.expectEqual(@as(u32, 2), c.get("p", "spec").?.line);
    try t.expectEqualStrings("1", c.get("p", "after").?.value);
    try t.expectEqual(@as(u32, 5), c.get("p", "after").?.line);
    // A backslash on the last line of the file continues onto nothing.
    try t.expectEqualStrings("x ", c.get("p", "last").?.value);
}

test "buckconfig: <file:PATH> and <?file:PATH> are kept as includes with their lines, not read" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const c = try parsed(ar.allocator(), "<file:a/b.config>\n[x]\n<?file:.buckconfig.local>\n");
    try t.expectEqual(@as(usize, 2), c.includes.len);
    try t.expectEqualStrings("a/b.config", c.includes[0].path);
    try t.expectEqual(@as(u32, 1), c.includes[0].line);
    try t.expectEqualStrings(".buckconfig.local", c.includes[1].path);
    try t.expectEqual(@as(u32, 3), c.includes[1].line);
}

fn expectFault(src: []const u8, line: u32, message: []const u8) !void {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    switch (try kit.sweep(ar.allocator(), bc.parse, .{src})) {
        .config => return error.TestUnexpectedResult,
        .fault => |f| {
            try t.expectEqual(line, f.line);
            try t.expectEqualStrings(message, f.message);
        },
    }
}

test "buckconfig: a header with no `]` or no name, a key before any section, a key with no name, a bad include and a line of no form are refused with their lines (defect: read as some other key)" {
    try expectFault("[cells\n", 1, "a section header has no closing `]`");
    try expectFault("\n[ ]\n", 2, "a section header names no section");
    try expectFault("x = 1\n", 1, "`x` is set before any section");
    try expectFault("[a]\n = 1\n", 2, "a line sets a value with no key");
    try expectFault("[a]\n<file:x\n", 2, "`<file:x` is not an include: an include is <file:PATH> or <?file:PATH>");
    try expectFault("[a]\n<include x>\n", 2, "`<include x>` is not an include: an include is <file:PATH> or <?file:PATH>");
    try expectFault("[a]\n<file:>\n", 2, "`<file:>` is not an include: an include is <file:PATH> or <?file:PATH>");
    try expectFault("[a]\nx = 1\njust words\n", 3, "`just words` is not a section header, a comment, an include or `key = value`");
}

test "buckconfig: split drops the blanks around each part and the empty parts" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const parts = try bc.split(ar.allocator(), " a, b ,,c ,", ",");
    try t.expectEqual(@as(usize, 3), parts.len);
    try t.expectEqualStrings("a", parts[0]);
    try t.expectEqualStrings("b", parts[1]);
    try t.expectEqualStrings("c", parts[2]);
    try t.expectEqual(@as(usize, 0), (try bc.split(ar.allocator(), " , ", ",")).len);
}
