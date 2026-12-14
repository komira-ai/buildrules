//! The site the docs_site macro writes for the green fixture (rules/docs/tests/fixture, rules/docs/README.md "docs_site"), read back
//! after buck2 built it: docs_green_makes_dist (dist holds every page and its raw twin, the reference pages of the API and of the
//! program, the llms files, the sitemap and robots.txt, 404.html, the style sheets under their hash and the example file a page links to,
//! and nothing else), reference_pages_of_the_descriptor_set (the API pages are protodoc's of the fixture's descriptor set, listed under
//! llms.txt's `## Reference`, their links resolved on the site, and the command reference is the program's help), dist_passes_check_dist (the
//! marker `check marker` writes only when `docsite check-dist` passed on that dist is there), publish_bundle_of_the_checked_dist
//! (the bundle of the held publish script holds that dist byte for byte, its manifest and the script named after the site),
//! dist_skill_md_equals_bundle (the skill's tree and tarball in dist are the bundle `skillbundle assemble` wrote, byte for byte),
//! tarball_in_dist_equals_tree (the tarball in dist unpacks to the tree in dist, file for file and byte for byte) and
//! repro_green_for_fixture_site (the listing `:docs_repro` writes only when the site rendered twice, from its tree at two paths, is the
//! same bytes, and it names every file of dist).
//!
//! The five outputs are given as `dist/`, `checked`, `bundle/`, `skill/` and `repro` of the directory BUILDRULES_TEST_WORK, which the
//! build rule hands a test its data in (rules/zig/zig.bzl).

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

/// The name of the fixture's skill, `[skill] name` of its docs.toml.
const skill = "docs-site-fixture";

/// The files of the fixture's site, written by hand from rules/docs/tests/fixture/docs.toml: its home page (at `/`, its raw twin
/// `/index.md`), guide.md at the URL of its path, the example file index.md links to under `examples/`, the reference pages (the
/// command reference of `greeter` and the API pages of the service Greeter, its two methods, its package and the two messages the methods
/// reach), the skill's tarball and its tree (SKILL.md, the page and the example file its text links to, and the command reference it includes), and the files of every site.
const want_dist = [_][]const u8{
    "404.html",
    "assets/HASH/site.css",
    "assets/HASH/theme.css",
    "examples/rules/docs/tests/fixture/examples/greet.conf",
    "index.html",
    "index.md",
    "llms-full.txt",
    "llms.txt",
    "reference/api/Greeter.md",
    "reference/api/Greeter/Hello.md",
    "reference/api/Greeter/Hello/index.html",
    "reference/api/Greeter/Wave.md",
    "reference/api/Greeter/Wave/index.html",
    "reference/api/Greeter/index.html",
    "reference/api/fixture.v1.md",
    "reference/api/fixture.v1/HelloReply.md",
    "reference/api/fixture.v1/HelloReply/index.html",
    "reference/api/fixture.v1/HelloRequest.md",
    "reference/api/fixture.v1/HelloRequest/index.html",
    "reference/api/fixture.v1/index.html",
    "reference/cli.md",
    "reference/cli/index.html",
    "robots.txt",
    "rules/docs/tests/fixture/docs/guide.md",
    "rules/docs/tests/fixture/docs/guide/index.html",
    "sitemap.xml",
    "skills/" ++ skill ++ ".tar.gz",
    "skills/" ++ skill ++ "/SKILL.md",
    "skills/" ++ skill ++ "/examples/greet.conf",
    "skills/" ++ skill ++ "/references/cli.md",
    "skills/" ++ skill ++ "/references/guide.md",
};

/// The files of the skill's tree, each a path below `skills/<skill>/` of dist and below `<skill>/` of the bundle.
const skill_tree = [_][]const u8{ "SKILL.md", "examples/greet.conf", "references/cli.md", "references/guide.md" };

/// rules/docs/tests/fixture/examples/greet.conf, the example file index.md links to.
const greet = "# An example of this fixture: a greeting to the world.\nname = \"world\"\n";

fn expectFiles(want: []const []const u8, got: []const []const u8) !void {
    for (want, 0..) |w, i| {
        if (i >= got.len) return error.FileMissing;
        try t.expectEqualStrings(w, got[i]);
    }
    try t.expectEqual(want.len, got.len);
}

