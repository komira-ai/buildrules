// SPDX-License-Identifier: Apache-2.0
//! cli.zig: each refusal of the flag grammar with exit 2, a clean bundle (exit 0, the empty report), a refused one (exit 1, its lines and
//! report), an input that cannot be read and a report that cannot be written (exit 2, nothing written), a report that cannot be rendered,
//! and every allocation failing.

const std = @import("std");
const cli = @import("cli.zig");
const report = @import("docblocks_lib").report;
const kit = @import("kit_test.zig");
const t = std.testing;
const Allocator = std.mem.Allocator;

const usage = "usage: skillbundle assemble --docs FILE --out DIR --report FILE [--page FILE...] [--example-root DIR...] [--cli FILE] [--api DIR]\n" ++
    "       skillbundle validate DIR --tarball FILE --tarball-again FILE --report FILE\n";

/// A bundle `x` in `dir` with SKILL.md `skill`, and its tarball `x.tar.gz`.
fn bundle(a: Allocator, dir: std.fs.Dir, skill: []const u8) !void {
    try dir.makePath("x");
    var b = try dir.openDir("x", .{ .iterate = true });
    defer b.close();
    try b.writeFile(.{ .sub_path = "SKILL.md", .data = skill });
    try dir.writeFile(.{ .sub_path = "x.tar.gz", .data = try kit.gzipStored(a, try kit.tarOf(a, b, "x", 0)) });
}

test "flags_refused_exit_2: each refusal of the grammar, with the usage" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const full = [_][]const u8{ "--tarball", "x.tar.gz", "--tarball-again", "x.tar.gz", "--report", "r.json" };
    const cases = [_]struct { argv: []const []const u8, why: []const u8 }{
        .{ .argv = &.{"skillbundle"}, .why = "no verb" },
        .{ .argv = &.{ "skillbundle", "bogus" }, .why = "unknown verb bogus" },
        // A verb as long as `validate` or `assemble` is compared byte by byte, not by length.
        .{ .argv = &.{ "skillbundle", "validata" }, .why = "unknown verb validata" },
        .{ .argv = &.{ "skillbundle", "assembly" }, .why = "unknown verb assembly" },
        .{ .argv = &.{ "skillbundle", "validate" }, .why = "validate needs the bundle directory DIR first" },
        .{ .argv = &.{ "skillbundle", "validate", "" }, .why = "validate needs the bundle directory DIR first" },
        .{ .argv = &(.{ "skillbundle", "validate" } ++ full), .why = "validate needs the bundle directory DIR first" },
        .{ .argv = &(.{ "skillbundle", "validate", "." } ++ full), .why = "DIR . does not end in the bundle's name" },
        .{ .argv = &(.{ "skillbundle", "validate", "a/.." } ++ full), .why = "DIR a/.. does not end in the bundle's name" },
        .{ .argv = &(.{ "skillbundle", "validate", "/" } ++ full), .why = "DIR / does not end in the bundle's name" },
        .{ .argv = &(.{ "skillbundle", "validate", "x", "--bogus", "1" } ++ full), .why = "unknown flag --bogus" },
        .{ .argv = &(.{ "skillbundle", "validate", "x", "tarball", "1" } ++ full), .why = "unknown flag tarball" },
        .{ .argv = &(.{ "skillbundle", "validate", "x", "--report=b" } ++ full), .why = "--report given twice" },
        .{ .argv = &(.{ "skillbundle", "validate", "x" } ++ full ++ .{"--report"}), .why = "--report given twice" },
        .{ .argv = &.{ "skillbundle", "validate", "x", "--report" }, .why = "--report needs a value" },
        .{ .argv = &.{ "skillbundle", "validate", "x", "--report=" }, .why = "--report needs a value" },
        .{ .argv = &.{ "skillbundle", "validate", "x", "--report", "" }, .why = "--report needs a value" },
        .{ .argv = &.{ "skillbundle", "validate", "x", "--report", "r" }, .why = "--tarball is required" },
        .{ .argv = &.{ "skillbundle", "validate", "x", "--report", "r", "--tarball=t" }, .why = "--tarball-again is required" },
        .{ .argv = &.{ "skillbundle", "validate", "x", "--tarball=t", "--tarball-again=t" }, .why = "--report is required" },
    };
    for (cases) |c| {
        errdefer std.debug.print("case: {s}\n", .{c.why});
        const got = try cli.run(a, std.fs.cwd(), c.argv);
        try t.expectEqual(@as(u8, 2), got.code);
        try t.expectEqualStrings(try std.mem.concat(a, u8, &.{ "skillbundle: ", c.why, "\n", usage }), got.stdout);
    }
}

