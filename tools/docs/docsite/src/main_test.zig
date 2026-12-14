//! //tools/docs/docsite:docsite_driver: the built program end to end, as the build runs it: render, llms-lint and check-dist. The program
//! is the environment variable DOCSITE of the test action (`exec_tools` in the BUCK file), and the files go to the writable directory
//! BUILDRULES_TEST_WORK.
//!
//! The two variables are how the build rule hands a test its inputs, not settings of the tool: `zig_test` (rules/zig/zig.bzl) gives a
//! built program only as `exec_tools` (an absolute path in the environment) and the writable directory only as BUILDRULES_TEST_WORK
//! (set by the launcher, rules/zig/zig_launch.zig). docsite itself reads no environment variable: every setting it takes is a flag.

const std = @import("std");
const fixture = @import("fixture_test.zig");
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

/// A fresh copy of the fixture site (testdata/site/README.md) under BUILDRULES_TEST_WORK at `name`. Returns its absolute path.
fn tree(a: std.mem.Allocator, name: []const u8) ![]const u8 {
    const work = try std.fs.cwd().realpathAlloc(a, try std.process.getEnvVarOwned(a, "BUILDRULES_TEST_WORK"));
    const root = try std.fs.path.join(a, &.{ work, name });
    try std.fs.cwd().makePath(root);
    var dir = try std.fs.cwd().openDir(root, .{});
    defer dir.close();
    try fixture.write(dir);
    return root;
}

/// Every file under `dir`, path and bytes, in the order of the paths.
fn files(a: std.mem.Allocator, dir: []const u8) ![]const [2][]const u8 {
    var d = try std.fs.cwd().openDir(dir, .{ .iterate = true });
    defer d.close();
    var walker = try d.walk(a);
    defer walker.deinit();
    var out = std.ArrayList([2][]const u8).empty;
    while (try walker.next()) |e| {
        if (e.kind != .file) continue;
        try out.append(a, .{ try a.dupe(u8, e.path), try d.readFileAlloc(a, e.path, 1 << 20) });
    }
    std.mem.sort([2][]const u8, out.items, {}, struct {
        fn lt(_: void, x: [2][]const u8, y: [2][]const u8) bool {
            return std.mem.lessThan(u8, x[0], y[0]);
        }
    }.lt);
    return out.items;
}

fn expectSameFiles(want: []const [2][]const u8, got: []const [2][]const u8) !void {
    try t.expectEqual(want.len, got.len);
    for (want, got) |w, g| {
        try t.expectEqualStrings(w[0], g[0]);
        try t.expectEqualStrings(w[1], g[1]);
    }
}

test "site_of_12_pages_identical_in_two_runs_and_at_two_paths" {
    // The fixture site of twelve pages rendered twice into two directories, and once more from a copy of the tree at another path named
    // by an absolute path: every file the same bytes in all three, holding neither path.
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const left = try tree(a, "left");
    const right = try tree(a, "right/deeper");
    const one = try docsite(a, left, &.{ "render", "--docs", "docs.toml", "--out", "one" });
    try t.expectEqual(@as(u8, 0), one.code);
    try t.expectEqualStrings("", one.stdout);
    const two = try docsite(a, left, &.{ "render", "--docs", "docs.toml", "--out", "two" });
    try t.expectEqual(@as(u8, 0), two.code);
    const far = try docsite(a, left, &.{ "render", "--docs", try std.fs.path.join(a, &.{ right, "docs.toml" }), "--out", try std.fs.path.join(a, &.{ right, "out" }) });
    try t.expectEqual(@as(u8, 0), far.code);
    const first = try files(a, try std.fs.path.join(a, &.{ left, "one" }));
    // Twelve pages and their twelve raw twins, 404.html, two style sheets, two example files, llms.txt, llms-full.txt, robots.txt and
    // sitemap.xml.
    try t.expectEqual(@as(usize, 33), first.len);
    try expectSameFiles(first, try files(a, try std.fs.path.join(a, &.{ left, "two" })));
    try expectSameFiles(first, try files(a, try std.fs.path.join(a, &.{ right, "out" })));
    for (first) |f| {
        try t.expect(std.mem.indexOf(u8, f[1], left) == null);
        try t.expect(std.mem.indexOf(u8, f[1], right) == null);
    }
}

