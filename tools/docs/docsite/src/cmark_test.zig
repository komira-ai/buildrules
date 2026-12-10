//! cmark.zig: the declarations are cmark-gfm 0.29.0.gfm.14's, and the constants docsite uses are the values the library acts on.

const std = @import("std");
const cmark = @import("cmark");
const t = std.testing;

test "the library linked is cmark-gfm 0.29.0.gfm.14, the pinned release" {
    try t.expectEqualStrings("0.29.0.gfm.14", std.mem.span(cmark.cmark_version_string()));
}

/// The HTML of `page` parsed and rendered with `options` and no extension, as a slice the caller frees with `mem.free`.
fn renderPlain(page: []const u8, options: c_int) [*:0]u8 {
    const parser = cmark.cmark_parser_new(options);
    defer cmark.cmark_parser_free(parser);
    cmark.cmark_parser_feed(parser, page.ptr, page.len);
    const doc = cmark.cmark_parser_finish(parser);
    defer cmark.cmark_node_free(doc);
    return cmark.cmark_render_html(doc, options, null);
}

fn expectRender(page: []const u8, options: c_int, want: []const u8) !void {
    const got = renderPlain(page, options);
    defer cmark.cmark_get_default_mem_allocator().free(@ptrCast(got));
    try t.expectEqualStrings(want, std.mem.span(got));
}

test "OPT_UNSAFE passes raw HTML through, and OPT_FOOTNOTES reads footnotes" {
    try expectRender("<!-- c -->\n", 0, "<!-- raw HTML omitted -->\n");
    try expectRender("<!-- c -->\n", cmark.OPT_UNSAFE, "<!-- c -->\n");
    // Without the option a footnote reference is text, and a definition is a link reference definition of the label `^1`.
    try expectRender("a[^1]\n", 0, "<p>a[^1]</p>\n");
    try expectRender("a[^1]\n\n[^1]: b\n", 0, "<p>a<a href=\"b\">^1</a></p>\n");
    try expectRender("a[^1]\n\n[^1]: b\n", cmark.OPT_FOOTNOTES, "<p>a<sup class=\"footnote-ref\"><a href=\"#fn-1\" id=\"fnref-1\" " ++
        "data-footnote-ref>1</a></sup></p>\n<section class=\"footnotes\" data-footnotes>\n<ol>\n<li id=\"fn-1\">\n<p>b " ++
        "<a href=\"#fnref-1\" class=\"footnote-backref\" data-footnote-backref data-footnote-backref-idx=\"1\" " ++
        "aria-label=\"Back to reference 1\">↩</a></p>\n</li>\n</ol>\n</section>\n");
}

test "the node types, events and fence accessors are the library's" {
    // One node of each type docsite tells apart, in the order a walk enters them.
    const parser = cmark.cmark_parser_new(cmark.OPT_UNSAFE);
    defer cmark.cmark_parser_free(parser);
    const page = "# t\n\n<div></div>\n\n`c` ![i](j)\n\n~~~ text x\nbody\n~~~\n\n    indented\n";
    cmark.cmark_parser_feed(parser, page.ptr, page.len);
    const doc = cmark.cmark_parser_finish(parser);
    defer cmark.cmark_node_free(doc);
    const iter = cmark.cmark_iter_new(doc);
    defer cmark.cmark_iter_free(iter);
    var entered = std.ArrayList(c_int).empty;
    defer entered.deinit(t.allocator);
    var exits: usize = 0;
    var fences: usize = 0;
    while (true) {
        const event = cmark.cmark_iter_next(iter);
        if (event == cmark.EVENT_DONE) break;
        if (event == cmark.EVENT_EXIT) {
            exits += 1;
            continue;
        }
        try t.expectEqual(cmark.EVENT_ENTER, event);
        const node = cmark.cmark_iter_get_node(iter);
        const kind = cmark.cmark_node_get_type(node);
        try entered.append(t.allocator, kind);
        if (kind != cmark.NODE_CODE_BLOCK) continue;
        var length: c_int = 0;
        var offset: c_int = 0;
        var char: u8 = 0;
        if (cmark.cmark_node_get_fenced(node, &length, &offset, &char) == 0) {
            try t.expectEqualStrings("indented\n", std.mem.span(cmark.cmark_node_get_literal(node)));
            continue;
        }
        fences += 1;
        try t.expectEqual(@as(c_int, 3), length);
        try t.expectEqual(@as(u8, '~'), char);
        try t.expectEqual(@as(c_int, 7), cmark.cmark_node_get_start_line(node));
        try t.expectEqualStrings("text x", std.mem.span(cmark.cmark_node_get_fence_info(node)));
        try t.expectEqualStrings("body\n", std.mem.span(cmark.cmark_node_get_literal(node)));
    }
    try t.expectEqual(@as(usize, 1), fences);
    // The document, the heading, its text, the HTML block, the paragraph, the code span, the text between, the image and its text,
    // and the two code blocks; the four containers (the document, the heading, the paragraph, the image) are exited, the leaves are not.
    const document: c_int = 0x8000 | 0x0001;
    try t.expectEqualSlices(c_int, &.{
        document,             cmark.NODE_HEADING, cmark.NODE_TEXT, cmark.NODE_HTML_BLOCK, cmark.NODE_PARAGRAPH,
        cmark.NODE_CODE,      cmark.NODE_TEXT,    cmark.NODE_IMAGE, cmark.NODE_TEXT,      cmark.NODE_CODE_BLOCK,
        cmark.NODE_CODE_BLOCK,
    }, entered.items);
    try t.expectEqual(@as(usize, 4), exits);
}

