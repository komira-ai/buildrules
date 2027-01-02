//! `buildrules graph diff` (docs/build-graph-tables.md, "Comparing two producers"): the tables `targets`, `edges` and `files` of two spaces of
//! one object store, compared row by row. The store holds the graph of one checkout twice, one space written by `graph build` (the engine's
//! evaluation) and one by `graph from-buck2` (Buck2's); the comparison finds what the engine's producer does not give as Buck2's does.
//!
//! Both spaces are read at their head. The rows of each table are walked in key order, the two walks side by side. A key only one space holds is a
//! difference of the field `row`; a key both hold is compared field by field:
//!
//! | table | node | fields compared |
//! |---|---|---|
//! | `targets` | the label | `kind`, `deps`, `srcs` |
//! | `edges` | `SRC -> DST`, the labels of the two ends | none: the key names both ends |
//! | `files` | the path | `owners`, `language`, `state`, `sha256` |
//!
//! The source of an edge is named by its `targets` row in either space (an edge's row holds the destination alone); a source with no `targets` row
//! in either is written as the hex digits of its h64. The symbol count of a `files` row is not compared.
//!
//! A difference is one line, a row of the page's table (`row`): `| table | `node` | field | against | space |`, where `against` is the value in the
//! space `--against` names and `space` the value in the space of `--space`. A list is its items joined by one space (so a path with a space in it
//! reads as two), a state is `file`, `directory` or `absent`, a digest is 64 lowercase hex digits, and an empty list or an empty string is
//! `(none)`. For the field `row` the two values are the words `absent` and `present` alone; every other value is a code span.
//!
//! The page (docs/graph-differences.md) lists the differences that stay, each with its cause. Its table's rows (the lines after the `|---` line
//! under the header row, up to the first line that is not a row) hold six cells (`row_cells`): the table, the node, the field, the value in
//! `against`, the value in `space` and the cause. The node and the two values are code spans, as the file comment of engine/check_corpus/listed.zig
//! describes them: a run of backquotes longer than any inside the text, a space inside each end when the text begins or ends with a backquote, a
//! `|` written `\|`.
//!
//! The report: one line per difference, `listed: ROW` or `unlisted: ROW`, then `stale: ROW CAUSE |` for each row of the page that no difference
//! matches, then the counts, the rows of `space` in each table:
//!
//! ```
//! unlisted: | targets | `buildrules//a:b` | kind | `x` | `y` |
//! targets 12, edges 30, files 40, differences 1 (listed 0, unlisted 1, stale 0)
//! ```
//!
//! Exit codes: 0 every difference is listed and no row is stale; 1 a difference is not listed, a row is stale, or a space, a table or a row of the
//! page could not be read (the reason on the error stream, after `buildrules: graph: `). A report that cannot be written does not change the code.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const os = @import("object_store.zig");
const R = @import("reader.zig");
const table = @import("table.zig");
const gt = @import("graph_tables.zig");

pub const exit_ok: u8 = 0;
pub const exit_fail: u8 = 1;

/// The tables compared, in the order they are walked: `targets` first, since its rows name the sources of the `edges`.
pub const Table = enum { targets, edges, files };

/// The field of a row only one space holds.
pub const field_row = "row";

/// The fields a difference of `t` is in.
pub fn fields(t: Table) []const []const u8 {
    return switch (t) {
        .targets => &.{ field_row, "kind", "deps", "srcs" },
        .edges => &.{field_row},
        .files => &.{ field_row, "owners", "language", "state", "sha256" },
    };
}

/// One difference: the row's table and node, the field, and what each space has there.
pub const Difference = struct {
    table: Table,
    node: []const u8,
    field: []const u8,
    against: []const u8,
    space: []const u8,

    pub fn eql(x: Difference, y: Difference) bool {
        return x.table == y.table and std.mem.eql(u8, x.node, y.node) and std.mem.eql(u8, x.field, y.field) and std.mem.eql(u8, x.against, y.against) and std.mem.eql(u8, x.space, y.space);
    }
};

pub const Error = error{ OutOfMemory, Refused };

