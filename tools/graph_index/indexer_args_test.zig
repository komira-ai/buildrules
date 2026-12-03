//! The command line of the syntactic indexer (indexer.zig): every way it is refused, with the exact line it says, and that it writes nothing
//! when it refuses.

const std = @import("std");
const t = std.testing;
const kit = @import("testkit.zig");

const good = [_][]const u8{ "--language", "zig", "--package", "p", "--files-out", "out/files", "--syms-out", "out/public.syms" };

fn expectRefused(args: []const []const u8, want: []const u8) !void {
    var c = kit.Case.init();
    defer c.deinit();
    const r = kit.runIndexer(&c, args);
    try t.expectEqual(@as(u8, 1), r.status);
    try t.expectEqualStrings("", r.out);
    try t.expectEqualStrings(want, r.err);
    try t.expect(!c.exists("out"));
}

test "a required option that is missing is refused by name, in the order language, package, files-out, syms-out" {
    try expectRefused(&.{}, "syntactic: missing --language\n");
    try expectRefused(&.{ "--package", "p", "--files-out", "f", "--syms-out", "s" }, "syntactic: missing --language\n");
    try expectRefused(&.{ "--language", "zig" }, "syntactic: missing --package\n");
    try expectRefused(&.{ "--language", "zig", "--package", "p" }, "syntactic: missing --files-out\n");
    try expectRefused(&.{ "--language", "zig", "--package", "p", "--files-out", "f" }, "syntactic: missing --syms-out\n");
}

test "a language that is not zig, rust, mojo or c is refused" {
    try expectRefused(&.{ "--language", "go", "--package", "p", "--files-out", "f", "--syms-out", "s" }, "syntactic: --language must be zig, rust, mojo or c, not go\n");
    try expectRefused(&.{ "--language", "", "--package", "p", "--files-out", "f", "--syms-out", "s" }, "syntactic: --language must be zig, rust, mojo or c, not \n");
}

test "an option that is not known, has no value or is given twice is refused" {
    try expectRefused(&(good ++ [_][]const u8{"--nope"}), "syntactic: unknown option --nope\n");
    try expectRefused(&(good ++ [_][]const u8{"a.zig=src/a.zig"}), "syntactic: unknown option a.zig=src/a.zig\n");
    try expectRefused(&.{ "--language", "zig", "--package" }, "syntactic: --package needs a value\n");
    try expectRefused(&.{"--dep-syms"}, "syntactic: --dep-syms needs a value\n");
    try expectRefused(&(good ++ [_][]const u8{ "--package", "q" }), "syntactic: --package is given twice\n");
    try expectRefused(&(good ++ [_][]const u8{ "--doc-json", "a", "--doc-json", "b" }), "syntactic: --doc-json is given twice\n");
}

test "a source that is not NAME=PATH, has a name that is not a relative path, has no path, or repeats a name is refused" {
    try expectRefused(&(good ++ [_][]const u8{ "--", "plain" }), "syntactic: source needs NAME=PATH, got plain\n");
    try expectRefused(&(good ++ [_][]const u8{ "--", "../x=p" }), "syntactic: the name ../x (source) is not a relative path of plain segments\n");
    try expectRefused(&(good ++ [_][]const u8{ "--", "/abs=p" }), "syntactic: the name /abs (source) is not a relative path of plain segments\n");
    try expectRefused(&(good ++ [_][]const u8{ "--", "a=" }), "syntactic: source a= has no path\n");
    try expectRefused(&(good ++ [_][]const u8{ "--", "a.zig=x", "b.zig=y", "a.zig=z" }), "syntactic: the source name a.zig is given twice\n");
}
