//! The page of listed differences (docs/action-differences.md): each difference between Buck2's actions and the engine's that the
//! repository accepts for now, with its reason. `audit-actions --against FILE --listed PAGE` passes a difference the page lists, and fails
//! on one it does not list and on a row that no difference matches.
//!
//! The rows of the page's table (the lines after its `|---` line, up to the first line that is not a row) hold four cells: the field
//! (compare.zig's `Field`, by its name), the target, the action (its first output), and the reason. The target and the action are code
//! spans, one backquote each side; the action is empty for the fields `analysis` and `kind` and given for every other. A row lists every
//! difference of its field, target and action, whatever the two texts are:
//!
//!     | argv | `root//pkg:t` | `$OUT(root//pkg:t)/t.o` | the engine's cc rule writes `-c` after `-o`; a change of the rule is open |
//!
//! `cells` writes a difference's first three cells so, as the report prints them: the row is those three and the reason.

const std = @import("std");
const Allocator = std.mem.Allocator;
const compare = @import("compare.zig");
const Difference = compare.Difference;

/// A row of the page: its line (from 1), what it lists and its reason.
pub const Row = struct {
    line: usize,
    field: compare.Field,
    target: []const u8,
    action: []const u8,
    reason: []const u8,
};

pub const Error = error{ OutOfMemory, Refused };

/// The rows of the table of `page` (named `name` in a refusal). A row that is not what the file comment says, or that lists what an
/// earlier row lists, is refused with its line, `why` saying what is wrong with it.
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
        var parts: std.ArrayList([]const u8) = .empty;
        var it = std.mem.splitScalar(u8, std.mem.trim(u8, line, " "), '|');
        _ = it.next();
        while (it.next()) |c| try parts.append(a, std.mem.trim(u8, c, " "));
        // The text after the last `|` of the line (there is one at least: the line begins with one) is empty, the line ending with it.
        if (parts.items[parts.items.len - 1].len != 0) return refuse(a, why, name, number, "a row ends with `|`");
        parts.items.len -= 1;
        if (parts.items.len != 4) return refuse(a, why, name, number, try std.fmt.allocPrint(a, "a row has 4 cells, and this one has {d}", .{parts.items.len}));
        const c = parts.items;
        const field = std.meta.stringToEnum(compare.Field, c[0]) orelse return refuse(a, why, name, number, try std.mem.concat(a, u8, &.{ "`", c[0], "` is not a field: analysis, action, category, identifier, argv, contents, inputs, outputs or kind" }));
        const target = codeSpan(c[1]) orelse return refuse(a, why, name, number, "the target is a code span, `cell//pkg:name`");
        const action = if (c[2].len == 0) "" else codeSpan(c[2]) orelse return refuse(a, why, name, number, "the action is a code span, or empty");
        const whole = field == .analysis or field == .kind;
        if (whole != (action.len == 0)) return refuse(a, why, name, number, "a row of the field analysis or kind names no action, and a row of any other field names one");
        if (c[3].len == 0) return refuse(a, why, name, number, "the row gives no reason");
        const row: Row = .{ .line = number, .field = field, .target = target, .action = action, .reason = c[3] };
        for (out.items) |x| {
            if (x.field == row.field and std.mem.eql(u8, x.target, row.target) and std.mem.eql(u8, x.action, row.action))
                return refuse(a, why, name, number, try std.fmt.allocPrint(a, "the row lists what the row of line {d} lists", .{x.line}));
        }
        try out.append(a, row);
    }
    return out.items;
}

/// The text of a code span of one backquote each side, not empty; null when `cell` is not one.
fn codeSpan(cell: []const u8) ?[]const u8 {
    if (cell.len < 3 or cell[0] != '`' or cell[cell.len - 1] != '`') return null;
    return cell[1 .. cell.len - 1];
}

fn refuse(a: Allocator, why: *[]const u8, name: []const u8, line: usize, message: []const u8) Error {
    why.* = try std.fmt.allocPrint(a, "{s}:{d}: {s}", .{ name, line, message });
    return error.Refused;
}

/// The first three cells of the row that lists `d`, as the report prints them: `| field | `target` | `action` |`.
pub fn cells(a: Allocator, d: Difference) Allocator.Error![]const u8 {
    const action = if (d.action.len == 0) "" else try std.mem.concat(a, u8, &.{ "`", d.action, "`" });
    return std.mem.concat(a, u8, &.{ "| ", @tagName(d.field), " | `", d.target, "` | ", action, if (action.len == 0) "|" else " |" });
}

/// The index of the row that lists `d`, or null.
pub fn find(rows: []const Row, d: Difference) ?usize {
    for (rows, 0..) |r, i| {
        if (r.field == d.field and std.mem.eql(u8, r.target, d.target) and std.mem.eql(u8, r.action, d.action)) return i;
    }
    return null;
}
