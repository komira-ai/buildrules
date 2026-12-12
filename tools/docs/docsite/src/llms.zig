// SPDX-License-Identifier: Apache-2.0
//! llms.txt and llms-full.txt: the two files an agent reads first, written by the rules of the llms.txt proposal (llmstxt.org) and of
//! the docs design. Pure: the pages, their raw twins and the example files are given (dist.zig); nothing is read or written here.
//!
//! llms.txt:
//!
//!     # <name>
//!
//!     > <summary>
//!
//!     Base URL: https://<domain>/
//!
//!     ## <section>
//!
//!     - [<title>](https://<domain>/<raw path>): <note>
//!
//! Line 1 is the H1, line 3 the blockquote, line 5 the Base URL. Then the sections that are not optional, in the order of docs.toml,
//! then `## Reference` (the reference pages), `## Skills` (the skills, each by its name, the URL of its `SKILL.md` and its
//! `use_when`), and one `## Optional` that holds the pages of every
//! `optional = true` section, in the order of docs.toml; a section with no page is not written. Each page is a line of its title (its
//! H1, with `\`, `[` and `]` escaped by a `\`), the URL of its raw twin (twin.zig, `url`), and its note: the section's `note` when it
//! has one, else the first sentence of the page's first paragraph cut at 160 characters (`note`), white space collapsed to single
//! spaces; a page with neither has no `: <note>`. Sections are a blank line apart; the file ends with one line ending.
//!
//! llms-full.txt is `# <name>: the docs in one file`, the blockquote, and each page of llms.txt in the same order, the skills left out (a
//! skill is not a page: an agent installs its tree or tarball, and its SKILL.md starts with front matter, which llms-lint refuses after a
//! page marker): a line
//! `<!-- <its URL> -->`, its raw twin whole (and a line ending when the twin has none at its end), then each example file the page links
//! to that is text (UTF-8, no NUL byte; a picture helps no agent), in the order the page first links each: a blank line,
//! `<!-- file: <its path from the tree's root> -->` and the file in a fence of backticks one longer than the longest run of backticks in
//! it (three at least), its info string the file's extension when that is letters and digits. Pages are apart by a blank line, `---`
//! and a blank line. A page `[pages] exclude` names is in neither file: site.zig leaves it out of the site.

const std = @import("std");
const twin = @import("twin.zig");
const Allocator = std.mem.Allocator;

/// A file an item links to, for llms-full.txt: its path from the tree's root and its bytes.
pub const File = struct { path: []const u8, bytes: []const u8 };

/// A line of llms.txt and a page of llms-full.txt.
pub const Item = struct {
    title: []const u8,
    /// Its URL path from `/`: its raw twin's (`/docs/x.md`).
    path: []const u8,
    /// Its note, as llms.txt writes it after collapsing its white space; empty for none.
    note: []const u8,
    /// Its raw twin, which llms-full.txt holds whole.
    text: []const u8,
    /// The example files it links to that llms-full.txt holds after it, in order.
    files: []const File = &.{},
};

pub const Section = struct { name: []const u8, items: []const Item };

/// What the two files are written from.
pub const Input = struct {
    name: []const u8,
    summary: []const u8,
    domain: []const u8,
    /// The sections that are not optional, in the order of docs.toml.
    sections: []const Section,
    /// The reference pages (render is given none yet, tools/docs/README.md, so dist.zig passes none) and the skills, which llms.txt
    /// lists and llms-full.txt leaves out.
    reference: []const Item = &.{},
    skills: []const Item = &.{},
    /// The pages of every optional section, in the order of docs.toml.
    optional: []const Item = &.{},
};

/// The sections of `in` in the order both files list them, each with a name.
fn ordered(alloc: Allocator, in: Input) Allocator.Error![]const Section {
    var out = try std.ArrayList(Section).initCapacity(alloc, in.sections.len + 3);
    out.appendSliceAssumeCapacity(in.sections);
    out.appendAssumeCapacity(.{ .name = "Reference", .items = in.reference });
    out.appendAssumeCapacity(.{ .name = "Skills", .items = in.skills });
    out.appendAssumeCapacity(.{ .name = "Optional", .items = in.optional });
    return out.items;
}

/// llms.txt of `in`.
pub fn index(alloc: Allocator, in: Input) Allocator.Error![]u8 {
    var w = std.Io.Writer.Allocating.init(alloc);
    writeIndex(&w.writer, alloc, in) catch return error.OutOfMemory;
    return w.written();
}

