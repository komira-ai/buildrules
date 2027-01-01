//! `Base`: the graph of the manifest a delta is made on, read whole: each live row of the tables a delta takes rows from, sorted by key, each
//! copied into the caller's arena (a reader's rows are valid until its next read).
//!
//! A delta reads `validity` (which packages the base holds, what each depended on and the edges of its loads), `attrs` (each package's
//! targets and the node row of each), `targets` and `files`; and `configured` when the base lists it. A base that lists no `validity` table was
//! not made by `graph build` (graphstore's `graph from-buck2` records nothing of what a package depended on), and a delta cannot be made on it.

const std = @import("std");
const Allocator = std.mem.Allocator;
const bg = @import("buck2_graph");
const gs = bg.graph;
const table = gs.table;
const vt = bg.validity;
const ct = bg.configured;
const at = bg.attrs;

/// `Refused`: the base graph cannot be read as a graph `graph build` wrote; `why` says which row or table.
pub const Error = error{ OutOfMemory, Refused };

pub const Base = struct {
    /// The base manifest's trunk.
    trunk: u64,
    /// Each table's live rows, sorted by key.
    validity: []const table.Entry,
    attrs: []const table.Entry,
    targets: []const table.Entry,
    files: []const table.Entry,
    /// Null when the base lists no `configured` table.
    configured: ?[]const table.Entry,
};

/// The row of `key` among `entries`, which are sorted by key; null when there is none.
pub fn find(entries: []const table.Entry, key: []const u8) ?table.Entry {
    var lo: usize = 0;
    var hi: usize = entries.len;
    while (lo < hi) {
        const mid = lo + (hi - lo) / 2;
        switch (std.mem.order(u8, entries[mid].key, key)) {
            .lt => lo = mid + 1,
            .gt => hi = mid,
            .eq => return entries[mid],
        }
    }
    return null;
}

/// The tables `read` needs a base to list.
const needed = [_][]const u8{ vt.name, "attrs", "targets", "files" };

/// The graph `r` has read the manifest of, everything allocated from `a`. A base that lists none of a table a delta needs, or whose
/// tables cannot be read, is refused, `why` saying which.
pub fn read(a: Allocator, r: *gs.GraphReader, why: *[]const u8) Error!Base {
    const m = r.manifest();
    for (needed) |name| {
        if (gs.manifest.schemaVersion(m, name) != null) continue;
        why.* = try std.fmt.allocPrint(a, "the base graph lists no `{s}` table: a delta is made on a graph `graph build` wrote", .{name});
        return error.Refused;
    }
    return .{
        .trunk = m.trunk,
        .validity = try scan(a, r, vt.name, why),
        .attrs = try scan(a, r, "attrs", why),
        .targets = try scan(a, r, "targets", why),
        .files = try scan(a, r, "files", why),
        .configured = if (gs.manifest.schemaVersion(m, ct.name) == null) null else try scan(a, r, ct.name, why),
    };
}

fn scan(a: Allocator, r: *gs.GraphReader, name: []const u8, why: *[]const u8) Error![]const table.Entry {
    return scanAll(a, r, name) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        else => {
            why.* = try std.fmt.allocPrint(a, "cannot read the table `{s}` of the base graph: {s}", .{ name, @errorName(e) });
            return error.Refused;
        },
    };
}

/// Every live row of table `name`, in key order.
fn scanAll(a: Allocator, r: *gs.GraphReader, name: []const u8) anyerror![]const table.Entry {
    var s = try r.scan(name, "", null);
    defer s.deinit();
    var out: std.ArrayList(table.Entry) = .empty;
    while (try s.next()) |e| try out.append(a, .{ .key = try a.dupe(u8, e.key), .value = try a.dupe(u8, e.value) });
    return out.items;
}

/// Fails with `fmt` formatted with `args` as the reason.
pub fn refuse(a: Allocator, why: *[]const u8, comptime fmt: []const u8, args: anytype) Error {
    why.* = try std.fmt.allocPrint(a, fmt, args);
    return error.Refused;
}

/// Fails with `what`, a row of the base graph, and the name of `e`, the reason it was not read; out of memory as itself.
pub fn unreadable(a: Allocator, why: *[]const u8, what: []const u8, e: anyerror) Error {
    if (e == error.OutOfMemory) return error.OutOfMemory;
    return refuse(a, why, "{s} cannot be read: {s}", .{ what, @errorName(e) });
}

/// The `attrs` row of the package `package` (`cell//dir`): its bytes, and the labels of the targets it names in their order.
pub const PackageRow = struct { value: []const u8, labels: []const []const u8 };

/// The package row of `package` among the base's `attrs` rows. A base with no row of a package its `validity` table lists is refused.
pub fn packageRow(a: Allocator, b: Base, package: []const u8, why: *[]const u8) Error!PackageRow {
    const row = find(b.attrs, &at.key(at.package_row, table.keys.h64(package))) orelse
        return refuse(a, why, "the base graph has no `attrs` row of the package `{s}`", .{package});
    const p = at.decodePackage(a, row.value) catch |e| return unreadable(a, why, "an `attrs` package row of the base graph", e);
    const out = try a.alloc([]const u8, p.names.len);
    for (p.names, out) |name, *label| label.* = try std.fmt.allocPrint(a, "{s}//{s}:{s}", .{ p.cell, p.path, name });
    return .{ .value = row.value, .labels = out };
}
