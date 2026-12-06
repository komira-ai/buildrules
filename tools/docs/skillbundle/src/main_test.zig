// SPDX-License-Identifier: Apache-2.0
//! //tools/docs/skillbundle:skillbundle_driver: the built program end to end, as the build runs it. The program is the environment
//! variable SKILLBUNDLE of the test action (`exec_tools` in the BUCK file); the bundle, its tarball and the report are in the writable
//! directory BUILDRULES_TEST_WORK.
//!
//! The two variables are how the build rule hands a test its inputs, not settings of the tool: `zig_test` (rules/zig/zig.bzl) gives a
//! built program only as `exec_tools` (an absolute path in the environment) and the writable directory only as BUILDRULES_TEST_WORK.
//! skillbundle itself reads no environment variable: every setting it takes is a flag.

const std = @import("std");
const kit = @import("kit_test.zig");
const t = std.testing;

const Ran = struct { code: u8, stdout: []const u8 };

/// The program run with `args` in the directory `cwd`.
fn skillbundle(a: std.mem.Allocator, cwd: []const u8, args: []const []const u8) !Ran {
    const tool = try std.process.getEnvVarOwned(a, "SKILLBUNDLE");
    const argv = try std.mem.concat(a, []const u8, &.{ &.{tool}, args });
    const got = try std.process.Child.run(.{ .allocator = a, .argv = argv, .cwd = cwd });
    try t.expectEqualStrings("", got.stderr);
    return .{ .code = switch (got.term) {
        .Exited => |c| c,
        else => return error.NotExited,
    }, .stdout = got.stdout };
}

test "validate_end_to_end: a clean bundle exits 0 with the empty report, a refused one exits 1, an unknown flag 2" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const work = try std.fs.cwd().realpathAlloc(a, try std.process.getEnvVarOwned(a, "BUILDRULES_TEST_WORK"));
    const root = try std.fs.path.join(a, &.{ work, "e2e" });
    try std.fs.cwd().makePath(try std.fs.path.join(a, &.{ root, "skills", "demo", "references" }));
    var dir = try std.fs.cwd().openDir(root, .{});
    defer dir.close();
    try dir.writeFile(.{ .sub_path = "skills/demo/SKILL.md", .data = "---\nname: demo\ndescription: Show a demo.\n---\n# demo\n\nRead [the guide](references/guide.md).\n" });
    try dir.writeFile(.{ .sub_path = "skills/demo/references/guide.md", .data = "# Guide\n" });
    try dir.writeFile(.{ .sub_path = "skills/demo.tar.gz", .data = try kit.tarballOf(a, try std.fs.path.join(a, &.{ root, "skills", "demo" }), 0) });
    const args: []const []const u8 = &.{ "validate", "skills/demo", "--tarball", "skills/demo.tar.gz", "--tarball-again", "skills/demo.tar.gz", "--report", "r.json" };
    const clean = try skillbundle(a, root, args);
    try t.expectEqual(@as(u8, 0), clean.code);
    try t.expectEqualStrings("", clean.stdout);
    try t.expectEqualStrings("{\"refusals\":[]}\n", try dir.readFileAlloc(a, "r.json", 1 << 16));

    try dir.deleteFile("skills/demo/references/guide.md");
    const refused = try skillbundle(a, root, args);
    try t.expectEqual(@as(u8, 1), refused.code);
    try t.expectEqualStrings("demo.tar.gz:1:tarball-tree: demo/references/guide.md is not a file of the tree\n" ++
        "demo/SKILL.md:7:link-dead: `references/guide.md`: the bundle has no file references/guide.md\n", refused.stdout);

    const flag = try skillbundle(a, root, &.{ "validate", "skills/demo", "--bogus", "x" });
    try t.expectEqual(@as(u8, 2), flag.code);
    try t.expectEqualStrings("skillbundle: unknown flag --bogus\nusage: skillbundle validate DIR --tarball FILE --tarball-again FILE --report FILE\n", flag.stdout);
}
