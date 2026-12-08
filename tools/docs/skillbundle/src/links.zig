// SPDX-License-Identifier: Apache-2.0
//! The links of a SKILL.md body, and where a link may point inside a bundle.
//!
//! `find` reads the body line by line, each ending at `\n` or `\r\n`. It skips fenced code (a line of three or more backticks or tildes, up to three spaces in, to a
//! closing fence of the same character at least as long, or to the end) and code spans (a run of backticks to the next run of the same
//! length on the line). It finds each inline link and image, `[text](dest)` and `![alt](dest)`, with the destination written plain (to
//! the first space, or the `)` that balances the `(`) or in `<...>`, and each link reference definition, a line `[label]: dest` up to three
//! spaces in. A link whose text wraps to the next line is not found; the assembler writes each link on one line.
//!
//! `place` says what a destination is: one to leave alone (empty, a `#` anchor, or with a scheme such as `https:` or `mailto:`), or a path
//! inside the bundle. A path is percent-decoded, its `#` fragment and `?` query dropped, and it is in place only when it is
//! `references/<file>`, `examples/<file>`, or `references/<directory>/index.md` (the API index): the Agent Skills specification keeps
//! references one level deep, and the design adds the index.

const std = @import("std");
const Allocator = std.mem.Allocator;

/// A destination as the body writes it, and its line in SKILL.md.
pub const Link = struct { dest: []const u8, line: u32 };

/// The links of `body`, whose first line is line `first` of SKILL.md, in the order they are written.
pub fn find(alloc: Allocator, body: []const u8, first: u32) Allocator.Error![]Link {
    var out: std.ArrayList(Link) = .empty;
    var lines = std.mem.splitScalar(u8, body, '\n');
    var n = first;
    // The fence a code block was opened with: its character and length.
    var fence: ?struct { c: u8, len: usize } = null;
    while (lines.next()) |raw| : (n += 1) {
        // A line ends at `\n` or `\r\n`: the `\r` is no part of a destination or of a closing fence.
        const line = std.mem.trimRight(u8, raw, "\r");
        const lead = leadingSpaces(line);
        const rest = line[lead..];
        const run = if (lead <= 3 and rest.len > 0 and (rest[0] == '`' or rest[0] == '~')) runOf(rest, rest[0]) else 0;
        if (fence) |f| {
            if (run >= f.len and rest[0] == f.c and std.mem.trim(u8, rest[run..], " \t").len == 0) fence = null;
            continue;
        }
        if (run >= 3 and !(rest[0] == '`' and std.mem.indexOfScalar(u8, rest[run..], '`') != null)) {
            fence = .{ .c = rest[0], .len = run };
            continue;
        }
        if (lead <= 3 and rest.len > 0 and rest[0] == '[') {
            if (definition(rest)) |dest| {
                try out.append(alloc, .{ .dest = dest, .line = n });
                continue;
            }
        }
        try inline_(alloc, &out, line, n);
    }
    return out.items;
}

fn leadingSpaces(line: []const u8) usize {
    var i: usize = 0;
    while (i < line.len and line[i] == ' ') i += 1;
    return i;
}

fn runOf(s: []const u8, c: u8) usize {
    var i: usize = 0;
    while (i < s.len and s[i] == c) i += 1;
    return i;
}

/// The destination of a link reference definition `[label]: dest`, or null when `line` is not one.
fn definition(line: []const u8) ?[]const u8 {
    const close = std.mem.indexOf(u8, line, "]:") orelse return null;
    if (close < 2 or line[1] == '^' or std.mem.indexOfScalar(u8, line[1..close], ']') != null) return null;
    const after = std.mem.trimLeft(u8, line[close + 2 ..], " \t");
    if (after.len == 0) return null;
    if (after[0] == '<') {
        const end = std.mem.indexOfScalar(u8, after, '>') orelse return null;
        return after[1..end];
    }
    const end = std.mem.indexOfAny(u8, after, " \t") orelse after.len;
    return after[0..end];
}

/// The inline links of one line, outside code spans.
fn inline_(alloc: Allocator, out: *std.ArrayList(Link), line: []const u8, n: u32) Allocator.Error!void {
    var i: usize = 0;
    // The `[` opened and not yet closed: a `](` closes a link text only when one is open.
    var open: usize = 0;
    while (i < line.len) {
        const c = line[i];
        if (c == '\\') {
            i += 2;
            continue;
        }
        if (c == '`') {
            const run = runOf(line[i..], '`');
            i = closeSpan(line, i + run, run) orelse i + run;
            continue;
        }
        if (c == '[') open += 1;
        if (c == ']' and open > 0) {
            open -= 1;
            if (open == 0 and i + 1 < line.len and line[i + 1] == '(') {
                if (destination(line[i + 2 ..])) |d| {
                    try out.append(alloc, .{ .dest = d.dest, .line = n });
                    i += 2 + d.used;
                    continue;
                }
            }
        }
        i += 1;
    }
}

