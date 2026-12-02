//! One script of the conformance data, as starlark-rust's harness reads it (starlark/src/assert/conformance.rs and starlark/src/tests/go.rs at the
//! pinned commit), with the expected errors read as starlark-go reads them:
//!
//!   - the script's lines are Rust's `str::lines` (split at each newline; a carriage return before a newline is left out);
//!   - a line holding a substring that exclusions.tsv lists for the script is dropped (go.rs, `ignore_bad_lines`);
//!   - a line that is exactly `---` ends a chunk; `---` anywhere else in a line (a string, a comment) is code;
//!   - a line holding `###` is the chunk's expected error: what follows it is one quoted string, `"..."` (Go's double-quoted form, of which
//!     the scripts use the escapes `\\` and `\"`) or `` `...` `` (raw), whose text is a pattern (regex.zig). A chunk holds at most one;
//!   - the entries of tolerated.tsv for the script name chunks in order, as `conformance_except` does (`tolerate`).

const std = @import("std");
const regex = @import("regex.zig");
const text = @import("text.zig");

pub const Expect = struct {
    /// The script's line the marker is on.
    line: usize,
    /// The pattern as the script spells it, inside its quotes, unescaped.
    source: []const u8,
    pattern: regex.Pattern,
};

pub const Chunk = struct {
    /// 1 for the script's first chunk.
    index: usize,
    /// The script's line the chunk starts at: 1, or the line after its `---`.
    start: usize,
    /// The chunk's lines that are not dropped, each with its newline: the file the interpreter is given.
    code: []const u8,
    expect: ?Expect = null,
    /// The substring of the tolerated.tsv entry that names this chunk.
    tolerated: ?[]const u8 = null,
};

/// The chunks of the script `name` (for messages) whose bytes are `bytes`, without the lines that hold one of `drops`.
pub fn split(a: std.mem.Allocator, name: []const u8, bytes: []const u8, drops: []const []const u8, d: *text.Diag) text.Error![]Chunk {
    var chunks: std.ArrayList(Chunk) = .empty;
    var code: std.ArrayList(u8) = .empty;
    var expect: ?Expect = null;
    var start: usize = 1;
    var number: usize = 0;
    var rest = bytes;
    while (rest.len != 0) {
        number += 1;
        var line = rest;
        rest = rest[rest.len..];
        if (std.mem.indexOfScalar(u8, line, '\n')) |nl| {
            rest = line[nl + 1 ..];
            line = line[0..nl];
            if (std.mem.endsWith(u8, line, "\r")) line = line[0 .. line.len - 1];
        }
        if (dropped(line, drops)) continue;
        if (std.mem.eql(u8, line, "---")) {
            try chunks.append(a, .{ .index = chunks.items.len + 1, .start = start, .code = try code.toOwnedSlice(a), .expect = expect });
            expect = null;
            start = number + 1;
            continue;
        }
        if (std.mem.indexOf(u8, line, "###")) |at| {
            if (expect) |first| return d.fail("{s}:{d}: a second expected error in the chunk whose expected error is on line {d}", .{ name, number, first.line });
            expect = try marker(a, name, number, line[at + 3 ..], d);
        }
        try code.ensureUnusedCapacity(a, line.len + 1);
        code.appendSliceAssumeCapacity(line);
        code.appendAssumeCapacity('\n');
    }
    try chunks.append(a, .{ .index = chunks.items.len + 1, .start = start, .code = try code.toOwnedSlice(a), .expect = expect });
    return chunks.toOwnedSlice(a);
}

fn dropped(line: []const u8, drops: []const []const u8) bool {
    for (drops) |s| {
        if (std.mem.indexOf(u8, line, s) != null) return true;
    }
    return false;
}

/// The expected error written after `###` on line `number`.
fn marker(a: std.mem.Allocator, name: []const u8, number: usize, after: []const u8, d: *text.Diag) text.Error!Expect {
    const quoted = std.mem.trim(u8, after, " \t");
    if (quoted.len < 2 or (quoted[0] != '"' and quoted[0] != '`') or quoted[quoted.len - 1] != quoted[0])
        return d.fail("{s}:{d}: what follows ### is not one quoted string: {s}", .{ name, number, quoted });
    const inner = quoted[1 .. quoted.len - 1];
    const source = (if (quoted[0] == '`') raw(inner) else try unquote(a, inner)) orelse
        return d.fail("{s}:{d}: the expected error {s} is not a string the runner reads (a raw string without a backquote, or a double-quoted one whose only escapes are \\\\ and \\\")", .{ name, number, quoted });
    var bad: usize = 0;
    const pattern = regex.compile(a, source, &bad) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Unsupported => return d.fail("{s}:{d}: the pattern {s} has a character at offset {d} outside what the runner matches (README.md, \"Expected errors\")", .{ name, number, source, bad }),
    };
    return .{ .line = number, .source = source, .pattern = pattern };
}

/// A raw string's text: anything but a backquote.
fn raw(inner: []const u8) ?[]const u8 {
    return if (std.mem.indexOfScalar(u8, inner, '`') == null) inner else null;
}

/// A double-quoted string's text: `\\` and `\"` are its only escapes, and a quote must be escaped.
fn unquote(a: std.mem.Allocator, inner: []const u8) error{OutOfMemory}!?[]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < inner.len) : (i += 1) {
        var c = inner[i];
        if (c == '"') return null;
        if (c == '\\') {
            i += 1;
            if (i == inner.len or (inner[i] != '\\' and inner[i] != '"')) return null;
            c = inner[i];
        }
        try out.append(a, c);
    }
    return try out.toOwnedSlice(a);
}

/// Marks the chunks the tolerated.tsv entries `entries` of the script `name` name: each entry, in order, names the first chunk after the previous
/// entry's chunk whose code holds it (`conformance_except`, which compares only the next entry with each chunk). An entry that names no chunk is
/// an error, as it is upstream (`Exception given but not used`).
pub fn tolerate(chunks: []Chunk, name: []const u8, entries: []const []const u8, d: *text.Diag) error{Data}!void {
    var next: usize = 0;
    for (chunks) |*c| {
        if (next < entries.len and std.mem.indexOf(u8, c.code, entries[next]) != null) {
            c.tolerated = entries[next];
            next += 1;
        }
    }
    if (next < entries.len) return d.fail("tolerated.tsv: {s}: {s} is in no chunk after the chunk of the entry before it", .{ name, entries[next] });
}
