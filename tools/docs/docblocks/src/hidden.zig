// SPDX-License-Identifier: Apache-2.0
//! The hidden lines of a page's Mojo blocks: code a block runs with that the page does not show. Pure: no I/O.
//!
//! A hidden-lines comment is an HTML comment block (fence.zig's `Comment`) whose first line reads `<!-- mojo-hidden`. One that ends on
//! the line just before a fence whose info string's first word is `mojo` gives that block its lines before its own; one that starts on
//! the line just after such a fence's closing line gives it its lines after. It is either one line, `<!-- mojo-hidden CODE -->` (CODE
//! without the space around it, none when it is empty), or the marker alone on its first line, code lines (whole, as the page holds
//! them inside the comment's containers), and `-->` on its last line, before which a line of code may stand. GitHub does not show an
//! HTML comment, so the page shows the block clean, and a raw view of the page shows the hidden lines; nothing rewrites the page. Only
//! Mojo has hidden lines: a block of another language that needs code it does not show uses `file=` and `group=`, where the reader
//! sees it.
//!
//! Each hidden line keeps its page line, as the block's own lines do, so that line n of the block's program is line n of the page
//! (mojo.zig). Refused, each at the line it names, so that hidden code never silently runs nowhere:
//!
//! - `hidden-marker`: a comment whose first line spells the marker otherwise (`<!-- mojo_hidden`, `<!-- Mojo-hidden`, any word that
//!   starts with `mojo` in any case), and a `<!-- mojo` line inside another comment, which is part of that one;
//! - `hidden-layout`: text after `-->` on a hidden line, text after the marker on the first line of a comment of more lines, a
//!   comment never closed;
//! - `hidden-orphan`: a comment next to no Mojo block, and one that both follows one Mojo block and precedes another (a blank line on
//!   one side says which it belongs to).
//!
//! Ported from the hidden lines of the README examples tool of the project this repository grew out of
//! (tools/build/readme_examples/examples.zig there, Apache-2.0, as this file is): the same marker, forms, lines and refusals, with the
//! comments as CommonMark finds them (fence.zig) and each refusal a code of the report.

const std = @import("std");
const fence = @import("fence.zig");
const Code = @import("info.zig").Code;
const report = @import("report.zig");
const Allocator = std.mem.Allocator;

pub const MARK = "mojo-hidden";

/// The hidden lines of one fence, each with its page line.
pub const Lines = struct {
    before: []const fence.Line = &.{},
    after: []const fence.Line = &.{},
};

pub const Attached = struct {
    /// For each fence, in the order given: its hidden lines (none for a fence that is not Mojo's).
    lines: []const Lines,
    /// In report order (report.before).
    refusals: []const report.Refusal,
};

/// A comment that holds hidden lines.
const Hidden = struct {
    first: usize,
    last: usize,
    code: []const fence.Line,
};

fn isBlank(s: []const u8) bool {
    for (s) |c| {
        if (c != ' ' and c != '\t') return false;
    }
    return true;
}

/// `s` up to its first space or tab.
fn firstWord(s: []const u8) []const u8 {
    const k = std.mem.indexOfAny(u8, s, " \t") orelse s.len;
    return s[0..k];
}

fn lowerStartsWith(s: []const u8, prefix: []const u8) bool {
    return s.len >= prefix.len and std.ascii.eqlIgnoreCase(s[0..prefix.len], prefix);
}

/// Whether the info string of a fence opens a Mojo block: its first word is `mojo`, whatever follows.
pub fn isMojo(info: []const u8) bool {
    return std.mem.eql(u8, firstWord(info), "mojo");
}