/// Where the code span opened by a run of `run` backticks ending at `from` closes (the index after its closing run), or null when it
/// does not close on the line.
fn closeSpan(line: []const u8, from: usize, run: usize) ?usize {
    var j = from;
    while (j < line.len) {
        if (line[j] != '`') {
            j += 1;
            continue;
        }
        const r = runOf(line[j..], '`');
        if (r == run) return j + r;
        j += r;
    }
    return null;
}

const Dest = struct { dest: []const u8, used: usize };

/// The destination at the start of `s` (the text after `](`), and how many bytes up to and with its `)`; null when there is no `)`.
fn destination(s: []const u8) ?Dest {
    var i: usize = 0;
    while (i < s.len and s[i] == ' ') i += 1;
    if (i < s.len and s[i] == '<') {
        const end = std.mem.indexOfScalarPos(u8, s, i, '>') orelse return null;
        const close = std.mem.indexOfScalarPos(u8, s, end, ')') orelse return null;
        return .{ .dest = s[i + 1 .. end], .used = close + 1 };
    }
    const start = i;
    var depth: usize = 0;
    while (i < s.len) : (i += 1) {
        switch (s[i]) {
            '\\' => i += 1,
            '(' => depth += 1,
            ')' => {
                if (depth == 0) return .{ .dest = s[start..i], .used = i + 1 };
                depth -= 1;
            },
            ' ', '\t' => {
                const close = std.mem.indexOfScalarPos(u8, s, i, ')') orelse return null;
                return .{ .dest = s[start..i], .used = close + 1 };
            },
            else => {},
        }
    }
    return null;
}

/// What a destination is.
pub const Place = union(enum) {
    /// Not a path in the bundle: empty, an anchor, or a URL with a scheme.
    skip,
    /// A path outside where a link may point, and why.
    outside: []const u8,
    /// A path where a link may point: the file it names, relative to the bundle.
    target: []const u8,
};

fn hasScheme(dest: []const u8) bool {
    const colon = std.mem.indexOfScalar(u8, dest, ':') orelse return false;
    if (colon == 0 or !std.ascii.isAlphabetic(dest[0])) return false;
    for (dest[1..colon]) |c| {
        if (!std.ascii.isAlphanumeric(c) and c != '+' and c != '.' and c != '-') return false;
    }
    return true;
}

/// The value of the hex digit `c`.
fn hexValue(c: u8) u8 {
    return if (c <= '9') c - '0' else (c | 0x20) - 'a' + 10;
}

/// `s` with each `%XX` decoded; null when a `%` is not followed by two hex digits.
fn decode(alloc: Allocator, s: []const u8) Allocator.Error!?[]u8 {
    const out = try alloc.alloc(u8, s.len);
    var i: usize = 0;
    var n: usize = 0;
    while (i < s.len) : (n += 1) {
        if (s[i] != '%') {
            out[n] = s[i];
            i += 1;
            continue;
        }
        if (i + 3 > s.len or !std.ascii.isHex(s[i + 1]) or !std.ascii.isHex(s[i + 2])) return null;
        out[n] = hexValue(s[i + 1]) * 16 + hexValue(s[i + 2]);
        i += 3;
    }
    return out[0..n];
}

const where = "a link points at references/<file>, examples/<file> or references/<directory>/index.md";

/// What `dest` is (see the file comment).
pub fn place(alloc: Allocator, dest: []const u8) Allocator.Error!Place {
    if (dest.len == 0 or dest[0] == '#' or hasScheme(dest)) return .skip;
    const end = std.mem.indexOfAny(u8, dest, "#?") orelse dest.len;
    const path = try decode(alloc, dest[0..end]) orelse return .{ .outside = "a `%` not followed by two hex digits" };
    if (path.len == 0) return .skip;
    if (path[0] == '/') return .{ .outside = "an absolute path; " ++ where };
    var parts: [4][]const u8 = undefined;
    var count: usize = 0;
    var it = std.mem.splitScalar(u8, path, '/');
    while (it.next()) |part| {
        if (part.len == 0 or std.mem.eql(u8, part, ".") or std.mem.eql(u8, part, "..")) return .{ .outside = "a path with an empty, `.` or `..` part; " ++ where };
        if (count == parts.len) return .{ .outside = "more than one level down; " ++ where };
        parts[count] = part;
        count += 1;
    }
    const top = parts[0];
    const refs = std.mem.eql(u8, top, "references");
    if (!refs and !std.mem.eql(u8, top, "examples")) return .{ .outside = "not under references/ or examples/; " ++ where };
    if (count == 2) return .{ .target = path };
    if (count == 3 and refs and std.mem.eql(u8, parts[2], "index.md")) return .{ .target = path };
    if (count == 1) return .{ .outside = "a directory, not a file; " ++ where };
    return .{ .outside = "more than one level down; " ++ where };
}
