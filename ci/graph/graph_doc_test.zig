//! The documentation JSON a library names (`graph_doc_json`) is an input of its graph key (ci/graph/doc/BUCK): lib_a, lib_b and lib_none are one source that name
//! a.json, b.json and no document. The files are the `[graph][key]` and `[graph][public.syms]` outputs of those targets and the two documents, staged by the test's `data`.

const std = @import("std");
const kit = @import("kit.zig");
const t = std.testing;

/// The lines of the staged key `name`, checked by `kit.parseKey`.
fn key(a: std.mem.Allocator, name: []const u8) ![]const []const u8 {
    return kit.parseKey(a, try kit.read(a, name));
}

test "the doc line of a key is the digest of the bytes of the library's documentation JSON" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_][]const u8{ "a", "b" }) |which| {
        const lines = try key(a, try std.fmt.allocPrint(a, "lib_{s}.key", .{which}));
        const json = try kit.read(a, try std.fmt.allocPrint(a, "{s}.json", .{which}));
        const want = try std.fmt.allocPrint(a, "doc {s}", .{try kit.sha256Hex(a, json)});
        // One source, no dependency: the header, the indexer, the source, the document and the key.
        try t.expectEqual(@as(usize, 5), lines.len);
        try t.expectEqualStrings(want, lines[3]);
    }
}

test "a library that names no documentation JSON has the line doc none" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const lines = try key(a, "lib_none.key");
    try t.expectEqual(@as(usize, 5), lines.len);
    try t.expectEqualStrings("doc none", lines[3]);
}

test "other documentation bytes change the doc line and the key line and nothing else" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expect(!std.mem.eql(u8, try kit.read(a, "a.json"), try kit.read(a, "b.json")));
    const names = [_][]const u8{ "lib_a.key", "lib_b.key", "lib_none.key" };
    for (names, 0..) |x, i| {
        for (names[i + 1 ..]) |y| {
            const kx = try key(a, x);
            const ky = try key(a, y);
            try t.expectEqual(kx.len, ky.len);
            for (kx, ky, 0..) |lx, ly, n| {
                // The header, the indexer and the source are the same; the doc line and the key line differ.
                if (n < 3) try t.expectEqualStrings(lx, ly) else try t.expect(!std.mem.eql(u8, lx, ly));
            }
        }
    }
}

test "the public.syms of a documented library is the one function of its source and nothing of its document" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // The default indexer's symbol names the library's package, so the two files differ in that and are each exactly this.
    for ([_][]const u8{ "a", "b" }) |which| {
        const want = try std.fmt.allocPrint(a, "public.syms 1\nbuildrules . buildrules//ci/graph/doc:lib_{s} . ci/graph/doc/lib/documented().\n", .{which});
        try t.expectEqualStrings(want, try kit.read(a, try std.fmt.allocPrint(a, "lib_{s}.syms", .{which})));
    }
}
