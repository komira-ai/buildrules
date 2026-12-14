// SPDX-License-Identifier: Apache-2.0
//! //tools/docs/protodoc:protodoc_driver: the built program end to end, as the build runs it. The program is the environment variable
//! PROTODOC of the test action (`exec_tools` in the BUCK file); the descriptor set is written from code (converge_test.zig) into the
//! writable directory BUILDRULES_TEST_WORK, and the pages go there too.
//!
//! The two variables are how the build rule hands a test its inputs, not settings of the tool: `zig_test` (rules/zig/zig.bzl) gives a built
//! program only as `exec_tools` and the writable directory only as BUILDRULES_TEST_WORK. protodoc itself reads no environment variable:
//! every setting it takes is a flag.

const std = @import("std");
const C = @import("converge_test.zig");
const t = std.testing;

const Ran = struct { code: u8, stdout: []const u8 };

fn protodoc(a: std.mem.Allocator, cwd: []const u8, args: []const []const u8) !Ran {
    const tool = try std.process.getEnvVarOwned(a, "PROTODOC");
    const head = [_][]const u8{tool};
    const argv = try std.mem.concat(a, []const u8, &.{ &head, args });
    const got = try std.process.Child.run(.{ .allocator = a, .argv = argv, .cwd = cwd });
    try t.expectEqualStrings("", got.stderr);
    return .{ .code = switch (got.term) {
        .Exited => |c| c,
        else => return error.NotExited,
    }, .stdout = got.stdout };
}

test "pages_writes_the_golden_converge_page_and_exits_0" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const work = try std.fs.cwd().realpathAlloc(a, try std.process.getEnvVarOwned(a, "BUILDRULES_TEST_WORK"));
    var dir = try std.fs.cwd().openDir(work, .{});
    defer dir.close();
    try dir.writeFile(.{ .sub_path = "set.binpb", .data = try C.bytes(a) });
    const got = try protodoc(a, work, &.{ "pages", "--descriptors", "set.binpb", "--out", "api" });
    try t.expectEqualStrings("protodoc: wrote 7 pages\n", got.stdout);
    try t.expectEqual(@as(u8, 0), got.code);
    try t.expectEqualStrings(@embedFile("testdata/releases_converge.md"), try dir.readFileAlloc(a, "api/Releases/Converge.md", 1 << 20));
    try t.expectEqualStrings(@embedFile("testdata/hostkeeper.operator.v1.Convergence.md"), try dir.readFileAlloc(a, "api/hostkeeper.operator.v1/Convergence.md", 1 << 20));
    const check = try protodoc(a, work, &.{ "check", "--descriptors", "set.binpb", "--max-page-lines", "18" });
    try t.expectEqualStrings("protodoc: Releases/Converge.md: 19 lines, over the cap of 18 (--max-page-lines)\n", check.stdout);
    try t.expectEqual(@as(u8, 1), check.code);
}

test "catalog_writes_the_golden_converge_catalog_and_exits_0; an unknown flag is exit 2" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const work = try std.fs.cwd().realpathAlloc(a, try std.process.getEnvVarOwned(a, "BUILDRULES_TEST_WORK"));
    var dir = try std.fs.cwd().openDir(work, .{});
    defer dir.close();
    try dir.writeFile(.{ .sub_path = "catalog_set.binpb", .data = try C.bytes(a) });
    const got = try protodoc(a, work, &.{ "catalog", "--descriptors", "catalog_set.binpb", "--server", "hostkeeper", "--out", "mcp/catalog.json" });
    try t.expectEqualStrings("protodoc: wrote mcp/catalog.json, tools: 1\n", got.stdout);
    try t.expectEqual(@as(u8, 0), got.code);
    try t.expectEqualStrings(@embedFile("testdata/releases_converge.catalog.json"), try dir.readFileAlloc(a, "mcp/catalog.json", 1 << 20));
    const refused = try protodoc(a, work, &.{ "catalog", "--descriptors", "catalog_set.binpb", "--server", "hostkeeper", "--out", "gone.json", "--exclude", "Releases/Gone" });
    try t.expectEqual(@as(u8, 1), refused.code);
    try t.expectEqualStrings("protodoc: Releases/Gone: excluded, but it is no method of the services listed\n", refused.stdout);
    const flag = try protodoc(a, work, &.{ "check", "--bogus", "x" });
    try t.expectEqual(@as(u8, 2), flag.code);
    try t.expect(std.mem.startsWith(u8, flag.stdout, "protodoc: unknown flag --bogus\nusage: protodoc check "));
}