test "validate_clean_exit_0_refused_exit_1: the report written each time, the lines printed" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    try bundle(a, tmp.dir, "---\nname: x\ndescription: Use it.\n---\n# x\n");
    const argv = [_][]const u8{ "skillbundle", "validate", "x", "--tarball", "x.tar.gz", "--tarball-again=x.tar.gz", "--report", "r.json" };
    const clean = try cli.run(a, tmp.dir, &argv);
    try t.expectEqual(@as(u8, 0), clean.code);
    try t.expectEqualStrings("", clean.stdout);
    try t.expectEqualStrings("{\"refusals\":[]}\n", try tmp.dir.readFileAlloc(a, "r.json", 1 << 16));

    try bundle(a, tmp.dir, "---\nname: xy\ndescription: Use it.\n---\n# x\n\nUse it.\n");
    const refused = try cli.run(a, tmp.dir, &argv);
    try t.expectEqual(@as(u8, 1), refused.code);
    try t.expectEqualStrings("x/SKILL.md:2:name-dir-mismatch: name `xy` is not the name of its directory, `x`\n" ++
        "x/SKILL.md:7:use-when-copy: this page holds the description whole; the front matter is its one home\n", refused.stdout);
    try t.expectEqualStrings("{\"refusals\":[{\"file\":\"x/SKILL.md\",\"line\":2,\"code\":\"name-dir-mismatch\",\"message\":\"name `xy` is not the " ++
        "name of its directory, `x`\"},{\"file\":\"x/SKILL.md\",\"line\":7,\"code\":\"use-when-copy\",\"message\":\"this page holds the " ++
        "description whole; the front matter is its one home\"}]}\n", try tmp.dir.readFileAlloc(a, "r.json", 1 << 16));
}

test "unreadable_input_and_unwritable_report_exit_2_and_write_nothing" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    try bundle(a, tmp.dir, "---\nname: x\ndescription: d\n---\n");
    const missing = try cli.run(a, tmp.dir, &.{ "skillbundle", "validate", "x", "--tarball", "none.tar.gz", "--tarball-again", "x.tar.gz", "--report", "r.json" });
    try t.expectEqual(@as(u8, 2), missing.code);
    try t.expectEqualStrings("skillbundle: cannot read none.tar.gz: FileNotFound\n", missing.stdout);
    try t.expectError(error.FileNotFound, tmp.dir.access("r.json", .{}));
    const unwritable = try cli.run(a, tmp.dir, &.{ "skillbundle", "validate", "x", "--tarball", "x.tar.gz", "--tarball-again", "x.tar.gz", "--report", "no/r.json" });
    try t.expectEqual(@as(u8, 2), unwritable.code);
    try t.expectEqualStrings("skillbundle: cannot write no/r.json: FileNotFound\n", unwritable.stdout);
}

test "a_report_that_cannot_be_rendered_exit_2: a file named by an absolute path or not in UTF-8" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    var abs = [_]report.Refusal{.{ .file = "/x/SKILL.md", .line = 1, .code = "name-bad", .message = "m" }};
    const got = try cli.writeReport(a, tmp.dir, "r.json", &abs);
    try t.expectEqual(@as(u8, 2), got.code);
    try t.expectEqualStrings("skillbundle: the report cannot be written: AbsolutePath\n", got.stdout);
    var utf = [_]report.Refusal{.{ .file = "\xff/SKILL.md", .line = 1, .code = "name-bad", .message = "m" }};
    try t.expectEqualStrings("skillbundle: the report cannot be written: InvalidUtf8\n", (try cli.writeReport(a, tmp.dir, "r.json", &utf)).stdout);
    try t.expectError(error.FileNotFound, tmp.dir.access("r.json", .{}));
}

fn runAll(a: Allocator, dir: std.fs.Dir, argvs: []const []const []const u8) !void {
    for (argvs) |argv| _ = try cli.run(a, dir, argv);
}

test "every allocation of run failing in turn returns OutOfMemory" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    try bundle(a, tmp.dir, "---\nname: xy\ndescription: d\n---\n# x\n");
    const argvs = [_][]const []const u8{
        &.{ "skillbundle", "validate", "x", "--tarball", "x.tar.gz", "--tarball-again", "x.tar.gz", "--report", "r.json" },
        &.{ "skillbundle", "validate", "x", "--tarball", "none", "--tarball-again", "x.tar.gz", "--report", "r.json" },
        &.{ "skillbundle", "validate", "x", "--tarball", "x.tar.gz", "--tarball-again", "x.tar.gz", "--report", "no/r.json" },
        &.{ "skillbundle", "validate", "x", "--bogus" },
        &.{"skillbundle"},
    };
    for (argvs) |argv| try kit.everyAllocationFails(runAll, .{ tmp.dir, @as([]const []const []const u8, &.{argv}) });
    var abs = [_]report.Refusal{.{ .file = "/x", .line = 1, .code = "c", .message = "m" }};
    try kit.everyAllocationFails(cli.writeReport, .{ tmp.dir, @as([]const u8, "r.json"), @as([]report.Refusal, &abs) });
}
