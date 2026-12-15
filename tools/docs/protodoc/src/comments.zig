// SPDX-License-Identifier: Apache-2.0
//! The comments of a .proto file, from the source code info of its descriptor (descriptor.zig), as the text of a page.
//!
//! An element's documentation is its leading comment (the block right above it), or, when it has none, its trailing comment (the
//! comment after it on its line, or the block right below it). A detached comment (a block separated from the element by a blank line)
//! is never an element's documentation. The text is the comment as it was written, line for line: protoc has taken off the `//`, and
//! `clean` takes off one space after it (only one, so indentation inside the comment is kept), a `\r` that ended a CRLF line, and the
//! empty lines at the end. Lines are not rewrapped.
//!
//! The package conventions text of a file is the comment block before its `syntax` or `package` statement. A block right above the
//! statement (its leading comment) comes first: `syntax`'s, then `package`'s. Only when neither has one is a detached block taken
//! (one separated from the statement by a blank line): the last before `package`, then the last before `syntax`, the one nearest the
//! statement each time. So a licence header at the top of the file is taken only when the file has no other block there.
//!
//! In a Markdown table cell (`tableCell`) a `|` is written `\|` and a line break is written as a space: a cell is one line.
//! A package page lists each type with the first sentence of its comment (`firstSentence`), one line.
//!
//! A cleaned text may be shorter than the buffer it was allocated in: give `alloc` an arena, as for the rest of protodoc.

const std = @import("std");
const descriptor = @import("descriptor.zig");
const Allocator = std.mem.Allocator;
const Location = descriptor.Location;

/// The path of a file's `syntax` statement in its source code info (FileDescriptorProto field 12).
pub const syntax_path = [_]i32{12};
/// The path of a file's `package` statement (FileDescriptorProto field 2).
pub const package_path = [_]i32{2};

/// The first location of `path`, or null when the source code info has none.
pub fn find(locations: []const Location, path: []const i32) ?*const Location {
    for (locations) |*l| {
        if (std.mem.eql(i32, l.path, path)) return l;
    }
    return null;
}

/// The documentation of the element at `loc`: its leading comment, else its trailing one, cleaned; null when it has neither.
pub fn doc(alloc: Allocator, loc: *const Location) Allocator.Error!?[]u8 {
    for ([_][]const u8{ loc.leading, loc.trailing }) |raw| {
        const text = try clean(alloc, raw);
        if (text.len != 0) return text;
    }
    return null;
}

/// The package conventions text of the file whose source code info is `locations`, or null when it has none.
pub fn conventions(alloc: Allocator, locations: []const Location) Allocator.Error!?[]u8 {
    const syntax = find(locations, &syntax_path);
    const package = find(locations, &package_path);
    const blocks = [_]?[]const u8{ leadingOf(syntax), leadingOf(package), lastDetached(package), lastDetached(syntax) };
    for (blocks) |block| {
        const text = try clean(alloc, block orelse continue);
        if (text.len != 0) return text;
    }
    return null;
}

fn leadingOf(loc: ?*const Location) ?[]const u8 {
    const l = loc orelse return null;
    return l.leading;
}

fn lastDetached(loc: ?*const Location) ?[]const u8 {
    const l = loc orelse return null;
    if (l.detached.len == 0) return null;
    return l.detached[l.detached.len - 1];
}

/// `raw`, a comment as protoc recorded it, as text: per line one leading space and a final `\r` removed, then the empty lines at the
/// end removed; the lines are joined by `\n` with none after the last.
pub fn clean(alloc: Allocator, raw: []const u8) Allocator.Error![]u8 {
    const out = try alloc.alloc(u8, raw.len);
    var n: usize = 0;
    var kept: usize = 0;
    var lines = std.mem.splitScalar(u8, raw, '\n');
    var first = true;
    while (lines.next()) |whole| {
        var line = whole;
        if (std.mem.endsWith(u8, line, "\r")) line = line[0 .. line.len - 1];
        if (std.mem.startsWith(u8, line, " ")) line = line[1..];
        if (!first) {
            out[n] = '\n';
            n += 1;
        }
        first = false;
        @memcpy(out[n..][0..line.len], line);
        n += line.len;
        if (line.len != 0) kept = n;
    }
    return out[0..kept];
}

/// The first sentence of `text` (a cleaned comment) as one line: its first paragraph (its lines up to the first blank one, the blank
/// lines before it skipped), each line's spaces and tabs at either end dropped and the lines joined by one space, cut after the first
/// `.`, `!` or `?` that ends the paragraph or has a space after it. A paragraph with no such mark is whole, and a text of blank lines is
/// empty. An abbreviation is a mark too: `For example, e.g. this` is cut after `e.g.`.
pub fn firstSentence(alloc: Allocator, text: []const u8) Allocator.Error![]u8 {
    // A space between two lines stands for the `\n` that ended the first, so the sentence fits in the text's length.
    const out = try alloc.alloc(u8, text.len);
    var n: usize = 0;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t");
        if (line.len == 0) {
            if (n == 0) continue;
            break;
        }
        if (n != 0) {
            out[n] = ' ';
            n += 1;
        }
        @memcpy(out[n..][0..line.len], line);
        n += line.len;
    }
    for (out[0..n], 0..) |c, i| {
        if ((c == '.' or c == '!' or c == '?') and (i + 1 == n or out[i + 1] == ' ')) return out[0 .. i + 1];
    }
    return out[0..n];
}

/// `text` for a Markdown table cell: `|` as `\|`, each `\n` as a space.
pub fn tableCell(alloc: Allocator, text: []const u8) Allocator.Error![]u8 {
    const out = try alloc.alloc(u8, text.len + std.mem.count(u8, text, "|"));
    var n: usize = 0;
    for (text) |c| {
        switch (c) {
            '|' => {
                out[n] = '\\';
                out[n + 1] = '|';
                n += 2;
            },
            '\n' => {
                out[n] = ' ';
                n += 1;
            },
            else => {
                out[n] = c;
                n += 1;
            },
        }
    }
    return out;
}
