//! The differential the fence reader of docblocks (tools/docs/docblocks/src/fence.zig) is held to: on every page of its corpus
//! (docblocks/src/testdata/corpus, given as `corpus/` of BUILDRULES_TEST_WORK) and every page of docsite's own fixtures
//! (testdata/pages), the fenced code blocks `fence.find` finds are exactly the fenced code blocks of the tree cmark-gfm parses for the site
//! (render.parse): the same opening line, info string and text, in the same order. A block docblocks would run that the site does not show
//! as code, or one the site shows that docblocks would not run, fails here, by page.
//!
//! fence.zig keeps the bytes of an info string and cmark-gfm decodes its backslash escapes and entities; no page here has either in an
//! info string, so the strings are compared as they are. Indented code blocks are not fences and are left out on both sides.

const std = @import("std");
const cmark = @import("cmark");
const fence = @import("fence");
const render = @import("render.zig");
const t = std.testing;

/// The fenced blocks fence.find finds, in the corpus format (`fence <line> <info>` and `|<line>` per line of text).
fn fromReader(a: std.mem.Allocator, page: []const u8) ![]const u8 {
    var out = std.ArrayList(u8).empty;
    for (try fence.find(a, page)) |f| {
        try out.print(a, "fence {d}", .{f.line});
        if (f.info.len > 0) try out.print(a, " {s}", .{f.info});
        try out.append(a, '\n');
        for (f.body) |l| try out.print(a, "|{s}\n", .{l.text});
    }
    return out.items;
}

/// The fenced code blocks of the tree cmark-gfm parses, in the same format.
fn fromCmark(a: std.mem.Allocator, page: []const u8) ![]const u8 {
    const doc = render.parse(page);
    defer doc.deinit();
    const iter = cmark.cmark_iter_new(doc.root);
    defer cmark.cmark_iter_free(iter);
    var out = std.ArrayList(u8).empty;
    while (true) {
        const event = cmark.cmark_iter_next(iter);
        if (event == cmark.EVENT_DONE) break;
        const node = cmark.cmark_iter_get_node(iter);
        if (event != cmark.EVENT_ENTER or cmark.cmark_node_get_type(node) != cmark.NODE_CODE_BLOCK) continue;
        var length: c_int = 0;
        var offset: c_int = 0;
        var char: u8 = 0;
        if (cmark.cmark_node_get_fenced(node, &length, &offset, &char) == 0) continue;
        try out.print(a, "fence {d}", .{cmark.cmark_node_get_start_line(node)});
        const info = std.mem.span(cmark.cmark_node_get_fence_info(node));
        if (info.len > 0) try out.print(a, " {s}", .{info});
        try out.append(a, '\n');
        // The text of a block is its lines, each with its line ending.
        var lines = std.mem.splitScalar(u8, std.mem.span(cmark.cmark_node_get_literal(node)), '\n');
        while (lines.next()) |l| {
            if (lines.peek() == null) break;
            try out.print(a, "|{s}\n", .{l});
        }
    }
    return out.items;
}

fn expectSame(name: []const u8, page: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    t.expectEqualStrings(try fromCmark(a, page), try fromReader(a, page)) catch |e| {
        std.debug.print("page {s}\n", .{name});
        return e;
    };
}

const pages = [_][]const u8{
    "01_quickstart",
    "02_tables",
    "03_task_lists",
    "04_strikethrough",
    "05_autolinks",
    "06_nested_lists",
    "07_footnotes",
    "08_alerts_and_quotes",
    "09_raw_html",
    "10_headings",
    "11_inline",
    "12_blocks",
};

test "fences_equal_cmark_gfm_code_blocks" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    inline for (pages) |name| try expectSame(name, @embedFile("testdata/pages/" ++ name ++ ".md"));
    // The corpus, in name order; a corpus that is missing or holds no page fails.
    const work = try std.process.getEnvVarOwned(a, "BUILDRULES_TEST_WORK");
    var dir = try std.fs.cwd().openDir(try std.fs.path.join(a, &.{ work, "corpus" }), .{ .iterate = true });
    defer dir.close();
    var names = std.ArrayList([]const u8).empty;
    var it = dir.iterate();
    while (try it.next()) |e| {
        if (std.mem.endsWith(u8, e.name, ".md") and !std.mem.eql(u8, e.name, "README.md")) try names.append(a, try a.dupe(u8, e.name));
    }
    std.mem.sort([]const u8, names.items, {}, struct {
        fn lt(_: void, x: []const u8, y: []const u8) bool {
            return std.mem.lessThan(u8, x, y);
        }
    }.lt);
    try t.expect(names.items.len > 0);
    for (names.items) |name| try expectSame(name, try dir.readFileAlloc(a, name, 1 << 20));
}

test "the differential sees a block the two readers disagree on" {
    // A fence in a footnote definition: cmark-gfm reads the definition as a container, fence.zig (which does not model footnote
    // definitions) reads its indented line as indented code. The comparison must not pass such a page.
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const page = "a[^n]\n\n[^n]: note\n\n    ```sh\n    x\n    ```\n";
    try t.expectEqualStrings("fence 5 sh\n|x\n", try fromCmark(a, page));
    try t.expectEqualStrings("", try fromReader(a, page));
}
