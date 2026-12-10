// SPDX-License-Identifier: Apache-2.0
//! A Markdown page as the HTML of its body: what cmark-gfm makes of it, with an id on each heading, each diagram block drawn, each link
//! to a page or an example file made its URL on the site, a short example file shown folded under a link to it, and the reason of each
//! block the build does not run shown above it. No I/O; the parse and the HTML are cmark-gfm's (cmark.zig), the ids are slug.zig's, the
//! pictures diagram.zig's, where a link goes links.zig's.
//!
//! The page is read as GitHub reads it: every extension cmark-gfm has is on (table, strikethrough, autolink, tagfilter, tasklist), and so
//! are footnotes. Raw HTML is passed through (CMARK_OPT_UNSAFE), so an HTML comment, `<details>` or `<kbd>` of a page reaches the site;
//! the tagfilter extension still writes the tags GitHub never passes (`<script>`, `<style>`, `<iframe>`, ...) as text. A GitHub alert
//! (`> [!NOTE]`) is a block quote whose first paragraph starts with `[!NOTE]`, as cmark-gfm renders it: it is not refused and not
//! restyled. Code blocks are `<pre><code class="language-x">`, cmark-gfm's own form, `x` the first word of the info string, except a
//! diagram block (below): that class is what the highlighter (highlight/) is to replace the block by.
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
//!
//! The title of the page is the text of its first H1 (the same text its id is made from); docs.toml's schema has every page start with
//! its one H1 (`page-h1`).
//!
//! The first paragraph of the page, for its note in llms.txt (llms.zig), is the text of the first paragraph that is not inside another
//! block (a quote, a list, a table), read from the page as written: its text and code spans, a line break in it as one space, and no
//! image, raw HTML or footnote reference.
//!
//! A link or an image, given the site (links.zig): its destination is replaced in the tree by its URL on the site, a page's or an
//! example file's, before anything is rendered, so a link in a heading is rewritten too; a link that leaves dist refuses the page,
//! `link-escape`, at the link's line (the line of its `](`). Without the site every destination is kept as written (the fixtures of
//! cmark-gfm's own output, render_test.zig). A link written as raw HTML (`<a href>`) is left as written: docs.toml's schema refuses such
//! tags in a page (`page-raw-html`), and csp.zig refuses a `javascript:` one.
//!
//! The view of an example file. Under a link (not an image) to an example file of `max_view_lines` lines or fewer, given in `files`,
//! the page shows the file itself, folded: a raw HTML block `<details class="example-file"><summary>` (the file's path from the tree's
//! root and its count of lines) `</summary><pre><code>` (the file, escaped) `</code></pre></details>`, opened by a click and closed again
//! with no script. A view goes after the block the link is in: the paragraph or heading, or the whole table for a link in a table, inside
//! the list item, block quote or footnote that holds that block. A block that links to several example files shows each once, in the
//! order linked. A file is counted in lines as an editor shows it (its newlines, and one more for text after the last); a file that is
//! not UTF-8 or holds a NUL byte is not text and gets no view, nor does a file not in `files`.
//!
//! A code block whose info string holds `ignore (reason)` (after its first word, the language; the grammar is docblocks' info.zig, which
//! refuses a malformed one) gets `<p class="not-run">Not run by the build: <reason></p>` as a raw HTML block before it, the reason
//! escaped.

const std = @import("std");
const cmark = @import("cmark");
const diagram = @import("diagram.zig");
const layout = @import("layout.zig");
const links = @import("links.zig");
const slug = @import("slug.zig");
const Allocator = std.mem.Allocator;

/// The most lines an example file has for its view to be shown under a link to it (see the file comment).
pub const max_view_lines = 80;

/// An example file a page may show: its path from the tree's root and its bytes.
pub const File = struct { path: []const u8, bytes: []const u8 };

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

/// A page rendered.
pub const Page = struct {
    /// The HTML of its body.
    html: []u8,
    /// The text of its first H1; null when it has none.
    title: ?[]const u8,
    /// The text of its first paragraph (see the file comment); empty when it has none.
    first: []const u8,
    /// The example files it links to, from the tree's root, in the order linked (a file linked twice is here twice).
    examples: []const []const u8,
};

/// What a page renders to: the page, or why it cannot be rendered, one line per refusal (without its newline).
pub const Html = union(enum) { page: Page, refused: []const []const u8 };

