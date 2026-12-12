//! llms.zig: llms.txt and llms-full.txt from their input, byte for byte, and the note of a page; every allocation failing.

const std = @import("std");
const llms = @import("llms.zig");
const t = std.testing;

const start = [_]llms.Item{
    .{ .title = "Start", .path = "/index.md", .note = "The home page.", .text = "# Start\n\nThe home page.\n" },
    .{ .title = "A [b] \\ c", .path = "/docs/a b.md", .note = "  Two\n\tlines,  collapsed. ", .text = "# A [b] \\ c\n" },
};
const guide = [_]llms.Item{.{ .title = "Guide", .path = "/docs/guide.md", .note = "", .text = "# Guide" }};

/// Two sections, a reference page, a skill and two optional pages (of two optional sections of docs.toml, merged by dist.zig).
const input: llms.Input = .{
    .name = "demo",
    .summary = "A demo\ntool.",
    .domain = "docs.example.org",
    .sections = &.{ .{ .name = "Start", .items = &start }, .{ .name = "Guide", .items = &guide } },
    .reference = &.{.{ .title = "demo command reference", .path = "/reference/cli.md", .note = "Every command.", .text = "# demo command reference\n" }},
    .skills = &.{.{ .title = "demo", .path = "/skills/demo/SKILL.md", .note = "Use when configuring demo.", .text = "---\nname: demo\n---\n" }},
    .optional = &.{
        .{ .title = "Tree", .path = "/docs/tree.md", .note = "The tree.", .text = "# Tree\n" },
        .{ .title = "Old", .path = "/docs/old.md", .note = "Old notes.", .text = "# Old\n" },
    },
};