test "render_is_order_independent" {
    // The two flags in both orders, and both spellings: the same bytes.
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const root = try tree(a, "order");
    const first = try docsite(a, root, &.{ "render", "--docs", "docs.toml", "--out", "one" });
    try t.expectEqual(@as(u8, 0), first.code);
    const second = try docsite(a, root, &.{ "render", "--out=two", "--docs=docs.toml" });
    try t.expectEqual(@as(u8, 0), second.code);
    try expectSameFiles(try files(a, try std.fs.path.join(a, &.{ root, "one" })), try files(a, try std.fs.path.join(a, &.{ root, "two" })));
}

test "the program exits 2 with the usage for an unknown verb, and 1 for a refused site" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const root = try tree(a, "refused");
    const verb = try docsite(a, root, &.{"publish"});
    try t.expectEqual(@as(u8, 2), verb.code);
    try t.expectEqualStrings("docsite: unknown verb publish\nusage: docsite render --docs FILE --out DIR [--api DIR] [--cli FILE] [--skill DIR]\n       docsite llms-lint --dist DIR\n" ++
        "       docsite check-dist --dist DIR\n       docsite publish-script --dist DIR --name NAME --out DIR\n       docsite mcp-on --docs FILE\n" ++
        "       docsite mcp-flags --docs FILE --out FILE [--descriptors FILE]\n", verb.stdout);
    try std.fs.cwd().writeFile(.{ .sub_path = try std.fs.path.join(a, &.{ root, "docs/faq.md" }), .data = "# FAQ\n\n[x](/x)\n" });
    const refused = try docsite(a, root, &.{ "render", "--docs", "docs.toml", "--out", "out" });
    try t.expectEqual(@as(u8, 1), refused.code);
    try t.expectEqualStrings("docsite: link-escape: docs/faq.md:3: `/x` starts with `/`; a link of a page is relative to the page\n", refused.stdout);
}

test "llms_lint_end_to_end: the site render wrote passes llms-lint, exit 0; a dist whose llms.txt is not there is exit 2" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const root = try tree(a, "lint");
    try t.expectEqual(@as(u8, 0), (try docsite(a, root, &.{ "render", "--docs", "docs.toml", "--out", "out" })).code);
    const clean = try docsite(a, root, &.{ "llms-lint", "--dist", "out" });
    try t.expectEqual(@as(u8, 0), clean.code);
    try t.expectEqualStrings("", clean.stdout);
    try std.fs.cwd().deleteFile(try std.fs.path.join(a, &.{ root, "out/llms.txt" }));
    const missing = try docsite(a, root, &.{ "llms-lint", "--dist", "out" });
    try t.expectEqual(@as(u8, 2), missing.code);
    try t.expect(std.mem.startsWith(u8, missing.stdout, "docsite: "));
}

test "check_dist_end_to_end: the site render wrote passes check-dist, exit 0; one with a page left without its raw twin is exit 1" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const root = try tree(a, "check");
    try t.expectEqual(@as(u8, 0), (try docsite(a, root, &.{ "render", "--docs", "docs.toml", "--out", "out" })).code);
    const clean = try docsite(a, root, &.{ "check-dist", "--dist", "out" });
    try t.expectEqualStrings("", clean.stdout);
    try t.expectEqual(@as(u8, 0), clean.code);
    try std.fs.cwd().deleteFile(try std.fs.path.join(a, &.{ root, "out/docs/faq.md" }));
    const refused = try docsite(a, root, &.{ "check-dist", "--dist", "out" });
    try t.expectEqual(@as(u8, 1), refused.code);
    // Two lines: the page without its twin, and the line of llms.txt that names the twin.
    try t.expect(std.mem.startsWith(u8, refused.stdout, "docsite: twin: docs/faq/index.html: the page has no raw twin `docs/faq.md`\n" ++
        "docsite: llms-dead-url: llms.txt:"));
    try t.expectEqual(@as(usize, 2), std.mem.count(u8, refused.stdout, "\n"));
}
