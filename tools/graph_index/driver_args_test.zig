//! The command line of the driver (driver.zig): every way it is refused, with the exact line it says. A refused run starts no indexer and
//! writes no file.

const std = @import("std");
const t = std.testing;
const kit = @import("testkit.zig");

const required = [_][]const u8{ "--language", "zig", "--package", "p", "--indexer", "tool/indexer", "--files-out", "out/files", "--syms-out", "out/public.syms", "--key-out", "out/graph.key" };

fn expectRefused(args: []const []const u8, want: []const u8) !void {
    var c = kit.Case.init();
    defer c.deinit();
    try kit.driverFixture(&c);
    try c.put("tree/x.zig", "pub fn x() void {}\n");
    var fake = kit.Fake{ .c = &c };
    const r = kit.runDriver(&c, &fake, args);
    try t.expectEqual(@as(u8, 1), r.status);
    try t.expectEqualStrings("", r.out);
    try t.expectEqualStrings(want, r.err);
    try t.expectEqual(@as(usize, 0), fake.calls);
    try t.expect(!c.exists("out"));
}

test "a required option that is missing is refused by name, in the order language, package, indexer, files-out, syms-out, key-out" {
    try expectRefused(&.{}, "graph_index: missing --language\n");
    try expectRefused(&.{ "--language", "zig" }, "graph_index: missing --package\n");
    try expectRefused(&.{ "--language", "zig", "--package", "p" }, "graph_index: missing --indexer\n");
    try expectRefused(&.{ "--language", "zig", "--package", "p", "--indexer", "i" }, "graph_index: missing --files-out\n");
    try expectRefused(&.{ "--language", "zig", "--package", "p", "--indexer", "i", "--files-out", "f" }, "graph_index: missing --syms-out\n");
    try expectRefused(&.{ "--language", "zig", "--package", "p", "--indexer", "i", "--files-out", "f", "--syms-out", "s" }, "graph_index: missing --key-out\n");
    try expectRefused(&.{ "--package", "p", "--indexer", "i", "--files-out", "f", "--syms-out", "s", "--key-out", "k" }, "graph_index: missing --language\n");
}

test "a language that is not zig, rust, mojo or c is refused" {
    try expectRefused(&.{ "--language", "go", "--package", "p", "--indexer", "i", "--files-out", "f", "--syms-out", "s", "--key-out", "k" }, "graph_index: --language must be zig, rust, mojo or c, not go\n");
}

test "an option that is not known, has no value, or is given twice is refused" {
    try expectRefused(&(required ++ [_][]const u8{"--nope"}), "graph_index: unknown option --nope\n");
    try expectRefused(&(required ++ [_][]const u8{"--"}), "graph_index: unknown option --\n");
    try expectRefused(&(required ++ [_][]const u8{ "--", "a=b" }), "graph_index: unknown option --\n");
    try expectRefused(&(required ++ [_][]const u8{"stray"}), "graph_index: unknown option stray\n");
    try expectRefused(&.{ "--language", "zig", "--package" }, "graph_index: --package needs a value\n");
    try expectRefused(&(required ++ [_][]const u8{"--src"}), "graph_index: --src needs a value\n");
    try expectRefused(&(required ++ [_][]const u8{"--dep-syms"}), "graph_index: --dep-syms needs a value\n");
    try expectRefused(&(required ++ [_][]const u8{ "--doc-json", "a", "--doc-json", "b" }), "graph_index: --doc-json is given twice\n");
    try expectRefused(&(required ++ [_][]const u8{ "--indexer", "other" }), "graph_index: --indexer is given twice\n");
    try expectRefused(&(required ++ [_][]const u8{ "--key-out", "other" }), "graph_index: --key-out is given twice\n");
}

test "a --src or --src-tree that is not NAME=PATH, whose name is not a relative path, or that has no path is refused" {
    try expectRefused(&(required ++ [_][]const u8{ "--src", "plain" }), "graph_index: --src needs NAME=PATH, got plain\n");
    try expectRefused(&(required ++ [_][]const u8{ "--src-tree", "plain" }), "graph_index: --src-tree needs NAME=PATH, got plain\n");
    try expectRefused(&(required ++ [_][]const u8{ "--src", "../a.zig=src/a.zig" }), "graph_index: the name ../a.zig (--src) is not a relative path of plain segments\n");
    try expectRefused(&(required ++ [_][]const u8{ "--src", "/a.zig=src/a.zig" }), "graph_index: the name /a.zig (--src) is not a relative path of plain segments\n");
    try expectRefused(&(required ++ [_][]const u8{ "--src", "a//b.zig=src/a.zig" }), "graph_index: the name a//b.zig (--src) is not a relative path of plain segments\n");
    try expectRefused(&(required ++ [_][]const u8{ "--src-tree", "=tree" }), "graph_index: the name  (--src-tree) is not a relative path of plain segments\n");
    try expectRefused(&(required ++ [_][]const u8{ "--src", "a.zig=" }), "graph_index: --src a.zig= has no path\n");
    try expectRefused(&(required ++ [_][]const u8{ "--src-tree", "lib=" }), "graph_index: --src-tree lib= has no path\n");
}

test "a source name that is given twice is refused, whether by two --src or by --src and a tree" {
    try expectRefused(&(required ++ [_][]const u8{ "--src", "a.zig=src/a.zig", "--src", "a.zig=src/b.zig" }), "graph_index: the source name a.zig is given twice\n");
    try expectRefused(&(required ++ [_][]const u8{ "--src", "t/x.zig=src/a.zig", "--src-tree", "t=tree" }), "graph_index: the source name t/x.zig is given twice\n");
    try expectRefused(&(required ++ [_][]const u8{ "--src-tree", "t=tree", "--src-tree", "t=tree" }), "graph_index: the source name t/x.zig is given twice\n");
}
