// SPDX-License-Identifier: Apache-2.0
//! The output compare of `docblocks run`: what a block printed against its output fence, byte for byte. Pure: no I/O.
//!
//! The fence holds the bytes (page.zig: each line of the fence and one "\n" after it, so an empty fence means no output). There is no
//! trim, no case fold, no ellipsis, no filter: a byte more or less is a difference, and a missing final newline is one too. When the two
//! differ, `diff` says where, for the report and for a person:
//!
//!     README.md:33: the first line that differs
//!     -hello
//!     +hellp
//!     the whole output, 12 bytes:
//!     hello
//!     hellp
//!
//! The first line names the page line of the first fence line that differs (or the line of the closing fence, when the fence ends
//! first); the `-` line is that line of the fence, the `+` line that line of the output, either `(the fence ends here)` or
//! `(the output ends here)` when there is none, and a line without its newline says so. Then the whole output. A byte that is not part
//! of UTF-8 text is written `\xNN`, so the text can go into the report, which is JSON and UTF-8.

const std = @import("std");
const Allocator = std.mem.Allocator;

const Line = struct { text: []const u8, nl: bool };

/// The lines of `s`: each with its newline, the last without one when `s` does not end in a newline.
fn lines(alloc: Allocator, s: []const u8) Allocator.Error![]const Line {
    var list: std.ArrayList(Line) = .empty;
    var rest = s;
    while (rest.len > 0) {
        if (std.mem.indexOfScalar(u8, rest, '\n')) |k| {
            try list.append(alloc, .{ .text = rest[0..k], .nl = true });
            rest = rest[k + 1 ..];
        } else {
            try list.append(alloc, .{ .text = rest, .nl = false });
            break;
        }
    }
    return list.items;
}

/// Appends `bytes`, each byte that is not part of UTF-8 text as `\xNN`.
fn render(out: *std.ArrayList(u8), alloc: Allocator, bytes: []const u8) Allocator.Error!void {
    var i: usize = 0;
    while (i < bytes.len) {
        const n = std.unicode.utf8ByteSequenceLength(bytes[i]) catch 0;
        if (n > 0 and i + n <= bytes.len and std.unicode.utf8ValidateSlice(bytes[i .. i + n])) {
            try out.appendSlice(alloc, bytes[i .. i + n]);
            i += n;
        } else {
            try out.print(alloc, "\\x{x:0>2}", .{bytes[i]});
            i += 1;
        }
    }
}

/// `bytes` as text: each byte that is not part of UTF-8 text as `\xNN`.
pub fn printable(alloc: Allocator, bytes: []const u8) Allocator.Error![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    try render(&out, alloc, bytes);
    return out.items;
}

fn side(out: *std.ArrayList(u8), alloc: Allocator, mark: []const u8, all: []const Line, i: usize, ends: []const u8) Allocator.Error!void {
    try out.appendSlice(alloc, mark);
    if (i < all.len) {
        try render(out, alloc, all[i].text);
        if (!all[i].nl) try out.appendSlice(alloc, " (no newline at the end)");
    } else {
        try out.appendSlice(alloc, ends);
    }
    try out.append(alloc, '\n');
}

/// Null when `actual` is `expected` byte for byte; else the text above. `file` is the page and `fence_line` the line of the output
/// fence's opening, so that the fence's line i (from 0) is page line fence_line + 1 + i.
pub fn diff(alloc: Allocator, file: []const u8, fence_line: u32, expected: []const u8, actual: []const u8) Allocator.Error!?[]const u8 {
    if (std.mem.eql(u8, expected, actual)) return null;
    const exp = try lines(alloc, expected);
    const act = try lines(alloc, actual);
    var i: usize = 0;
    while (i < exp.len and i < act.len and exp[i].nl == act[i].nl and std.mem.eql(u8, exp[i].text, act[i].text)) i += 1;
    var out: std.ArrayList(u8) = .empty;
    try out.print(alloc, "{s}:{d}: the first line that differs\n", .{ file, fence_line + 1 + i });
    try side(&out, alloc, "-", exp, i, " (the fence ends here)");
    try side(&out, alloc, "+", act, i, " (the output ends here)");
    try out.print(alloc, "the whole output, {d} bytes:\n", .{actual.len});
    try render(&out, alloc, actual);
    if (actual.len > 0 and actual[actual.len - 1] != '\n') try out.append(alloc, '\n');
    return out.items;
}