/// The HTML of `page`, allocated with `alloc`. `name` is the page's path from the tree's root: what its links are resolved from, and
/// what a refusal names. `site`: what its links may reach (null: every link as written). `files`: the example files whose view a link
/// to them may show (see the file comment).
pub fn html(alloc: Allocator, name: []const u8, page: []const u8, site: ?links.Site, files: []const File) Allocator.Error!Html {
    const doc = parse(page);
    defer doc.deinit();
    const extensions = cmark.cmark_parser_get_syntax_extensions(doc.parser);
    const first = try firstParagraph(alloc, doc.root);
    var refused = std.ArrayList([]const u8).empty;
    var examples = std.ArrayList([]const u8).empty;
    var views = std.ArrayList(View).empty;
    if (site) |s| try rewriteLinks(alloc, doc.root, s, name, &refused, &examples, &views);
    var headings = std.ArrayList(*cmark.Node).empty;
    var diagrams = std.ArrayList(*cmark.Node).empty;
    var ignored = std.ArrayList(Ignored).empty;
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
            } else if (kind == cmark.NODE_CODE_BLOCK) {
                const info = std.mem.span(cmark.cmark_node_get_fence_info(node));
                if (std.mem.eql(u8, info[0 .. std.mem.indexOfAny(u8, info, " \t{") orelse info.len], "diagram")) {
                    try diagrams.append(alloc, node);
                } else if (ignoreReason(info)) |reason| {
                    try ignored.append(alloc, .{ .block = node, .reason = reason });
                }
            }
        }
    }
    for (diagrams.items) |block| {
        const d = switch (try diagram.parse(alloc, std.mem.span(cmark.cmark_node_get_literal(block)), name)) {
            .diagram => |ok| ok,
            .refused => |why| {
                try refused.append(alloc, why);
                continue;
            },
        };
        var figure = std.Io.Writer.Allocating.init(alloc);
        diagram.write(&figure.writer, d, .page) catch return error.OutOfMemory;
        replace(doc.mem, block, try alloc.dupeZ(u8, figure.written()));
    }
    if (refused.items.len > 0) return .{ .refused = refused.items };
    try showFiles(alloc, doc.mem, views.items, files);
    for (ignored.items) |i| {
        var note = std.Io.Writer.Allocating.init(alloc);
        notRun(&note.writer, i.reason) catch return error.OutOfMemory;
        insertBefore(doc.mem, i.block, try alloc.dupeZ(u8, note.written()));
    }
    const title = try headingIds(alloc, doc.mem, headings.items, extensions);
    return .{ .page = .{
        .html = try take(alloc, doc.mem, cmark.cmark_render_html(doc.root, options, extensions)),
        .title = title,
        .first = first,
        .examples = examples.items,
    } };
}

/// A code block the build does not run, and why.
const Ignored = struct { block: *cmark.Node, reason: []const u8 };

/// Replaces the destination of each link and image under `root` by where it goes on `site` (links.zig), from the page `name`; a link
/// that leaves dist is added to `refused`, each example file reached to `examples`, and each link (not image) to one, with its block, to
/// `views`.
fn rewriteLinks(
    alloc: Allocator,
    root: *cmark.Node,
    site: links.Site,
    name: []const u8,
    refused: *std.ArrayList([]const u8),
    examples: *std.ArrayList([]const u8),
    views: *std.ArrayList(View),
) Allocator.Error!void {
    const iter = cmark.cmark_iter_new(root);
    defer cmark.cmark_iter_free(iter);
    while (true) {
        const event = cmark.cmark_iter_next(iter);
        if (event == cmark.EVENT_DONE) break;
        if (event != cmark.EVENT_ENTER) continue;
        const node = cmark.cmark_iter_get_node(iter);
        const kind = cmark.cmark_node_get_type(node);
        if (kind != cmark.NODE_LINK and kind != cmark.NODE_IMAGE) continue;
        const dest = std.mem.span(cmark.cmark_node_get_url(node));
        switch (try links.resolve(alloc, site, name, dest)) {
            .keep => {},
            .page => |url| _ = cmark.cmark_node_set_url(node, try alloc.dupeZ(u8, url)),
            .example => |e| {
                try examples.append(alloc, e.path);
                if (kind == cmark.NODE_LINK) try views.append(alloc, .{ .block = blockOf(node), .path = e.path });
                _ = cmark.cmark_node_set_url(node, try alloc.dupeZ(u8, e.url));
            },
            .escape => |why| try refused.append(alloc, try std.fmt.allocPrint(alloc, "link-escape: {s}:{d}: `{s}` {s}", .{
                name, cmark.cmark_node_get_start_line(node), dest, why,
            })),
        }
    }
}

