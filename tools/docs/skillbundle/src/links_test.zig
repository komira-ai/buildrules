// SPDX-License-Identifier: Apache-2.0
//! links.zig: which destinations `find` gives and with which line (inline links, images, definitions; none in code), and what `place`
//! makes of each kind of destination, every allocation failing included.

const std = @import("std");
const links = @import("links.zig");
const kit = @import("kit_test.zig");
const t = std.testing;
const Allocator = std.mem.Allocator;

/// The links of `body` (first line 10) as `line dest` lines.
fn found(a: Allocator, body: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (try links.find(a, body, 10)) |l| try out.print(a, "{d} {s}\n", .{ l.line, l.dest });
    return out.items;
}

test "find_gives_each_link_and_its_line" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings("10 references/a.md\n11 examples/b.toml\n11 https://example.org\n", try found(a,
        \\See [a](references/a.md).
        \\Run ![b](examples/b.toml "title") and [c](https://example.org).
    ));
    try t.expectEqualStrings("10 references/x y.md\n10 references/f(1).md\n", try found(a, "[a](<references/x y.md>) [b](references/f(1).md)"));
    try t.expectEqualStrings("10 references/[x].md\n", try found(a, "[a [b] c](references/[x].md)"));
    try t.expectEqualStrings("10 references/d.md\n11 examples/e\n", try found(a, "[d]: references/d.md \"t\"\n   [e]: <examples/e>"));
    try t.expectEqualStrings("", try found(a, "[^1]: a footnote\n[a]b]: c\n[]: x\n[a]:\n[a]: <x\n    [b]: four/spaces\nno link] (x) here](x)\n"));
    try t.expectEqualStrings("", try found(a, "[a](unclosed\n[a](<unclosed>\n[a](<x> y\n[a](x y\n[a](\n[a](   \n[a](<x"));
    try t.expectEqualStrings("10 \n10 #anchor\n", try found(a, "[a]() [b](  #anchor)"));
    try t.expectEqualStrings("10 x\\)y\n", try found(a, "[a](x\\)y)"));
}

test "find_reads_crlf_lines: a definition's destination ends before the \\r, and a fence closes on a line ending \\r\\n" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings("10 references/d.md\n11 examples/e\n15 references/f.md\n", try found(a, "[d]: references/d.md\r\n[a](examples/e)\r\n```\r\n[x](in-fence)\r\n```\r\n[f]: references/f.md\r\n"));
}

test "find_skips_code_fences_and_spans" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const body =
        \\`[a](in-span)` and ``[b](`span`)`` then [c](after-span)
        \\```md
        \\[d](in-fence)
        \\~~~
        \\``
        \\````
        \\[e](after-fence)
        \\   ~~~~
        \\[f](in-tilde)
        \\~~~ not a close
        \\~~~~~
        \\``` `not a fence` [g](inline)
        \\\[h](escaped) [i](kept) `unclosed [j](j)
        \\    ```
        \\[k](after-indented)
    ;
    try t.expectEqualStrings("10 after-span\n16 after-fence\n21 inline\n22 kept\n22 j\n24 after-indented\n", try found(a, body));
    try t.expectEqualStrings("", try found(a, "```\n[x](in-unclosed-fence)\n"));
}

fn placed(a: Allocator, dest: []const u8) ![]const u8 {
    return switch (try links.place(a, dest)) {
        .skip => "skip",
        .outside => |why| std.fmt.allocPrint(a, "outside: {s}", .{why}),
        .target => |p| std.fmt.allocPrint(a, "target: {s}", .{p}),
    };
}

test "place_takes_references_examples_and_the_index_only" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const where = "a link points at references/<file>, examples/<file> or references/<directory>/index.md";
    const cases = [_][2][]const u8{
        .{ "", "skip" },
        .{ "#usage", "skip" },
        .{ "https://example.org/x", "skip" },
        .{ "mailto:x", "skip" },
        .{ "git+ssh.x-y:z", "skip" },
        .{ "?q", "skip" },
        .{ "references/a.md", "target: references/a.md" },
        .{ "references/a.md#part", "target: references/a.md" },
        .{ "examples/b.toml?x=1", "target: examples/b.toml" },
        .{ "references/My%20Page.md", "target: references/My Page.md" },
        .{ "references/api/index.md", "target: references/api/index.md" },
        .{ "references/a/b.md", "outside: more than one level down; " ++ where },
        .{ "examples/api/index.md", "outside: more than one level down; " ++ where },
        .{ "references/a/b/index.md", "outside: more than one level down; " ++ where },
        .{ "references/a/b/c/d.md", "outside: more than one level down; " ++ where },
        .{ "references", "outside: a directory, not a file; " ++ where },
        .{ "scripts/run.sh", "outside: not under references/ or examples/; " ++ where },
        .{ "SKILL.md", "outside: not under references/ or examples/; " ++ where },
        .{ "../../docs/configure.md", "outside: a path with an empty, `.` or `..` part; " ++ where },
        .{ "./references/a.md", "outside: a path with an empty, `.` or `..` part; " ++ where },
        .{ "references//a.md", "outside: a path with an empty, `.` or `..` part; " ++ where },
        .{ "references/", "outside: a path with an empty, `.` or `..` part; " ++ where },
        .{ "/references/a.md", "outside: an absolute path; " ++ where },
        .{ "references/a%2", "outside: a `%` not followed by two hex digits" },
        .{ "references/a%zz.md", "outside: a `%` not followed by two hex digits" },
        .{ "references/a%+1.md", "outside: a `%` not followed by two hex digits" },
        .{ "references/a%1-.md", "outside: a `%` not followed by two hex digits" },
        .{ "references/%4a%4F.md", "target: references/JO.md" },
        .{ "1http:x", "outside: not under references/ or examples/; " ++ where },
        .{ ":x", "outside: not under references/ or examples/; " ++ where },
        .{ "a b:c", "outside: not under references/ or examples/; " ++ where },
    };
    for (cases) |c| {
        errdefer std.debug.print("dest: {s}\n", .{c[0]});
        try t.expectEqualStrings(c[1], try placed(a, c[0]));
    }
}

fn findAndPlace(a: Allocator, body: []const u8) !void {
    for (try links.find(a, body, 1)) |l| _ = try links.place(a, l.dest);
}

test "every allocation of find and place failing in turn returns OutOfMemory" {
    try kit.everyAllocationFails(findAndPlace, .{@as([]const u8, "[a](references/a%20b.md) [b](#x)\n[c]: examples/c\n[d](references/%zz)\n")});
}
