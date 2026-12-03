//! T21: a library's graph key follows the `public.syms` of its direct dependencies and nothing else of them (ci/graph/t21/BUCK). The dependencies a, b and c are
//! three modules named `dep`: a and b have the same public function with different bodies, c has another one; user_a, user_b and user_c are one source over each.
//! The files are the `[graph][key]` and `[graph][public.syms]` outputs of those targets, staged by the test's `data`.

const std = @import("std");
const kit = @import("kit.zig");
const t = std.testing;

fn arenaOver(backing: std.mem.Allocator) std.heap.ArenaAllocator {
    return std.heap.ArenaAllocator.init(backing);
}

test "dependencies that export the same function with different bodies have equal public.syms and different keys" {
    var arena = arenaOver(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const syms_a = try kit.read(a, "a.syms");
    const syms_b = try kit.read(a, "b.syms");
    try t.expectEqualStrings(syms_a, syms_b);
    try t.expectEqualStrings("public.syms 1\nbuildrules . fixture . value().\n", syms_a);
    // The body is an input of the dependency's own key: its `src` line is the digest of the file.
    const key_a = try kit.parseKey(a, try kit.read(a, "a.key"));
    const key_b = try kit.parseKey(a, try kit.read(a, "b.key"));
    try t.expect(!std.mem.eql(u8, key_a[2], key_b[2]));
    try t.expect(!std.mem.eql(u8, key_a[key_a.len - 1], key_b[key_b.len - 1]));
}

test "a dependency that exports another function has other public.syms" {
    var arena = arenaOver(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const syms_a = try kit.read(a, "a.syms");
    const syms_c = try kit.read(a, "c.syms");
    try t.expectEqualStrings("public.syms 1\nbuildrules . fixture . other().\n", syms_c);
    try t.expect(!std.mem.eql(u8, syms_a, syms_c));
}

test "libraries of one source over dependencies of equal public.syms have byte-equal keys" {
    var arena = arenaOver(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const key_a = try kit.read(a, "user_a.key");
    const key_b = try kit.read(a, "user_b.key");
    _ = try kit.parseKey(a, key_a);
    try t.expectEqualStrings(key_a, key_b);
}

test "a library over a dependency of other public.syms differs only in its dep line and its key line" {
    var arena = arenaOver(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const key_a = try kit.parseKey(a, try kit.read(a, "user_a.key"));
    const key_c = try kit.parseKey(a, try kit.read(a, "user_c.key"));
    try t.expectEqual(key_a.len, key_c.len);
    var differing: usize = 0;
    for (key_a, key_c) |line_a, line_c| {
        if (std.mem.eql(u8, line_a, line_c)) continue;
        differing += 1;
        const same_kind = (std.mem.startsWith(u8, line_a, "dep ") and std.mem.startsWith(u8, line_c, "dep ")) or
            (std.mem.startsWith(u8, line_a, "key ") and std.mem.startsWith(u8, line_c, "key "));
        if (!same_kind) {
            std.debug.print("a line other than dep and key differs:\n  {s}\n  {s}\n", .{ line_a, line_c });
            return error.TestUnexpectedResult;
        }
    }
    try t.expectEqual(@as(usize, 2), differing);
}

test "the dep line of a key is the digest of the dependency's public.syms bytes" {
    var arena = arenaOver(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_][]const u8{ "a", "b", "c" }) |which| {
        const key = try kit.parseKey(a, try kit.read(a, try std.fmt.allocPrint(a, "user_{s}.key", .{which})));
        const syms = try kit.read(a, try std.fmt.allocPrint(a, "{s}.syms", .{which}));
        const want = try std.fmt.allocPrint(a, "dep {s}", .{try kit.sha256Hex(a, syms)});
        // One source, one dependency: the lines are the header, the indexer, the source, the dependency, the document and the key.
        try t.expectEqual(@as(usize, 6), key.len);
        try t.expectEqualStrings(want, key[3]);
        try t.expectEqualStrings("doc none", key[4]);
    }
}
