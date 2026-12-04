// SPDX-License-Identifier: Apache-2.0
//! The commands a help lists, read from the `Commands:` block of the help clap (version 4) prints:
//!
//!     Commands:
//!       remote  Manage the remotes of the repository: add one, list them, or
//!               remove one
//!       serve   Serve the API [aliases: s]
//!       help    Print this message or the help of the given subcommand(s)
//!
//! The block starts at a line that is exactly `Commands:` and ends at the next line that does not start with a space (the `Options:`
//! header, say) or at the end of the text. In it, a line of two spaces and then a character that is not a space starts a command: its
//! name runs to the first space or comma. A line of three spaces or more continues the description of the command before it (clap wraps a
//! long one, and when the names are long it puts every description on the line after the name, ten spaces in), and a line of nothing but
//! spaces is skipped (the long help clap prints for `--help` sets `[aliases: ...]` a blank line below the description). Only the first
//! such block is read. `help` is clap's own command and is left out.
//!
//! The layout is held strictly, so a change of it is refused rather than read as fewer commands: a line in the block indented by one
//! space, a continuation before the first command, a name that is not 1 to 64 letters, digits, `-` and `_` (starting with a
//! letter or a digit), a name listed twice and a block with no command are each a `Bad`, with its line in the help.
//! `golden_discovery_of_clap_help` in help_test.zig holds this reading to helps written as clap prints them.

const std = @import("std");
const Allocator = std.mem.Allocator;

/// A help whose `Commands:` block does not have the layout above: the line (from 1) and why.
pub const Bad = struct { line: usize, why: []const u8 };

/// The names of the commands a help lists (slices of the help, in its order, without `help`), or why the block cannot be read.
pub const Listed = union(enum) { names: []const []const u8, bad: Bad };

/// The longest name read.
pub const max_name = 64;

/// The commands `text` lists: none when it has no `Commands:` block.
pub fn commands(alloc: Allocator, text: []const u8) Allocator.Error!Listed {
    var all: std.ArrayList([]const u8) = .empty;
    var lines = std.mem.splitScalar(u8, text, '\n');
    var n: usize = 0;
    var header: ?usize = null;
    while (lines.next()) |line| {
        n += 1;
        if (header == null) {
            if (std.mem.eql(u8, line, "Commands:")) header = n;
            continue;
        }
        if (std.mem.trimLeft(u8, line, " ").len == 0) continue;
        if (line[0] != ' ') break;
        if (std.mem.startsWith(u8, line, "   ")) {
            if (all.items.len == 0) return .{ .bad = .{ .line = n, .why = "a continuation line before the first command" } };
            continue;
        }
        if (line[1] != ' ') return .{ .bad = .{ .line = n, .why = "a line of the Commands: block indented by one space" } };
        const rest = line[2..];
        const name = rest[0 .. std.mem.indexOfAny(u8, rest, " ,") orelse rest.len];
        if (!isName(name)) {
            return .{ .bad = .{ .line = n, .why = "a command name that is not 1 to 64 letters, digits, - and _" } };
        }
        for (all.items) |seen| {
            if (std.mem.eql(u8, seen, name)) return .{ .bad = .{ .line = n, .why = "a command listed twice" } };
        }
        try all.append(alloc, name);
    }
    const first = header orelse return .{ .names = &.{} };
    if (all.items.len == 0) return .{ .bad = .{ .line = first, .why = "a Commands: block with no command" } };
    var names: std.ArrayList([]const u8) = .empty;
    for (all.items) |name| {
        if (!std.mem.eql(u8, name, "help")) try names.append(alloc, name);
    }
    return .{ .names = names.items };
}

/// 1 to `max_name` letters, digits, `-` and `_`, the first a letter or a digit.
pub fn isName(name: []const u8) bool {
    if (name.len == 0 or name.len > max_name or !std.ascii.isAlphanumeric(name[0])) return false;
    for (name) |c| {
        if (!(std.ascii.isAlphanumeric(c) or c == '-' or c == '_')) return false;
    }
    return true;
}
