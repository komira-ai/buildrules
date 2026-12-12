//! The site the docs_site macro writes for the green fixture (rules/docs/tests/fixture, rules/docs/README.md "docs_site"), read back
//! after buck2 built it: docs_green_makes_dist (dist holds every page and its raw twin, the llms files, the sitemap and robots.txt,
//! 404.html, the style sheets under their hash and the example file a page links to, and nothing else), dist_passes_check_dist (the
//! marker `check marker` writes only when `docsite check-dist` passed on that dist is there), publish_bundle_of_the_checked_dist
//! (the bundle of the held publish script holds that dist byte for byte, its manifest and the script named after the site) and
//! repro_green_for_fixture_site (the listing `:docs_repro` writes only when the site rendered twice, from its tree at two paths, is the
//! same bytes, and it names every file of dist).
//!
//! The four outputs are given as `dist/`, `checked`, `bundle/` and `repro` of the directory BUILDRULES_TEST_WORK, which the build rule
//! hands a test its data in (rules/zig/zig.bzl).

const std = @import("std");
const t = std.testing;
const Allocator = std.mem.Allocator;

/// The directory the build rule put the data in.
fn work(a: Allocator) ![]const u8 {
    return std.process.getEnvVarOwned(a, "BUILDRULES_TEST_WORK");
}

fn lessThan(_: void, x: []const u8, y: []const u8) bool {
    return std.mem.lessThan(u8, x, y);
}

/// The paths of the regular files under `dir`, sorted, each `assets/<hash>/` written `assets/HASH/`: the hash is that of the bytes of
/// the style sheets, which the tool's own tests hold (tools/docs/docsite, asset_hash_follows_asset_bytes).
fn files(a: Allocator, dir: std.fs.Dir) ![]const []const u8 {
    var list: std.ArrayList([]const u8) = .empty;
    var walker = try dir.walk(a);
    defer walker.deinit();
    while (try walker.next()) |e| {
        if (e.kind != .file) continue;
        var path = try a.dupe(u8, e.path);
        if (std.mem.startsWith(u8, path, "assets/")) {
            const rest = path["assets/".len..];
            const slash = std.mem.indexOfScalar(u8, rest, '/') orelse return error.AssetNotUnderItsHash;
            try t.expectEqual(@as(usize, 16), slash);
            path = try std.mem.concat(a, u8, &.{ "assets/HASH", rest[slash..] });
        }
        try list.append(a, path);
    }
    std.mem.sort([]const u8, list.items, {}, lessThan);
    return list.items;
}

/// The files of the fixture's site, written by hand from rules/docs/tests/fixture/docs.toml: its home page (at `/`, its raw twin
/// `/index.md`), guide.md at the URL of its path, the example file index.md links to under `examples/`, and the files of every site.
const want_dist = [_][]const u8{
    "404.html",
    "assets/HASH/site.css",
    "assets/HASH/theme.css",
    "examples/rules/docs/tests/fixture/examples/greet.conf",
    "index.html",
    "index.md",
    "llms-full.txt",
    "llms.txt",
    "robots.txt",
    "rules/docs/tests/fixture/docs/guide.md",
    "rules/docs/tests/fixture/docs/guide/index.html",
    "sitemap.xml",
};

/// rules/docs/tests/fixture/examples/greet.conf, the example file index.md links to.
const greet = "# An example of this fixture: a greeting to the world.\nname = \"world\"\n";

fn expectFiles(want: []const []const u8, got: []const []const u8) !void {
    for (want, 0..) |w, i| {
        if (i >= got.len) return error.FileMissing;
        try t.expectEqualStrings(w, got[i]);
    }
    try t.expectEqual(want.len, got.len);
}

