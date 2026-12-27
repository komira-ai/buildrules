//! symbols.txt, the hand-kept list of every symbol the library exports, and what differs between it and a list of the symbols a library
//! has: what both tests of the list share (symbols_test.zig reads the built library's, abi_test.zig capi.zig's).
const std = @import("std");
const Allocator = std.mem.Allocator;

pub const listed_text = @embedFile("symbols.txt");

/// The names of `text`, one a line; a line that starts with `#` and an empty line are none. Each is a view into `text`.
pub fn names(gpa: Allocator, text: []const u8) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    errdefer out.deinit(gpa);
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |l| {
        if (l.len == 0 or l[0] == '#') continue;
        try out.append(gpa, l);
    }
    return out.toOwnedSlice(gpa);
}

fn less(_: void, x: []const u8, y: []const u8) bool {
    return std.mem.lessThan(u8, x, y);
}

fn has(list: []const []const u8, name: []const u8) bool {
    for (list) |x| {
        if (std.mem.eql(u8, x, name)) return true;
    }
    return false;
}

/// What differs between the list `text` and the symbols `actual` (in any order), one line each in `out`: a line of the list out of order
/// or given twice, a symbol the list lacks, and a listed symbol that is not one.
pub fn problems(gpa: Allocator, text: []const u8, actual: []const []const u8, out: *std.ArrayList(u8)) !void {
    const listed = try names(gpa, text);
    defer gpa.free(listed);
    for (listed, 0..) |n, i| {
        if (i > 0 and !less({}, listed[i - 1], n)) try out.print(gpa, "{s} is not after {s}: the list is sorted, each once\n", .{ n, listed[i - 1] });
    }
    const sorted = try gpa.dupe([]const u8, actual);
    defer gpa.free(sorted);
    std.mem.sort([]const u8, sorted, {}, less);
    for (sorted) |s| {
        if (!has(listed, s)) try out.print(gpa, "{s} is exported and not listed\n", .{s});
    }
    for (listed) |n| {
        if (!has(sorted, n)) try out.print(gpa, "{s} is listed and not exported\n", .{n});
    }
}