test "a line ending in a paragraph is a soft break, and two spaces before it a hard one" {
    const parser = cmark.cmark_parser_new(cmark.OPT_UNSAFE);
    defer cmark.cmark_parser_free(parser);
    const page = "a\nb  \nc\n";
    cmark.cmark_parser_feed(parser, page.ptr, page.len);
    const doc = cmark.cmark_parser_finish(parser);
    defer cmark.cmark_node_free(doc);
    const iter = cmark.cmark_iter_new(doc);
    defer cmark.cmark_iter_free(iter);
    var entered = std.ArrayList(c_int).empty;
    defer entered.deinit(t.allocator);
    while (true) {
        const event = cmark.cmark_iter_next(iter);
        if (event == cmark.EVENT_DONE) break;
        if (event == cmark.EVENT_ENTER) try entered.append(t.allocator, cmark.cmark_node_get_type(cmark.cmark_iter_get_node(iter)));
    }
    try t.expectEqualSlices(c_int, &.{
        0x8000 | 0x0001,     cmark.NODE_PARAGRAPH, cmark.NODE_TEXT, cmark.NODE_SOFTBREAK, cmark.NODE_TEXT,
        cmark.NODE_LINEBREAK, cmark.NODE_TEXT,
    }, entered.items);
}

test "a raw HTML block made by hand renders its literal, where it is put" {
    const mem = cmark.cmark_get_default_mem_allocator();
    const parser = cmark.cmark_parser_new(cmark.OPT_UNSAFE);
    defer cmark.cmark_parser_free(parser);
    const page = "a\n";
    cmark.cmark_parser_feed(parser, page.ptr, page.len);
    const doc = cmark.cmark_parser_finish(parser);
    defer cmark.cmark_node_free(doc);
    const iter = cmark.cmark_iter_new(doc);
    _ = cmark.cmark_iter_next(iter); // the document
    _ = cmark.cmark_iter_next(iter); // the paragraph
    const para = cmark.cmark_iter_get_node(iter);
    cmark.cmark_iter_free(iter);
    const block = cmark.cmark_node_new_with_mem(cmark.NODE_HTML_BLOCK, mem);
    try t.expectEqual(@as(c_int, 1), cmark.cmark_node_set_literal(block, "<hr id=\"x\">\n"));
    try t.expectEqual(@as(c_int, 1), cmark.cmark_node_insert_before(para, block));
    const got = cmark.cmark_render_html(doc, cmark.OPT_UNSAFE, null);
    defer mem.free(@ptrCast(got));
    try t.expectEqualStrings("<hr id=\"x\">\n<p>a</p>\n", std.mem.span(got));
}

