//! The page of listed differences (docs/corpus-differences.md): each difference between Buck2's targets and the engine's that is a quirk of
//! Buck2 the owner has not ruled on, with the question it asks. `check-corpus --listed PAGE` passes a difference the page lists, and
//! fails on one it does not list and on a row that no difference matches.
//!
//! The rows of the page's table (the lines after its header row and the `|---|` line under it, up to the first line that is not a row)
//! hold these cells (`row_cells`): the kind (`package`, `missing node`, `extra node` or `attribute`), the target, the attribute (empty for any kind but
//! `attribute`), Buck2's text, the engine's text, and the question. The target, the attribute and the two texts are code spans:
//!
//!     | attribute | `buildrules//a:b` | `srcs` | `["x","y"]` | `["y","x"]` | Is the order of `srcs` ... ? |
//!
//! A code span is delimited by a run of backquotes longer than any run inside it, with a space inside each end when the text begins or
//! ends with a backquote; a `|` of a cell is written `\|`. `row` writes a difference so, as the report prints it, so that the line the
//! report prints is the row, its question added.

const std = @import("std");
const Allocator = std.mem.Allocator;
const compare = @import("compare.zig");
const Difference = compare.Difference;

/// A row of the page: its line (from 1), the difference it lists and its question.
pub const Row = struct {
    line: usize,
    difference: Difference,
    question: []const u8,
};

/// The cells of a row: the kind, the target, the attribute, Buck2's text, the engine's text and the question.
pub const row_cells = 6;

pub const Error = error{ OutOfMemory, Refused };

/// The rows of the table of `page` (named `name` in a refusal). A row that is not the cells the file comment says is refused
/// with its line, `why` saying what is wrong with it.
pub fn parse(a: Allocator, name: []const u8, page: []const u8, why: *[]const u8) Error![]const Row {
    var out: std.ArrayList(Row) = .empty;
    var in_table = false;
    var number: usize = 0;
    var lines = std.mem.splitScalar(u8, page, '\n');
    while (lines.next()) |line| {
        number += 1;
        if (!in_table) {
            in_table = std.mem.startsWith(u8, line, "|---");
            continue;
        }
        if (!std.mem.startsWith(u8, line, "|")) break;
        const cells = try split(a, line);
        if (cells.len != row_cells) return refuse(a, why, name, number, try std.fmt.allocPrint(a, "a row has {d} cells, and this one has {d}", .{ row_cells, cells.len }));
        const kind = compare.Kind.of(cells[0]) orelse return refuse(a, why, name, number, try std.mem.concat(a, u8, &.{ "`", cells[0], "` is not a kind: package, missing node, extra node or attribute" }));
        if (cells[1].len == 0) return refuse(a, why, name, number, "the target is empty");
        if ((kind == .attribute) != (cells[2].len > 0)) return refuse(a, why, name, number, "an attribute is named in a row of the kind attribute, and in no other");
        if (cells[5].len == 0) return refuse(a, why, name, number, "the row asks no question");
        try out.append(a, .{
            .line = number,
            .difference = .{ .kind = kind, .node = cells[1], .attribute = cells[2], .buck2 = cells[3], .engine = cells[4] },
            .question = cells[5],
        });
    }
    return out.items;
}

/// The cells of the row `line`, each trimmed, unescaped and out of its code span.
fn split(a: Allocator, line: []const u8) Allocator.Error![]const []const u8 {
    var cells: std.ArrayList([]const u8) = .empty;
    const body = std.mem.trim(u8, line, " \t\r");
    // The row's text between its first `|` and its last; a row of no cells is `|`.
    const inner = if (body.len >= 2 and body[body.len - 1] == '|') body[1 .. body.len - 1] else body[1..];
    var start: usize = 0;
    var i: usize = 0;
    while (i < inner.len) : (i += 1) {
        if (inner[i] == '\\' and i + 1 < inner.len and inner[i + 1] == '|') {
            i += 1;
            continue;
        }
        if (inner[i] != '|') continue;
        try cells.append(a, try cell(a, inner[start..i]));
        start = i + 1;
    }
    try cells.append(a, try cell(a, inner[start..]));
    return cells.items;
}

/// The text of a cell: trimmed, out of its code span when it is one, each `\|` a `|`.
fn cell(a: Allocator, raw: []const u8) Allocator.Error![]const u8 {
    var s = std.mem.trim(u8, raw, " \t");
    var ticks: usize = 0;
    while (ticks < s.len and s[ticks] == '`') ticks += 1;
    if (ticks > 0 and s.len >= 2 * ticks and std.mem.allEqual(u8, s[s.len - ticks ..], '`')) {
        s = s[ticks .. s.len - ticks];
        if (s.len >= 2 and s[0] == ' ' and s[s.len - 1] == ' ') s = s[1 .. s.len - 1];
    }
    return std.mem.replaceOwned(u8, a, s, "\\|", "|");
}

/// The row of the difference `d`, without its question: `| kind | `node` | `attribute` | `buck2` | `engine` |`.
pub fn row(a: Allocator, d: Difference) Allocator.Error![]const u8 {
    const attribute = if (d.attribute.len == 0) "" else try span(a, d.attribute);
    return std.mem.concat(a, u8, &.{ "| ", d.kind.word(), " | ", try span(a, d.node), " | ", attribute, " | ", try span(a, d.buck2), " | ", try span(a, d.engine), " |" });
}

/// `s` as a code span of a table cell (the file comment); summary.zig writes its cells so too.
pub fn span(a: Allocator, s: []const u8) Allocator.Error![]const u8 {
    var longest: usize = 0;
    var run: usize = 0;
    for (s) |c| {
        run = if (c == '`') run + 1 else 0;
        longest = @max(longest, run);
    }
    const fence = try a.alloc(u8, longest + 1);
    @memset(fence, '`');
    const pad = if (s.len > 0 and (s[0] == '`' or s[s.len - 1] == '`')) " " else "";
    return std.mem.concat(a, u8, &.{ fence, pad, try std.mem.replaceOwned(u8, a, s, "|", "\\|"), pad, fence });
}

/// The index of the row that lists `d`, or null.
pub fn find(rows: []const Row, d: Difference) ?usize {
    for (rows, 0..) |r, i| {
        if (r.difference.eql(d)) return i;
    }
    return null;
}

fn refuse(a: Allocator, why: *[]const u8, name: []const u8, line: usize, message: []const u8) Error {
    why.* = std.fmt.allocPrint(a, "{s}:{d}: {s}", .{ name, line, message }) catch return error.OutOfMemory;
    return error.Refused;
}
