//! cli.zig: the verb, the flag grammar and its refusals, the page it writes, the files it cannot read or write, and an allocation that
//! fails on every path.

const std = @import("std");
const cli = @import("cli.zig");
const t = std.testing;

const usage_text = "usage: docsite render --docs FILE --page FILE --out FILE\n";

/// `docsite <args>` in `dir`; the outcome's bytes live in `arena`.
fn run(arena: *std.heap.ArenaAllocator, dir: std.fs.Dir, args: []const []const u8) !cli.Outcome {
    const a = arena.allocator();
    const argv = try std.mem.concat(a, []const u8, &.{ &.{"docsite"}, args });
    return cli.run(a, dir, argv);
}

/// A tree of a docs.toml at `docs`, its directory holding `docs/a.md` (`# A`) and `docs/bad.md` (a diagram with a box off the grid).
fn tree(dir: std.fs.Dir, docs: []const u8) !void {
    const root = std.fs.path.dirname(docs) orelse ".";
    try dir.makePath(root);
    var r = try dir.openDir(root, .{});
    defer r.close();
    try r.makePath("docs");
    try r.writeFile(.{ .sub_path = std.fs.path.basename(docs), .data = "schema = 1\n" });
    try r.writeFile(.{ .sub_path = "docs/a.md", .data = "# A\n" });
    try r.writeFile(.{ .sub_path = "docs/bad.md", .data = "# Bad\n\n```diagram\nalt: A.\nnode c 3 0 \"C\" \"c\"\n```\n" });
}

/// `args` in a tree of `docs.toml` gives exit 2 and exactly `want`, and writes no `a.html`.
fn exits2(args: []const []const u8, want: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tree(tmp.dir, "docs.toml");
    const got = try run(&arena, tmp.dir, args);
    try t.expectEqual(@as(u8, 2), got.code);
    try t.expectEqualStrings(want, got.stdout);
    try t.expectError(error.FileNotFound, tmp.dir.access("a.html", .{}));
}

/// `args` refused as bad usage, the reason `why` and the usage after it.
fn refused(args: []const []const u8, why: []const u8) !void {
    var buf: [512]u8 = undefined;
    try exits2(args, try std.fmt.bufPrint(&buf, "docsite: {s}\n{s}", .{ why, usage_text }));
}

test "flags_unknown_refused_exit_2" {
    // An unknown flag is refused, not skipped: with it ignored, this run would write a.html and exit 0.
    try refused(&.{ "render", "--docs", "docs.toml", "--page", "docs/a.md", "--out", "a.html", "--bogus", "x" }, "unknown flag --bogus");
    try refused(&.{ "render", "--bogus=x" }, "unknown flag --bogus");
    try refused(&.{ "render", "docs", "docs.toml" }, "unknown flag docs");
}

test "flags: a missing value, a flag given twice, a required flag left out or empty" {
    try refused(&.{ "render", "--docs" }, "--docs needs a value");
    try refused(&.{ "render", "--docs", "docs.toml", "--docs", "docs.toml" }, "--docs given twice");
    try refused(&.{ "render", "--docs", "docs.toml", "--page", "docs/a.md" }, "--out is required");
    try refused(&.{ "render", "--docs", "docs.toml", "--out", "a.html" }, "--page is required");
    try refused(&.{ "render", "--docs=", "--page", "docs/a.md", "--out", "a.html" }, "--docs is required");
}

test "verbs: none and an unknown one" {
    try refused(&.{}, "no verb");
    try refused(&.{"publish"}, "unknown verb publish");
}

test "render writes the HTML of the page to --out and prints nothing, with either flag spelling" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tree(tmp.dir, "docs.toml");
    const got = try run(&arena, tmp.dir, &.{ "render", "--docs", "docs.toml", "--page", "docs/a.md", "--out", "a.html" });
    try t.expectEqual(@as(u8, 0), got.code);
    try t.expectEqualStrings("", got.stdout);
    try t.expectEqualStrings("<h1 id=\"a\">A</h1>\n", try tmp.dir.readFileAlloc(arena.allocator(), "a.html", 1 << 16));
    const again = try run(&arena, tmp.dir, &.{ "render", "--out=b.html", "--page=docs/a.md", "--docs=docs.toml" });
    try t.expectEqual(@as(u8, 0), again.code);
    try t.expectEqualStrings("<h1 id=\"a\">A</h1>\n", try tmp.dir.readFileAlloc(arena.allocator(), "b.html", 1 << 16));
}

