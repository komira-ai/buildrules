//! docs/run-arguments.md, the table of what each argument of `ctx.actions.run` does, held to run.zig. The test reads the page from its
//! data directory, BUILDRULES_TEST_WORK (engine/actions/BUCK), and `faultsOf` finds, one line each:
//!
//!  - an argument run.zig takes with no row;
//!  - a row that names no argument run.zig takes, or one named twice;
//!  - a row whose effect is none of the five the page defines, or whose why is empty;
//!  - rows out of run.zig's order (Buck2's), once every argument has one row.
//!
//! `faultsOf` is a function of the text, so each rule is tested against an edited text as well as against the real page.

const std = @import("std");
const run = @import("run.zig");
const t = std.testing;
const Allocator = std.mem.Allocator;

/// The effects the page defines.
const effects = [_][]const u8{ "executed", "job attribute", "cache rule", "recorded only", "accepted only" };

const Row = struct { name: []const u8, effect: []const u8, why: []const u8 };

/// The rows of the table: each line `| `<name>` | <effect> | <why> |`.
fn rowsOf(a: Allocator, text: []const u8) ![]const Row {
    var out: std.ArrayList(Row) = .empty;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        if (!std.mem.startsWith(u8, line, "| `")) continue;
        var cells = std.mem.splitScalar(u8, line[1..], '|');
        const first = std.mem.trim(u8, cells.next().?, " ");
        const effect = std.mem.trim(u8, cells.next() orelse "", " ");
        const why = std.mem.trim(u8, cells.next() orelse "", " ");
        try out.append(a, .{ .name = std.mem.trim(u8, first, "`"), .effect = effect, .why = why });
    }
    return out.items;
}

fn add(a: Allocator, out: *std.ArrayList(u8), comptime fmt: []const u8, args: anytype) !void {
    try out.appendSlice(a, try std.fmt.allocPrint(a, fmt, args));
    try out.append(a, '\n');
}

fn indexOf(rows: []const Row, name: []const u8) ?usize {
    for (rows, 0..) |r, i| {
        if (std.mem.eql(u8, r.name, name)) return i;
    }
    return null;
}

/// The faults of the page `text` (named `page`), one line each; empty when there is none.
fn faultsOf(a: Allocator, page: []const u8, text: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    const rows = try rowsOf(a, text);
    for (run.params) |p| {
        if (indexOf(rows, p.name) == null) try add(a, &out, "{s}: run.zig takes `{s}`, which has no row", .{ page, p.name });
    }
    for (rows, 0..) |r, i| {
        const known = for (run.params) |p| {
            if (std.mem.eql(u8, p.name, r.name)) break true;
        } else false;
        if (!known) try add(a, &out, "{s}: the row `{s}` names no argument run.zig takes", .{ page, r.name });
        if (indexOf(rows[0..i], r.name) != null) try add(a, &out, "{s}: the row `{s}` is there twice", .{ page, r.name });
        const effect_ok = for (effects) |e| {
            if (std.mem.eql(u8, e, r.effect)) break true;
        } else false;
        if (!effect_ok) try add(a, &out, "{s}: the row `{s}` has the effect `{s}`, which the page does not define", .{ page, r.name, r.effect });
        if (r.why.len == 0) try add(a, &out, "{s}: the row `{s}` gives no why", .{ page, r.name });
    }
    if (out.items.len != 0) return out.items;
    for (rows, run.params) |r, p| {
        if (!std.mem.eql(u8, r.name, p.name)) {
            try add(a, &out, "{s}: the row `{s}` is where run.zig takes `{s}`: the rows follow run.zig's order", .{ page, r.name, p.name });
            break;
        }
    }
    return out.items;
}

test "docs/run-arguments.md: every argument run.zig takes has one row, in its order, with an effect the page defines and a why" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const work = try std.process.getEnvVarOwned(a, "BUILDRULES_TEST_WORK");
    const text = try std.fs.cwd().readFileAlloc(a, try std.fs.path.join(a, &.{ work, "run-arguments.md" }), 1024 * 1024);
    try t.expectEqualStrings("", try faultsOf(a, "run-arguments.md", text));
}

/// A page of a row for each argument, in run.zig's order, each `executed`, with `extra` after it.
fn pageOf(a: Allocator, extra: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(a, "| argument | effect | why |\n|---|---|---|\n");
    for (run.params) |p| try out.appendSlice(a, try std.fmt.allocPrint(a, "| `{s}` | executed | Because. |\n", .{p.name}));
    try out.appendSlice(a, extra);
    return out.items;
}

/// `text` with `old` (there once) replaced by `new`.
fn edited(a: Allocator, text: []const u8, old: []const u8, new: []const u8) ![]const u8 {
    try t.expectEqual(1, std.mem.count(u8, text, old));
    return std.mem.replaceOwned(u8, a, text, old, new);
}

test "docs/run-arguments.md: a missing row, an unknown or doubled row, an undefined effect, an empty why and rows out of order are each found (defect: the table drifts from run.zig)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const good = try pageOf(a, "");
    try t.expectEqualStrings("", try faultsOf(a, "p", good));
    try t.expectEqualStrings("p: run.zig takes `exec_group`, which has no row\n", try faultsOf(a, "p", try edited(a, good, "| `exec_group` | executed | Because. |\n", "")));
    try t.expectEqualStrings("p: the row `required_local_resources` names no argument run.zig takes\n", try faultsOf(a, "p", try pageOf(a, "| `required_local_resources` | executed | Because. |\n")));
    try t.expectEqualStrings("p: the row `env` is there twice\n", try faultsOf(a, "p", try pageOf(a, "| `env` | executed | Again. |\n")));
    try t.expectEqualStrings("p: the row `weight` has the effect `cores`, which the page does not define\n", try faultsOf(a, "p", try edited(a, good, "| `weight` | executed |", "| `weight` | cores |")));
    try t.expectEqualStrings("p: the row `exe` gives no why\n", try faultsOf(a, "p", try edited(a, good, "| `exe` | executed | Because. |", "| `exe` | executed |  |")));
    const swapped = try edited(a, try edited(a, good, "| `category` |", "| `x` |"), "| `identifier` |", "| `category` |");
    try t.expectEqualStrings("p: the row `identifier` is where run.zig takes `category`: the rows follow run.zig's order\n", try faultsOf(a, "p", try edited(a, swapped, "| `x` |", "| `identifier` |")));
}