test "docs_green_makes_dist: the pages, their raw twins, the llms files, the sitemap, the assets, the example file and the skill, and no other" {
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
        \\<url><loc>https://docs.example.org/reference/cli/</loc></url>
        \\<url><loc>https://docs.example.org/reference/api/Greeter/</loc></url>
        \\<url><loc>https://docs.example.org/reference/api/Greeter/Hello/</loc></url>
        \\<url><loc>https://docs.example.org/reference/api/Greeter/Wave/</loc></url>
        \\<url><loc>https://docs.example.org/reference/api/fixture.v1/</loc></url>
        \\<url><loc>https://docs.example.org/reference/api/fixture.v1/HelloReply/</loc></url>
        \\<url><loc>https://docs.example.org/reference/api/fixture.v1/HelloRequest/</loc></url>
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
    // The skill: its name, the URL of its SKILL.md and its use_when, the one line of `## Skills`, the last section.
    try t.expect(std.mem.endsWith(u8, llms, "\n\n## Skills\n\n- [" ++ skill ++ "](https://docs.example.org/skills/" ++ skill ++ "/SKILL.md): " ++
        "Use when a test of the docs rules needs a skill with a reference page and an example file.\n"));
    // llms-full.txt: each page's raw twin whole, and the example file a page links to after it; no skill, so no part of it is under
    // `/skills/` (the home page's install block names the tarball's URL in its text, which is the page's, not a part of its own).
    const full = try dist.readFileAlloc(a, "llms-full.txt", 1 << 20);
    try t.expect(std.mem.startsWith(u8, full, "# docs-site-fixture: the docs in one file\n"));
    try t.expect(std.mem.indexOf(u8, full, "<!-- https://docs.example.org/skills/") == null);
    try t.expect(std.mem.indexOf(u8, full, "curl -fsSL https://docs.example.org/skills/" ++ skill ++ ".tar.gz") != null);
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

test "reference_pages_of_the_descriptor_set: the API pages and the command reference, listed and linked" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var dist = try std.fs.cwd().openDir(try std.fs.path.join(a, &.{ try work(a), "dist" }), .{});
    defer dist.close();
    // llms.txt's `## Reference`, after the sections of docs.toml and just before `## Skills` (the last section, docs_green_makes_dist):
    // the command reference, then every API page in the order of its path, each by its H1, no note.
    const llms = try dist.readFileAlloc(a, "llms.txt", 1 << 16);
    try t.expectEqual(@as(usize, 1), std.mem.count(u8, llms, "\n## Reference\n"));
    try t.expect(std.mem.indexOf(u8, llms, "\n## Reference\n\n" ++
        "- [greeter command reference](https://docs.example.org/reference/cli.md)\n" ++
        "- [Greeter](https://docs.example.org/reference/api/Greeter.md)\n" ++
        "- [Greeter.Hello](https://docs.example.org/reference/api/Greeter/Hello.md)\n" ++
        "- [Greeter.Wave](https://docs.example.org/reference/api/Greeter/Wave.md)\n" ++
        "- [fixture.v1](https://docs.example.org/reference/api/fixture.v1.md)\n" ++
        "- [HelloReply](https://docs.example.org/reference/api/fixture.v1/HelloReply.md)\n" ++
        "- [HelloRequest](https://docs.example.org/reference/api/fixture.v1/HelloRequest.md)\n" ++
        "\n## Skills\n") != null);
    try t.expect(std.mem.indexOf(u8, llms, "\n## Run\n").? < std.mem.indexOf(u8, llms, "\n## Reference\n").?);
    // The method page protodoc wrote from the descriptor set: its full name, its comment from the proto, and its request and response
    // with the comment of each field.
    const hello = try dist.readFileAlloc(a, "reference/api/Greeter/Hello.md", 1 << 16);
    // The docs_site call gives no api_cli_style, so the header line names no command line.
    try t.expect(std.mem.startsWith(u8, hello, "# Greeter.Hello\n\n`fixture.v1.Greeter/Hello` · access: unclassified · gateway: "));
    try t.expect(std.mem.indexOf(u8, hello, "\nSays hello to a name. Changes nothing.\n") != null);
    try t.expect(std.mem.indexOf(u8, hello, "\n## Request: HelloRequest\n") != null);
    try t.expect(std.mem.indexOf(u8, hello, "| `name` | `name` | string | 1 | The name to greet. |\n") != null);
    try t.expect(std.mem.indexOf(u8, hello, "\n## Response: HelloReply\n") != null);
    // Each message the methods reach has its page, with its comment and its fields; the package page lists it, with the first sentence
    // of its comment, and links it at its URL on the site (absolute in the raw twin).
    const request = try dist.readFileAlloc(a, "reference/api/fixture.v1/HelloRequest.md", 1 << 16);
    try t.expect(std.mem.startsWith(u8, request, "# HelloRequest\n\n`fixture.v1.HelloRequest` · message\n\nWhat to greet.\n\n"));
    try t.expect(std.mem.indexOf(u8, request, "| `name` | `name` | string | 1 | The name to greet. |\n") != null);
    // The service page links to its package and its methods at their URLs on the site, absolute in the raw twin.
    const greeter = try dist.readFileAlloc(a, "reference/api/Greeter.md", 1 << 16);
    try t.expect(std.mem.indexOf(u8, greeter, "package: [fixture.v1](https://docs.example.org/reference/api/fixture.v1.md)") != null);
    try t.expect(std.mem.indexOf(u8, greeter, "| [Hello](https://docs.example.org/reference/api/Greeter/Hello.md) |") != null);
    // Wave has no comment, which the allow file lets through: its page says so.
    const wave = try dist.readFileAlloc(a, "reference/api/Greeter/Wave.md", 1 << 16);
    try t.expect(std.mem.indexOf(u8, wave, "\n_No comment in the proto._\n") != null);
    // The package page holds the conventions, the comment above `syntax`.
    const package = try dist.readFileAlloc(a, "reference/api/fixture.v1.md", 1 << 16);
    try t.expect(std.mem.indexOf(u8, package, "The API of the docs_site fixture: one service that greets.") != null);
    try t.expect(std.mem.indexOf(u8, package, "\n- [HelloRequest](https://docs.example.org/reference/api/fixture.v1/HelloRequest.md) · message · What to greet.\n") != null);
    const package_html = try dist.readFileAlloc(a, "reference/api/fixture.v1/index.html", 1 << 20);
    try t.expect(std.mem.indexOf(u8, package_html, "href=\"/reference/api/fixture.v1/HelloReply/\"") != null);
    // The command reference: the help of the program, byte for byte, under its H1.
    const cli = try dist.readFileAlloc(a, "reference/cli.md", 1 << 16);
    try t.expect(std.mem.startsWith(u8, cli, "# greeter command reference\n"));
    try t.expect(std.mem.indexOf(u8, cli, "Greets by name: the program of the docs_site fixture.\n") != null);
    // The navigation of every page lists the command reference, the service and the package, and no method or type: the service page
    // links to its methods, the package page to its types.
    const home = try dist.readFileAlloc(a, "index.html", 1 << 20);
    for ([_][]const u8{ "href=\"/reference/cli/\"", "href=\"/reference/api/Greeter/\"", "href=\"/reference/api/fixture.v1/\"" }) |want| {
        try t.expect(std.mem.indexOf(u8, home, want) != null);
    }
    try t.expect(std.mem.indexOf(u8, home, "/reference/api/fixture.v1/HelloRequest/") == null);
    const service = try dist.readFileAlloc(a, "reference/api/Greeter/index.html", 1 << 20);
    try t.expect(std.mem.indexOf(u8, service, "href=\"/reference/api/Greeter/Wave/\"") != null);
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

/// The directory `name` of the test's data.
fn openData(a: Allocator, name: []const u8) !std.fs.Dir {
    return std.fs.cwd().openDir(try std.fs.path.join(a, &.{ try work(a), name }), .{ .iterate = true });
}

test "dist_skill_md_equals_bundle: the skill's tree and tarball in dist are the bundle skillbundle assemble wrote, byte for byte" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var dist = try openData(a, "dist");
    defer dist.close();
    var bundle = try openData(a, "skill");
    defer bundle.close();
    // The bundle is the tree and the tarball, and nothing else.
    const want_bundle = [_][]const u8{
        skill ++ ".tar.gz",
        skill ++ "/SKILL.md",
        skill ++ "/examples/greet.conf",
        skill ++ "/references/cli.md",
        skill ++ "/references/guide.md",
    };
    try expectFiles(&want_bundle, try files(a, bundle));
    for (skill_tree) |f| {
        const want = try bundle.readFileAlloc(a, try std.mem.concat(a, u8, &.{ skill, "/", f }), 1 << 20);
        try t.expectEqualStrings(want, try dist.readFileAlloc(a, try std.mem.concat(a, u8, &.{ "skills/", skill, "/", f }), 1 << 20));
    }
    try t.expectEqualStrings(try bundle.readFileAlloc(a, skill ++ ".tar.gz", 1 << 20), try dist.readFileAlloc(a, "skills/" ++ skill ++ ".tar.gz", 1 << 20));
    // SKILL.md is the text of the skill after its front matter, each link rewritten to its place in the tree.
    const md = try dist.readFileAlloc(a, "skills/" ++ skill ++ "/SKILL.md", 1 << 20);
    try t.expect(std.mem.startsWith(u8, md, "---\n"));
    try t.expect(std.mem.indexOf(u8, md, "\n# The docs_site fixture skill\n") != null);
    try t.expect(std.mem.indexOf(u8, md, "[the guide](references/guide.md)") != null);
    try t.expect(std.mem.indexOf(u8, md, "[the example](examples/greet.conf)") != null);
    try t.expectEqualStrings(greet, try dist.readFileAlloc(a, "skills/" ++ skill ++ "/examples/greet.conf", 1 << 20));
}