test "a link's destination and line, its new destination rendered, and a heading's level" {
    // The link is on line 3 of its paragraph, which starts on line 3 of the page; the line is the link's own (where its `](` is), and the
    // destination is given with its entity decoded.
    const mem = cmark.cmark_get_default_mem_allocator();
    const parser = cmark.cmark_parser_new(cmark.OPT_UNSAFE);
    defer cmark.cmark_parser_free(parser);
    const page = "## h\n\none\ntwo\n[x](a&amp;b.md) and ![i](p.png)\n";
    cmark.cmark_parser_feed(parser, page.ptr, page.len);
    const doc = cmark.cmark_parser_finish(parser);
    defer cmark.cmark_node_free(doc);
    const iter = cmark.cmark_iter_new(doc);
    defer cmark.cmark_iter_free(iter);
    var seen: usize = 0;
    while (true) {
        const event = cmark.cmark_iter_next(iter);
        if (event == cmark.EVENT_DONE) break;
        if (event != cmark.EVENT_ENTER) continue;
        const node = cmark.cmark_iter_get_node(iter);
        const kind = cmark.cmark_node_get_type(node);
        if (kind == cmark.NODE_HEADING) {
            try t.expectEqual(@as(c_int, 2), cmark.cmark_node_get_heading_level(node));
        } else if (kind == cmark.NODE_LINK) {
            seen += 1;
            try t.expectEqualStrings("a&b.md", std.mem.span(cmark.cmark_node_get_url(node)));
            try t.expectEqual(@as(c_int, 5), cmark.cmark_node_get_start_line(node));
            try t.expectEqual(@as(c_int, 1), cmark.cmark_node_set_url(node, "/a b/"));
        } else if (kind == cmark.NODE_IMAGE) {
            seen += 1;
            try t.expectEqualStrings("p.png", std.mem.span(cmark.cmark_node_get_url(node)));
            try t.expectEqual(@as(c_int, 0), cmark.cmark_node_get_heading_level(node));
        }
    }
    try t.expectEqual(@as(usize, 2), seen);
    const got = cmark.cmark_render_html(doc, cmark.OPT_UNSAFE, null);
    defer mem.free(@ptrCast(got));
    try t.expectEqualStrings("<h2>h</h2>\n<p>one\ntwo\n<a href=\"/a%20b/\">x</a> and <img src=\"p.png\" alt=\"i\" /></p>\n", std.mem.span(got));
}

test "the nodes that hold blocks, a node's parent, and a raw HTML block put after a node" {
    // A quote, a list item and a footnote, each holding a paragraph: each paragraph's parent is of the type declared, and the
    // document's parent is null. A raw block put after the quote's paragraph renders inside the quote, after it.
    const mem = cmark.cmark_get_default_mem_allocator();
    const parser = cmark.cmark_parser_new(cmark.OPT_UNSAFE | cmark.OPT_FOOTNOTES);
    defer cmark.cmark_parser_free(parser);
    const page = "> q\n\n- i\n\nx[^1]\n\n[^1]: f\n";
    cmark.cmark_parser_feed(parser, page.ptr, page.len);
    const doc = cmark.cmark_parser_finish(parser);
    defer cmark.cmark_node_free(doc);
    try t.expectEqual(cmark.NODE_DOCUMENT, cmark.cmark_node_get_type(doc));
    try t.expect(cmark.cmark_node_parent(doc) == null);
    const paragraph: c_int = 0x8000 | 0x0008;
    var parents = std.ArrayList(c_int).empty;
    defer parents.deinit(t.allocator);
    var quoted: ?*cmark.Node = null;
    const iter = cmark.cmark_iter_new(doc);
    defer cmark.cmark_iter_free(iter);
    while (true) {
        const event = cmark.cmark_iter_next(iter);
        if (event == cmark.EVENT_DONE) break;
        const node = cmark.cmark_iter_get_node(iter);
        if (event != cmark.EVENT_ENTER or cmark.cmark_node_get_type(node) != paragraph) continue;
        const up = cmark.cmark_node_parent(node).?;
        try parents.append(t.allocator, cmark.cmark_node_get_type(up));
        if (quoted == null) quoted = node;
    }
    try t.expectEqualSlices(c_int, &.{ cmark.NODE_BLOCK_QUOTE, cmark.NODE_ITEM, cmark.NODE_DOCUMENT, cmark.NODE_FOOTNOTE_DEFINITION }, parents.items);
    const block = cmark.cmark_node_new_with_mem(cmark.NODE_HTML_BLOCK, mem);
    try t.expectEqual(@as(c_int, 1), cmark.cmark_node_set_literal(block, "<hr id=\"x\">\n"));
    try t.expectEqual(@as(c_int, 1), cmark.cmark_node_insert_after(quoted.?, block));
    const got = cmark.cmark_render_html(doc, cmark.OPT_UNSAFE | cmark.OPT_FOOTNOTES, null);
    defer mem.free(@ptrCast(got));
    try t.expect(std.mem.startsWith(u8, std.mem.span(got), "<blockquote>\n<p>q</p>\n<hr id=\"x\">\n</blockquote>\n"));
}