/// Says `fmt` in `why` (allocated with `a`) and answers `error.Refused`.
fn refuse(a: Allocator, why: *[]const u8, comptime fmt: []const u8, args: anytype) Error {
    why.* = std.fmt.allocPrint(a, fmt, args) catch return error.OutOfMemory;
    return error.Refused;
}

// The page.

/// A row of the page: its line (from 1), the difference it lists and its cause.
pub const Row = struct { line: usize, difference: Difference, cause: []const u8 };

/// The cells of a row: the table, the node, the field, the value in `against`, the value in `space` and the cause.
pub const row_cells = 6;

/// The rows of the table of `page` (named `name` in a refusal), allocated with `a`. A page with no table, and a row that is not the cells the file
/// comment says, are refused with `why` saying what is wrong (and the row's line).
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
        if (cells.len != row_cells) return refuse(a, why, "{s}:{d}: a row has {d} cells, and this one has {d}", .{ name, number, row_cells, cells.len });
        const t = std.meta.stringToEnum(Table, cells[0]) orelse return refuse(a, why, "{s}:{d}: `{s}` is not a table: targets, edges or files", .{ name, number, cells[0] });
        if (cells[1].len == 0) return refuse(a, why, "{s}:{d}: the node is empty", .{ name, number });
        if (!isField(t, cells[2])) return refuse(a, why, "{s}:{d}: `{s}` is not a field of table {s}: {s}", .{ name, number, cells[2], cells[0], try std.mem.join(a, ", ", fields(t)) });
        if (cells[5].len == 0) return refuse(a, why, "{s}:{d}: the row gives no cause", .{ name, number });
        try out.append(a, .{
            .line = number,
            .difference = .{ .table = t, .node = cells[1], .field = cells[2], .against = cells[3], .space = cells[4] },
            .cause = cells[5],
        });
    }
    if (!in_table) return refuse(a, why, "{s}: the page has no table: no line starts with `|---`", .{name});
    return out.items;
}