/// The trimmed text of a field of a tar header: up to its first NUL.
fn field(bytes: []const u8) []const u8 {
    return bytes[0 .. std.mem.indexOfScalar(u8, bytes, 0) orelse bytes.len];
}

/// The files of the ustar archive `tar`, each path and bytes; a directory is left out, any other kind of entry is an error.
fn untar(a: Allocator, tar: []const u8) ![]const [2][]const u8 {
    var list: std.ArrayList([2][]const u8) = .empty;
    var at: usize = 0;
    while (true) {
        if (at + 512 > tar.len) return error.ArchiveEndsEarly;
        const h = tar[at .. at + 512];
        if (std.mem.allEqual(u8, h, 0)) break;
        const name = field(h[0..100]);
        const prefix = field(h[345..500]);
        const path = if (prefix.len == 0) name else try std.mem.concat(a, u8, &.{ prefix, "/", name });
        const size = try std.fmt.parseInt(usize, std.mem.trim(u8, field(h[124..136]), " "), 8);
        const data = at + 512;
        if (data + size > tar.len) return error.EntryPastTheEnd;
        switch (h[156]) {
            '0', 0 => try list.append(a, .{ path, tar[data .. data + size] }),
            '5' => {},
            else => return error.EntryOfAnotherKind,
        }
        at = data + std.mem.alignForward(usize, size, 512);
    }
    return list.items;
}

test "tarball_in_dist_equals_tree: the tarball in dist unpacks to the tree in dist, file for file and byte for byte" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var dist = try openData(a, "dist");
    defer dist.close();
    const gz = try dist.readFileAlloc(a, "skills/" ++ skill ++ ".tar.gz", 1 << 20);
    var in: std.Io.Reader = .fixed(gz);
    var window: [std.compress.flate.max_window_len]u8 = undefined;
    var d: std.compress.flate.Decompress = .init(&in, .gzip, &window);
    const tar = try d.reader.allocRemaining(a, .limited(1 << 24));
    const entries = try untar(a, tar);
    try t.expectEqual(@as(usize, skill_tree.len), entries.len);
    for (skill_tree, entries) |f, e| {
        try t.expectEqualStrings(try std.mem.concat(a, u8, &.{ skill, "/", f }), e[0]);
        try t.expectEqualStrings(try dist.readFileAlloc(a, try std.mem.concat(a, u8, &.{ "skills/", skill, "/", f }), 1 << 20), e[1]);
    }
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