/// A link to an example file: the block it is in (`blockOf`) and the file's path from the tree's root.
const View = struct { block: *cmark.Node, path: []const u8 };

/// The block `node` is in: its ancestor (or itself) whose parent is the document, a block quote, a list item or a footnote, the
/// nodes that hold blocks. A node of a page is always under the document.
fn blockOf(node: *cmark.Node) *cmark.Node {
    var at = node;
    while (true) {
        const up = cmark.cmark_node_parent(at).?;
        const kind = cmark.cmark_node_get_type(up);
        if (kind == cmark.NODE_DOCUMENT or kind == cmark.NODE_BLOCK_QUOTE or kind == cmark.NODE_ITEM or kind == cmark.NODE_FOOTNOTE_DEFINITION) return at;
        at = up;
    }
}

/// Puts after each block of `views` the view of each file it links to that `files` holds and that can be shown (see the file comment),
/// each once, in the order linked. The views of one block are consecutive in `views`: a walk enters a block's links one after another.
fn showFiles(alloc: Allocator, mem: *cmark.Mem, views: []const View, files: []const File) Allocator.Error!void {
    var i: usize = 0;
    while (i < views.len) {
        const block = views[i].block;
        var out = std.Io.Writer.Allocating.init(alloc);
        var shown = std.ArrayList([]const u8).empty;
        while (i < views.len and views[i].block == block) : (i += 1) {
            const path = views[i].path;
            if (has(shown.items, path)) continue;
            try shown.append(alloc, path);
            const f = fileOf(files, path) orelse continue;
            const n = linesOf(f.bytes) orelse continue;
            if (n > max_view_lines) continue;
            fileView(&out.writer, f, n) catch return error.OutOfMemory;
        }
        if (out.written().len > 0) {
            const literal = try alloc.dupeZ(u8, out.written());
            const html_block = cmark.cmark_node_new_with_mem(cmark.NODE_HTML_BLOCK, mem);
            _ = cmark.cmark_node_set_literal(html_block, literal.ptr);
            _ = cmark.cmark_node_insert_after(block, html_block);
        }
    }
}

fn has(list: []const []const u8, s: []const u8) bool {
    for (list) |x| {
        if (std.mem.eql(u8, x, s)) return true;
    }
    return false;
}

fn fileOf(files: []const File, path: []const u8) ?File {
    for (files) |f| {
        if (std.mem.eql(u8, f.path, path)) return f;
    }
    return null;
}

/// The lines of `bytes` as an editor counts them: its newlines, and one more for text after the last; null when it is not text (not
/// UTF-8, or holding a NUL byte).
pub fn linesOf(bytes: []const u8) ?usize {
    if (!std.unicode.utf8ValidateSlice(bytes) or std.mem.indexOfScalar(u8, bytes, 0) != null) return null;
    return std.mem.count(u8, bytes, "\n") + @intFromBool(bytes.len > 0 and bytes[bytes.len - 1] != '\n');
}

fn fileView(w: *std.Io.Writer, f: File, lines: usize) std.Io.Writer.Error!void {
    try w.writeAll("<details class=\"example-file\">\n<summary>");
    try layout.text(w, f.path);
    try w.print(" ({d} line{s})</summary>\n<pre><code>", .{ lines, if (lines == 1) "" else "s" });
    try layout.text(w, f.bytes);
    try w.writeAll("</code></pre>\n</details>\n");
}

/// The reason of `ignore (reason)` in the info string `info`: the word `ignore` after the first word, white space, and the text between
/// `(` and the first `)`; null when the info string holds no such attribute.
pub fn ignoreReason(info: []const u8) ?[]const u8 {
    var words = std.mem.tokenizeAny(u8, info, " \t");
    _ = words.next();
    while (words.next()) |w| {
        if (!std.mem.eql(u8, w, "ignore")) continue;
        const rest = words.rest();
        if (!std.mem.startsWith(u8, rest, "(")) return null;
        const close = std.mem.indexOfScalar(u8, rest, ')') orelse return null;
        return rest[1..close];
    }
    return null;
}

