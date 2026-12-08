//! text.zig: a front matter value written plain only when it reads back as itself, and quoted with its escapes for each rule that makes it
//! not, or refused for a control character no escape writes; every value it writes read back as itself by `skillbundle validate`'s reader
//! (frontmatter.zig); a path as a link destination, each byte outside the kept set as `%XX`; the text of a link with `\`, `[` and `]`
//! escaped; the title of a page and the first sentence of its first paragraph, each boundary of what is a paragraph and where a sentence
//! ends; and every allocation failing, each growth of a list included at every length up to some hundreds of bytes.

const std = @import("std");
const text = @import("text.zig");
const frontmatter = @import("frontmatter.zig");
const kit = @import("kit_test.zig");
const t = std.testing;
const Allocator = std.mem.Allocator;

fn expectScalar(want: []const u8, s: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    try t.expectEqualStrings(want, (try text.scalar(arena.allocator(), s)).?);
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
    try expectScalar("\"a\\tb\"", "a\tb");
    try expectScalar("\"a\\nb\"", "a\nb");
    try expectScalar("\"a: \\\"q\\\" \\\\ z\"", "a: \"q\" \\ z");
}

test "each word a YAML reader takes as a boolean or null is quoted, in any case" {
    for ([_][]const u8{ "true", "False", "YES", "no", "On", "off", "y", "N", "null", "~" }) |w| {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        const got = (try text.scalar(arena.allocator(), w)).?;
        try t.expectEqual(w.len + 2, got.len);
        try t.expectEqual(@as(u8, '"'), got[0]);
        try t.expectEqualStrings(w, got[1 .. got.len - 1]);
    }
}

test "a control character other than a tab and a newline has no escape a front matter reads, and is no value" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_][]const u8{ "a\x00b", "a\rb", "a\x1bb", "a\x7fb", "\x01", "key: \x1f" }) |s| {
        errdefer std.debug.print("value: {any}\n", .{s});
        try t.expect((try text.scalar(a, s)) == null);
    }
}

/// What `skillbundle validate` reads back from `written`, the value of a line `key: <written>`.
fn readBack(a: Allocator, written: []const u8) ![]const u8 {
    return switch (try frontmatter.scalar(a, try std.mem.concat(a, u8, &.{ " ", written }))) {
        .ok => |v| v,
        .bad => |why| {
            std.debug.print("{s}: {s}\n", .{ written, why });
            return error.TestUnexpectedResult;
        },
    };
}

