//! The driver when an allocation fails (driver.zig): each run is replayed with the allocator failing at its first allocation, then its second, and so
//! on to the last; every run in which one failed ends with status 1, and the run in which none did is the plain one, whose outputs are then checked.

const std = @import("std");
const t = std.testing;
const kit = @import("testkit.zig");

const Ctx = struct {
    c: *kit.Case,
    fake: *kit.Fake,
    args: []const []const u8,
};

fn step(ctx: *const Ctx, alloc: std.mem.Allocator) u8 {
    return kit.runDriverWith(ctx.c, alloc, ctx.fake.runner(), ctx.args).status;
}

fn sweepOf(c: *kit.Case, fake: *kit.Fake, args: []const []const u8, want_status: u8) !void {
    try c.tmp.dir.deleteTree("out");
    const ctx = Ctx{ .c = c, .fake = fake, .args = args };
    const result = try kit.sweep(&ctx, step);
    try t.expectEqual(want_status, result.status);
}

test "every allocation of a run with sources, a tree, dependencies and a doc, failed in turn" {
    var c = kit.Case.init();
    defer c.deinit();
    try kit.driverFixture(&c);
    try c.put("tree/x.zig", "pub fn x() void {}\n");
    try c.put("tree/sub/y.zig", "pub fn y() void {}\n");
    var fake = kit.Fake{ .c = &c, .extra_stdout = "read dep1.syms\n", .extra_stderr = "note\n" };
    const args = try kit.driverArgs(&c, &.{ "--src", "a.zig=src/a.zig", "--src", "d/b.zig=src/b.zig", "--src-tree", "t=tree", "--dep-syms", "dep1.syms", "--dep-syms", "dep2.syms", "--doc-json", "doc.json" });
    try sweepOf(&c, &fake, args, 0);
    try t.expect(c.exists("out/graph.key"));
    try t.expect(c.exists("out/files/t/sub/y.zig.kgfi"));
}

test "every allocation of a run with no sources and no dependencies, failed in turn" {
    var c = kit.Case.init();
    defer c.deinit();
    try kit.driverFixture(&c);
    var fake = kit.Fake{ .c = &c };
    try sweepOf(&c, &fake, try kit.driverArgs(&c, &.{}), 0);
    try t.expect(c.exists("out/graph.key"));
}

test "every allocation of a run that is refused after the indexer ran, failed in turn" {
    var c = kit.Case.init();
    defer c.deinit();
    try kit.driverFixture(&c);
    const args = try kit.driverArgs(&c, &.{ "--src", "a.zig=src/a.zig", "--src", "d/b.zig=src/b.zig", "--dep-syms", "dep2.syms", "--doc-json", "doc.json" });
    var undeclared = kit.Fake{ .c = &c, .extra_stdout = "read nowhere\n" };
    try sweepOf(&c, &undeclared, args, 1);
    var garbage = kit.Fake{ .c = &c, .extra_stdout = "garbage\n" };
    try sweepOf(&c, &garbage, args, 1);
    var failed = kit.Fake{ .c = &c, .status = 2, .extra_stderr = "x\n" };
    try sweepOf(&c, &failed, args, 1);
    var gone = kit.Fake{ .c = &c, .not_started = "FileNotFound" };
    try sweepOf(&c, &gone, args, 1);
    var bad_syms = kit.Fake{ .c = &c, .after = kit.writes("out/public.syms", "bad\n") };
    try sweepOf(&c, &bad_syms, args, 1);
    var stray = kit.Fake{ .c = &c, .after = kit.writes("out/files/stray", "x") };
    try sweepOf(&c, &stray, args, 1);
    var missing = kit.Fake{ .c = &c, .after = kit.removes("out/files/d/b.zig.kgfi") };
    try sweepOf(&c, &missing, args, 1);
    var no_magic = kit.Fake{ .c = &c, .after = kit.writes("out/files/a.zig.kgfi", "nope") };
    try sweepOf(&c, &no_magic, args, 1);
}

test "every allocation of a run that is refused before the indexer ran, failed in turn" {
    var c = kit.Case.init();
    defer c.deinit();
    try kit.driverFixture(&c);
    try c.put("bad.syms", "bad\n");
    try c.tmp.dir.symLink("nowhere", "dangling.zig", .{});
    try c.tmp.dir.makePath("tree");
    try c.tmp.dir.symLink("nowhere.zig", "tree/dangling.zig", .{});
    var fake = kit.Fake{ .c = &c };
    try sweepOf(&c, &fake, try kit.driverArgs(&c, &.{ "--src", "a.zig=src/nope.zig" }), 1);
    try sweepOf(&c, &fake, try kit.driverArgs(&c, &.{ "--dep-syms", "bad.syms" }), 1);
    try sweepOf(&c, &fake, try kit.driverArgs(&c, &.{ "--dep-syms", "nope.syms" }), 1);
    try sweepOf(&c, &fake, try kit.driverArgs(&c, &.{ "--doc-json", "nope.json" }), 1);
    try sweepOf(&c, &fake, try kit.driverArgs(&c, &.{ "--src-tree", "t=nodir" }), 1);
    try sweepOf(&c, &fake, try kit.driverArgs(&c, &.{ "--src-tree", "t=tree" }), 1);
    try sweepOf(&c, &fake, try kit.driverArgs(&c, &.{ "--src", "a.zig=src/a.zig", "--src", "a.zig=src/b.zig" }), 1);
    try sweepOf(&c, &fake, try kit.driverArgs(&c, &.{ "--bogus" }), 1);
    try sweepOf(&c, &fake, &.{ "--language", "go" }, 1);
    try t.expectEqual(@as(usize, 0), fake.calls);
}

test "every allocation of a run whose indexer is named without a directory and whose tree holds many sources, failed in turn" {
    var c = kit.Case.init();
    defer c.deinit();
    try c.put("indexer", "abc");
    for ([_][]const u8{ "a", "b", "c", "d", "e", "f" }) |name| {
        try c.put(try std.fmt.allocPrint(c.a(), "tree/{s}.zig", .{name}), "pub fn x() void {}\n");
    }
    var fake = kit.Fake{ .c = &c };
    const args: []const []const u8 = &.{ "--language", "zig", "--package", "p", "--indexer", "indexer", "--files-out", "out/files", "--syms-out", "out/public.syms", "--key-out", "out/graph.key", "--src-tree", "t=tree" };
    try sweepOf(&c, &fake, args, 0);
    try c.tmp.dir.deleteTree("out");
    try t.expectEqual(@as(u8, 0), kit.runDriver(&c, &fake, args).status);
    try t.expectEqualStrings("./indexer", fake.argv[0]);
    try t.expect(c.exists("out/files/t/f.zig.kgfi"));
}
