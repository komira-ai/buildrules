//! One package's analysis at a tree, as bytes: what `buildrules job-analyze` (job.zig) writes, and what the overlay (overlay.zig) reads of
//! each package it evaluates, whether the package was evaluated in this process or in a job (docs/graph-delta.md, "The analysis of a
//! package"). The bytes are the same either way: the overlay's own analysis is `run`, the one the job runs.
//!
//! `run` evaluates the package (produce.zig's `evaluate`) and `encode`s what the evaluation gives; `decode` gives it back. The rows are
//! graphstore's own (graphstore/docs/build-graph-tables.md): the package's `validity` row, its `attrs` package row and, for each of its
//! targets, its `targets` row and its `attrs` node row, each as the value bytes the table holds. A package that failed to evaluate has its
//! `validity` row alone, which holds the message.
//!
//! The bytes: the version byte 0x00; the `validity` value (a string: its length as a varint, then its bytes); 0x00 for a package with no
//! `attrs` package row, or 0x01 and that row's value; the count of targets (a varint), then the `targets` value and the `attrs` node value of
//! each, in the order of the package row. A `targets` value's dependencies and sources are sorted, each once, as the table holds them.
//!
//! `decode` refuses (`error.BadAnalysis`, `why` saying what) another version byte, bytes that end inside a field or go on past the last, a
//! row that does not decode, a failed package with a package row or a target, an evaluated one without its package row, a target of another
//! package, and a package row whose targets are not the ones given, in their order.

const std = @import("std");
const Allocator = std.mem.Allocator;
const labels = @import("labels");
const rule = @import("rule");
const bg = @import("buck2_graph");
const produce = @import("produce.zig");
const fb = bg.from_buck2;
const vt = bg.validity;
const at = bg.attrs;
const gt = bg.tables;
const table = bg.graph.table;

/// The first byte of the bytes of an analysis.
pub const version: u8 = 0x00;

pub const DecodeError = error{ OutOfMemory, BadAnalysis };

/// The package `cp` evaluated at `o.repository` with the globals `globals`, as bytes allocated from `a`.
pub fn run(a: Allocator, o: produce.Options, globals: rule.package.Natives, cp: labels.CellPath) Allocator.Error![]const u8 {
    return encode(a, try produce.evaluate(a, o, globals, cp));
}

/// The bytes of the evaluation `e`, allocated from `a`: the `targets` rows are made first, then the bytes are sized and written into one
/// allocation.
pub fn encode(a: Allocator, e: produce.Evaluation) Allocator.Error![]const u8 {
    const rows = try a.alloc([]const u8, e.nodes.len);
    for (e.nodes, rows) |n, *row| {
        const sorted: gt.Target = .{ .label = n.target.label, .kind = n.target.kind, .deps = try sortedOnce(a, n.target.deps), .srcs = try sortedOnce(a, n.target.srcs) };
        row.* = try gt.encodeTarget(a, sorted);
    }
    const package: []const u8 = if (e.row) |row| row.value else "";
    var size: usize = 1 + strSize(e.validity.value) + 1 + varintSize(e.nodes.len);
    if (e.row != null) size += strSize(package);
    for (e.nodes, rows) |n, row| size += strSize(row) + strSize(n.attrs);
    const out = try a.alloc(u8, size);
    var pos: usize = 0;
    out[pos] = version;
    pos += 1;
    pos = putStr(out, pos, e.validity.value);
    out[pos] = @intFromBool(e.row != null);
    pos += 1;
    if (e.row != null) pos = putStr(out, pos, package);
    pos = putVarint(out, pos, e.nodes.len);
    for (e.nodes, rows) |n, row| pos = putStr(out, putStr(out, pos, row), n.attrs);
    std.debug.assert(pos == size);
    return out;
}

fn varintSize(v: u64) usize {
    var buf: [table.max_varint]u8 = undefined;
    return table.encodeVarint(&buf, v);
}

fn strSize(s: []const u8) usize {
    return varintSize(s.len) + s.len;
}

/// Writes `v` at `out[pos..]` and answers where the next field starts.
fn putVarint(out: []u8, pos: usize, v: u64) usize {
    var buf: [table.max_varint]u8 = undefined;
    const n = table.encodeVarint(&buf, v);
    @memcpy(out[pos..][0..n], buf[0..n]);
    return pos + n;
}

fn putStr(out: []u8, pos: usize, s: []const u8) usize {
    const next = putVarint(out, pos, s.len);
    @memcpy(out[next..][0..s.len], s);
    return next + s.len;
}

/// A sorted copy of `items` with each string once, in `a`: a `targets` row's lists as graphstore's builder makes them.
pub fn sortedOnce(a: Allocator, items: []const []const u8) Allocator.Error![]const []const u8 {
    const out = try a.dupe([]const u8, items);
    std.mem.sort([]const u8, out, {}, lessString);
    var n: usize = 0;
    for (out) |s| {
        if (n > 0 and std.mem.eql(u8, out[n - 1], s)) continue;
        out[n] = s;
        n += 1;
    }
    return out[0..n];
}

fn lessString(_: void, x: []const u8, y: []const u8) bool {
    return std.mem.lessThan(u8, x, y);
}

