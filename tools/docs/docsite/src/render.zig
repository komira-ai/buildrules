// SPDX-License-Identifier: Apache-2.0
//! A Markdown page as the HTML of its body: what cmark-gfm makes of it, with an id on each heading and each diagram block drawn. No I/O;
//! the parse and the HTML are cmark-gfm's (cmark.zig), the ids are slug.zig's, the pictures diagram.zig's.
//!
//! The page is read as GitHub reads it: every extension cmark-gfm has is on (table, strikethrough, autolink, tagfilter, tasklist), and so
//! are footnotes. Raw HTML is passed through (CMARK_OPT_UNSAFE), so an HTML comment, `<details>` or `<kbd>` of a page reaches the site;
//! the tagfilter extension still writes the tags GitHub never passes (`<script>`, `<style>`, `<iframe>`, ...) as text. A GitHub alert
//! (`> [!NOTE]`) is a block quote whose first paragraph starts with `[!NOTE]`, as cmark-gfm renders it: it is not refused and not
//! restyled. Code blocks are `<pre><code class="language-x">`, cmark-gfm's own form, except a diagram block (below).
//!
//! The id of a heading. cmark-gfm writes `<h2>`; GitHub gives the heading an anchor after the parse. Here each heading's own HTML is
//! rendered by cmark-gfm alone, `id="..."` is put into its start tag, and the heading is replaced in the tree by that HTML as a raw HTML
//! block, which cmark-gfm writes out unchanged where the heading was (a heading and a raw block each start on a line of their own and end
//! with a line ending, so nothing else of the page moves). The heading's text, for slug.zig, is the text of its text and code spans
//! (emphasis, links and the like add their own text; raw HTML tags, line breaks and footnote references add none; an image adds none, as
//! its description is an attribute on the site).
//!
//! A diagram. A fenced code block whose language (the first word of its info string, up to a space, a tab or `{`) is `diagram` is read
//! by diagram.zig and replaced in the tree, the same way, by a raw HTML block of its picture: a `<figure>` with the inline SVG and the
//! caption. A block that cannot be drawn refuses the page, with diagram.zig's message. The Markdown of the page is not changed: a raw
//! copy of the page, and GitHub, show the block as its text.

const std = @import("std");
const cmark = @import("cmark");
const diagram = @import("diagram.zig");
const slug = @import("slug.zig");
const Allocator = std.mem.Allocator;

/// The options of the parse and of the HTML.
pub const options: c_int = cmark.OPT_UNSAFE | cmark.OPT_FOOTNOTES;

/// A page parsed as the site reads it: the tree of the page and what it was parsed with. `deinit` frees them.
pub const Doc = struct {
    parser: *cmark.Parser,
    /// Every extension cmark-gfm has; the parser has each attached.
    all: ?*cmark.LList,
    root: *cmark.Node,
    mem: *cmark.Mem,

    pub fn deinit(self: Doc) void {
        cmark.cmark_node_free(self.root);
        cmark.cmark_llist_free(self.mem, self.all);
        cmark.cmark_parser_free(self.parser);
    }
};

/// `page` parsed with `options` and every extension on.
pub fn parse(page: []const u8) Doc {
    cmark.cmark_gfm_core_extensions_ensure_registered();
    const mem = cmark.cmark_get_default_mem_allocator();
    const parser = cmark.cmark_parser_new(options);
    const all = cmark.cmark_list_syntax_extensions(mem);
    var cell = all;
    while (cell) |c| : (cell = c.next) _ = cmark.cmark_parser_attach_syntax_extension(parser, @ptrCast(c.data));
    cmark.cmark_parser_feed(parser, page.ptr, page.len);
    return .{ .parser = parser, .all = all, .root = cmark.cmark_parser_finish(parser), .mem = mem };
}

/// What a page renders to: its HTML, or why it cannot be rendered.
pub const Html = union(enum) { html: []u8, refused: []const u8 };