const Reader = struct {
    alloc: Allocator,
    file: []const u8,
    refusals: std.ArrayList(report.Refusal) = .empty,

    /// `attach` reserved room for every refusal: at most one per line of a comment and two more, and one per comment for its place.
    fn refuse(r: *Reader, line: usize, code: Code, message: []const u8) void {
        r.refusals.appendAssumeCapacity(.{ .file = r.file, .line = @intCast(line), .code = @tagName(code), .message = message });
    }

    /// The hidden lines of `c`, or null when it holds none: it is no hidden-lines comment, or one that is never closed.
    fn comment(r: *Reader, c: fence.Comment) Allocator.Error!?Hidden {
        const lines = c.lines;
        // The first line starts with `<!--` (fence.zig); what follows it, without the space around it.
        const body = fence.strip(lines[0].text[4..]);
        const L = MARK.len;
        const marked = std.mem.startsWith(u8, body, MARK) and
            (body.len == L or body[L] == ' ' or body[L] == '\t' or std.mem.startsWith(u8, body[L..], "-->"));
        if (!marked) {
            if (lowerStartsWith(body, "mojo")) {
                r.refuse(c.line, .@"hidden-marker", try std.fmt.allocPrint(r.alloc, "`<!-- {s}`: the hidden-lines marker is exactly `<!-- mojo-hidden`", .{firstWord(body)}));
            }
            // A marker inside this comment is part of it, so its lines would run nowhere.
            for (lines[1..]) |l| {
                const t = fence.strip(l.text);
                if (std.mem.startsWith(u8, t, "<!--") and lowerStartsWith(fence.strip(t[4..]), "mojo")) {
                    r.refuse(l.number, .@"hidden-marker", try std.fmt.allocPrint(r.alloc, "a `<!-- mojo` comment inside the HTML comment opened on line {d}" ++
                        " is part of it and runs nowhere; close that comment with `-->` first", .{c.line}));
                }
            }
            return null;
        }
        const rest = body[L..];
        var code: std.ArrayList(fence.Line) = .empty;
        if (c.close_line != null and c.close_line.? == c.line) {
            // One line: `<!-- mojo-hidden CODE -->`. The line holds the `-->` that closed it, after the marker.
            const end = std.mem.indexOf(u8, rest, "-->").?;
            const text = fence.strip(rest[0..end]);
            if (fence.strip(rest[end + 3 ..]).len > 0) r.refuse(c.line, .@"hidden-layout", "text after `-->` on a mojo-hidden line");
            if (text.len > 0) try code.append(r.alloc, .{ .number = c.line, .text = text });
            return .{ .first = c.line, .last = c.line, .code = code.items };
        }
        if (fence.strip(rest).len > 0) {
            r.refuse(c.line, .@"hidden-layout", "a mojo-hidden comment of more than one line holds nothing after `<!-- mojo-hidden` on its first line");
        }
        const close = c.close_line orelse {
            r.refuse(c.line, .@"hidden-layout", "a mojo-hidden comment is never closed with `-->`");
            return null;
        };
        // The lines between the first and the last, and the code before `-->` on the last when it holds some.
        const last = lines[lines.len - 1];
        const e = std.mem.indexOf(u8, last.text, "-->").?;
        const tail = !isBlank(last.text[0..e]);
        const inner = lines[1 .. lines.len - 1];
        const all = try r.alloc.alloc(fence.Line, inner.len + @intFromBool(tail));
        @memcpy(all[0..inner.len], inner);
        if (tail) all[inner.len] = .{ .number = close, .text = last.text[0..e] };
        if (fence.strip(last.text[e + 3 ..]).len > 0) r.refuse(close, .@"hidden-layout", "text after `-->` on a mojo-hidden line");
        return .{ .first = c.line, .last = close, .code = all };
    }
};

/// The hidden lines of each of `fences` (fence.findAll) from `comments`, and the refusals of the comments, each naming `file`.
pub fn attach(alloc: Allocator, file: []const u8, fences: []const fence.Fence, comments: []const fence.Comment) Allocator.Error!Attached {
    var room: usize = 0;
    for (comments) |c| room += c.lines.len + 3;
    var r = Reader{ .alloc = alloc, .file = file, .refusals = try std.ArrayList(report.Refusal).initCapacity(alloc, room) };
    var hidden: std.ArrayList(Hidden) = .empty;
    for (comments) |c| {
        if (try r.comment(c)) |h| try hidden.append(alloc, h);
    }
    const used = try alloc.alloc(bool, hidden.items.len);
    @memset(used, false);
    const out = try alloc.alloc(Lines, fences.len);
    for (fences, out) |f, *o| {
        o.* = .{};
        if (!isMojo(f.info)) continue;
        for (hidden.items, used) |h, *u| {
            if (h.last + 1 == f.line) {
                // Fences come in page order, so a comment that follows an earlier block is used by now.
                if (u.*) r.refuse(h.first, .@"hidden-orphan", "a mojo-hidden comment both follows one block and precedes another;" ++
                    " put a blank line on one side");
                u.* = true;
                o.before = h.code;
            }
            if (f.close_line != null and h.first == f.close_line.? + 1) {
                u.* = true;
                o.after = h.code;
            }
        }
    }
    for (hidden.items, used) |h, u| {
        if (!u) r.refuse(h.first, .@"hidden-orphan", "a mojo-hidden comment must end on the line just before a ```mojo fence or start" ++
            " on the line just after its closing fence; this one runs nowhere");
    }
    std.mem.sort(report.Refusal, r.refusals.items, {}, report.before);
    return .{ .lines = out, .refusals = r.refusals.items };
}
