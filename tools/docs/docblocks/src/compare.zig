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
const report = @import("report.zig");
const Allocator = std.mem.Allocator;
const Sink = report.Sink;

const Line = struct { text: []const u8, nl: bool };

/// The lines of a text, one at a time: each with its newline, the last without one when the text does not end in a newline.
const Lines = struct {
    rest: []const u8,

    fn next(l: *Lines) ?Line {
        if (l.rest.len == 0) return null;
        if (std.mem.indexOfScalar(u8, l.rest, '\n')) |k| {
            const line: Line = .{ .text = l.rest[0..k], .nl = true };
            l.rest = l.rest[k + 1 ..];
            return line;
        }
        const line: Line = .{ .text = l.rest, .nl = false };
        l.rest = "";
        return line;
    }
};

/// Puts `bytes`, each byte that is not part of UTF-8 text as `\xNN`.
fn render(s: *Sink, bytes: []const u8) void {
    const hex = "0123456789abcdef";
    var i: usize = 0;
    while (i < bytes.len) {
        const n = std.unicode.utf8ByteSequenceLength(bytes[i]) catch 0;
        if (n > 0 and i + n <= bytes.len and std.unicode.utf8ValidateSlice(bytes[i .. i + n])) {
            s.put(bytes[i .. i + n]);
            i += n;
        } else {
            const escaped = [4]u8{ '\\', 'x', hex[bytes[i] >> 4], hex[bytes[i] & 15] };
            s.put(&escaped);
            i += 1;
        }
    }
}

/// `bytes` as text: each byte that is not part of UTF-8 text as `\xNN`.
pub fn printable(alloc: Allocator, bytes: []const u8) Allocator.Error![]const u8 {
    var count: Sink = .{ .buf = null };
    render(&count, bytes);
    const buf = try alloc.alloc(u8, count.n);
    var fill: Sink = .{ .buf = buf };
    render(&fill, bytes);
    return buf;
}

/// The decimal digits of `n`.
fn decimal(s: *Sink, n: usize) void {
    var digits: [20]u8 = undefined;
    var i: usize = digits.len;
    var v = n;
    while (true) {
        i -= 1;
        digits[i] = '0' + @as(u8, @intCast(v % 10));
        v /= 10;
        if (v == 0) break;
    }
    s.put(digits[i..]);
}

fn side(s: *Sink, mark: []const u8, line: ?Line, ends: []const u8) void {
    s.put(mark);
    if (line) |l| {
        render(s, l.text);
        if (!l.nl) s.put(" (no newline at the end)");
    } else {
        s.put(ends);
    }
    s.put("\n");
}

/// Where the two texts part: the index of the first line that differs, and that line of each (null past its end).
const Parting = struct { index: usize, expected: ?Line, actual: ?Line };

fn parting(expected: []const u8, actual: []const u8) Parting {
    var exp: Lines = .{ .rest = expected };
    var act: Lines = .{ .rest = actual };
    var i: usize = 0;
    while (true) : (i += 1) {
        const e = exp.next();
        const a = act.next();
        if (e != null and a != null and e.?.nl == a.?.nl and std.mem.eql(u8, e.?.text, a.?.text)) continue;
        return .{ .index = i, .expected = e, .actual = a };
    }
}

fn write(s: *Sink, file: []const u8, line: usize, at: Parting, actual: []const u8) void {
    s.put(file);
    s.put(":");
    decimal(s, line);
    s.put(": the first line that differs\n");
    side(s, "-", at.expected, " (the fence ends here)");
    side(s, "+", at.actual, " (the output ends here)");
    s.put("the whole output, ");
    decimal(s, actual.len);
    s.put(" bytes:\n");
    render(s, actual);
    if (actual.len > 0 and actual[actual.len - 1] != '\n') s.put("\n");
}

/// Null when `actual` is `expected` byte for byte; else the text above. `file` is the page and `fence_line` the line of the output
/// fence's opening, so that the fence's line i (from 0) is page line fence_line + 1 + i.
pub fn diff(alloc: Allocator, file: []const u8, fence_line: u32, expected: []const u8, actual: []const u8) Allocator.Error!?[]const u8 {
    if (std.mem.eql(u8, expected, actual)) return null;
    const at = parting(expected, actual);
    const line = @as(usize, fence_line) + 1 + at.index;
    var count: Sink = .{ .buf = null };
    write(&count, file, line, at, actual);
    const buf = try alloc.alloc(u8, count.n);
    var fill: Sink = .{ .buf = buf };
    write(&fill, file, line, at, actual);
    return buf;
}
