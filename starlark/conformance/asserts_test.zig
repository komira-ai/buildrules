//! asserts.star, the module the scripts load: it exports exactly the names the scripts load, and `asserts` has exactly the functions they call.

const std = @import("std");
const t = std.testing;
const kit = @import("testkit.zig");

/// The global names asserts.star binds at its top level that `load` can reach: `def NAME(` and `NAME = ...` at the start of a line, without a
/// leading underscore.
fn exported(a: std.mem.Allocator, src: []const u8) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    var it = std.mem.splitScalar(u8, src, '\n');
    while (it.next()) |line| {
        if (line.len == 0 or !(std.ascii.isAlphabetic(line[0]) or line[0] == '_')) continue;
        const rest = if (std.mem.startsWith(u8, line, "def ")) line[4..] else line;
        var end: usize = 0;
        while (end < rest.len and (std.ascii.isAlphanumeric(rest[end]) or rest[end] == '_')) end += 1;
        const name = rest[0..end];
        try t.expect(name.len != 0);
        if (name[0] != '_') try out.append(a, name);
    }
    std.mem.sort([]const u8, out.items, {}, lessThan);
    return out.items;
}

fn lessThan(_: void, x: []const u8, y: []const u8) bool {
    return std.mem.lessThan(u8, x, y);
}

/// The fields of `asserts = struct(...)`: one `NAME = ...,` per line up to the closing parenthesis.
fn fields(a: std.mem.Allocator, src: []const u8) ![]const []const u8 {
    const head = "asserts = struct(\n";
    const start = (std.mem.indexOf(u8, src, head) orelse return error.TestUnexpectedResult) + head.len;
    const end = std.mem.indexOfPos(u8, src, start, "\n)") orelse return error.TestUnexpectedResult;
    var out: std.ArrayList([]const u8) = .empty;
    var it = std.mem.splitScalar(u8, src[start..end], '\n');
    while (it.next()) |line| {
        const trimmed = std.mem.trim(u8, line, " ");
        try out.append(a, trimmed[0 .. std.mem.indexOf(u8, trimmed, " = ") orelse return error.TestUnexpectedResult]);
    }
    std.mem.sort([]const u8, out.items, {}, lessThan);
    return out.items;
}

test "asserts.star exports exactly asserts, assert and freeze: loading matches, len or froze from it fails, as misc.star expects" {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src = try std.fs.cwd().readFileAlloc(a, try kit.staged(a, "asserts.star"), 1 << 20);
    const names = try exported(a, src);
    try kit.expectLines(names, &.{ "assert", "asserts", "freeze" });
    for ([_][]const u8{ "matches", "len", "froze", "catch", "fail", "struct" }) |absent| {
        for (names) |n| try t.expect(!std.mem.eql(u8, n, absent));
    }
    try t.expect(std.mem.startsWith(u8, src, "# SPDX-License-Identifier: Apache-2.0\n"));
}

test "asserts.star: the fields of asserts are exactly the asserts.<name> the 10 scripts call" {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var called: std.ArrayList([]const u8) = .empty;
    for ([_][]const u8{ "assign", "bool", "builtin", "control", "dict", "float", "function", "misc", "set", "tuple" }) |name| {
        const bytes = try std.fs.cwd().readFileAlloc(a, try kit.staged(a, try std.fmt.allocPrint(a, "data/eval_go/{s}.star", .{name})), 1 << 20);
        var from: usize = 0;
        while (std.mem.indexOfPos(u8, bytes, from, "asserts.")) |at| {
            from = at + "asserts.".len;
            if (at > 0 and (std.ascii.isAlphanumeric(bytes[at - 1]) or bytes[at - 1] == '_')) continue;
            var end = from;
            while (end < bytes.len and (std.ascii.isAlphanumeric(bytes[end]) or bytes[end] == '_')) end += 1;
            const field = bytes[from..end];
            // `"asserts.star"`, the module's own name in each load.
            if (std.mem.eql(u8, field, "star")) continue;
            for (called.items) |seen| {
                if (std.mem.eql(u8, seen, field)) break;
            } else try called.append(a, field);
        }
    }
    std.mem.sort([]const u8, called.items, {}, lessThan);
    try kit.expectLines(called.items, &.{ "contains", "eq", "fail", "fails", "lt", "ne", "true" });
    const src = try std.fs.cwd().readFileAlloc(a, try kit.staged(a, "asserts.star"), 1 << 20);
    try kit.expectLines(try fields(a, src), called.items);
}