fn notRun(w: *std.Io.Writer, reason: []const u8) std.Io.Writer.Error!void {
    try w.writeAll("<p class=\"not-run\">Not run by the build: ");
    try layout.text(w, reason);
    try w.writeAll("</p>\n");
}

/// A string cmark-gfm returned, copied into `alloc`'s memory and freed.
fn take(alloc: Allocator, mem: *cmark.Mem, s: [*:0]u8) Allocator.Error![]u8 {
    defer mem.free(@ptrCast(s));
    return alloc.dupe(u8, std.mem.span(s));
}

/// Puts a raw HTML block of `literal` before `node`.
fn insertBefore(mem: *cmark.Mem, node: *cmark.Node, literal: [:0]const u8) void {
    const block = cmark.cmark_node_new_with_mem(cmark.NODE_HTML_BLOCK, mem);
    _ = cmark.cmark_node_set_literal(block, literal.ptr);
    _ = cmark.cmark_node_insert_before(node, block);
}

/// Puts a raw HTML block of `literal` where `node` is, and frees `node`.
fn replace(mem: *cmark.Mem, node: *cmark.Node, literal: [:0]const u8) void {
    insertBefore(mem, node, literal);
    cmark.cmark_node_free(node);
}

/// Replaces each of `headings` with the raw HTML block of the same heading with its id; returns the text of the first H1.
fn headingIds(alloc: Allocator, mem: *cmark.Mem, headings: []const *cmark.Node, extensions: ?*cmark.LList) Allocator.Error!?[]const u8 {
    var ids = slug.Slugger{};
    var title: ?[]const u8 = null;
    for (headings) |heading| {
        const words = try text(alloc, heading);
        if (title == null and cmark.cmark_node_get_heading_level(heading) == 1) title = words;
        const id = try ids.next(alloc, words);
        // "<hN>" ++ the heading's content ++ "</hN>\n": a heading rendered alone starts with its start tag.
        const own = try take(alloc, mem, cmark.cmark_render_html(heading, options, extensions));
        replace(mem, heading, try std.mem.concatWithSentinel(alloc, u8, &.{ own[0..3], " id=\"", id, "\"", own[3..] }, 0));
    }
    return title;
}

/// The text of the first paragraph of the document `root` that is not inside another block (see the file comment).
fn firstParagraph(alloc: Allocator, root: *cmark.Node) Allocator.Error![]const u8 {
    const iter = cmark.cmark_iter_new(root);
    defer cmark.cmark_iter_free(iter);
    // The document is entered first; then each block of its own, whose content is skipped up to its paragraph.
    _ = cmark.cmark_iter_next(iter);
    while (true) {
        const event = cmark.cmark_iter_next(iter);
        if (event == cmark.EVENT_DONE) return "";
        if (event != cmark.EVENT_ENTER) continue;
        const node = cmark.cmark_iter_get_node(iter);
        if (cmark.cmark_node_get_type(node) == cmark.NODE_PARAGRAPH) return paragraphText(alloc, node);
        cmark.cmark_iter_reset(iter, node, cmark.EVENT_EXIT);
    }
}

/// The text of `paragraph`: its text and code spans, each line break as one space; an image, raw HTML and a footnote reference add none.
fn paragraphText(alloc: Allocator, paragraph: *cmark.Node) Allocator.Error![]const u8 {
    var out = std.ArrayList(u8).empty;
    const iter = cmark.cmark_iter_new(paragraph);
    defer cmark.cmark_iter_free(iter);
    while (true) {
        const event = cmark.cmark_iter_next(iter);
        if (event == cmark.EVENT_DONE) break;
        if (event != cmark.EVENT_ENTER) continue;
        const node = cmark.cmark_iter_get_node(iter);
        const kind = cmark.cmark_node_get_type(node);
        if (kind == cmark.NODE_TEXT or kind == cmark.NODE_CODE) {
            try out.appendSlice(alloc, std.mem.span(cmark.cmark_node_get_literal(node)));
        } else if (kind == cmark.NODE_SOFTBREAK or kind == cmark.NODE_LINEBREAK) {
            try out.append(alloc, ' ');
        } else if (kind == cmark.NODE_IMAGE) {
            cmark.cmark_iter_reset(iter, node, cmark.EVENT_EXIT);
        }
    }
    return out.items;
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
