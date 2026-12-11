// SPDX-License-Identifier: Apache-2.0
//! The expect.json of a fixture: what it names, and where a report differs from it. Pure: no I/O.
//!
//! An expect.json is a report of docblocks, written by hand: of `manifest` and `links`, `{"refusals":[...]}` (and `"listed":[...]` for
//! links), each row an object with a string `code`; of `run`, `{"page":...,"rows":[...],"refusals":[...]}`, each row an object with a
//! string `class`. A fixture is of the codes (or classes) its expect.json names.

const std = @import("std");
const plan = @import("plan.zig");
const Allocator = std.mem.Allocator;

/// What an expect.json names, or why it is not a report (said for a person).
pub const Names = union(enum) { names: []const []const u8, bad: []const u8 };

/// `why`, formatted by the caller (its failure passed on here, so that the one branch on it is this function's), as why a text is no
/// report.
fn bad(why: Allocator.Error![]u8) Allocator.Error!Names {
    return .{ .bad = try why };
}

/// The codes (`key` .code: of the `refusals` and `listed` arrays) or classes (.class: of `rows`) `text` names, in the order written,
/// each once.
pub fn names(alloc: Allocator, text: []const u8, key: plan.Key) Allocator.Error!Names {
    const root = std.json.parseFromSliceLeaky(std.json.Value, alloc, text, .{}) catch |e| switch (e) {
        error.OutOfMemory => |oom| return oom,
        else => return bad(std.fmt.allocPrint(alloc, "not JSON: {s}", .{@errorName(e)})),
    };
    if (root != .object) return bad(std.fmt.allocPrint(alloc, "not a JSON object", .{}));
    const arrays: []const []const u8 = switch (key) {
        .code => &.{ "refusals", "listed" },
        .class => &.{"rows"},
    };
    const field = @tagName(key);
    var out: std.ArrayList([]const u8) = .empty;
    for (arrays, 0..) |name, k| {
        const v = root.object.get(name) orelse {
            // `refusals` and `rows` are in every report of their verbs; `listed` only in the reports of `links`.
            if (k == 0) return bad(std.fmt.allocPrint(alloc, "no `{s}` array", .{name}));
            continue;
        };
        if (v != .array) return bad(std.fmt.allocPrint(alloc, "`{s}` is not an array", .{name}));
        for (v.array.items, 0..) |row, i| {
            const s = if (row == .object) row.object.get(field) else null;
            const text_of = if (s) |x| (if (x == .string) x.string else null) else null;
            const got = text_of orelse return bad(std.fmt.allocPrint(alloc, "row {d} of `{s}` has no string `{s}`", .{ i, name, field }));
            for (out.items) |seen| {
                if (std.mem.eql(u8, seen, got)) break;
            } else try out.append(alloc, got);
        }
    }
    return .{ .names = out.items };
}

/// Where a report differs from its expect.json: the line (from 1) of the first byte that differs, and that line of each (without its
/// newline; a file that ends before it has the empty line).
pub const Difference = struct { line: usize, want: []const u8, got: []const u8 };

fn lineAt(text: []const u8, from: usize) []const u8 {
    const end = std.mem.indexOfScalarPos(u8, text, from, '\n') orelse text.len;
    return text[from..end];
}

/// The first difference between `want` and `got`, byte for byte; null when they are the same bytes.
pub fn difference(want: []const u8, got: []const u8) ?Difference {
    const at = std.mem.indexOfDiff(u8, want, got) orelse return null;
    const start = if (std.mem.lastIndexOfScalar(u8, want[0..at], '\n')) |n| n + 1 else 0;
    return .{
        .line = std.mem.count(u8, want[0..start], "\n") + 1,
        // `start` is at or before the first byte that differs, so within both.
        .want = lineAt(want, start),
        .got = lineAt(got, start),
    };
}