/// llms.txt of `in`, written to `w`; `index` gives it as bytes.
pub fn writeIndex(w: *std.Io.Writer, alloc: Allocator, in: Input) (std.Io.Writer.Error || Allocator.Error)!void {
    try w.print("# {s}\n\n> {s}\n\nBase URL: https://{s}/\n", .{ in.name, try collapse(alloc, in.summary), in.domain });
    for (try ordered(alloc, in)) |s| {
        if (s.items.len == 0) continue;
        try w.print("\n## {s}\n\n", .{s.name});
        for (s.items) |item| {
            try w.writeAll("- [");
            for (item.title) |c| {
                if (c == '\\' or c == '[' or c == ']') try w.writeByte('\\');
                try w.writeByte(c);
            }
            try w.print("]({s})", .{try twin.url(alloc, in.domain, item.path)});
            const said = try collapse(alloc, item.note);
            if (said.len > 0) try w.print(": {s}", .{said});
            try w.writeByte('\n');
        }
    }
}

/// llms-full.txt of `in`.
pub fn full(alloc: Allocator, in: Input) Allocator.Error![]u8 {
    var w = std.Io.Writer.Allocating.init(alloc);
    writeFull(&w.writer, alloc, in) catch return error.OutOfMemory;
    return w.written();
}

/// llms-full.txt of `in`, written to `w`; `full` gives it as bytes.
pub fn writeFull(w: *std.Io.Writer, alloc: Allocator, in: Input) (std.Io.Writer.Error || Allocator.Error)!void {
    try w.print("# {s}: the docs in one file\n\n> {s}\n", .{ in.name, try collapse(alloc, in.summary) });
    var pages = in;
    pages.skills = &.{};
    var first = true;
    for (try ordered(alloc, pages)) |s| {
        for (s.items) |item| {
            if (!first) try w.writeAll("\n---\n");
            first = false;
            try w.print("\n<!-- {s} -->\n", .{try twin.url(alloc, in.domain, item.path)});
            try withEnd(w, item.text);
            for (item.files) |f| {
                const fence = try fenceOf(alloc, f.bytes);
                try w.print("\n<!-- file: {s} -->\n{s}{s}\n", .{ f.path, fence, extension(f.path) });
                try withEnd(w, f.bytes);
                try w.print("{s}\n", .{fence});
            }
        }
    }
}

/// Writes `bytes`, and a line ending after them when they do not end in one.
fn withEnd(w: *std.Io.Writer, bytes: []const u8) std.Io.Writer.Error!void {
    try w.writeAll(bytes);
    if (!std.mem.endsWith(u8, bytes, "\n")) try w.writeByte('\n');
}

/// A fence of backticks for `bytes`: one longer than the longest run of backticks in them, three at least.
fn fenceOf(alloc: Allocator, bytes: []const u8) Allocator.Error![]const u8 {
    var longest: usize = 2;
    var run: usize = 0;
    for (bytes) |c| {
        run = if (c == '`') run + 1 else 0;
        longest = @max(longest, run);
    }
    const fence = try alloc.alloc(u8, longest + 1);
    @memset(fence, '`');
    return fence;
}

/// The extension of the file `path` when it is one or more letters and digits (`toml`, `sh`), else empty.
fn extension(path: []const u8) []const u8 {
    const base = std.fs.path.basename(path);
    const dot = std.mem.lastIndexOfScalar(u8, base, '.') orelse return "";
    const ext = base[dot + 1 ..];
    if (ext.len == 0) return "";
    for (ext) |c| {
        if (!std.ascii.isAlphanumeric(c)) return "";
    }
    return ext;
}

/// Whether llms-full.txt holds `bytes` of an example file: text, UTF-8 with no NUL byte.
pub fn isText(bytes: []const u8) bool {
    return std.unicode.utf8ValidateSlice(bytes) and std.mem.indexOfScalar(u8, bytes, 0) == null;
}

/// `s` with each run of spaces, tabs and line endings made one space, and none at either end.
pub fn collapse(alloc: Allocator, s: []const u8) Allocator.Error![]const u8 {
    var out = std.ArrayList(u8).empty;
    var words = std.mem.tokenizeAny(u8, s, " \t\r\n");
    while (words.next()) |word| {
        if (out.items.len > 0) try out.append(alloc, ' ');
        try out.appendSlice(alloc, word);
    }
    return out.items;
}

/// The longest note, in characters.
pub const note_max = 160;

/// The note of a page whose first paragraph is `text`: its white space collapsed, then its first sentence (up to and with the first `.`,
/// `!` or `?` that ends the text or has a space after it), then its first 160 characters, less white space at the end.
pub fn note(alloc: Allocator, text: []const u8) Allocator.Error![]const u8 {
    const flat = try collapse(alloc, text);
    var end = flat.len;
    for (flat, 0..) |c, i| {
        if ((c == '.' or c == '!' or c == '?') and (i + 1 == flat.len or flat[i + 1] == ' ')) {
            end = i + 1;
            break;
        }
    }
    // The byte where the 161st character starts, if there is one: the start of a character is a byte that does not continue one.
    var chars: usize = 0;
    for (flat[0..end], 0..) |c, i| {
        if (c & 0xc0 == 0x80) continue;
        if (chars == note_max) {
            end = i;
            break;
        }
        chars += 1;
    }
    return std.mem.trimRight(u8, flat[0..end], " ");
}
