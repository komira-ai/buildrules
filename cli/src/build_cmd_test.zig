//! `buildrules build`, `test` and `run` through the command line (cli/build holds the commands and their own tests): the usage lists them
//! and `--help` prints each one's flags; the binary, which has no runner yet, refuses to build after reading the command line; a runner
//! the context gives builds, and `run` starts the program through the context's seam with the arguments after `--`.
const std = @import("std");
const kit = @import("testkit.zig");
const main = @import("main.zig");
const ctxm = @import("ctx.zig");
const build_cmd = @import("build_cmd");
const t = std.testing;

const rules_toml =
    \\[cells]
    \\root = "."
    \\
;

test "build_cmd: the usage lists build, test and run, and each one's --help prints its flags (defect: a command the usage does not name)" {
    const h = try kit.Harness.create();
    defer h.destroy();
    const top = h.run(&.{"--help"});
    try t.expect(kit.contains(top.out, "\n  build   build targets with a runner"));
    try t.expect(kit.contains(top.out, "\n  test    build and run the tests"));
    try t.expect(kit.contains(top.out, "\n  run     build one target and run its RunInfo"));
    for ([_][]const u8{ "build", "test", "run" }) |verb| {
        const r = h.run(&.{ verb, "--help" });
        try t.expectEqual(@as(u8, 0), r.code);
        try t.expectEqualStrings(try std.fmt.allocPrint(h.a(), "{s}\n", .{build_cmd.usageText(build_cmd.verbOf(verb).?)}), r.out);
    }
}

test "build_cmd: the binary with no runner reads the command line, then refuses to build, exit 1 (defect: a build that claims to have run)" {
    const h = try kit.Harness.create();
    defer h.destroy();
    try h.put("RULES.toml", rules_toml);
    const r = h.run(&.{ "build", "//a:b" });
    try t.expectEqual(@as(u8, 1), r.code);
    try t.expectEqualStrings("buildrules: build: this buildrules has no runner to build with\n", r.err);
    const usage = h.run(&.{ "test", "//a:b", "--frob" });
    try t.expectEqual(@as(u8, 2), usage.code);
}

var spawned: [8][]const u8 = undefined;
var spawned_len: usize = 0;

fn fakeSpawn(ctx: *ctxm.Ctx, argv: []const []const u8) anyerror!u8 {
    if (!kit.replaying) {
        spawned_len = 0;
        for (argv) |x| {
            spawned[spawned_len] = try ctx.a.dupe(u8, x);
            spawned_len += 1;
        }
    }
    return 5;
}

/// A runner whose one target has a RunInfo.
const Runner = struct {
    const vtable = build_cmd.Runner.VTable{ .begin = begin, .build = build, .testPattern = testPattern, .report = report };
    var unused: u8 = 0;

    fn runner() build_cmd.Runner {
        return .{ .ctx = &unused, .vtable = &vtable };
    }

    fn begin(_: *anyopaque, a: std.mem.Allocator, _: *const build_cmd.runner.Request) anyerror![]const u8 {
        return a.dupe(u8, "r1");
    }

    fn build(_: *anyopaque, a: std.mem.Allocator, _: build_cmd.runner.Pattern) anyerror!build_cmd.runner.Batch {
        const targets = try a.alloc(build_cmd.runner.Built, 1);
        targets[0] = .{ .label = "root//a:bin", .status = .ran, .run = &.{"buck-out/bin"} };
        return .{ .targets = targets, .jobs = .{ .jobs = 1, .ran = 1 } };
    }

    fn testPattern(_: *anyopaque, _: std.mem.Allocator, _: build_cmd.runner.Pattern) anyerror!build_cmd.runner.Tested {
        return error.NotHere;
    }

    fn report(_: *anyopaque, _: std.mem.Allocator) anyerror![]const u8 {
        return error.NotHere;
    }
};

test "build_cmd: run builds with the context's runner and starts the program through the context's seam, exiting with its code (defect: the program started outside the seam, or its code lost)" {
    const h = try kit.Harness.create();
    defer h.destroy();
    try h.put("RULES.toml", rules_toml);
    h.ctx.builder = Runner.runner();
    h.ctx.runner = &fakeSpawn;
    spawned_len = 0;
    const r = h.run(&.{ "run", "//a:bin", "--", "x" });
    try t.expectEqual(@as(u8, 5), r.code);
    try t.expectEqualStrings("", r.out);
    try t.expectEqualStrings("Request: r1\nran root//a:bin\nJobs: 1 (cached: 0, ran: 1, failed: 0)\n", r.err);
    try t.expectEqual(@as(usize, 2), spawned_len);
    try t.expectEqualStrings("buck-out/bin", spawned[0]);
    try t.expectEqualStrings("x", spawned[1]);
    // the runner's other calls, which this runner refuses, for the record of the test.
    try t.expectError(error.NotHere, Runner.testPattern(&Runner.unused, h.a(), .{ .recursive = .{ .cell = "root", .path = "" } }));
    try t.expectError(error.NotHere, Runner.report(&Runner.unused, h.a()));
}
