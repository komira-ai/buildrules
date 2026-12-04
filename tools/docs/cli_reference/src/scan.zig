// SPDX-License-Identifier: Apache-2.0
//! What a help must not hold, because it would make the reference page depend on the machine, the run or the terminal: bytes that are
//! not UTF-8, an escape byte (a colour or a cursor move), a run of 40 hex digits or more (a commit or a hash), and an absolute path (where
//! the program, its build or its working directory happens to be). Each is reported once, at its first place, as a line and a column
//! (both from 1, the column counted in bytes).
//!
//! An absolute path is a `/` that starts a word, that is, at the start of the text or after a space, a tab, a newline, `=`, a quote, a
//! backtick or an opening bracket (`(`, `[`, `<`, `{`), and that a letter, a digit, `_` or `.` follows. So `/opt/demo`, `--dir=/tmp` and
//! `[default: /etc/x]` are paths; `a/b`, `and/or`, `https://host/x` (the `/` after `:` starts no word) and a lone ` / ` are not.

const std = @import("std");
const Allocator = std.mem.Allocator;

/// One thing a help must not hold: its code, its place and what it is.
pub const Finding = struct {
    code: []const u8,
    line: usize,
    column: usize,
    what: []const u8,
};

/// The shortest run of hex digits refused: the length of a SHA-1 in hex.
pub const hex_run = 40;

/// The findings of `text`, in the order: not UTF-8 (alone: the other checks are not made), escape, hex, path.
pub fn scan(alloc: Allocator, text: []const u8) Allocator.Error![]Finding {
    var found: [3]Finding = undefined;
    var n: usize = 0;
    if (!std.unicode.utf8ValidateSlice(text)) {
        found[0] = .{ .code = "help-utf8", .line = 1, .column = 1, .what = "the help is not UTF-8" };
        n = 1;
    } else {
        if (std.mem.indexOfScalar(u8, text, 0x1b)) |i| {
            found[n] = at(text, i, "help-escape", "an escape byte (a colour or a cursor move of a terminal)");
            n += 1;
        }
        if (hexRun(text)) |i| {
            found[n] = at(text, i, "help-hex", "40 hex digits or more (a commit or a hash)");
            n += 1;
        }
        if (absolutePath(text)) |i| {
            found[n] = at(text, i, "help-path", "an absolute path");
            n += 1;
        }
    }
    return alloc.dupe(Finding, found[0..n]);
}

fn at(text: []const u8, i: usize, code: []const u8, what: []const u8) Finding {
    const start = if (std.mem.lastIndexOfScalar(u8, text[0..i], '\n')) |nl| nl + 1 else 0;
    return .{ .code = code, .line = std.mem.count(u8, text[0..i], "\n") + 1, .column = i - start + 1, .what = what };
}

/// Where the first run of `hex_run` hex digits or more starts.
pub fn hexRun(text: []const u8) ?usize {
    var run: usize = 0;
    for (text, 0..) |c, i| {
        run = if (std.ascii.isHex(c)) run + 1 else 0;
        if (run == hex_run) return i + 1 - hex_run;
    }
    return null;
}

/// Where the first absolute path starts (its `/`).
pub fn absolutePath(text: []const u8) ?usize {
    for (text, 0..) |c, i| {
        if (c != '/' or i + 1 == text.len) continue;
        const next = text[i + 1];
        if (!(std.ascii.isAlphanumeric(next) or next == '_' or next == '.')) continue;
        if (i == 0 or std.mem.indexOfScalar(u8, " \t\n=\"'`([<{", text[i - 1]) != null) return i;
    }
    return null;
}
