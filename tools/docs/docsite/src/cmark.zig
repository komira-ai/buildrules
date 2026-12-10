// SPDX-License-Identifier: Apache-2.0
//! The part of cmark-gfm's C interface (src/cmark-gfm.h, src/cmark-gfm-extension_api.h, src/registry.h and
//! extensions/cmark-gfm-core-extensions.h of github/cmark-gfm 0.29.0.gfm.14) that docsite calls, declared by hand. The library is
//! //third_party/cmark-gfm:cmark-gfm, a static archive the pinned zig builds; this module names it in `c_libs`, so everything that imports
//! the module links it.
//!
//! Nothing here allocates through Zig. cmark-gfm allocates with its default allocator (calloc, realloc and free of the libc), which aborts
//! the process when memory runs out instead of returning null: so every function below that returns a node, a parser, an iterator or a
//! string is declared to return a pointer that is never null, and none of them is checked. Each object is freed by the function named
//! beside it.
//!
//! The constants are the values of the header's enums and #defines; cmark_test.zig holds the ones docsite's output depends on to what the
//! library does with them.

/// A parser (cmark_parser_free).
pub const Parser = opaque {};
/// A node of a document; the document is freed by cmark_node_free of its root, a node unlinked from it by its own.
pub const Node = opaque {};
/// A walk over a tree (cmark_iter_free).
pub const Iter = opaque {};
pub const SyntaxExtension = opaque {};

/// cmark_mem: the allocator of the library. Memory a function returns is freed by `free` of the default one.
pub const Mem = extern struct {
    calloc: *const fn (usize, usize) callconv(.c) ?*anyopaque,
    realloc: *const fn (?*anyopaque, usize) callconv(.c) ?*anyopaque,
    free: *const fn (?*anyopaque) callconv(.c) void,
};

/// cmark_llist: a singly linked list (cmark_llist_free frees the cells, not what they point to).
pub const LList = extern struct {
    next: ?*LList,
    /// Never null in the lists of extensions docsite reads.
    data: *anyopaque,
};

// cmark_node_type.
const type_block: c_int = 0x8000;
const type_inline: c_int = 0x8000 | 0x4000;
pub const NODE_DOCUMENT: c_int = type_block | 0x0001;
pub const NODE_BLOCK_QUOTE: c_int = type_block | 0x0002;
pub const NODE_ITEM: c_int = type_block | 0x0004;
pub const NODE_CODE_BLOCK: c_int = type_block | 0x0005;
pub const NODE_HTML_BLOCK: c_int = type_block | 0x0006;
pub const NODE_PARAGRAPH: c_int = type_block | 0x0008;
pub const NODE_HEADING: c_int = type_block | 0x0009;
pub const NODE_FOOTNOTE_DEFINITION: c_int = type_block | 0x000b;
pub const NODE_TEXT: c_int = type_inline | 0x0001;
pub const NODE_SOFTBREAK: c_int = type_inline | 0x0002;
pub const NODE_LINEBREAK: c_int = type_inline | 0x0003;
pub const NODE_CODE: c_int = type_inline | 0x0004;
pub const NODE_LINK: c_int = type_inline | 0x0009;
pub const NODE_IMAGE: c_int = type_inline | 0x000a;

// cmark_event_type.
pub const EVENT_DONE: c_int = 1;
pub const EVENT_ENTER: c_int = 2;
pub const EVENT_EXIT: c_int = 3;

// Options (CMARK_OPT_*).
/// Footnote definitions and references.
pub const OPT_FOOTNOTES: c_int = 1 << 13;
/// Raw HTML and dangerous links are rendered, not replaced by a comment.
pub const OPT_UNSAFE: c_int = 1 << 17;

pub extern fn cmark_version_string() [*:0]const u8;
pub extern fn cmark_get_default_mem_allocator() *Mem;

/// Registers table, strikethrough, autolink, tagfilter and tasklist, once per process.
pub extern fn cmark_gfm_core_extensions_ensure_registered() void;
/// Every registered extension (cmark_llist_free); null when none is.
pub extern fn cmark_list_syntax_extensions(mem: *Mem) ?*LList;
pub extern fn cmark_llist_free(mem: *Mem, head: ?*LList) void;

pub extern fn cmark_parser_new(options: c_int) *Parser;
pub extern fn cmark_parser_free(parser: *Parser) void;
pub extern fn cmark_parser_attach_syntax_extension(parser: *Parser, extension: *SyntaxExtension) c_int;
/// The extensions attached to the parser, owned by it.
pub extern fn cmark_parser_get_syntax_extensions(parser: *Parser) ?*LList;
pub extern fn cmark_parser_feed(parser: *Parser, buffer: [*]const u8, len: usize) void;
/// The document (cmark_node_free).
pub extern fn cmark_parser_finish(parser: *Parser) *Node;

/// The HTML of `root` and everything under it, NUL-terminated (`free` of the default allocator).
pub extern fn cmark_render_html(root: *Node, options: c_int, extensions: ?*LList) [*:0]u8;

pub extern fn cmark_iter_new(root: *Node) *Iter;
pub extern fn cmark_iter_free(iter: *Iter) void;
pub extern fn cmark_iter_next(iter: *Iter) c_int;
pub extern fn cmark_iter_get_node(iter: *Iter) *Node;
/// Moves the walk to `current` with `event`: EXIT on a node skips what is under it.
pub extern fn cmark_iter_reset(iter: *Iter, current: *Node, event: c_int) void;

pub extern fn cmark_node_get_type(node: *Node) c_int;
/// The text of a text, code, HTML or code block node (owned by the node). Not for other nodes: they have none.
pub extern fn cmark_node_get_literal(node: *Node) [*:0]const u8;
/// The info string of a code block, backslash escapes and entities decoded (owned by the node).
pub extern fn cmark_node_get_fence_info(node: *Node) [*:0]const u8;
/// Whether a code block is fenced (1) or indented (0); the out-parameters are the fence's length, indentation and character.
pub extern fn cmark_node_get_fenced(node: *Node, length: *c_int, offset: *c_int, character: *u8) c_int;
pub extern fn cmark_node_get_start_line(node: *Node) c_int;
/// The level of a heading, 1 to 6; 0 for any other node.
pub extern fn cmark_node_get_heading_level(node: *Node) c_int;
/// The destination of a link or an image, entities and backslash escapes decoded (owned by the node). Not for other nodes: they have none.
pub extern fn cmark_node_get_url(node: *Node) [*:0]const u8;
/// Copies `url` into a link or an image as its destination; 1 on success, 0 for any other node.
pub extern fn cmark_node_set_url(node: *Node, url: [*:0]const u8) c_int;
pub extern fn cmark_node_new_with_mem(node_type: c_int, mem: *Mem) *Node;
/// Copies `content` into the node; 1 on success, 0 for a node that has no literal.
pub extern fn cmark_node_set_literal(node: *Node, content: [*:0]const u8) c_int;
/// Links `sibling` in before `node`; 1 on success, 0 when the parent cannot hold it.
pub extern fn cmark_node_insert_before(node: *Node, sibling: *Node) c_int;
/// Links `sibling` in after `node`; 1 on success, 0 when the parent cannot hold it.
pub extern fn cmark_node_insert_after(node: *Node, sibling: *Node) c_int;
/// The node `node` is under; null for the document.
pub extern fn cmark_node_parent(node: *Node) ?*Node;
/// Unlinks the node and frees it and everything under it.
pub extern fn cmark_node_free(node: *Node) void;