fn isField(t: Table, name: []const u8) bool {
    for (fields(t)) |f| {
        if (std.mem.eql(u8, f, name)) return true;
    }
    return false;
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

/// `s` as a code span of a table cell (the file comment).
fn span(a: Allocator, s: []const u8) Allocator.Error![]const u8 {
    var longest: usize = 0;
    var streak: usize = 0;
    for (s) |c| {
        streak = if (c == '`') streak + 1 else 0;
        longest = @max(longest, streak);
    }
    const fence = try a.alloc(u8, longest + 1);
    @memset(fence, '`');
    const pad = if (s.len > 0 and (s[0] == '`' or s[s.len - 1] == '`')) " " else "";
    return std.mem.concat(a, u8, &.{ fence, pad, try std.mem.replaceOwned(u8, a, s, "|", "\\|"), pad, fence });
}

/// The row of the difference `d`, without its cause: `| table | `node` | field | against | space |`. The two values of a row only one space holds are
/// the bare words `absent` and `present`; every other is a code span.
pub fn row(a: Allocator, d: Difference) Allocator.Error![]const u8 {
    const bare = std.mem.eql(u8, d.field, field_row);
    const against = if (bare) d.against else try span(a, d.against);
    const space = if (bare) d.space else try span(a, d.space);
    return std.mem.concat(a, u8, &.{ "| ", @tagName(d.table), " | ", try span(a, d.node), " | ", d.field, " | ", against, " | ", space, " |" });
}

/// The index of the row that lists `d`, or null.
pub fn find(rows: []const Row, d: Difference) ?usize {
    for (rows, 0..) |r, i| {
        if (r.difference.eql(d)) return i;
    }
    return null;
}

// The comparison.

/// The two spaces of a comparison: index 0 is the one `--against` names, index 1 the one of `--space`.
const Side = enum(u1) { against, space };

const absent = "absent";
const present = "present";
/// The text of an empty list and an empty string.
const none = "(none)";

/// What the comparison found: the rows of `space` in each table (indexed by `Table`) and every difference, in the order of the tables and of their keys.
pub const Result = struct { rows: [@typeInfo(Table).@"enum".fields.len]usize, differences: []const Difference };

/// What a side has in a field: a string, or a list of them.
const Value = union(enum) { text: []const u8, list: []const []const u8 };

const Ctx = struct {
    a: Allocator,
    why: *[]const u8,
    names: [2][]const u8,
    readers: [2]*R.GraphReader,
    /// The label of each `targets` row seen in either space, by its key: the name of the source of an edge.
    labels: std.StringHashMapUnmanaged([]const u8) = .empty,
    found: std.ArrayList(Difference) = .empty,
    rows: [@typeInfo(Table).@"enum".fields.len]usize = @splat(0),

    fn nameOf(c: *const Ctx, side: Side) []const u8 {
        return c.names[@intFromEnum(side)];
    }

    /// The refusal of a read of table `t` of `side` that failed with `e`: a full store is not a refusal.
    fn readFailed(c: *Ctx, side: Side, t: Table, e: anyerror) Error {
        return switch (e) {
            error.OutOfMemory => error.OutOfMemory,
            error.UnknownTable => refuse(c.a, c.why, "the manifest of space {s} lists no table {s}", .{ c.nameOf(side), @tagName(t) }),
            else => refuse(c.a, c.why, "cannot read table {s} of space {s}: {s}", .{ @tagName(t), c.nameOf(side), @errorName(e) }),
        };
    }

    /// The refusal of a row of table `t` of `side` that does not decode.
    fn rowFailed(c: *Ctx, side: Side, t: Table, e: anyerror) Error {
        if (e == error.OutOfMemory) return error.OutOfMemory;
        return refuse(c.a, c.why, "a row of table {s} of space {s} cannot be read: {s}", .{ @tagName(t), c.nameOf(side), @errorName(e) });
    }

    /// A copy of `s` in `a`; an empty one is `none`.
    fn keep(c: *Ctx, s: []const u8) Allocator.Error![]const u8 {
        return if (s.len == 0) none else c.a.dupe(u8, s);
    }

    /// The text of a value, in `a`: a string kept, a list its items joined by one space; an empty one is `none`.
    fn own(c: *Ctx, v: Value) Allocator.Error![]const u8 {
        return switch (v) {
            .text => |s| c.keep(s),
            .list => |items| if (items.len == 0) none else std.mem.join(c.a, " ", items),
        };
    }

    /// Records a difference of field `field` of the row `node` (already kept).
    fn differ(c: *Ctx, t: Table, node: []const u8, field: []const u8, against: Value, space: Value) Allocator.Error!void {
        const x = try c.own(against);
        const y = try c.own(space);
        try c.found.append(c.a, .{ .table = t, .node = node, .field = field, .against = x, .space = y });
    }

    fn step(c: *Ctx, s: *R.Scan, side: Side, t: Table) Error!?table.Entry {
        return s.next() catch |e| return c.readFailed(side, t, e);
    }

    /// Walks table `t` of both spaces.
    fn walk(c: *Ctx, t: Table) Error!void {
        const name = @tagName(t);
        var against = c.readers[0].scan(name, "", null) catch |e| return c.readFailed(.against, t, e);
        defer against.deinit();
        var space = c.readers[1].scan(name, "", null) catch |e| return c.readFailed(.space, t, e);
        defer space.deinit();
        var a_cur: ?table.Entry = null;
        var s_cur: ?table.Entry = null;
        var take_a = true;
        var take_s = true;
        while (true) {
            if (take_a) a_cur = try c.step(&against, .against, t);
            if (take_s) s_cur = try c.step(&space, .space, t);
            if (a_cur == null and s_cur == null) break;
            const order: std.math.Order = if (a_cur == null) .gt else if (s_cur == null) .lt else std.mem.order(u8, a_cur.?.key, s_cur.?.key);
            take_a = order != .gt;
            take_s = order != .lt;
            c.rows[@intFromEnum(t)] += @intFromBool(take_s);
            switch (order) {
                .lt => try c.only(t, .against, a_cur.?),
                .gt => try c.only(t, .space, s_cur.?),
                .eq => try c.both(t, a_cur.?, s_cur.?),
            }
        }
    }

    fn target(c: *Ctx, side: Side, e: table.Entry) Error!gt.Target {
        return gt.decodeTarget(c.a, e.value) catch |err| return c.rowFailed(side, .targets, err);
    }

    fn file(c: *Ctx, side: Side, e: table.Entry) Error!gt.File {
        return gt.decodeFile(c.a, e.value) catch |err| return c.rowFailed(side, .files, err);
    }

    /// The node of an `edges` row of `side`: `SRC -> DST`.
    fn edge(c: *Ctx, side: Side, e: table.Entry) Error![]const u8 {
        if (e.key.len != gt.edge_key_len) return refuse(c.a, c.why, "a key of table edges of space {s} is {d} bytes, not {d}", .{ c.nameOf(side), e.key.len, gt.edge_key_len });
        const dst = gt.decodeEdge(e.value) catch |err| return c.rowFailed(side, .edges, err);
        const src_key = e.key[1..gt.edge_prefix_len];
        const src: []const u8 = c.labels.get(src_key) orelse try std.fmt.allocPrint(c.a, "{x}", .{src_key});
        return std.fmt.allocPrint(c.a, "{s} -> {s}", .{ src, dst });
    }

    /// Remembers the label of the `targets` row with this key.
    fn remember(c: *Ctx, key: []const u8, label: []const u8) Allocator.Error!void {
        try c.labels.put(c.a, try c.a.dupe(u8, key), label);
    }

    /// A row only `side` holds.
    fn only(c: *Ctx, t: Table, side: Side, e: table.Entry) Error!void {
        const node = switch (t) {
            .targets => blk: {
                const label = try c.keep((try c.target(side, e)).label);
                try c.remember(e.key, label);
                break :blk label;
            },
            .edges => try c.edge(side, e),
            .files => try c.keep((try c.file(side, e)).path),
        };
        const held = if (side == .against) [2][]const u8{ present, absent } else [2][]const u8{ absent, present };
        try c.differ(t, node, field_row, .{ .text = held[0] }, .{ .text = held[1] });
    }

    /// A row both spaces hold (the same key).
    fn both(c: *Ctx, t: Table, against: table.Entry, space: table.Entry) Error!void {
        switch (t) {
            .targets => {
                const x = try c.target(.against, against);
                const y = try c.target(.space, space);
                const node = try c.keep(y.label);
                try c.remember(space.key, node);
                if (!std.mem.eql(u8, x.kind, y.kind)) try c.differ(t, node, "kind", .{ .text = x.kind }, .{ .text = y.kind });
                if (!sameList(x.deps, y.deps)) try c.differ(t, node, "deps", .{ .list = x.deps }, .{ .list = y.deps });
                if (!sameList(x.srcs, y.srcs)) try c.differ(t, node, "srcs", .{ .list = x.srcs }, .{ .list = y.srcs });
            },
            // The key names both ends of an edge, and the value is the label of one of them: two rows of one key are one edge.
            .edges => {},
            .files => {
                const x = try c.file(.against, against);
                const y = try c.file(.space, space);
                const node = try c.keep(y.path);
                if (!sameList(x.owners, y.owners)) try c.differ(t, node, "owners", .{ .list = x.owners }, .{ .list = y.owners });
                if (!std.mem.eql(u8, x.language, y.language)) try c.differ(t, node, "language", .{ .text = x.language }, .{ .text = y.language });
                if (x.state != y.state) try c.differ(t, node, "state", .{ .text = @tagName(x.state) }, .{ .text = @tagName(y.state) });
                if (!std.mem.eql(u8, &x.sha256, &y.sha256)) {
                    const xs = std.fmt.bytesToHex(x.sha256, .lower);
                    const ys = std.fmt.bytesToHex(y.sha256, .lower);
                    try c.differ(t, node, "sha256", .{ .text = &xs }, .{ .text = &ys });
                }
            },
        }
    }
};

fn sameList(x: []const []const u8, y: []const []const u8) bool {
    if (x.len != y.len) return false;
    for (x, y) |p, q| {
        if (!std.mem.eql(u8, p, q)) return false;
    }
    return true;
}

/// The graph of `name` at its head, or the refusal saying why not.
fn open(a: Allocator, store: os.ObjectStore, name: []const u8, why: *[]const u8) Error!*R.GraphReader {
    const r = try a.create(R.GraphReader);
    r.* = R.GraphReader.open(a, store, name, .head) catch |e| {
        if (e == error.OutOfMemory) return error.OutOfMemory;
        return refuse(a, why, "cannot read the graph of space {s}: {s}", .{ name, @errorName(e) });
    };
    return r;
}

/// Compares the graph at the head of `space` with the one at the head of `against`. Everything is allocated with `a`, an arena: nothing is freed.
pub fn compare(a: Allocator, store: os.ObjectStore, space: []const u8, against: []const u8, why: *[]const u8) Error!Result {
    const ra = try open(a, store, against, why);
    const rs = try open(a, store, space, why);
    var c = Ctx{ .a = a, .why = why, .names = .{ against, space }, .readers = .{ ra, rs } };
    inline for (@typeInfo(Table).@"enum".fields) |f| try c.walk(@field(Table, f.name));
    return .{ .rows = c.rows, .differences = c.found.items };
}

// The report.

/// `w.print(fmt, args)`; a line that cannot be written is dropped: the exit code says the outcome of the comparison either way.
fn emit(w: *Writer, comptime fmt: []const u8, args: anytype) void {
    w.print(fmt, args) catch return;
}

/// Writes the report the file comment shows, and answers the exit code.
pub fn report(a: Allocator, w: *Writer, result: Result, rows: []const Row) Allocator.Error!u8 {
    const used = try a.alloc(bool, rows.len);
    @memset(used, false);
    var unlisted: usize = 0;
    for (result.differences) |d| {
        const at = find(rows, d);
        if (at) |i| used[i] = true else unlisted += 1;
        emit(w, "{s}: {s}\n", .{ if (at == null) "unlisted" else "listed", try row(a, d) });
    }
    var stale: usize = 0;
    for (rows, used) |r, u| {
        if (u) continue;
        stale += 1;
        emit(w, "stale: {s} {s} |\n", .{ try row(a, r.difference), r.cause });
    }
    const n = result.differences.len;
    emit(w, "targets {d}, edges {d}, files {d}, differences {d} (listed {d}, unlisted {d}, stale {d})\n", .{ result.rows[0], result.rows[1], result.rows[2], n, n - unlisted, unlisted, stale });
    w.flush() catch {};
    return if (unlisted == 0 and stale == 0) exit_ok else exit_fail;
}

/// A page, as the command reads it: its name (for a refusal) and its text.
pub const Page = struct { name: []const u8, text: []const u8 };

/// What a comparison is of: the store, the space (the engine's graph), the space it is compared with, and the page of listed differences (none:
/// no difference is listed).
pub const Input = struct { store: os.ObjectStore, space: []const u8, against: []const u8, page: ?Page = null };

/// Writes the refusal `why` to `err` and answers 1; a full store (`error.OutOfMemory`) is the caller's.
fn refused(e: Error, err: *Writer, why: []const u8) Allocator.Error!u8 {
    if (e == error.OutOfMemory) return error.OutOfMemory;
    err.print("buildrules: graph: {s}\n", .{why}) catch {};
    return exit_fail;
}

/// Reads the page, compares the two spaces and writes the report to `out` (a refusal to `err`); answers the exit code. Everything is allocated
/// with `a`, an arena: nothing is freed.
pub fn run(a: Allocator, in: Input, out: *Writer, err: *Writer) Allocator.Error!u8 {
    var why: []const u8 = "";
    const rows: []const Row = if (in.page) |p| (parse(a, p.name, p.text, &why) catch |e| return refused(e, err, why)) else &.{};
    const result = compare(a, in.store, in.space, in.against, &why) catch |e| return refused(e, err, why);
    return report(a, out, result, rows);
}
