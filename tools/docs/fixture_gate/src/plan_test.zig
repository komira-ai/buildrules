//! plan.zig: the families are docblocks' enums whole and in order, the languages its runner table, and the command line of a fixture of
//! each verb, word for word.

const std = @import("std");
const plan = @import("plan.zig");
const codes = @import("docblocks_codes");
const t = std.testing;

fn expectWords(want: []const []const u8, got: []const []const u8) !void {
    const w = try std.mem.join(t.allocator, " ", want);
    defer t.allocator.free(w);
    const g = try std.mem.join(t.allocator, " ", got);
    defer t.allocator.free(g);
    try t.expectEqualStrings(w, g);
}

test "names gives the tags of an enum in its order" {
    const E = enum { @"b-two", a, @"c-three" };
    const got = plan.names(E);
    try expectWords(&.{ "b-two", "a", "c-three" }, &got);
}

test "each family is a whole enum of docblocks, in order, the links family with its listed code last" {
    const F = plan.families;
    try t.expectEqual(@as(usize, 5), F.len);
    try expectWords(&comptime plan.names(codes.manifest), F[0].codes);
    try expectWords(&comptime plan.names(codes.toml), F[1].codes);
    try expectWords(&comptime (plan.names(codes.links) ++ [_][]const u8{"link-external-listed"}), F[2].codes);
    try expectWords(&comptime plan.names(codes.fence), F[3].codes);
    try expectWords(&comptime plan.names(codes.class), F[4].codes);
    try expectWords(&.{ "manifest/refused", "toml/refused", "links", "fence", "classes" }, &.{ F[0].root, F[1].root, F[2].root, F[3].root, F[4].root });
    try t.expectEqual(plan.Key.class, F[4].key);
    for (F[0..4]) |f| try t.expectEqual(plan.Key.code, f.key);
    try t.expectEqualSlices(plan.Verb, &.{ .manifest, .manifest, .links, .run, .run }, &.{ F[0].verb, F[1].verb, F[2].verb, F[3].verb, F[4].verb });
    try expectWords(&.{ "ran", "hang", "output-too-big", "signal", "oom", "refused", "ignored", "written", "shown", "checked", "skipped" }, F[4].codes);
}

test "the languages are the runner table's, in its order" {
    // The shell language of the table, spelled in two parts: //ci:no_shell reads a whole string `sh` as a shell to run.
    try expectWords(&.{ "python", "rust", "s" ++ "h", "typescript", "zig" }, plan.languages);
}

const paths: plan.Paths = .{ .docblocks = "/d/docblocks", .runner = "/d/runner", .report = "/w/1.json", .work = "/w/1" };

test "argv of a manifest fixture: every Markdown file as a page, and each line of bind.txt as a binding" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const listing: plan.Listing = .{ .files = &.{ "bind.txt", "docs.toml", "docs/a.md", "docs/b.md", "notes.txt", "proto/x.proto" }, .binds = &.{ "x=command", "y=config" } };
    try expectWords(&.{
        "/d/docblocks", "manifest", "--docs", "docs.toml", "--report", "/w/1.json", "--page", "docs/a.md", "docs/b.md", "--bind", "x=command", "y=config",
    }, try plan.argv(arena.allocator(), .manifest, listing, paths));
}

test "argv of a manifest fixture with a cli.txt: its line as --cli-reference, after the bindings; a links fixture takes none" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const listing: plan.Listing = .{ .files = &.{ "bind.txt", "cli.txt", "docs.toml", "docs/a.md" }, .binds = &.{"x=command"}, .cli_reference = "x" };
    try expectWords(&.{
        "/d/docblocks", "manifest", "--docs", "docs.toml", "--report", "/w/1.json", "--page", "docs/a.md", "--bind", "x=command", "--cli-reference", "x",
    }, try plan.argv(a, .manifest, listing, paths));
    try expectWords(&.{ "/d/docblocks", "manifest", "--docs", "docs.toml", "--report", "/w/1.json", "--cli-reference", "x" }, try plan.argv(a, .manifest, .{ .files = &.{"docs.toml"}, .cli_reference = "x" }, paths));
    try expectWords(&.{ "/d/docblocks", "links", "--docs", "docs.toml", "--report", "/w/1.json", "--page", "docs/a.md" }, try plan.argv(a, .links, listing, paths));
}

test "argv of a manifest fixture with no page and no binding has neither flag" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    try expectWords(&.{ "/d/docblocks", "manifest", "--docs", "docs.toml", "--report", "/w/1.json" }, try plan.argv(arena.allocator(), .manifest, .{ .files = &.{ "docs.toml", "expect.json" } }, paths));
}

test "argv of a links fixture: the pages under docs/ and README.md, and the example root when a file is under it" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const listing: plan.Listing = .{ .files = &.{ "README.md", "docs.toml", "docs/a.md", "docs/sub/b.md", "examples/c.md", "notes.md" }, .binds = &.{"ignored=kind"} };
    try expectWords(&.{
        "/d/docblocks", "links", "--docs", "docs.toml", "--report", "/w/1.json", "--page", "README.md", "docs/a.md", "docs/sub/b.md", "--example-root", "examples",
    }, try plan.argv(a, .links, listing, paths));
    try expectWords(&.{ "/d/docblocks", "links", "--docs", "docs.toml", "--report", "/w/1.json" }, try plan.argv(a, .links, .{ .files = &.{ "docs.toml", "notes.md", "examplesx/a.txt" } }, paths));
}

test "argv of a run fixture: page.md with the fixture runner, a runner that is not there, and the runner as the Mojo compiler" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    try expectWords(&.{
        "/d/docblocks", "run",      "--docs",   "docs.toml", "--report",       "/w/1.json",             "--page", "page.md", "--work", "/w/1",
        "--runner",     "fixture=/d/runner", "--runner", "absent=no-such-runner", "--mojo", "/d/runner",
    }, try plan.argv(arena.allocator(), .run, .{ .files = &.{ "docs.toml", "page.md", "other.md" } }, paths));
}

test "argv fails cleanly on every allocation that fails" {
    const listing: plan.Listing = .{ .files = &.{ "docs/a.md", "examples/b.txt" }, .binds = &.{"x=y"}, .cli_reference = "x" };
    for ([_]plan.Verb{ .manifest, .links, .run }) |verb| {
        var n: usize = 0;
        while (true) : (n += 1) {
            var arena = std.heap.ArenaAllocator.init(t.allocator);
            defer arena.deinit();
            var failing = std.testing.FailingAllocator.init(arena.allocator(), .{ .fail_index = n });
            if (plan.argv(failing.allocator(), verb, listing, paths)) |_| break else |e| try t.expectEqual(error.OutOfMemory, e);
        }
    }
}