/// The HTML of `page`, allocated with `alloc`; `name` (the page's path) is in a refusal.
pub fn html(alloc: Allocator, name: []const u8, page: []const u8) Allocator.Error!Html {
    const doc = parse(page);
    defer doc.deinit();
    const extensions = cmark.cmark_parser_get_syntax_extensions(doc.parser);
    var headings = std.ArrayList(*cmark.Node).empty;
    var diagrams = std.ArrayList(*cmark.Node).empty;
    {
        const iter = cmark.cmark_iter_new(doc.root);
        defer cmark.cmark_iter_free(iter);
        while (true) {
            const event = cmark.cmark_iter_next(iter);
            if (event == cmark.EVENT_DONE) break;
            const node = cmark.cmark_iter_get_node(iter);
            if (event != cmark.EVENT_ENTER) continue;
            const kind = cmark.cmark_node_get_type(node);
            if (kind == cmark.NODE_HEADING) {
                try headings.append(alloc, node);
                // What is under a heading is inline: no heading there.
                cmark.cmark_iter_reset(iter, node, cmark.EVENT_EXIT);
            } else if (kind == cmark.NODE_CODE_BLOCK and isDiagram(node)) {
                try diagrams.append(alloc, node);
            }
        }
    }
    for (diagrams.items) |block| {
        const d = switch (try diagram.parse(alloc, std.mem.span(cmark.cmark_node_get_literal(block)), name)) {
            .diagram => |ok| ok,
            .refused => |why| return .{ .refused = why },
        };
        var figure = std.Io.Writer.Allocating.init(alloc);
        diagram.write(&figure.writer, d, .page) catch return error.OutOfMemory;
        replace(doc.mem, block, try alloc.dupeZ(u8, figure.written()));
    }
    try headingIds(alloc, doc.mem, headings.items, extensions);
    return .{ .html = try take(alloc, doc.mem, cmark.cmark_render_html(doc.root, options, extensions)) };
}

/// Whether the code block `node` is a diagram: its language is `diagram`.
fn isDiagram(node: *cmark.Node) bool {
    const info = std.mem.span(cmark.cmark_node_get_fence_info(node));
    return std.mem.eql(u8, info[0 .. std.mem.indexOfAny(u8, info, " \t{") orelse info.len], "diagram");
}

/// A string cmark-gfm returned, copied into `alloc`'s memory and freed.
fn take(alloc: Allocator, mem: *cmark.Mem, s: [*:0]u8) Allocator.Error![]u8 {
    defer mem.free(@ptrCast(s));
    return alloc.dupe(u8, std.mem.span(s));
}

/// Puts a raw HTML block of `literal` where `node` is, and frees `node`.
fn replace(mem: *cmark.Mem, node: *cmark.Node, literal: [:0]const u8) void {
    const block = cmark.cmark_node_new_with_mem(cmark.NODE_HTML_BLOCK, mem);
    _ = cmark.cmark_node_set_literal(block, literal.ptr);
    _ = cmark.cmark_node_insert_before(node, block);
    cmark.cmark_node_free(node);
}

/// Replaces each of `headings` with the raw HTML block of the same heading with its id.
fn headingIds(alloc: Allocator, mem: *cmark.Mem, headings: []const *cmark.Node, extensions: ?*cmark.LList) Allocator.Error!void {
    var ids = slug.Slugger{};
    for (headings) |heading| {
        const id = try ids.next(alloc, try text(alloc, heading));
        // "<hN>" ++ the heading's content ++ "</hN>\n": a heading rendered alone starts with its start tag.
        const own = try take(alloc, mem, cmark.cmark_render_html(heading, options, extensions));
        replace(mem, heading, try std.mem.concatWithSentinel(alloc, u8, &.{ own[0..3], " id=\"", id, "\"", own[3..] }, 0));
    }
}

/// The text of a heading the id is made from (see the file comment).
fn text(alloc: Allocator, heading: *cmark.Node) Allocator.Error![]const u8 {
    var out = std.ArrayList(u8).empty;
    const iter = cmark.cmark_iter_new(heading);
    defer cmark.cmark_iter_free(iter);
    while (true) {
        const event = cmark.cmark_iter_next(iter);
        if (event == cmark.EVENT_DONE) break;
        if (event != cmark.EVENT_ENTER) continue;
        const node = cmark.cmark_iter_get_node(iter);
        const kind = cmark.cmark_node_get_type(node);
        if (kind == cmark.NODE_TEXT or kind == cmark.NODE_CODE) {
            try out.appendSlice(alloc, std.mem.span(cmark.cmark_node_get_literal(node)));
        } else if (kind == cmark.NODE_IMAGE) {
            cmark.cmark_iter_reset(iter, node, cmark.EVENT_EXIT);
        }
    }
    return out.items;
}
