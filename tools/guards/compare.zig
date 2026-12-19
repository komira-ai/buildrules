//! The side-by-side check of a BXL script and its replacement (docs/design/bxl-replacements.md): the problem lines each gives for the same graph,
//! compared as sets, less the differences the exclusions file accepts.
//!
//! The exclusions file (tools/guards/exclusions.tsv) holds one accepted difference a row: the script's name, the problem line, and the
//! reason, separated by tabs. A line starting with `#` and a blank line are comments. A row that accepts no difference is a difference
//! itself: the list holds only what is still true.

const std = @import("std");
const lines = @import("lines.zig");
const Allocator = std.mem.Allocator;

pub const Exclusion = struct { script: []const u8, line: []const u8, reason: []const u8 };

/// Why an exclusions file did not parse: the row (1-based) and what is wrong with it.
pub const BadRow = struct { row: usize = 0, what: []const u8 = "" };

/// The rows of an exclusions file. A row that is not three fields, or has an empty field, is refused (`error.BadExclusions`, `bad` set).
pub fn parseExclusions(a: Allocator, text: []const u8, bad: *BadRow) (Allocator.Error || error{BadExclusions})![]const Exclusion {
    var out: std.ArrayList(Exclusion) = .empty;
    var rows = std.mem.splitScalar(u8, text, '\n');
    var n: usize = 0;
    while (rows.next()) |row| {
        n += 1;
        if (row.len == 0 or row[0] == '#') continue;
        var fields = std.mem.splitScalar(u8, row, '\t');
        const script = fields.next().?;
        const line = fields.next() orelse "";
        const reason = fields.next() orelse "";
        if (fields.next() != null) {
            bad.* = .{ .row = n, .what = "more than three fields" };
            return error.BadExclusions;
        }
        if (script.len == 0 or line.len == 0 or reason.len == 0) {
            bad.* = .{ .row = n, .what = "not a script, a line and a reason separated by tabs" };
            return error.BadExclusions;
        }
        try out.append(a, .{ .script = script, .line = line, .reason = reason });
    }
    return out.items;
}

/// The lines of a BXL script's output: one problem a line, blank lines left out.
pub fn linesOf(a: Allocator, text: []const u8) Allocator.Error![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    var it = std.mem.splitScalar(u8, text, '\n');
    while (it.next()) |l| {
        if (l.len > 0) try lines.push(a, &out, l);
    }
    return out.items;
}

fn lessStr(_: void, x: []const u8, y: []const u8) bool {
    return std.mem.lessThan(u8, x, y);
}

fn contains(set: []const []const u8, s: []const u8) bool {
    for (set) |x| {
        if (std.mem.eql(u8, x, s)) return true;
    }
    return false;
}

/// The differences between the lines of the BXL script (`old`) and of its replacement (`new`) for `script`, sorted, each a line to print;
/// none when the two give the same set of lines, less the accepted differences of `exclusions` (the rows for other scripts are ignored).
pub fn differences(a: Allocator, script: []const u8, old: []const []const u8, new: []const []const u8, exclusions: []const Exclusion) Allocator.Error![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    var used: std.ArrayList([]const u8) = .empty;
    const sides = [_]struct { []const []const u8, []const []const u8, []const u8 }{
        .{ old, new, "only the BXL script gives" },
        .{ new, old, "only the query gives" },
    };
    for (sides) |side| {
        const mine = try a.dupe([]const u8, side[0]);
        std.mem.sort([]const u8, mine, {}, lessStr);
        for (mine, 0..) |l, i| {
            if (i > 0 and std.mem.eql(u8, mine[i - 1], l)) continue;
            if (contains(side[1], l)) continue;
            if (accepted(exclusions, script, l)) {
                try lines.push(a, &used, l);
                continue;
            }
            try lines.push(a, &out, try std.fmt.allocPrint(a, "{s}: {s}", .{ side[2], l }));
        }
    }
    for (exclusions) |e| {
        if (!std.mem.eql(u8, e.script, script) or contains(used.items, e.line)) continue;
        try lines.push(a, &out, try std.fmt.allocPrint(a, "the exclusion of {s} `{s}` accepts no difference (remove it)", .{ script, e.line }));
    }
    return out.items;
}

fn accepted(exclusions: []const Exclusion, script: []const u8, line: []const u8) bool {
    for (exclusions) |e| {
        if (std.mem.eql(u8, e.script, script) and std.mem.eql(u8, e.line, line)) return true;
    }
    return false;
}

/// The differences between the lines a file lists (`want`, named `name`) and those the query gives (`got`), as sets, sorted: what the file
/// lists and the query does not give, then what the query gives and the file does not list.
pub fn against(a: Allocator, name: []const u8, want: []const []const u8, got: []const []const u8) Allocator.Error![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    const sides = [_]struct { []const []const u8, []const []const u8, []const u8 }{
        .{ want, got, "the query does not give" },
        .{ got, want, "the query gives, and the file does not list" },
    };
    for (sides) |side| {
        const mine = try a.dupe([]const u8, side[0]);
        std.mem.sort([]const u8, mine, {}, lessStr);
        for (mine, 0..) |l, i| {
            if (i > 0 and std.mem.eql(u8, mine[i - 1], l)) continue;
            if (!contains(side[1], l)) try lines.push(a, &out, try std.fmt.allocPrint(a, "{s}: {s}: {s}", .{ name, side[2], l }));
        }
    }
    return out.items;
}
