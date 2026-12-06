//! //tools/docs/skillbundle:skillbundle_driver: the built program end to end, as the build runs it. The program is the environment variable
//! SKILLBUNDLE of the test action (`exec_tools` in the BUCK file); it runs in the fixture repository (`assemble/tierstore` of the writable
//! directory BUILDRULES_TEST_WORK, testdata/assemble in the BUCK file) and writes its bundle and report there by absolute paths, which must
//! not reach the report.
//!
//! The two variables are how the build rule hands a test its inputs, not settings of the tool: `zig_test` (rules/zig/zig.bzl) runs the test
//! binary with no arguments of its own and gives a built program only as `exec_tools` (an absolute path in the environment) and the
//! writable directory only as BUILDRULES_TEST_WORK (set by the launcher, rules/zig/zig_launch.zig). skillbundle itself reads no environment
//! variable: every setting it takes is a flag.

const std = @import("std");
const t = std.testing;

const Ran = struct { code: u8, stdout: []const u8 };

/// The program run with `args` in the directory `cwd`.
fn skillbundle(a: std.mem.Allocator, cwd: []const u8, args: []const []const u8) !Ran {
    const tool = try std.process.getEnvVarOwned(a, "SKILLBUNDLE");
    const head = [_][]const u8{tool};
    const argv = try std.mem.concat(a, []const u8, &.{ &head, args });
    const got = try std.process.Child.run(.{ .allocator = a, .argv = argv, .cwd = cwd });
    try t.expectEqualStrings("", got.stderr);
    return .{ .code = switch (got.term) {
        .Exited => |c| c,
        else => return error.NotExited,
    }, .stdout = got.stdout };
}

fn workDir(a: std.mem.Allocator) ![]const u8 {
    return std.fs.cwd().realpathAlloc(a, try std.process.getEnvVarOwned(a, "BUILDRULES_TEST_WORK"));
}

test "assemble_end_to_end: the fixture's tree, its tarball and the report of none, exit 0" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const work = try workDir(a);
    const repo = try std.fs.path.join(a, &.{ work, "assemble", "tierstore" });
    const out = try std.fs.path.join(a, &.{ work, "driver-out" });
    const report = try std.fs.path.join(a, &.{ work, "driver.json" });
    const got = try skillbundle(a, repo, &.{
        "assemble", "--docs", "docs.toml", "--out", out, "--report", report,
        "--page", "docs/index.md", "docs/configure.md", "docs/configuration.md",
        "--example-root", "examples", "--cli", "build/cli.md",
    });
    try t.expectEqual(@as(u8, 0), got.code);
    try t.expectEqualStrings("", got.stdout);
    const cwd = std.fs.cwd();
    try t.expectEqualStrings("{\"refusals\":[]}\n", try cwd.readFileAlloc(a, report, 1 << 16));
    const want = try cwd.readFileAlloc(a, try std.fs.path.join(a, &.{ repo, "expect", "tierstore", "SKILL.md" }), 1 << 20);
    try t.expectEqualStrings(want, try cwd.readFileAlloc(a, try std.fs.path.join(a, &.{ out, "tierstore", "SKILL.md" }), 1 << 20));
    const tgz = try cwd.readFileAlloc(a, try std.fs.path.join(a, &.{ out, "tierstore.tar.gz" }), 1 << 20);
    try t.expect(std.mem.startsWith(u8, tgz, &.{ 0x1f, 0x8b }));
}

test "refused_end_to_end: a link from / is skill-link-outside, printed and in the report, no bundle, exit 1" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const work = try workDir(a);
    const repo = try std.fs.path.join(a, &.{ work, "refused" });
    var dir = try std.fs.cwd().makeOpenPath(repo, .{});
    defer dir.close();
    try dir.makePath("docs");
    try dir.writeFile(.{ .sub_path = "docs.toml", .data =
        \\schema = 1
        \\name = "demo"
        \\summary = "A demo tool."
        \\license = "Apache-2.0"
        \\lang = "en"
        \\home = "docs/index.md"
        \\
        \\[pages]
        \\roots = ["docs"]
        \\
        \\[skill]
        \\name = "demo"
        \\use_when = "Running the demo."
        \\text = "docs/skill.md"
        \\
    });
    try dir.writeFile(.{ .sub_path = "docs/skill.md", .data = "# Demo\n\nSee [the page](/abs.md).\n" });
    const report = try std.fs.path.join(a, &.{ repo, "r.json" });
    const got = try skillbundle(a, repo, &.{ "assemble", "--docs", "docs.toml", "--out", "out", "--report", report });
    try t.expectEqual(@as(u8, 1), got.code);
    const message = "the link `/abs.md` is absolute; a link of the skill is relative to its text page";
    try t.expectEqualStrings("docs/skill.md:3:skill-link-outside: " ++ message ++ "\n", got.stdout);
    try t.expectEqualStrings("{\"refusals\":[{\"file\":\"docs/skill.md\",\"line\":3,\"code\":\"skill-link-outside\",\"message\":\"" ++ message ++ "\"}]}\n", try dir.readFileAlloc(a, "r.json", 1 << 16));
    try t.expectError(error.FileNotFound, dir.access("out", .{}));
}

test "the program exits 2 for no verb and for an unknown flag" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const work = try workDir(a);
    const usage = "usage: skillbundle assemble --docs FILE --out DIR --report FILE [--page FILE...] [--example-root DIR...] [--cli FILE] [--api DIR]\n";
    const none = try skillbundle(a, work, &.{});
    try t.expectEqual(@as(u8, 2), none.code);
    try t.expectEqualStrings("skillbundle: no verb\n" ++ usage, none.stdout);
    const bogus = try skillbundle(a, work, &.{ "assemble", "--bogus", "x" });
    try t.expectEqual(@as(u8, 2), bogus.code);
    try t.expectEqualStrings("skillbundle: unknown flag --bogus\n" ++ usage, bogus.stdout);
}