test "every value written, plain or quoted, is read back as itself by validate's front matter reader" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var values: std.ArrayList([]const u8) = .empty;
    try values.appendSlice(a, &.{
        "tierstore", "Apache-2.0", "MIT OR Apache-2.0", "https://github.com/example/tierstore", "a:b and c#d", "\xc3\xa9t\xc3\xa9", "nothing",
        "", "1 node", "-x", "[x]", " x", "x ", "x:", "key: value", "x #y", "a\tb", "a\nb", "a: \"q\" \\ z", "1.0", "1.0.0", "0x1f",
        ".inf", "+1", "-", "?", ":", "1:20", "'q'", "\"q\"", "x\\", "Use it. Then: run it  # twice", "\t", "\n",
        "true", "False", "YES", "no", "On", "off", "y", "N", "null", "~", "Null", "TRUE",
    });
    // Each printable ASCII byte alone, first, last, after a space and after `: `.
    var c: u8 = 0x20;
    while (c < 0x7f) : (c += 1) {
        const one = [_]u8{c};
        for ([_][]const []const u8{ &.{&one}, &.{ &one, "x" }, &.{ "x", &one }, &.{ "x ", &one }, &.{ "x: ", &one } }) |parts| {
            try values.append(a, try std.mem.concat(a, u8, parts));
        }
    }
    for (values.items) |v| {
        errdefer std.debug.print("value: {any}\n", .{v});
        try t.expectEqualStrings(v, try readBack(a, (try text.scalar(a, v)).?));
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

test "the first sentence writes each inline link and image as its text, so no link reaches SKILL.md; code spans and escapes are kept" {
    try expectSentence("Pick a shape; see the keys.", "# T\n\nPick a shape; see [the keys](configuration.md). More.\n");
    // A `.` in a destination ends nothing; an image is its alt text; a link in a link's text goes too; nested parentheses close the destination.
    try expectSentence("Read the guide and logo now.", "# T\n\nRead [the guide](../docs/a.b.md) and ![logo](x.svg) now.\n");
    try expectSentence("See shape here.", "# T\n\nSee [![shape](s.png)](big.png) here.\n");
    try expectSentence("Call f now.", "# T\n\nCall [f](https://example.org/f_(x)) now.\n");
    // Not links: a code span, an escaped `[`, brackets with no `(` after, a `[` or `(` never closed, a bare `!`.
    try expectSentence("Write `[a](b)` here.", "# T\n\nWrite `[a](b)` here.\n");
    // A run of backticks no run closes is no code span: the link after it is a link.
    try expectSentence("Ticks `` open a end.", "# T\n\nTicks `` open [a](b) end.\n");
    try expectSentence("Keep \\[a](b) and [c] [d]e.", "# T\n\nKeep \\[a](b) and [c] [d]e.\n");
    try expectSentence("Open [a and ok.", "# T\n\nOpen [a and ok.\n");
    try expectSentence("Open [a](b and ok.", "# T\n\nOpen [a](b and ok.\n");
    try expectSentence("Wow!", "# T\n\nWow! Then.\n");
    try expectSentence("A ![x] b.", "# T\n\nA ![x] b.\n");
    // An escaped `]` or `)` closes nothing; the escape stays in the text.
    try expectSentence("Escaped a\\] is a.", "# T\n\nEscaped [a\\]](b\\)) is [a](c).\n");
    try expectSentence("End [x]", "# T\n\nEnd [x]\n");
    try expectSentence("Bang!", "# T\n\nBang!\n");
}

fn allocating(alloc: Allocator) !void {
    var arena = std.heap.ArenaAllocator.init(alloc);
    defer arena.deinit();
    const a = arena.allocator();
    _ = try text.scalar(a, "a: \"q\"\t");
    _ = try text.encodePath(a, "a b");
    _ = try text.linkText(a, "[x]");
    _ = try text.firstSentence(a, "# T\n\nOne\ntwo. Three.\n");
    _ = try text.firstSentence(a, "# T\n\nA [b [x](y)](c) `d` \\e ![f](g).\n");
}

test "every allocation that fails is returned as OutOfMemory" {
    try t.checkAllAllocationFailures(t.allocator, allocating, .{});
}

/// `pre`, then `s` `k` times, then `post`.
fn repeated(a: Allocator, pre: []const u8, s: []const u8, k: usize, post: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(a, pre);
    for (0..k) |_| try out.appendSlice(a, s);
    try out.appendSlice(a, post);
    return out.items;
}

test "every growth of a list fails as OutOfMemory, whichever append it falls on, at every length up to some hundreds of bytes" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // A list grows when an append passes its capacity; as the input grows a unit at a time, and its start moves a byte at a time, that
    // append is each kind in turn: a plain byte, an escape, the closing quote, a `%XX`, an escaping backslash, a space or a line of a
    // paragraph, an escaped byte, a code span, the text of a link.
    for (0..300) |k| {
        try kit.everyGrowthFails(text.scalar, .{try repeated(a, "a: ", "b", k, "")});
        try kit.everyGrowthFails(text.scalar, .{try repeated(a, "a: ", "\"", k, "")});
        try kit.everyGrowthFails(text.encodePath, .{try repeated(a, "", " ", k, "")});
        try kit.everyGrowthFails(text.linkText, .{try repeated(a, "", "[", k, "")});
        try kit.everyGrowthFails(text.firstSentence, .{try repeated(a, "# T\n\n", "ab\n", k, ".\n")});
        try kit.everyGrowthFails(text.firstSentence, .{try repeated(a, "# T\n\n", "abc\n", k, ".\n")});
    }
    for (0..12) |shift| {
        const start = try repeated(a, "# T\n\n", "a", shift + 1, "");
        for (0..40) |k| try kit.everyGrowthFails(text.firstSentence, .{try repeated(a, start, " \\x `c` [t](d)", k, ".\n")});
    }
}
