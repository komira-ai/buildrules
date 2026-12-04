// SPDX-License-Identifier: Apache-2.0
//! scan.zig: each thing a help must not hold, found at its line and column; its boundaries (39 hex digits pass, 40 do not; a `/` that
//! starts no word is no path); a clean help gives nothing; text that is not UTF-8 is reported alone.

const std = @import("std");
const scan = @import("scan.zig");
const t = std.testing;

fn expectOne(text: []const u8, code: []const u8, line: usize, column: usize) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const got = try scan.scan(arena.allocator(), text);
    try t.expectEqual(@as(usize, 1), got.len);
    try t.expectEqualStrings(code, got[0].code);
    try t.expectEqual(line, got[0].line);
    try t.expectEqual(column, got[0].column);
}

test "a clean help gives no finding" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const help = "Usage: demo [OPTIONS]\n\nSee https://example.org/demo/docs and/or a/b, a / b, ./x and //x.\n" ++
        "  --level <N>  0123456789abcdef0123456789abcdef0123456 (39 hex digits)\n";
    try t.expectEqual(@as(usize, 0), (try scan.scan(arena.allocator(), help)).len);
    try t.expectEqual(@as(usize, 0), (try scan.scan(arena.allocator(), "")).len);
    try t.expectEqual(@as(usize, 0), (try scan.scan(arena.allocator(), "end with a slash /")).len);
}

test "an escape byte is found at its line and column" {
    try expectOne("Usage:\n  \x1b[1mdemo\x1b[0m\n", "help-escape", 2, 3);
    try expectOne("\x1b", "help-escape", 1, 1);
}

test "40 hex digits are refused and 39 are not, in either case" {
    try expectOne("commit 0123456789abcdef0123456789abcdef01234567\n", "help-hex", 1, 8);
    try expectOne("a\nb\n0123456789ABCDEF0123456789ABCDEF01234567xyz", "help-hex", 3, 1);
    try t.expectEqual(@as(?usize, null), scan.hexRun("0123456789abcdef0123456789abcdef0123456"));
    try t.expectEqual(@as(?usize, 1), scan.hexRun("-0123456789abcdef0123456789abcdef01234567"));
    // A run of 64 (a sha256) is found where it starts, once.
    try t.expectEqual(@as(?usize, 2), scan.hexRun("x " ++ "ab" ** 32));
}

test "an absolute path is found wherever a word starts, and nowhere else" {
    try expectOne("  --config <FILE>  [default: /opt/demo/demo.toml]\n", "help-path", 1, 30);
    try expectOne("/usr/bin/demo", "help-path", 1, 1);
    const starts = [_][]const u8{ " ", "\t", "\n", "=", "\"", "'", "`", "(", "[", "<", "{" };
    for (starts) |before| {
        var buf: [16]u8 = undefined;
        const text = try std.fmt.bufPrint(&buf, "x{s}/tmp", .{before});
        try t.expectEqual(@as(?usize, 1 + before.len), scan.absolutePath(text));
    }
    try t.expectEqual(@as(?usize, 1), scan.absolutePath("=/_x"));
    try t.expectEqual(@as(?usize, 1), scan.absolutePath(" /.config"));
    const not_paths = [_][]const u8{ "https://example.org/x", "a/b", "and/or", " / ", " /", " //x", " /-x", "x:/y", "./x", "~/x" };
    for (not_paths) |text| try t.expectEqual(@as(?usize, null), scan.absolutePath(text));
}

test "every finding of a help, in order: escape, hex, path" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const got = try scan.scan(arena.allocator(), "/a\n0123456789abcdef0123456789abcdef01234567\n\x1b[0m\n");
    try t.expectEqual(@as(usize, 3), got.len);
    try t.expectEqualStrings("help-escape", got[0].code);
    try t.expectEqual(@as(usize, 3), got[0].line);
    try t.expectEqualStrings("help-hex", got[1].code);
    try t.expectEqual(@as(usize, 2), got[1].line);
    try t.expectEqualStrings("help-path", got[2].code);
    try t.expectEqual(@as(usize, 1), got[2].line);
    try t.expectEqualStrings("an absolute path", got[2].what);
}

test "text that is not UTF-8 is reported alone" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const got = try scan.scan(arena.allocator(), "/a \x1b \xff");
    try t.expectEqual(@as(usize, 1), got.len);
    try t.expectEqualStrings("help-utf8", got[0].code);
    try t.expectEqualStrings("the help is not UTF-8", got[0].what);
}

test "every allocation that fails is returned as OutOfMemory" {
    for ([_][]const u8{ "/a\n0123456789abcdef0123456789abcdef01234567\n\x1b[0m\n", "\xff" }) |text| {
        var n: usize = 0;
        while (true) : (n += 1) {
            var arena = std.heap.ArenaAllocator.init(t.allocator);
            defer arena.deinit();
            var failing = t.FailingAllocator.init(arena.allocator(), .{ .fail_index = n, .resize_fail_index = 0 });
            if (scan.scan(failing.allocator(), text)) |_| break else |e| try t.expectEqual(error.OutOfMemory, e);
        }
    }
}