test "render names the page from the directory of --docs" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tree(tmp.dir, "site/en/docs.toml");
    // docs/a.md of the working directory does not exist: the page is site/en/docs/a.md.
    const got = try run(&arena, tmp.dir, &.{ "render", "--docs", "site/en/docs.toml", "--page", "docs/a.md", "--out", "a.html" });
    try t.expectEqual(@as(u8, 0), got.code);
    try t.expectEqualStrings("<h1 id=\"a\">A</h1>\n", try tmp.dir.readFileAlloc(arena.allocator(), "a.html", 1 << 16));
}

test "render refuses a page outside the tree of --docs" {
    for ([_][]const u8{ "../a.md", "docs/../../a.md", "..", "/docs/a.md" }) |page| {
        var buf: [256]u8 = undefined;
        try refused(&.{ "render", "--docs", "docs.toml", "--page", page, "--out", "a.html" }, try std.fmt.bufPrint(&buf, "--page {s} is not a relative path inside the tree of --docs", .{page}));
    }
    // `..` inside a name is a name.
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tree(tmp.dir, "docs.toml");
    try tmp.dir.writeFile(.{ .sub_path = "docs/a..b.md", .data = "x\n" });
    const got = try run(&arena, tmp.dir, &.{ "render", "--docs", "docs.toml", "--page", "docs/a..b.md", "--out", "a.html" });
    try t.expectEqual(@as(u8, 0), got.code);
}

test "render: a --docs or --page that cannot be read, an --out that cannot be written" {
    try exits2(&.{ "render", "--docs", "none.toml", "--page", "docs/a.md", "--out", "a.html" }, "docsite: cannot read none.toml: FileNotFound\n");
    try exits2(&.{ "render", "--docs", "none/docs.toml", "--page", "docs/a.md", "--out", "a.html" }, "docsite: cannot read none/docs.toml: FileNotFound\n");
    try exits2(&.{ "render", "--docs", "docs.toml", "--page", "docs/b.md", "--out", "a.html" }, "docsite: cannot read docs/b.md: FileNotFound\n");
    try exits2(&.{ "render", "--docs", "docs.toml", "--page", "docs/a.md", "--out", "none/a.html" }, "docsite: cannot write none/a.html: FileNotFound\n");
}

test "render: a diagram that cannot be drawn is exit 1, its message printed and no page written" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tree(tmp.dir, "docs.toml");
    const got = try run(&arena, tmp.dir, &.{ "render", "--docs", "docs.toml", "--page", "docs/bad.md", "--out", "a.html" });
    try t.expectEqual(@as(u8, 1), got.code);
    try t.expectEqualStrings("docsite: diagram: docs/bad.md: node c is in column 3, not 0 to 2\n", got.stdout);
    try t.expectError(error.FileNotFound, tmp.dir.access("a.html", .{}));
}

test "every allocation that fails is returned as OutOfMemory" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tree(tmp.dir, "docs.toml");
    for ([_][]const []const u8{
        &.{ "docsite", "render", "--docs", "docs.toml", "--page", "docs/a.md", "--out", "a.html" },
        &.{ "docsite", "render", "--docs", "docs.toml", "--page", "docs/b.md", "--out", "a.html" },
        &.{ "docsite", "render", "--docs", "docs.toml", "--page", "docs/bad.md", "--out", "a.html" },
        &.{ "docsite", "render", "--docs", "docs.toml", "--page", "../a.md", "--out", "a.html" },
        &.{ "docsite", "render", "--docs", "none/docs.toml", "--page", "docs/a.md", "--out", "a.html" },
        &.{ "docsite", "render", "--docs", "none.toml", "--page", "docs/a.md", "--out", "a.html" },
        &.{ "docsite", "render", "--docs", "docs.toml", "--page", "docs/a.md", "--out", "none/a.html" },
        &.{ "docsite", "render", "--docs", "docs.toml", "--page", "docs/a.md" },
        &.{ "docsite", "render", "--docs", "docs.toml", "--out", "a.html" },
        &.{ "docsite", "render", "--docs=", "--page", "docs/a.md", "--out", "a.html" },
        &.{ "docsite", "render", "--docs", "docs.toml", "--bogus", "x" },
        &.{ "docsite", "render", "--docs" },
        &.{ "docsite", "render", "--docs", "a", "--docs", "b" },
        &.{ "docsite", "render" },
        &.{ "docsite", "publish" },
        &.{"docsite"},
    }) |argv| {
        var n: usize = 0;
        while (true) : (n += 1) {
            var arena = std.heap.ArenaAllocator.init(t.allocator);
            defer arena.deinit();
            var failing = t.FailingAllocator.init(arena.allocator(), .{ .fail_index = n });
            if (cli.run(failing.allocator(), tmp.dir, argv)) |_| {
                try t.expect(!failing.has_induced_failure);
                break;
            } else |err| try t.expectEqual(error.OutOfMemory, err);
        }
    }
}
