//! //tools/docs/docblocks:docblocks_driver: the built program end to end, as the build runs it. The program is the environment variable
//! DOCBLOCKS of the test action (`exec_tools` in the BUCK file); the report goes to the writable directory BUILDRULES_TEST_WORK, by an
//! absolute path that must not reach the report.
//!
//! The two variables are how the build rule hands a test its inputs, not settings of the tool: `zig_test` (rules/zig/zig.bzl) runs the test
//! binary with no arguments of its own and gives a built program only as `exec_tools` (an absolute path in the environment) and the
//! writable directory only as BUILDRULES_TEST_WORK (set by the launcher, rules/zig/zig_launch.zig). docblocks itself reads no environment
//! variable: every setting it takes is a flag.

const std = @import("std");
const t = std.testing;

const Ran = struct { code: u8, stdout: []const u8 };

fn docblocks(a: std.mem.Allocator, args: []const []const u8) !Ran {
    const tool = try std.process.getEnvVarOwned(a, "DOCBLOCKS");
    const head = [_][]const u8{tool};
    const argv = try std.mem.concat(a, []const u8, &.{ &head, args });
    const got = try std.process.Child.run(.{ .allocator = a, .argv = argv });
    try t.expectEqualStrings("", got.stderr);
    return .{ .code = switch (got.term) {
        .Exited => |c| c,
        else => return error.NotExited,
    }, .stdout = got.stdout };
}

test "selftest_refuse_writes_the_exact_report_and_exits_1" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const work = try std.fs.cwd().realpathAlloc(a, try std.process.getEnvVarOwned(a, "BUILDRULES_TEST_WORK"));
    const out = try std.fs.path.join(a, &.{ work, "report.json" });
    const got = try docblocks(a, &.{ "selftest-refuse", "--report", out });
    try t.expectEqual(@as(u8, 1), got.code);
    try t.expectEqualStrings("tools/docs/docblocks/selftest.md:1:selftest: the refusal selftest-refuse writes\n", got.stdout);
    try t.expectEqualStrings("{\"refusals\":[{\"file\":\"tools/docs/docblocks/selftest.md\",\"line\":1,\"code\":\"selftest\"," ++
        "\"message\":\"the refusal selftest-refuse writes\"}]}\n", try std.fs.cwd().readFileAlloc(a, out, 1 << 16));
}

test "selftest_pass_writes_an_empty_report_and_exits_0_end_to_end" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const work = try std.fs.cwd().realpathAlloc(a, try std.process.getEnvVarOwned(a, "BUILDRULES_TEST_WORK"));
    const out = try std.fs.path.join(a, &.{ work, "pass.json" });
    const got = try docblocks(a, &.{ "selftest-pass", "--report", out });
    try t.expectEqual(@as(u8, 0), got.code);
    try t.expectEqualStrings("", got.stdout);
    try t.expectEqualStrings("{\"refusals\":[]}\n", try std.fs.cwd().readFileAlloc(a, out, 1 << 16));
}

test "the program exits 2 for a verb not implemented yet and for an unknown flag" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const verb = try docblocks(a, &.{"manifest"});
    try t.expectEqual(@as(u8, 2), verb.code);
    try t.expectEqualStrings("docblocks: manifest is not implemented\n", verb.stdout);
    const flag = try docblocks(a, &.{ "selftest-refuse", "--bogus", "x" });
    try t.expectEqual(@as(u8, 2), flag.code);
    try t.expect(std.mem.startsWith(u8, flag.stdout, "docblocks: unknown flag --bogus\nusage: docblocks manifest\n"));
}
