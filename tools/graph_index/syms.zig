//! public.syms: the public symbols of a library, the one file a dependent reads of a dependency.
//!
//!   public.syms 1
//!   <symbol id>
//!   ...
//!
//! The first line is exactly `public.syms 1`; then come zero or more lines, each a SCIP global symbol id (symbol_id.zig), strictly increasing
//! bytewise (sorted, no id twice); no line is empty and the file ends with a newline. `parse` refuses anything else and names the line.

const std = @import("std");
const common = @import("common.zig");
const symbol_id = @import("symbol_id.zig");
const Alloc = common.Alloc;

pub const header = "public.syms 1";

/// The ids sorted bytewise with the repeats dropped (in place); the returned slice is the ids that are left.
pub fn sortedUnique(ids: [][]const u8) [][]const u8 {
    std.mem.sort([]const u8, ids, {}, common.lessBytes);
    var n: usize = 0;
    for (ids) |id| {
        if (n > 0 and std.mem.eql(u8, ids[n - 1], id)) continue;
        ids[n] = id;
        n += 1;
    }
    return ids[0..n];
}

fn emit(ids: []const []const u8, o: *common.Out) void {
    o.put(header ++ "\n");
    for (ids) |id| {
        o.put(id);
        o.byte('\n');
    }
}

/// The file for `ids`, which are sorted and unique (`sortedUnique`).
pub fn format(a: Alloc, ids: []const []const u8) Alloc.Error![]u8 {
    return common.built(a, ids, emit);
}

/// The ids in `text` (slices of it). A refusal names `path` and the line: `<path>: line N: <what is wrong>`.
pub fn parse(d: *common.Diag, path: []const u8, text: []const u8) common.Error![]const []const u8 {
    if (!std.mem.startsWith(u8, text, header)) return d.fail(&.{ path, ": line 1: the first line must be `", header, "`" });
    const after = text[header.len..];
    if (after.len > 0 and after[0] != '\n') return d.fail(&.{ path, ": line 1: the first line must be `", header, "`" });
    if (after.len == 0) return d.fail(&.{ path, ": line 1: the file does not end with a newline" });
    const body = after[1..];
    var ids: std.ArrayList([]const u8) = .empty;
    if (body.len == 0) return ids.items;
    if (body[body.len - 1] != '\n') {
        var buf: [20]u8 = undefined;
        const at = common.decimal(std.mem.count(u8, body, "\n") + 2, &buf);
        return d.fail(&.{ path, ": line ", at, ": the file does not end with a newline" });
    }
    var it = std.mem.splitScalar(u8, body[0 .. body.len - 1], '\n');
    var line: u64 = 2;
    while (it.next()) |id| : (line += 1) {
        var buf: [20]u8 = undefined;
        const at = common.decimal(line, &buf);
        if (id.len == 0) return d.fail(&.{ path, ": line ", at, ": the line is empty" });
        if (symbol_id.check(id)) |fault| return d.fail(&.{ path, ": line ", at, ": not a symbol id (bad ", @tagName(fault), "): ", id });
        if (ids.items.len > 0) {
            const prev = ids.items[ids.items.len - 1];
            switch (std.mem.order(u8, prev, id)) {
                .eq => return d.fail(&.{ path, ": line ", at, ": the id is listed twice: ", id }),
                .gt => return d.fail(&.{ path, ": line ", at, ": the ids are not sorted: ", id, " comes after ", prev }),
                .lt => {},
            }
        }
        try ids.append(d.a, id);
    }
    return ids.items;
}