/// Reads the fields of the bytes in order; every slice is of the bytes.
const Cursor = struct {
    data: []const u8,
    pos: usize = 1,

    fn varint(c: *Cursor) ?u64 {
        return table.decodeVarint(c.data, &c.pos);
    }

    fn bytes(c: *Cursor, n: u64) ?[]const u8 {
        if (n > c.data.len - c.pos) return null;
        const s = c.data[c.pos..][0..@intCast(n)];
        c.pos += s.len;
        return s;
    }

    fn str(c: *Cursor) ?[]const u8 {
        return c.bytes(c.varint() orelse return null);
    }

    fn byte(c: *Cursor) ?u8 {
        const s = c.bytes(1) orelse return null;
        return s[0];
    }
};

/// The evaluation the bytes `data` hold, its slices of `data` (which must outlive it) and its lists allocated from `a`.
pub fn decode(a: Allocator, data: []const u8, why: *[]const u8) DecodeError!produce.Evaluation {
    if (data.len == 0 or data[0] != version) return bad(a, why, &.{ "the analysis of a package does not start with the version byte 0x00" });
    var c: Cursor = .{ .data = data };
    const validity = c.str() orelse return short(a, why);
    const v = vt.decodePackage(a, validity) catch |e| return unreadable(a, why, "its `validity` row", e);
    var n1_buf: [20]u8 = undefined;
    const row: ?[]const u8 = switch (c.byte() orelse return short(a, why)) {
        0 => null,
        1 => c.str() orelse return short(a, why),
        else => |b| return bad(a, why, &.{ "the analysis of ", v.package, " has ", decimal(&n1_buf, b), " where 0 or 1 says whether a package row follows" }),
    };
    const count = c.varint() orelse return short(a, why);
    // Each target takes at least two bytes: a count above what is left is refused before anything is allocated.
    if (count > (data.len - c.pos) / 2) return short(a, why);
    const nodes = try a.alloc(fb.Node, @intCast(count));
    for (nodes) |*n| {
        const target = c.str() orelse return short(a, why);
        const attrs = c.str() orelse return short(a, why);
        n.* = .{ .target = gt.decodeTarget(a, target) catch |e| return unreadable(a, why, "a `targets` row", e), .attrs = attrs };
    }
    if (c.pos != data.len) return bad(a, why, &.{ "the analysis of ", v.package, " goes on past its last target" });
    return switch (v.outcome) {
        .failed => |message| {
            if (row != null or nodes.len > 0) return bad(a, why, &.{ "the analysis of ", v.package, " failed, and has targets or a package row" });
            return .{ .package = v.package, .row = null, .nodes = &.{}, .validity = .{ .package = v.package, .value = validity }, .loads = &.{}, .configuration = false, .failed = message };
        },
        .evaluated => |e| {
            const value = row orelse return bad(a, why, &.{ "the analysis of ", v.package, " has no package row" });
            try checkTargets(a, v.package, value, nodes, why);
            return .{
                .package = v.package,
                .row = .{ .package = v.package, .value = value },
                .nodes = nodes,
                .validity = .{ .package = v.package, .value = validity },
                .loads = e.loads,
                .configuration = e.configuration,
                .failed = null,
            };
        },
    };
}

/// Refuses a package row of `package` (`cell//dir`) that does not name `nodes`, in their order, or a target that is not of the package.
fn checkTargets(a: Allocator, package: []const u8, value: []const u8, nodes: []const fb.Node, why: *[]const u8) DecodeError!void {
    const p = at.decodePackage(a, value) catch |e| return unreadable(a, why, "its package row", e);
    const text = try std.fmt.allocPrint(a, "{s}//{s}", .{ p.cell, p.path });
    if (!std.mem.eql(u8, text, package)) return bad(a, why, &.{ "the analysis of ", package, " has the package row of ", text });
    var n1_buf: [20]u8 = undefined;
    var n2_buf: [20]u8 = undefined;
    if (p.names.len != nodes.len) return bad(a, why, &.{ "the package row of ", package, " names ", decimal(&n1_buf, p.names.len), " targets, and the analysis has ", decimal(&n2_buf, nodes.len) });
    for (p.names, nodes) |name, n| {
        const label = try std.fmt.allocPrint(a, "{s}:{s}", .{ package, name });
        if (!std.mem.eql(u8, label, n.target.label)) return bad(a, why, &.{ "the package row of ", package, " names ", label, " where the analysis has ", n.target.label });
    }
}

/// Refuses the analysis, `why` the `parts` joined (one function, not one per message: its failure to allocate is one arm).
fn bad(a: Allocator, why: *[]const u8, parts: []const []const u8) DecodeError {
    why.* = try std.mem.concat(a, u8, parts);
    return error.BadAnalysis;
}

/// `n` in decimal, written into `buf`.
fn decimal(buf: *[20]u8, n: u64) []const u8 {
    return buf[0..std.fmt.printInt(buf, n, 10, .lower, .{})];
}

fn short(a: Allocator, why: *[]const u8) DecodeError {
    return bad(a, why, &.{ "the analysis of a package ends inside a field" });
}

fn unreadable(a: Allocator, why: *[]const u8, what: []const u8, e: anyerror) DecodeError {
    if (e == error.OutOfMemory) return error.OutOfMemory;
    return bad(a, why, &.{ "the analysis of a package has ", what, " that cannot be read: ", @errorName(e) });
}
