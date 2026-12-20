//! The side-by-side check (docs/bxl-replacements.md): what a script printed and what the program that replaces it printed, on the same
//! repository, are the same text, or a difference the exclusions list names with its reason.
//!
//! The exclusions list (tools/query_checks/exclusions.txt) is a run of entries, each a line with the name of a pair and then, indented, the three
//! fields `old: TEXT`, `new: TEXT` and `why: TEXT`, in that order; blank lines and lines starting `#` are not read. An entry accepts the pair
//! of that name when the script printed exactly OLD and the program exactly NEW (each one line; a final newline of an output is not part of
//! it). An entry no pair used is refused too: a difference ruled acceptable that no longer occurs is a list that says what is not so. A pair
//! of which either side printed nothing is refused whatever the other printed: two empty outputs compare nothing.

const std = @import("std");
const Allocator = std.mem.Allocator;

pub const Exclusion = struct { name: []const u8, old: []const u8, new: []const u8, why: []const u8 };

/// A pair to compare: its name and the two outputs.
pub const Pair = struct { name: []const u8, old: []const u8, new: []const u8 };

/// The entries of the exclusions list `text`, or the reason it is not one, with its line number.
pub const Parsed = union(enum) { ok: []const Exclusion, bad: []const u8 };

pub fn parseExclusions(a: Allocator, text: []const u8) Allocator.Error!Parsed {
    var out: std.ArrayList(Exclusion) = .empty;
    const fields = [_][]const u8{ "old: ", "new: ", "why: " };
    var current: ?Exclusion = null;
    var next_field: usize = 0;
    var lines = std.mem.splitScalar(u8, text, '\n');
    var number: usize = 0;
    while (lines.next()) |line| {
        number += 1;
        if (line.len == 0 or line[0] == '#') continue;
        if (line[0] != ' ') {
            if (current != null) return .{ .bad = try std.fmt.allocPrint(a, "line {d}: the entry {s} has no `{s}` line", .{ number, current.?.name, std.mem.trimRight(u8, fields[next_field], " ") }) };
            for (out.items) |e| {
                if (std.mem.eql(u8, e.name, line)) return .{ .bad = try std.fmt.allocPrint(a, "line {d}: the entry {s} is given twice", .{ number, line }) };
            }
            current = .{ .name = line, .old = "", .new = "", .why = "" };
            next_field = 0;
            continue;
        }
        const field = std.mem.trimLeft(u8, line, " ");
        if (current == null) return .{ .bad = try std.fmt.allocPrint(a, "line {d}: a field before the name of an entry", .{number}) };
        if (!std.mem.startsWith(u8, field, fields[next_field])) return .{ .bad = try std.fmt.allocPrint(a, "line {d}: the entry {s} needs `{s}` here", .{ number, current.?.name, std.mem.trimRight(u8, fields[next_field], " ") }) };
        const value = field[fields[next_field].len..];
        switch (next_field) {
            0 => current.?.old = value,
            1 => current.?.new = value,
            else => current.?.why = value,
        }
        next_field += 1;
        if (next_field == fields.len) {
            try out.append(a, current.?);
            current = null;
        }
    }
    if (current) |e| return .{ .bad = try std.fmt.allocPrint(a, "the entry {s} has no `{s}` line", .{ e.name, std.mem.trimRight(u8, fields[next_field], " ") }) };
    return .{ .ok = out.items };
}

/// An output without its final newline.
fn body(s: []const u8) []const u8 {
    return if (std.mem.endsWith(u8, s, "\n")) s[0 .. s.len - 1] else s;
}

/// Compares each pair and writes a line for each (`same`, `excluded` with the reason, or `differs` with both texts), then a line for each
/// exclusion no pair used. True when every pair is the same or excluded and every exclusion was used.
pub fn compare(a: Allocator, pairs: []const Pair, exclusions: []const Exclusion, w: *std.Io.Writer) (Allocator.Error || std.Io.Writer.Error)!bool {
    var ok = true;
    const used = try a.alloc(bool, exclusions.len);
    @memset(used, false);
    for (pairs) |p| {
        const old = body(p.old);
        const new = body(p.new);
        if (old.len == 0 or new.len == 0) {
            ok = false;
            try w.print("empty: {s}: the {s} printed nothing\n", .{ p.name, if (old.len == 0) "script" else "program" });
            continue;
        }
        if (std.mem.eql(u8, old, new)) {
            try w.print("same: {s}\n", .{p.name});
            continue;
        }
        const hit = for (exclusions, 0..) |e, k| {
            if (std.mem.eql(u8, e.name, p.name) and std.mem.eql(u8, e.old, old) and std.mem.eql(u8, e.new, new)) break k;
        } else null;
        if (hit) |k| {
            used[k] = true;
            try w.print("excluded: {s}: {s}\n", .{ p.name, exclusions[k].why });
            continue;
        }
        ok = false;
        try w.print("differs: {s}\n  old: {s}\n  new: {s}\n", .{ p.name, old, new });
    }
    for (exclusions, 0..) |e, k| {
        if (used[k]) continue;
        ok = false;
        try w.print("unused exclusion: {s}: no pair of that name printed that old and that new text\n", .{e.name});
    }
    return ok;
}
