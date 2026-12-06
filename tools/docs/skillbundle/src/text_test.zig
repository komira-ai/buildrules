//! text.zig: a front matter value written plain only when it reads back as itself, and quoted with its escapes for each rule that makes it
//! not; a path as a link destination, each byte outside the kept set as `%XX`; the text of a link with `\`, `[` and `]` escaped; the title of
//! a page and the first sentence of its first paragraph, each boundary of what is a paragraph and where a sentence ends; and every
//! allocation failing.

const std = @import("std");
const text = @import("text.zig");
const t = std.testing;
const Allocator = std.mem.Allocator;

fn expectScalar(want: []const u8, s: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    try t.expectEqualStrings(want, try text.scalar(arena.allocator(), s));
}

test "a value that reads back as itself is written plain" {
    try expectScalar("tierstore", "tierstore");
    try expectScalar("Apache-2.0", "Apache-2.0");
    try expectScalar("MIT OR Apache-2.0", "MIT OR Apache-2.0");
    try expectScalar("https://github.com/example/tierstore", "https://github.com/example/tierstore");
    try expectScalar("Configure tierstore. Use when the user needs a tierstore.toml.", "Configure tierstore. Use when the user needs a tierstore.toml.");
    try expectScalar("a:b and c#d", "a:b and c#d");
    try expectScalar("\xc3\xa9t\xc3\xa9", "\xc3\xa9t\xc3\xa9"); // a first byte past ASCII
    try expectScalar("nothing", "nothing"); // starts with a special word, is not one
}

test "a value plain would read otherwise is double-quoted" {
    try expectScalar("\"\"", "");
    try expectScalar("\"1 node\"", "1 node");
    try expectScalar("\"-x\"", "-x");
    try expectScalar("\"[x]\"", "[x]");
    try expectScalar("\" x\"", " x");
    try expectScalar("\"x \"", "x ");
    try expectScalar("\"x:\"", "x:");
    try expectScalar("\"key: value\"", "key: value");
    try expectScalar("\"x #y\"", "x #y");
    try expectScalar("\"a\\x09b\"", "a\tb");
    try expectScalar("\"a\\x7Fb\"", "a\x7fb");
    try expectScalar("\"a: \\\"q\\\" \\\\ z\"", "a: \"q\" \\ z");
}

test "each word a YAML reader takes as a boolean or null is quoted, in any case" {
    for ([_][]const u8{ "true", "False", "YES", "no", "On", "off", "y", "N", "null", "~" }) |w| {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        const got = try text.scalar(arena.allocator(), w);
        try t.expectEqual(w.len + 2, got.len);
        try t.expectEqual(@as(u8, '"'), got[0]);
        try t.expectEqualStrings(w, got[1 .. got.len - 1]);
    }
}

test "a path keeps letters, digits and -._~/ and writes each other byte as %XX" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings("references/api/Svc_1/Get-x.~md", try text.encodePath(a, "references/api/Svc_1/Get-x.~md"));
    try t.expectEqualStrings("examples/my%20file%28v2%29%23.toml", try text.encodePath(a, "examples/my file(v2)#.toml"));
    try t.expectEqualStrings("%C3%A9%25", try text.encodePath(a, "\xc3\xa9%"));
    try t.expectEqualStrings("", try text.encodePath(a, ""));
}

test "the text of a link escapes backslash and brackets" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    try t.expectEqualStrings("a \\[b\\] \\\\ c", try text.linkText(arena.allocator(), "a [b] \\ c"));
    try t.expectEqualStrings("Configuring tierstore", try text.linkText(arena.allocator(), "Configuring tierstore"));
}

test "the title is the H1 of the first line, its closing marks taken off; else none" {
    try t.expectEqualStrings("Configuring tierstore", text.title("# Configuring tierstore\n\nText.\n").?);
    try t.expectEqualStrings("Configuration", text.title("# Configuration ##\r\n").?);
    try t.expectEqualStrings("Only", text.title("# Only").?);
    // A run of `#` that ends a word is part of the title.
    try t.expectEqualStrings("C#", text.title("# C#\n").?);
    try t.expectEqualStrings("C# ##x", text.title("# C# ##x\n").?);
    try t.expect(text.title("Text\n# Late\n") == null);
    try t.expect(text.title("## Two\n") == null);
    try t.expect(text.title("#\n") == null);
    try t.expect(text.title("# #\n") == null);
    try t.expect(text.title("") == null);
}

fn expectSentence(want: ?[]const u8, page: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const got = try text.firstSentence(arena.allocator(), page);
    if (want) |w| {
        try t.expectEqualStrings(w, got orelse return error.NoSentence);
    } else {
        try t.expect(got == null);
    }
}

test "the first sentence ends at the first stop that ends the paragraph or comes before a space" {
    try expectSentence("Pick one of four shapes for a node.", "# Configuring\n\nPick one of four shapes for a node. Each shape is one file.\n");
    try expectSentence("Every key of tierstore.toml, its type and its default.", "# Configuration\n\nEvery key of tierstore.toml, its type and its default.\n");
    try expectSentence("Is it up?", "# Q\n\nIs it up? Ask it.\n");
    try expectSentence("Run it!", "# R\n\nRun it!");
    try expectSentence("One line and the next.", "# T\n\n\n  One line\nand the next.  More.\n\nA later paragraph.\n");
    try expectSentence("No stop at all", "# T\n\nNo stop at all\n\n");
    try expectSentence("Windows lines.", "# T\r\n\r\nWindows lines.\r\nMore.\r\n");
}

test "no sentence: no H1, nothing after it, or a first block that is no paragraph" {
    try expectSentence(null, "Text first.\n");
    try expectSentence(null, "# T\n");
    try expectSentence(null, "# T\n\n\n");
    for ([_][]const u8{ "## Sub", "```text", "~~~", "| a | b |", "> quoted.", "- item.", "* item.", "+ item.", "<details>", "1. first.", "    code.", "\tcode." }) |block| {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        const page = try std.mem.concat(arena.allocator(), u8, &.{ "# T\n\n", block, "\n" });
        try expectSentence(null, page);
    }
}

fn allocating(alloc: Allocator) !void {
    var arena = std.heap.ArenaAllocator.init(alloc);
    defer arena.deinit();
    const a = arena.allocator();
    _ = try text.scalar(a, "a: \"q\"\t");
    _ = try text.encodePath(a, "a b");
    _ = try text.linkText(a, "[x]");
    _ = try text.firstSentence(a, "# T\n\nOne\ntwo. Three.\n");
}

test "every allocation that fails is returned as OutOfMemory" {
    try t.checkAllAllocationFailures(t.allocator, allocating, .{});
}
