//! The patterns of the scripts' expected errors (`### "pattern"`, README.md "Expected errors"). Upstream both quote forms are regular
//! expressions (Go's `regexp`, RE2 syntax); the scripts use a small part of it, and this matches exactly that part:
//!
//!   x     any other byte stands for itself
//!   \x    a backslash before ASCII punctuation: that character, as itself (`\.`, `\$`, `\\`, `\*`)
//!   .     any one character (one UTF-8 sequence, or one byte that starts none, as Go counts an invalid byte)
//!   .*    any run of characters, the empty one included
//!   ^     first in the pattern: the match starts at the start of the line
//!   $     last in the pattern: the match ends at the end of the line
//!
//! Anything else (`*` after anything but `.`, `+`, `?`, `|`, `(`, `)`, `[`, `]`, `{`, `}`, a `^` that is not first, a `$` that is not last,
//! a backslash before a letter, a digit, a space or nothing) is refused, so a pattern this cannot match the way Go does never passes or fails a
//! chunk silently. A pattern is searched for, as Go's `MatchString` does: it may match anywhere in the line.

const std = @import("std");

pub const Atom = union(enum) {
    /// One byte, as it is.
    byte: u8,
    /// `.`
    any,
    /// `.*`
    any_run,
};

pub const Pattern = struct {
    at_start: bool = false,
    at_end: bool = false,
    atoms: []const Atom,

    /// Whether the pattern matches somewhere in `line`, a text without a newline.
    pub fn matchesLine(p: Pattern, line: []const u8) bool {
        var i: usize = 0;
        while (true) {
            if (here(p.atoms, line[i..], p.at_end)) return true;
            if (p.at_start or i == line.len) return false;
            i += charLen(line[i..]);
        }
    }

    /// Whether the pattern matches somewhere in a line of `text` (split at each newline, a carriage return before it left out).
    pub fn matchesSomeLine(p: Pattern, text: []const u8) bool {
        var it = std.mem.splitScalar(u8, text, '\n');
        while (it.next()) |raw| {
            const line = if (std.mem.endsWith(u8, raw, "\r")) raw[0 .. raw.len - 1] else raw;
            if (p.matchesLine(line)) return true;
        }
        return false;
    }
};

/// The length of the character `s` starts with (`s` is not empty): a valid UTF-8 sequence, or one byte.
fn charLen(s: []const u8) usize {
    const n = std.unicode.utf8ByteSequenceLength(s[0]) catch return 1;
    if (n > s.len) return 1;
    _ = std.unicode.utf8Decode(s[0..n]) catch return 1;
    return n;
}

/// Whether `atoms` match a prefix of `s` (all of `s` when `at_end`).
fn here(atoms: []const Atom, s: []const u8, at_end: bool) bool {
    if (atoms.len == 0) return !at_end or s.len == 0;
    switch (atoms[0]) {
        .byte => |c| return s.len != 0 and s[0] == c and here(atoms[1..], s[1..], at_end),
        .any => return s.len != 0 and here(atoms[1..], s[charLen(s)..], at_end),
        .any_run => {
            var i: usize = 0;
            while (true) {
                if (here(atoms[1..], s[i..], at_end)) return true;
                if (i == s.len) return false;
                i += charLen(s[i..]);
            }
        },
    }
}

pub const CompileError = error{ OutOfMemory, Unsupported };

/// The pattern `src` spells. On `Unsupported`, `bad` is the offset in `src` of the first character outside the subset.
pub fn compile(a: std.mem.Allocator, src: []const u8, bad: *usize) CompileError!Pattern {
    var p = Pattern{ .atoms = &.{} };
    var atoms: std.ArrayList(Atom) = .empty;
    var i: usize = 0;
    if (src.len != 0 and src[0] == '^') {
        p.at_start = true;
        i = 1;
    }
    while (i < src.len) {
        const c = src[i];
        switch (c) {
            '\\' => {
                if (i + 1 == src.len or !escapable(src[i + 1])) {
                    bad.* = i;
                    return error.Unsupported;
                }
                try atoms.append(a, .{ .byte = src[i + 1] });
                i += 2;
            },
            '.' => {
                if (i + 1 < src.len and src[i + 1] == '*') {
                    try atoms.append(a, .any_run);
                    i += 2;
                } else {
                    try atoms.append(a, .any);
                    i += 1;
                }
            },
            '$' => {
                if (i + 1 != src.len) {
                    bad.* = i;
                    return error.Unsupported;
                }
                p.at_end = true;
                i += 1;
            },
            '^', '*', '+', '?', '|', '(', ')', '[', ']', '{', '}' => {
                bad.* = i;
                return error.Unsupported;
            },
            else => {
                try atoms.append(a, .{ .byte = c });
                i += 1;
            },
        }
    }
    p.atoms = try atoms.toOwnedSlice(a);
    return p;
}

/// ASCII punctuation: what Go's syntax lets a backslash stand before as the character itself.
fn escapable(c: u8) bool {
    return c > ' ' and c < 0x7f and !std.ascii.isAlphanumeric(c);
}