test "llms.txt: the H1, the blockquote, the Base URL, then each section, Reference, Skills and one Optional" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    try t.expectEqualStrings(
        \\# demo
        \\
        \\> A demo tool.
        \\
        \\Base URL: https://docs.example.org/
        \\
        \\## Start
        \\
        \\- [Start](https://docs.example.org/index.md): The home page.
        \\- [A \[b\] \\ c](https://docs.example.org/docs/a%20b.md): Two lines, collapsed.
        \\
        \\## Guide
        \\
        \\- [Guide](https://docs.example.org/docs/guide.md)
        \\
        \\## Reference
        \\
        \\- [demo command reference](https://docs.example.org/reference/cli.md): Every command.
        \\
        \\## Skills
        \\
        \\- [demo](https://docs.example.org/skills/demo/SKILL.md): Use when configuring demo.
        \\
        \\## Optional
        \\
        \\- [Tree](https://docs.example.org/docs/tree.md): The tree.
        \\- [Old](https://docs.example.org/docs/old.md): Old notes.
        \\
    , try llms.index(arena.allocator(), input));
}

test "optional_sections_merge" {
    // The pages of every optional section are under one `## Optional`, after Reference and Skills, which are left out with no page.
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var in = input;
    in.reference = &.{};
    in.skills = &.{};
    in.sections = in.sections[0..1];
    const got = try llms.index(arena.allocator(), in);
    try t.expectEqual(@as(usize, 1), std.mem.count(u8, got, "## Optional"));
    try t.expect(std.mem.indexOf(u8, got, "## Reference") == null);
    try t.expect(std.mem.indexOf(u8, got, "## Skills") == null);
    try t.expect(std.mem.endsWith(u8, got, "\n\n## Optional\n\n- [Tree](https://docs.example.org/docs/tree.md): The tree.\n" ++
        "- [Old](https://docs.example.org/docs/old.md): Old notes.\n"));
    // With no optional page there is no `## Optional`.
    in.optional = &.{};
    try t.expect(std.mem.endsWith(u8, try llms.index(arena.allocator(), in), "c](https://docs.example.org/docs/a%20b.md): Two lines, collapsed.\n"));
}

test "llms-full.txt: the H1 and blockquote, then each page of llms.txt in order, apart by ---, each after its URL, and no skill" {
    // `input` lists the skill demo, which llms.txt holds (above) and llms-full.txt does not: its SKILL.md starts with front matter,
    // which llms-lint refuses after a page marker.
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var in = input;
    in.sections = &.{.{ .name = "Start", .items = &start }};
    in.reference = &.{};
    in.optional = in.optional[1..];
    try t.expectEqualStrings(
        \\# demo: the docs in one file
        \\
        \\> A demo tool.
        \\
        \\<!-- https://docs.example.org/index.md -->
        \\# Start
        \\
        \\The home page.
        \\
        \\---
        \\
        \\<!-- https://docs.example.org/docs/a%20b.md -->
        \\# A [b] \ c
        \\
        \\---
        \\
        \\<!-- https://docs.example.org/docs/old.md -->
        \\# Old
        \\
    , try llms.full(arena.allocator(), in));
}

test "llms_full_holds_example_file_after_page: each in a fence longer than its backticks, its info its extension" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const files = [_]llms.File{
        .{ .path = "examples/a/tierstore.toml", .bytes = "[hot_store]\nkind = \"dir\"\n" },
        .{ .path = "examples/a/check.sh", .bytes = "echo ````\nexit 0" },
        .{ .path = "examples/Makefile", .bytes = "all:\n" },
        .{ .path = "examples/x.", .bytes = "" },
        .{ .path = "examples/a.t-x", .bytes = "``\n" },
    };
    const in: llms.Input = .{
        .name = "demo",
        .summary = "A demo.",
        .domain = "d.org",
        .sections = &.{.{ .name = "S", .items = &.{
            .{ .title = "A", .path = "/a.md", .note = "", .text = "# A\n", .files = &files },
            .{ .title = "B", .path = "/b.md", .note = "", .text = "# B\n" },
        } }},
    };
    try t.expectEqualStrings(
        \\# demo: the docs in one file
        \\
        \\> A demo.
        \\
        \\<!-- https://d.org/a.md -->
        \\# A
        \\
        \\<!-- file: examples/a/tierstore.toml -->
        \\```toml
        \\[hot_store]
        \\kind = "dir"
        \\```
        \\
        \\<!-- file: examples/a/check.sh -->
        \\`````sh
        \\echo ````
        \\exit 0
        \\`````
        \\
        \\<!-- file: examples/Makefile -->
        \\```
        \\all:
        \\```
        \\
        \\<!-- file: examples/x. -->
        \\```
        \\
        \\```
        \\
        \\<!-- file: examples/a.t-x -->
        \\```
        \\``
        \\```
        \\
        \\---
        \\
        \\<!-- https://d.org/b.md -->
        \\# B
        \\
    , try llms.full(arena.allocator(), in));
}

test "isText: UTF-8 with no NUL byte" {
    try t.expect(llms.isText("name = \"é\"\n"));
    try t.expect(llms.isText(""));
    try t.expect(!llms.isText("a\x00b"));
    try t.expect(!llms.isText("\x89PNG\r\n"));
}

test "note_is_first_sentence_cut_at_160" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // The first sentence ends at the first `.`, `!` or `?` with a space after it, or at the end of the text.
    for ([_][2][]const u8{
        .{ "First. Second.", "First." },
        .{ "Version 1.2 of docs.toml is read. Then", "Version 1.2 of docs.toml is read." },
        .{ "Wow! Yes.", "Wow!" },
        .{ "Why? Because.", "Why?" },
        .{ "Ends here.", "Ends here." },
        .{ "No full stop", "No full stop" },
        .{ "  Two\n lines\tand  spaces.  Then more.", "Two lines and spaces." },
        .{ "", "" },
        .{ " \n ", "" },
    }) |c| try t.expectEqualStrings(c[1], try llms.note(a, c[0]));
    // 160 characters are kept whole; the 161st and after are cut, and so is a space the cut leaves at the end.
    const x160 = "x" ** 160;
    try t.expectEqualStrings(x160, try llms.note(a, x160));
    try t.expectEqualStrings(x160, try llms.note(a, x160 ++ "y and more. Next."));
    try t.expectEqualStrings("x" ** 159, try llms.note(a, "x" ** 159 ++ " y"));
    // Characters, not bytes: 170 two-byte characters are cut to 160 of them.
    try t.expectEqualStrings("\xc3\xa9" ** 160, try llms.note(a, "\xc3\xa9" ** 170));
    try t.expectEqual(@as(usize, 160), llms.note_max);
}

test "collapse: each run of white space one space, none at either end" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    try t.expectEqualStrings("a b c", try llms.collapse(arena.allocator(), "\r\n a \t b\n\nc  "));
    try t.expectEqualStrings("", try llms.collapse(arena.allocator(), "   "));
}

test "every allocation that fails is returned as OutOfMemory" {
    const files = [_]llms.File{.{ .path = "examples/a.toml", .bytes = "x = 1" }};
    var in = input;
    in.sections = &.{.{ .name = "S", .items = &.{.{ .title = "[A]", .path = "/a.md", .note = "A note.", .text = "# A", .files = &files }} }};
    for (0..4) |which| {
        var n: usize = 0;
        while (true) : (n += 1) {
            var arena = std.heap.ArenaAllocator.init(t.allocator);
            defer arena.deinit();
            var failing = t.FailingAllocator.init(arena.allocator(), .{ .fail_index = n });
            const f = failing.allocator();
            const got = switch (which) {
                0 => llms.index(f, in),
                1 => llms.full(f, in),
                2 => llms.note(f, "Two  words. More."),
                else => llms.collapse(f, "a  b"),
            };
            if (got) |_| {
                try t.expect(!failing.has_induced_failure);
                break;
            } else |err| try t.expectEqual(error.OutOfMemory, err);
        }
    }
}

test "each write that fails is returned as WriteFailed, and each allocation as OutOfMemory when no buffer grows in place" {
    // A writer of each size from nothing to the whole file fails at each write in turn: a title with each escape, a note and none, two
    // pages and an example file, in every section. With every in-place growth refused, a buffer that grows allocates anew, and that
    // allocation fails in turn.
    const files = [_]llms.File{.{ .path = "examples/a.toml", .bytes = "x = 1" }};
    var in = input;
    in.sections = &.{
        .{ .name = "S", .items = &.{
            .{ .title = "[A] \\", .path = "/a.md", .note = "A note.", .text = "# A", .files = &files },
            .{ .title = "B", .path = "/b.md", .note = "", .text = "# B\n" },
        } },
        .{ .name = "Empty", .items = &.{} },
    };
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_]*const fn (*std.Io.Writer, std.mem.Allocator, llms.Input) (std.Io.Writer.Error || std.mem.Allocator.Error)!void{
        llms.writeIndex,
        llms.writeFull,
    }, [_][]const u8{ try llms.index(a, in), try llms.full(a, in) }) |write, whole| {
        for (0..whole.len) |size| {
            var w = std.Io.Writer.fixed(try a.alloc(u8, size));
            try t.expectError(error.WriteFailed, write(&w, a, in));
            try t.expectEqualStrings(whole[0..size], w.buffered());
        }
        var w = std.Io.Writer.fixed(try a.alloc(u8, whole.len));
        try write(&w, a, in);
        try t.expectEqualStrings(whole, w.buffered());
    }
    for (0..3) |which| {
        var n: usize = 0;
        while (true) : (n += 1) {
            var scratch = std.heap.ArenaAllocator.init(t.allocator);
            defer scratch.deinit();
            var failing = t.FailingAllocator.init(scratch.allocator(), .{ .fail_index = n, .resize_fail_index = 0 });
            // A word of 128 bytes fills collapse's first buffer (as render_test.zig says), so the space after it grows it.
            const got = switch (which) {
                0 => llms.index(failing.allocator(), in),
                1 => llms.full(failing.allocator(), in),
                else => llms.collapse(failing.allocator(), "a" ** 128 ++ " b"),
            };
            if (got) |_| {
                try t.expect(!failing.has_induced_failure);
                break;
            } else |err| try t.expectEqual(error.OutOfMemory, err);
        }
    }
}
