// SPDX-License-Identifier: Apache-2.0
//! What the help of a docs tool says of its flags, and which docs tools tools/docs/README.md says are programs. Pure: no I/O.
//!
//! The help is what a tool prints when it is run as `TOOL --help`, on stdout and stderr: the tools of tools/docs print their usage there
//! (a tool that takes no `--help` prints it after saying so, and exits 2). Its flags are its words that start with `--`. No flag of a
//! tool may hold `update`, `bless`, `accept` or `regenerate`, in any case: an expected file is written by hand, never by the tool it
//! holds.

const std = @import("std");
const Allocator = std.mem.Allocator;

/// The words no flag of a docs tool holds, sorted.
pub const banned_words = [_][]const u8{ "accept", "bless", "regenerate", "update" };

fn wordByte(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '-' or c == '_';
}

fn contains(list: []const []const u8, x: []const u8) bool {
    for (list) |y| {
        if (std.mem.eql(u8, x, y)) return true;
    }
    return false;
}

fn lessThan(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.lessThan(u8, a, b);
}

/// The flags `text` names, sorted, each once: each `--` that starts a word (the text's start, or after a byte that is not a letter,
/// digit, `-` or `_`), a letter or digit, then the letters, digits, `-` and `_` after it (`--name`, `[--page`, `--tsc=FILE` give
/// `--name`, `--page`, `--tsc`; `a--b`, `---x` and a bare `--` give none).
pub fn flags(alloc: Allocator, text: []const u8) Allocator.Error![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    var i: usize = 0;
    while (std.mem.indexOfPos(u8, text, i, "--")) |at| {
        i = at + 2;
        if (at > 0 and wordByte(text[at - 1])) continue;
        if (i == text.len or !std.ascii.isAlphanumeric(text[i])) continue;
        while (i < text.len and wordByte(text[i])) i += 1;
        const flag = text[at..i];
        for (out.items) |seen| {
            if (std.mem.eql(u8, seen, flag)) break;
        } else try out.append(alloc, flag);
    }
    std.mem.sort([]const u8, out.items, {}, lessThan);
    return out.items;
}

/// The first banned word `flag` holds, in any case; null when it holds none.
pub fn banned(flag: []const u8) ?[]const u8 {
    for (banned_words) |w| {
        if (std.ascii.indexOfIgnoreCase(flag, w) != null) return w;
    }
    return null;
}

/// The marks after a directory in the first table of tools/docs/README.md that say no program is there: nothing yet, a library
/// alone, or the scripts a site runs in the browser (tools/docs/browser), which have no help. A tool marked "(not in a release yet)"
/// is a program, and has a help.
const not_programs = [_][]const u8{ "(browser modules)", "(not added yet)", "(no program yet)" };

/// The programs the first table of tools/docs/README.md names, in its order, or why a row of it cannot be read.
pub const Readme = union(enum) { tools: []const []const u8, bad: []const u8 };

/// The programs of the first table of the README `text`: the first run of lines that start with `|`, its header and separator
/// skipped; a row is `| tool | ... | DIR |`, DIR being `` `tools/docs/<tool>/` ``, alone or followed by a space and a mark. A row of
/// one of `not_programs` names no program. A row that is not of that form is `bad`, so that a tool is never passed over unseen.
pub fn readmeTools(alloc: Allocator, text: []const u8) Allocator.Error!Readme {
    var out: std.ArrayList([]const u8) = .empty;
    var lines = std.mem.splitScalar(u8, text, '\n');
    var rows: usize = 0;
    while (lines.next()) |line| {
        if (!std.mem.startsWith(u8, line, "|")) {
            if (rows > 0) break;
            continue;
        }
        rows += 1;
        // The header, then the separator.
        if (rows <= 2) continue;
        var cells: std.ArrayList([]const u8) = .empty;
        var it = std.mem.splitScalar(u8, std.mem.trim(u8, line, " "), '|');
        while (it.next()) |c| try cells.append(alloc, std.mem.trim(u8, c, " "));
        // `| a | b |` splits into "", "a", "b", "".
        if (cells.items.len < 4) return .{ .bad = try std.fmt.allocPrint(alloc, "a row of fewer than two cells: {s}", .{line}) };
        const tool = cells.items[1];
        const dir = cells.items[cells.items.len - 2];
        const want = try std.fmt.allocPrint(alloc, "`tools/docs/{s}/`", .{tool});
        if (!std.mem.startsWith(u8, dir, want)) {
            return .{ .bad = try std.fmt.allocPrint(alloc, "the row of {s} names the directory {s}, not {s}", .{ tool, dir, want }) };
        }
        const mark = dir[want.len..];
        var program = true;
        if (mark.len > 0) {
            const marks = [_][]const u8{"(not in a release yet)"} ++ not_programs;
            const known = mark[0] == ' ' and contains(&marks, mark[1..]);
            if (!known) return .{ .bad = try std.fmt.allocPrint(alloc, "the row of {s} has `{s}` after its directory", .{ tool, mark }) };
            program = !contains(&not_programs, mark[1..]);
        }
        if (program) try out.append(alloc, tool);
    }
    if (rows == 0) return .{ .bad = "no table" };
    return .{ .tools = out.items };
}