test "docs_green_makes_dist: the pages, their raw twins, the llms files, the sitemap, the assets and the example file, and no other" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var dist = try std.fs.cwd().openDir(try std.fs.path.join(a, &.{ try work(a), "dist" }), .{ .iterate = true });
    defer dist.close();
    try expectFiles(&want_dist, try files(a, dist));

    try t.expectEqualStrings(
        \\<?xml version="1.0" encoding="UTF-8"?>
        \\<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">
        \\<url><loc>https://docs.example.org/</loc></url>
        \\<url><loc>https://docs.example.org/rules/docs/tests/fixture/docs/guide/</loc></url>
        \\</urlset>
        \\
    , try dist.readFileAlloc(a, "sitemap.xml", 1 << 16));
    try t.expectEqualStrings(
        \\User-agent: *
        \\Allow: /
        \\Sitemap: https://docs.example.org/sitemap.xml
        \\# llms.txt: https://docs.example.org/llms.txt
        \\
    , try dist.readFileAlloc(a, "robots.txt", 1 << 16));

    // llms.txt: the name, the summary and the base URL of docs.toml, then each section with each page by the URL of its raw twin.
    const llms = try dist.readFileAlloc(a, "llms.txt", 1 << 16);
    try t.expect(std.mem.startsWith(u8, llms, "# docs-site-fixture\n\n> The fixture of the docs_site macro.\n\nBase URL: https://docs.example.org/\n\n## Start\n\n" ++
        "- [The docs_site fixture](https://docs.example.org/index.md)"));
    try t.expect(std.mem.indexOf(u8, llms, "\n## Run\n\n- [Running blocks](https://docs.example.org/rules/docs/tests/fixture/docs/guide.md)") != null);
    // llms-full.txt: each page's raw twin whole, and the example file a page links to after it.
    const full = try dist.readFileAlloc(a, "llms-full.txt", 1 << 20);
    try t.expect(std.mem.startsWith(u8, full, "# docs-site-fixture: the docs in one file\n"));
    try t.expect(std.mem.indexOf(u8, full, "<!-- file: rules/docs/tests/fixture/examples/greet.conf -->\n```conf\n" ++ greet ++ "```\n") != null);

    // The raw twin of the home page: its Markdown with each link to a page made the URL of that page's raw twin, and the example file
    // the URL of its copy.
    const twin = try dist.readFileAlloc(a, "index.md", 1 << 16);
    try t.expect(std.mem.startsWith(u8, twin, "# The docs_site fixture\n"));
    try t.expect(std.mem.indexOf(u8, twin, "[The guide](https://docs.example.org/rules/docs/tests/fixture/docs/guide.md)") != null);
    try t.expect(std.mem.indexOf(u8, twin, "(https://docs.example.org/examples/rules/docs/tests/fixture/examples/greet.conf)") != null);
    // The example file, byte for byte.
    try t.expectEqualStrings(greet, try dist.readFileAlloc(a, "examples/rules/docs/tests/fixture/examples/greet.conf", 1 << 16));
    // Each page links to its raw twin.
    const guide = try dist.readFileAlloc(a, "rules/docs/tests/fixture/docs/guide/index.html", 1 << 20);
    try t.expect(std.mem.indexOf(u8, guide, "<title>") != null);
    try t.expect(std.mem.indexOf(u8, guide, "/rules/docs/tests/fixture/docs/guide.md") != null);
}

test "dist_passes_check_dist: the marker of check-dist on the fixture's dist is there, written only when it passed" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const marker = try std.fs.cwd().readFileAlloc(a, try std.fs.path.join(a, &.{ try work(a), "checked" }), 1 << 10);
    try t.expectEqualStrings("passed\n", marker);
}

test "publish_bundle_of_the_checked_dist: dist byte for byte under site/, manifest.tsv of each file, and publish_docs.sh" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const root = try work(a);
    var dist = try std.fs.cwd().openDir(try std.fs.path.join(a, &.{ root, "dist" }), .{ .iterate = true });
    defer dist.close();
    var bundle = try std.fs.cwd().openDir(try std.fs.path.join(a, &.{ root, "bundle" }), .{ .iterate = true });
    defer bundle.close();
    var site = try bundle.openDir("site", .{ .iterate = true });
    defer site.close();
    try expectFiles(&want_dist, try files(a, site));
    var walker = try dist.walk(a);
    defer walker.deinit();
    var count: usize = 0;
    while (try walker.next()) |e| {
        if (e.kind != .file) continue;
        try t.expectEqualStrings(try dist.readFileAlloc(a, e.path, 1 << 20), try site.readFileAlloc(a, e.path, 1 << 20));
        count += 1;
    }
    const tsv = try bundle.readFileAlloc(a, "manifest.tsv", 1 << 16);
    try t.expectEqual(count, std.mem.count(u8, tsv, "\n"));
    try t.expect(std.mem.startsWith(u8, tsv, "404.html\t"));
    const st = try bundle.statFile("publish_docs.sh");
    try t.expect(st.mode & 0o111 != 0);
}

test "repro_green_for_fixture_site: two renders of the fixture's tree at two paths are the same, and the listing names every file of dist" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // The listing `:docs_repro` writes only when dist_same found the two renders the same: each file's path, sorted, one a line.
    const listing = try std.fs.cwd().readFileAlloc(a, try std.fs.path.join(a, &.{ try work(a), "repro" }), 1 << 16);
    try t.expect(std.mem.endsWith(u8, listing, "\n"));
    var got: std.ArrayList([]const u8) = .empty;
    var lines = std.mem.splitScalar(u8, listing[0 .. listing.len - 1], '\n');
    while (lines.next()) |line| {
        var path = line;
        if (std.mem.startsWith(u8, path, "assets/")) path = try std.mem.concat(a, u8, &.{ "assets/HASH", path["assets/".len + 16 ..] });
        try got.append(a, path);
    }
    std.mem.sort([]const u8, got.items, {}, lessThan);
    // The same files as the dist of `:docs`: the check rendered the same site.
    try expectFiles(&want_dist, got.items);
}
