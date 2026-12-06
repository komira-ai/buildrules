//! //tools/docs/docsite:docsite_driver: the built program end to end, as the build runs it. The program is the environment variable
//! DOCSITE of the test action (`exec_tools` in the BUCK file), and the files go to the writable directory BUILDRULES_TEST_WORK.
//!
//! The two variables are how the build rule hands a test its inputs, not settings of the tool: `zig_test` (rules/zig/zig.bzl) gives a
//! built program only as `exec_tools` (an absolute path in the environment) and the writable directory only as BUILDRULES_TEST_WORK
//! (set by the launcher, rules/zig/zig_launch.zig). docsite itself reads no environment variable: every setting it takes is a flag.

const std = @import("std");
const t = std.testing;

const Ran = struct { code: u8, stdout: []const u8 };

/// The program run with `args` in the directory `cwd`.
fn docsite(a: std.mem.Allocator, cwd: []const u8, args: []const []const u8) !Ran {
    const tool = try std.process.getEnvVarOwned(a, "DOCSITE");
    const argv = try std.mem.concat(a, []const u8, &.{ &.{tool}, args });
    const got = try std.process.Child.run(.{ .allocator = a, .argv = argv, .cwd = cwd });
    try t.expectEqualStrings("", got.stderr);
    return .{ .code = switch (got.term) {
        .Exited => |c| c,
        else => return error.NotExited,
    }, .stdout = got.stdout };
}

/// A page whose HTML holds every part a path, a flag order or a run could leak into: headings with ids, a footnote, a table, a fence.
const page = "# Page\n\n## Page\n\nText[^n] and https://example.com.\n\n| a |\n| - |\n| b |\n\n```sh\nmake\n```\n\n[^n]: A note.\n";

/// A fresh tree under BUILDRULES_TEST_WORK at `name`: docs.toml and docs/p.md. Returns its absolute path.
fn tree(a: std.mem.Allocator, name: []const u8) ![]const u8 {
    const work = try std.fs.cwd().realpathAlloc(a, try std.process.getEnvVarOwned(a, "BUILDRULES_TEST_WORK"));
    const root = try std.fs.path.join(a, &.{ work, name });
    try std.fs.cwd().makePath(try std.fs.path.join(a, &.{ root, "docs" }));
    var dir = try std.fs.cwd().openDir(root, .{});
    defer dir.close();
    try dir.writeFile(.{ .sub_path = "docs.toml", .data = "schema = 1\n" });
    try dir.writeFile(.{ .sub_path = "docs/p.md", .data = page });
    return root;
}

fn read(a: std.mem.Allocator, dir: []const u8, name: []const u8) ![]u8 {
    return std.fs.cwd().readFileAlloc(a, try std.fs.path.join(a, &.{ dir, name }), 1 << 20);
}

test "render_is_order_independent" {
    // The three flags in two orders, and both spellings: the same bytes.
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const root = try tree(a, "order");
    const first = try docsite(a, root, &.{ "render", "--docs", "docs.toml", "--page", "docs/p.md", "--out", "one.html" });
    try t.expectEqual(@as(u8, 0), first.code);
    try t.expectEqualStrings("", first.stdout);
    const second = try docsite(a, root, &.{ "render", "--out=two.html", "--page=docs/p.md", "--docs=docs.toml" });
    try t.expectEqual(@as(u8, 0), second.code);
    const one = try read(a, root, "one.html");
    try t.expect(std.mem.startsWith(u8, one, "<h1 id=\"page\">Page</h1>\n<h2 id=\"page-1\">Page</h2>\n"));
    try t.expectEqualStrings(one, try read(a, root, "two.html"));
}

test "render_is_path_independent" {
    // Two copies of the tree at two paths, one named relative to the working directory and one by an absolute path: the same bytes,
    // holding neither path.
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const left = try tree(a, "left");
    const right = try tree(a, "right/deeper");
    const l = try docsite(a, left, &.{ "render", "--docs", "docs.toml", "--page", "docs/p.md", "--out", "out.html" });
    try t.expectEqual(@as(u8, 0), l.code);
    const r = try docsite(a, left, &.{ "render", "--docs", try std.fs.path.join(a, &.{ right, "docs.toml" }), "--page", "docs/p.md", "--out", try std.fs.path.join(a, &.{ right, "out.html" }) });
    try t.expectEqual(@as(u8, 0), r.code);
    const got = try read(a, left, "out.html");
    try t.expectEqualStrings(got, try read(a, right, "out.html"));
    try t.expect(std.mem.indexOf(u8, got, left) == null);
    try t.expect(std.mem.indexOf(u8, got, right) == null);
}

test "the program exits 2 with the usage for an unknown verb and for a page it cannot read" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const root = try tree(a, "refused");
    const verb = try docsite(a, root, &.{"publish"});
    try t.expectEqual(@as(u8, 2), verb.code);
    try t.expectEqualStrings("docsite: unknown verb publish\nusage: docsite render --docs FILE --page FILE --out FILE\n", verb.stdout);
    const missing = try docsite(a, root, &.{ "render", "--docs", "docs.toml", "--page", "docs/q.md", "--out", "q.html" });
    try t.expectEqual(@as(u8, 2), missing.code);
    try t.expectEqualStrings("docsite: cannot read docs/q.md: FileNotFound\n", missing.stdout);
}
