//! cli.zig: the verbs, the flag grammar and its refusals, the site it writes, a docs.toml that cannot be read, is not TOML or fails its
//! schema, a site refused (exit 1) and a file of it that cannot be read or written (exit 2); llms-lint on a site written, on one whose
//! llms.txt breaks a rule (exit 1) and on a --dist that cannot be read (exit 2); check-dist the same, a site render wrote passing it;
//! publish-script's flags, the bundle it writes, a site it refuses (exit 1), and a --dist, a file of it or an --out that cannot be read
//! or written (exit 2); mcp-on's flags, a docs.toml that declares the MCP server (exit 0), one that does not (exit 1, mcp-off) and one
//! that cannot be read, is not TOML or fails its schema (exit 2); render's reference pages (api_pages_in_llms_reference_section,
//! reference_links_resolve), its --api and --cli given exactly when docs.toml calls for them, an API directory or page that cannot be read
//! and a page of docs.toml where a reference page goes; mcp-flags' flags, the flags file it writes (its bytes, the directory of --out
//! made, the instructions path from the directory of --docs), what it refuses (exit 1: mcp-off, mcp-needs-api, mcp-descriptors-missing)
//! and what it cannot use (exit 2: a docs.toml, a value with a newline, an --out); and an allocation that fails on every path.

const std = @import("std");
const cli = @import("cli.zig");
const fixture = @import("fixture_test.zig");
const t = std.testing;

const usage_text = "usage: docsite render --docs FILE --out DIR [--api DIR] [--cli FILE] [--skill DIR]\n       docsite llms-lint --dist DIR\n       docsite check-dist --dist DIR\n       docsite publish-script --dist DIR --name NAME --out DIR\n       docsite mcp-on --docs FILE\n       docsite mcp-flags --docs FILE --out FILE [--descriptors FILE]\n";

/// `docsite <args>` in `dir`; the outcome's bytes live in `arena`.
fn run(arena: *std.heap.ArenaAllocator, dir: std.fs.Dir, args: []const []const u8) !cli.Outcome {
    const a = arena.allocator();
    const argv = try std.mem.concat(a, []const u8, &.{ &.{"docsite"}, args });
    return cli.run(a, dir, argv);
}

const head = "schema = 1\nname = \"demo\"\nsummary = \"A demo.\"\ndomain = \"docs.example.org\"\nlicense = \"MIT\"\nlang = \"en\"\n";

const mcp_api = "[api]\nprotos = [\"p/a.proto\"]\ncli = \"demo-cli\"\n";

/// A tree under `root` of `dir`: docs.toml (the page docs/a.md, `# A`), and beside it a docs.toml for each way a site fails: bad.toml (a
/// diagram with a box off the grid), twice.toml (two pages at one URL), escape.toml (a link out of the tree), missing.toml (a page that
/// is not there), broken.toml (not TOML) and schema.toml (no home); mcp.toml, docs.toml with `[api.mcp]`; skill.toml, docs.toml with
/// the `[skill]` demo, whose bundle, as `skillbundle assemble` writes one, is under bundle/ (render copies the tarball's bytes and reads
/// nothing in them); skill-bad.toml, bad.toml with the same `[skill]`; api.toml, docs.toml with `[api] protos` and `cli`, the API
/// pages under api/ as protodoc lays them out and the command reference cli.md, apionly.toml (`[api] protos` and no `cli`), clash.toml (a
/// page of docs.toml at the path of the command reference), url.toml (one at its URL), and notmd/ (an API directory holding a file that
/// is no page) and link/ (one whose page is a link to a directory); flags.toml (an MCP server with a name, instructions and three methods
/// left out, unsorted), flags_min.toml (an MCP server with none of them) and newline.toml (a method whose name holds a newline).
fn tree(dir: std.fs.Dir, root: []const u8) !void {
    try dir.makePath(root);
    var r = try dir.openDir(root, .{});
    defer r.close();
    try r.makePath("docs/x");
    try r.makePath("api/Greeter");
    try r.makePath("api/acme.v1");
    try r.makePath("notmd");
    try r.makePath("link");
    try r.symLink("../docs", "link/x.md", .{ .is_directory = true });
    try r.makePath("reference/cli");
    const api = "[api]\nprotos = [\"proto/greeter.proto\"]\ncli = \"demo-cli\"\n[[binding]]\nname = \"demo-cli\"\nkind = \"command\"\n";
    try r.makePath("bundle/demo/examples");
    const section = "[pages]\nroots = [\"docs\"]\n[[section]]\nname = \"S\"\n";
    for ([_][2][]const u8{
        .{ "docs.toml", head ++ "home = \"docs/a.md\"\n" ++ section ++ "pages = [\"docs/a.md\"]\n" },
        .{ "bad.toml", head ++ "home = \"docs/a.md\"\n" ++ section ++ "pages = [\"docs/a.md\", \"docs/bad.md\"]\n" },
        .{ "twice.toml", head ++ "home = \"docs/a.md\"\n" ++ section ++ "pages = [\"docs/x.md\", \"docs/x/index.md\"]\n" },
        .{ "escape.toml", head ++ "home = \"docs/out.md\"\n" ++ section ++ "pages = [\"docs/out.md\"]\n" },
        .{ "missing.toml", head ++ "home = \"docs/a.md\"\n" ++ section ++ "pages = [\"docs/none.md\"]\n" },
        .{ "broken.toml", "schema = \n" },
        .{ "schema.toml", head ++ section ++ "pages = [\"docs/a.md\"]\n" },
        .{ "mcp.toml", head ++ "home = \"docs/a.md\"\n" ++ section ++ "pages = [\"docs/a.md\"]\n[api.mcp]\nserver_name = \"demo\"\n" },
        .{ "api.toml", head ++ "home = \"docs/a.md\"\n" ++ section ++ "pages = [\"docs/a.md\"]\n" ++ api },
        .{ "apionly.toml", head ++ "home = \"docs/a.md\"\n" ++ section ++ "pages = [\"docs/a.md\"]\n[api]\nprotos = [\"proto/greeter.proto\"]\n" },
        .{ "clash.toml", head ++ "home = \"docs/a.md\"\n" ++ section ++ "pages = [\"docs/a.md\", \"reference/cli.md\"]\n" ++ api },
        .{ "url.toml", head ++ "home = \"docs/a.md\"\n" ++ section ++ "pages = [\"docs/a.md\", \"reference/cli/index.md\"]\n" ++ api },
        .{ "api/acme.v1.md", api_package },
        .{ "api/Greeter.md", api_service },
        .{ "api/Greeter/Hello.md", api_method },
        .{ "api/acme.v1/Req.md", api_type },
        .{ "cli.md", "# demo-cli command reference\n\n## demo-cli\n\n```text\nusage: demo-cli\n```\n" },
        .{ "notmd/acme.v1.md", api_package },
        .{ "notmd/descriptors.binpb", "\x0a" },
        .{ "reference/cli.md", "# Not the command reference\n" },
        .{ "reference/cli/index.md", "# Not the command reference either\n" },
        .{ "flags.toml", head ++ "home = \"docs/a.md\"\n" ++ section ++ "pages = [\"docs/a.md\"]\n" ++ mcp_api ++
            "[api.mcp]\nserver_name = \"srv\"\ninstructions = \"docs/mcp.md\"\n" ++
            "[api.excluded]\n\"Z/Last\" = \"Left out, the last.\"\n\"A/First\" = \"Left out, the first.\"\n\"M/Mid\" = \"Left out, in the middle.\"\n" },
        .{ "flags_min.toml", head ++ "home = \"docs/a.md\"\n" ++ section ++ "pages = [\"docs/a.md\"]\n" ++ mcp_api ++ "[api.mcp]\n" },
        .{ "newline.toml", head ++ "home = \"docs/a.md\"\n" ++ section ++ "pages = [\"docs/a.md\"]\n" ++ mcp_api ++
            "[api.mcp]\n[api.excluded]\n\"A/B\\nC\" = \"Left out, a name with a newline.\"\n" },
        .{ "skill.toml", head ++ "home = \"docs/a.md\"\n" ++ section ++ "pages = [\"docs/a.md\"]\n" ++ skill_table },
        .{ "skill-bad.toml", head ++ "home = \"docs/a.md\"\n" ++ section ++ "pages = [\"docs/a.md\", \"docs/bad.md\"]\n" ++ skill_table },
        .{ "bundle/demo/SKILL.md", skill_md },
        .{ "bundle/demo/examples/x.toml", "x = 1\n" },
        .{ "bundle/demo.tar.gz", "the tarball's bytes\n" },
        .{ "docs/a.md", "# A\n" },
        .{ "docs/bad.md", "# Bad\n\n```diagram\nalt: A.\nnode c 3 0 \"C\" \"c\"\n```\n" },
        .{ "docs/out.md", "# Out\n\n[up](../../x.md)\n" },
        .{ "docs/x.md", "# X\n" },
        .{ "docs/x/index.md", "# X index\n" },
    }) |f| try r.writeFile(.{ .sub_path = f[0], .data = f[1] });
}

// The API pages of tree(), as protodoc writes them: the package page, the index of the service, the page of its one method, and the
// page of the one type the method reaches, which the method page and the package page link to.
const api_package = "# acme.v1\n\n## Conventions\n\nFrom `greeter.proto`:\n\nThe greeter API.\n\n## Services\n\n- [Greeter](Greeter.md)\n\n" ++
    "## Types\n\n- [Req](acme.v1/Req.md) · message · A request.\n";
const api_type = "# Req\n\n`acme.v1.Req` · message\n\nA request.\n\n| field | JSON name | type | no. | comment |\n|---|---|---|---|---|\n" ++
    "| `name` | `name` | string | 1 | Who. |\n";
const api_service = "# Greeter\n\n`acme.v1.Greeter` · package: [acme.v1](acme.v1.md)\n\nGreets.\n\n| method | access | comment |\n|---|---|---|\n" ++
    "| [Hello](Greeter/Hello.md) | unclassified | Says hello. |\n";
const api_method = "# Greeter.Hello\n\n`acme.v1.Greeter/Hello` · access: unclassified · gateway: `POST /acme.v1.Greeter/Hello`\n\nSays hello.\n\n" ++
    "## Request: Req\n\n| field | JSON name | type | no. | comment |\n|---|---|---|---|---|\n| `name` | `name` | string | 1 | Who. |\n\n" ++
    "## Response: Req\n\nSee [Req](../acme.v1/Req.md).\n";

const skill_table = "[skill]\nname = \"demo\"\nuse_when = \"Use it for the demo.\"\ntext = \"docs/skill.md\"\n";
const skill_md = "---\nname: demo\ndescription: Use it for the demo.\n---\n\n# Demo\n\n[x](examples/x.toml)\n";

/// `args` in a fresh tree gives `code` and exactly `want`, and writes no `out/index.html`.
fn expectNoSite(args: []const []const u8, code: u8, want: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tree(tmp.dir, ".");
    const got = try run(&arena, tmp.dir, args);
    try t.expectEqual(code, got.code);
    try t.expectEqualStrings(want, got.stdout);
    try t.expectError(error.FileNotFound, tmp.dir.access("out/index.html", .{}));
}

/// `args` refused as bad usage, the reason `why` and the usage after it.
fn refused(args: []const []const u8, why: []const u8) !void {
    var buf: [640]u8 = undefined;
    try expectNoSite(args, 2, try std.fmt.bufPrint(&buf, "docsite: {s}\n{s}", .{ why, usage_text }));
}

test "flags_unknown_refused_exit_2" {
    // An unknown flag is refused, not skipped: with it ignored, this run would write the site and exit 0.
    try refused(&.{ "render", "--docs", "docs.toml", "--out", "out", "--bogus", "x" }, "unknown flag --bogus");
    try refused(&.{ "render", "--bogus=x" }, "unknown flag --bogus");
    try refused(&.{ "render", "docs", "docs.toml" }, "unknown flag docs");
    // --page is a flag of no verb now: a page is rendered because docs.toml lists it.
    try refused(&.{ "render", "--docs", "docs.toml", "--page", "docs/a.md", "--out", "out" }, "unknown flag --page");
}

test "flags: a missing value, a flag given twice, a required flag left out or empty" {
    try refused(&.{ "render", "--docs" }, "--docs needs a value");
    try refused(&.{ "render", "--docs", "docs.toml", "--docs", "docs.toml" }, "--docs given twice");
    try refused(&.{ "render", "--docs", "docs.toml" }, "--out is required");
    try refused(&.{ "render", "--out", "out" }, "--docs is required");
    try refused(&.{ "render", "--docs=", "--out", "out" }, "--docs is required");
}

test "verbs: none and an unknown one" {
    try refused(&.{}, "no verb");
    try refused(&.{"publish"}, "unknown verb publish");
}

test "llms-lint: the flags of the verb" {
    try refused(&.{"llms-lint"}, "--dist is required");
    try refused(&.{ "llms-lint", "--dist", "out", "--docs", "docs.toml" }, "unknown flag --docs");
    try refused(&.{ "llms-lint", "--dist" }, "--dist needs a value");
    try refused(&.{ "llms-lint", "--dist=" }, "--dist is required");
    try refused(&.{ "llms-lint", "--dist", "a", "--dist=b" }, "--dist given twice");
    try refused(&.{ "llms-lint", "dist", "out" }, "unknown flag dist");
}

test "llms-lint: a site render wrote holds no refusal (exit 0, nothing printed); one whose llms.txt breaks a rule is exit 1" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.makePath("site");
    var root = try tmp.dir.openDir("site", .{});
    defer root.close();
    try fixture.write(root);
    try t.expectEqual(@as(u8, 0), (try run(&arena, tmp.dir, &.{ "render", "--docs", "site/docs.toml", "--out", "out" })).code);
    const clean = try run(&arena, tmp.dir, &.{ "llms-lint", "--dist=out" });
    try t.expectEqual(@as(u8, 0), clean.code);
    try t.expectEqualStrings("", clean.stdout);
    // Its first line no H1: one line, the code, the file and the line.
    const llms = try tmp.dir.readFileAlloc(arena.allocator(), "out/llms.txt", 1 << 20);
    try tmp.dir.writeFile(.{ .sub_path = "out/llms.txt", .data = llms[2..] });
    const got = try run(&arena, tmp.dir, &.{ "llms-lint", "--dist", "out" });
    try t.expectEqual(@as(u8, 1), got.code);
    try t.expect(std.mem.startsWith(u8, got.stdout, "docsite: llms-h1: llms.txt:1: "));
    try t.expectEqual(@as(usize, 1), std.mem.count(u8, got.stdout, "\n"));
}

test "llms-lint: a --dist that cannot be read, or that has no llms.txt, is exit 2" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const none = try run(&arena, tmp.dir, &.{ "llms-lint", "--dist", "none" });
    try t.expectEqual(@as(u8, 2), none.code);
    try t.expectEqualStrings("docsite: cannot read none: FileNotFound\n", none.stdout);
    try tmp.dir.makePath("empty");
    const empty = try run(&arena, tmp.dir, &.{ "llms-lint", "--dist", "empty" });
    try t.expectEqual(@as(u8, 2), empty.code);
    try t.expect(std.mem.startsWith(u8, empty.stdout, "docsite: "));
    try t.expect(std.mem.indexOf(u8, empty.stdout, "llms.txt") != null);
}

test "check-dist: the flags of the verb" {
    try refused(&.{"check-dist"}, "--dist is required");
    try refused(&.{ "check-dist", "--dist", "out", "--docs", "docs.toml" }, "unknown flag --docs");
    try refused(&.{ "check-dist", "--dist" }, "--dist needs a value");
    try refused(&.{ "check-dist", "--dist=" }, "--dist is required");
    try refused(&.{ "check-dist", "--dist", "a", "--dist=b" }, "--dist given twice");
}

test "check-dist: the fixture site render wrote holds no refusal (exit 0, nothing printed); a page with an inline script is exit 1" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.makePath("site");
    var root = try tmp.dir.openDir("site", .{});
    defer root.close();
    try fixture.write(root);
    try t.expectEqual(@as(u8, 0), (try run(&arena, tmp.dir, &.{ "render", "--docs", "site/docs.toml", "--out", "out" })).code);
    const clean = try run(&arena, tmp.dir, &.{ "check-dist", "--dist=out" });
    try t.expectEqualStrings("", clean.stdout);
    try t.expectEqual(@as(u8, 0), clean.code);
    // `<script>alert(1)</script>` before the end of the head of the home page: one line, the code, the file and the line.
    const home = try tmp.dir.readFileAlloc(arena.allocator(), "out/index.html", 1 << 20);
    const head_end = std.mem.indexOf(u8, home, "</head>").?;
    try tmp.dir.writeFile(.{ .sub_path = "out/index.html", .data = try std.mem.concat(arena.allocator(), u8, &.{ home[0..head_end], "<script>alert(1)</script>\n", home[head_end..] }) });
    const line = 1 + std.mem.count(u8, home[0..head_end], "\n");
    const got = try run(&arena, tmp.dir, &.{ "check-dist", "--dist", "out" });
    try t.expectEqual(@as(u8, 1), got.code);
    try t.expectEqualStrings(try std.fmt.allocPrint(arena.allocator(), "docsite: script-inline: index.html:{d}: an inline <script>: the policy runs no script written into a page\n", .{line}), got.stdout);
}

test "check-dist: a --dist that cannot be read, or a file of it, is exit 2" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const none = try run(&arena, tmp.dir, &.{ "check-dist", "--dist", "none" });
    try t.expectEqual(@as(u8, 2), none.code);
    try t.expectEqualStrings("docsite: cannot read none: FileNotFound\n", none.stdout);
    try tmp.dir.makePath("bad");
    try tmp.dir.symLink("nowhere", "bad/gone.html", .{});
    const bad = try run(&arena, tmp.dir, &.{ "check-dist", "--dist", "bad" });
    try t.expectEqual(@as(u8, 2), bad.code);
    try t.expectEqualStrings("docsite: cannot read `gone.html` of dist: FileNotFound\n", bad.stdout);
}

test "publish-script: the flags of the verb, and --name only lowercase letters, digits, _ and -" {
    try refused(&.{"publish-script"}, "--dist is required");
    try refused(&.{ "publish-script", "--dist", "out", "--out", "pub" }, "--name is required");
    try refused(&.{ "publish-script", "--dist", "out", "--name", "demo" }, "--out is required");
    try refused(&.{ "publish-script", "--dist", "out", "--name=", "--out", "pub" }, "--name is required");
    try refused(&.{ "publish-script", "--dist", "out", "--name", "demo", "--out", "pub", "--go" }, "--go needs a value");
    try refused(&.{ "publish-script", "--dist", "out", "--name", "demo", "--out", "pub", "--target", "t" }, "unknown flag --target");
    try refused(&.{ "publish-script", "--name", "a", "--name=b" }, "--name given twice");
    try refused(&.{ "publish-script", "--dist" }, "--dist needs a value");
    try refused(&.{ "publish-script", "--dist", "out", "--name" }, "--name needs a value");
    try refused(&.{ "publish-script", "--dist", "out", "--name", "demo", "--out" }, "--out needs a value");
    try refused(&.{ "publish-script", "--dist=", "--name", "demo", "--out", "pub" }, "--dist is required");
    try refused(&.{ "publish-script", "--dist", "out", "--name", "demo", "--out=" }, "--out is required");
    try refused(&.{ "publish-script", "dist", "out" }, "unknown flag dist");
    try refused(&.{ "publish-script", "--bogus=x" }, "unknown flag --bogus");
    try refused(&.{ "publish-script", "--dist", "a", "--dist=b" }, "--dist given twice");
    try refused(&.{ "publish-script", "--out", "a", "--out", "b" }, "--out given twice");
    for ([_][]const u8{ "Demo", "a.b", "a/b", "a b", "\xc3\xa9" }) |name| {
        try refused(&.{ "publish-script", "--dist", "out", "--name", name, "--out", "pub" }, "--name is lowercase letters, digits, _ and -");
    }
}

test "publish-script writes the bundle of the site render wrote and prints nothing" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tree(tmp.dir, ".");
    try t.expectEqual(@as(u8, 0), (try run(&arena, tmp.dir, &.{ "render", "--docs", "docs.toml", "--out", "out" })).code);
    const got = try run(&arena, tmp.dir, &.{ "publish-script", "--dist", "out", "--name", "docs-site_2", "--out", "deep/pub" });
    try t.expectEqualStrings("", got.stdout);
    try t.expectEqual(@as(u8, 0), got.code);
    try t.expectEqualStrings(try tmp.dir.readFileAlloc(a, "out/index.html", 1 << 16), try tmp.dir.readFileAlloc(a, "deep/pub/site/index.html", 1 << 16));
    const manifest = try tmp.dir.readFileAlloc(a, "deep/pub/manifest.tsv", 1 << 16);
    try t.expect(std.mem.indexOf(u8, manifest, "\nindex.html\t") != null);
    try t.expect(std.mem.indexOf(u8, manifest, "\nllms.txt\t") != null);
    try tmp.dir.access("deep/pub/publish_docs-site_2.sh", .{});
}

test "publish-script: a site it refuses is exit 1, one line per refusal; a --dist, a file or an --out it cannot use is exit 2" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tree(tmp.dir, ".");
    try tmp.dir.makePath("bad/_publish");
    try tmp.dir.writeFile(.{ .sub_path = "bad/_publish/x", .data = "x" });
    try tmp.dir.writeFile(.{ .sub_path = "bad/a b.html", .data = "x" });
    const bad = try run(&arena, tmp.dir, &.{ "publish-script", "--dist", "bad", "--name", "demo", "--out", "pub" });
    try t.expectEqual(@as(u8, 1), bad.code);
    try t.expectEqualStrings("docsite: publish-reserved: _publish/x: is under _publish/, where the script keeps the live manifest\n" ++
        "docsite: publish-path: a b.html: holds a byte other than a letter, a digit or ._~-/, which a URL, an S3 key and the script would not read alike\n", bad.stdout);
    try t.expectError(error.FileNotFound, tmp.dir.access("pub/manifest.tsv", .{}));
    const none = try run(&arena, tmp.dir, &.{ "publish-script", "--dist", "none", "--name", "demo", "--out", "pub" });
    try t.expectEqual(@as(u8, 2), none.code);
    try t.expectEqualStrings("docsite: cannot read none: FileNotFound\n", none.stdout);
    const not_dir = try run(&arena, tmp.dir, &.{ "publish-script", "--dist", "docs", "--name", "demo", "--out", "docs/a.md" });
    try t.expectEqual(@as(u8, 2), not_dir.code);
    try t.expectEqualStrings("docsite: cannot write docs/a.md: NotDir\n", not_dir.stdout);
    try tmp.dir.symLink("nowhere", "docs/x/gone.md", .{});
    const gone = try run(&arena, tmp.dir, &.{ "publish-script", "--dist", "docs", "--name", "demo", "--out", "pub" });
    try t.expectEqual(@as(u8, 2), gone.code);
    try t.expectEqualStrings("docsite: cannot read docs/x/gone.md: FileNotFound\n", gone.stdout);
}

test "mcp-on: the flags of the verb" {
    try refused(&.{"mcp-on"}, "--docs is required");
    try refused(&.{ "mcp-on", "--docs=" }, "--docs is required");
    try refused(&.{ "mcp-on", "--docs" }, "--docs needs a value");
    try refused(&.{ "mcp-on", "--docs", "a", "--docs=b" }, "--docs given twice");
    try refused(&.{ "mcp-on", "--docs", "mcp.toml", "--out", "out" }, "unknown flag --out");
    try refused(&.{ "mcp-on", "docs", "mcp.toml" }, "unknown flag docs");
}

test "mcp_on_with_api_mcp_exits_0: a docs.toml with [api.mcp] is exit 0 and prints nothing, with either flag spelling" {
    try expectNoSite(&.{ "mcp-on", "--docs", "mcp.toml" }, 0, "");
    try expectNoSite(&.{ "mcp-on", "--docs=mcp.toml" }, 0, "");
}

test "mcp_off_without_api_mcp_exits_1: a docs.toml without [api.mcp] is exit 1, one line, mcp-off" {
    try expectNoSite(&.{ "mcp-on", "--docs", "docs.toml" }, 1, "docsite: mcp-off: docs.toml has no `[api.mcp]`: the site declares no MCP server\n");
}

test "mcp-on: a docs.toml that cannot be read, is not TOML or fails its schema is exit 2" {
    try expectNoSite(&.{ "mcp-on", "--docs", "none.toml" }, 2, "docsite: cannot read none.toml: FileNotFound\n");
    try expectNoSite(&.{ "mcp-on", "--docs", "docs" }, 2, "docsite: cannot read docs: IsDir\n");
    try expectNoSite(&.{ "mcp-on", "--docs", "broken.toml" }, 2, "docsite: broken.toml:1: not TOML: expected a value\n");
    try expectNoSite(&.{ "mcp-on", "--docs", "schema.toml" }, 2,
        "docsite: schema.toml:1: home-missing: docs.toml has no `home` (docblocks manifest names every refusal)\n");
}

test "mcp-flags: the flags of the verb" {
    try refused(&.{"mcp-flags"}, "--docs is required");
    try refused(&.{ "mcp-flags", "--docs", "flags.toml" }, "--out is required");
    try refused(&.{ "mcp-flags", "--out", "o.txt" }, "--docs is required");
    try refused(&.{ "mcp-flags", "--docs=", "--out", "o.txt" }, "--docs is required");
    try refused(&.{ "mcp-flags", "--docs", "flags.toml", "--out=" }, "--out is required");
    try refused(&.{ "mcp-flags", "--docs", "flags.toml", "--out", "o.txt", "--descriptors=" }, "--descriptors needs a value");
    try refused(&.{ "mcp-flags", "--docs", "flags.toml", "--out", "o.txt", "--descriptors" }, "--descriptors needs a value");
    try refused(&.{ "mcp-flags", "--docs", "flags.toml", "--out", "o.txt", "--descriptors", "a", "--descriptors=b" }, "--descriptors given twice");
    try refused(&.{ "mcp-flags", "--docs", "a", "--docs=b" }, "--docs given twice");
    try refused(&.{ "mcp-flags", "--docs", "flags.toml", "--out", "o.txt", "--server", "x" }, "unknown flag --server");
    try refused(&.{ "mcp-flags", "docs", "flags.toml" }, "unknown flag docs");
}

/// The bytes of `path` in `dir`, in `arena`.
fn bytesOf(arena: *std.heap.ArenaAllocator, dir: std.fs.Dir, path: []const u8) ![]const u8 {
    return dir.readFileAlloc(arena.allocator(), path, 1 << 16);
}

test "mcp-flags writes the flags file: descriptors, server, instructions from the directory of --docs, the excluded sorted; the directory of --out is made" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tree(tmp.dir, ".");
    try tree(tmp.dir, "site/deep");
    const want = "--descriptors=bin/set.pb\n--server=srv\n--instructions=docs/mcp.md\n--exclude=A/First\n--exclude=M/Mid\n--exclude=Z/Last\n";
    const got = try run(&arena, tmp.dir, &.{ "mcp-flags", "--docs", "flags.toml", "--out", "gen/a/b/flags.txt", "--descriptors", "bin/set.pb" });
    try t.expectEqual(@as(u8, 0), got.code);
    try t.expectEqualStrings("", got.stdout);
    try t.expectEqualStrings(want, try bytesOf(&arena, tmp.dir, "gen/a/b/flags.txt"));
    // Either flag spelling, an --out whose directory is there, and the same bytes.
    const again = try run(&arena, tmp.dir, &.{ "mcp-flags", "--descriptors=bin/set.pb", "--out=gen/a/b/two.txt", "--docs=flags.toml" });
    try t.expectEqual(@as(u8, 0), again.code);
    try t.expectEqualStrings(want, try bytesOf(&arena, tmp.dir, "gen/a/b/two.txt"));
    // A docs.toml in a directory: the instructions path starts with it.
    const nested = try run(&arena, tmp.dir, &.{ "mcp-flags", "--docs", "site/deep/flags.toml", "--out", "nested.txt", "--descriptors", "set.pb" });
    try t.expectEqual(@as(u8, 0), nested.code);
    try t.expectEqualStrings(
        "--descriptors=set.pb\n--server=srv\n--instructions=site/deep/docs/mcp.md\n--exclude=A/First\n--exclude=M/Mid\n--exclude=Z/Last\n",
        try bytesOf(&arena, tmp.dir, "nested.txt"),
    );
    // A written file is replaced, not appended to.
    try t.expectEqual(@as(u8, 0), (try run(&arena, tmp.dir, &.{ "mcp-flags", "--docs", "flags.toml", "--out", "gen/a/b/two.txt", "--descriptors", "s" })).code);
    try t.expectEqualStrings(
        "--descriptors=s\n--server=srv\n--instructions=docs/mcp.md\n--exclude=A/First\n--exclude=M/Mid\n--exclude=Z/Last\n",
        try bytesOf(&arena, tmp.dir, "gen/a/b/two.txt"),
    );
}

test "mcp-flags: no server_name is the name of the site, and no instructions and nothing excluded are no line" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tree(tmp.dir, ".");
    const got = try run(&arena, tmp.dir, &.{ "mcp-flags", "--docs", "flags_min.toml", "--out", "flags.txt", "--descriptors", "set.pb" });
    try t.expectEqual(@as(u8, 0), got.code);
    try t.expectEqualStrings("", got.stdout);
    try t.expectEqualStrings("--descriptors=set.pb\n--server=demo\n", try bytesOf(&arena, tmp.dir, "flags.txt"));
}

/// `args` refused or failed with `code` and exactly `want`, and `out` is not written.
fn expectNoFlagsFile(args: []const []const u8, code: u8, want: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tree(tmp.dir, ".");
    const got = try run(&arena, tmp.dir, args);
    try t.expectEqual(code, got.code);
    try t.expectEqualStrings(want, got.stdout);
    try t.expectError(error.FileNotFound, tmp.dir.access("gen", .{}));
}

test "mcp-flags: no [api.mcp] is exit 1, mcp-off, the line mcp-on prints; nothing is written" {
    try expectNoFlagsFile(&.{ "mcp-flags", "--docs", "docs.toml", "--out", "gen/f.txt", "--descriptors", "set.pb" }, 1,
        "docsite: mcp-off: docs.toml has no `[api.mcp]`: the site declares no MCP server\n");
    try expectNoFlagsFile(&.{ "mcp-flags", "--docs", "docs.toml", "--out", "gen/f.txt" }, 1,
        "docsite: mcp-off: docs.toml has no `[api.mcp]`: the site declares no MCP server\n");
}

test "mcp-flags: [api.mcp] without [api] protos and cli is exit 1, mcp-needs-api; nothing is written" {
    try expectNoFlagsFile(&.{ "mcp-flags", "--docs", "mcp.toml", "--out", "gen/f.txt", "--descriptors", "set.pb" }, 1,
        "docsite: mcp-needs-api: mcp.toml: an MCP server is made from `[api]` `protos` and `cli`, and docs.toml has not both\n");
}

test "mcp-flags: [api.mcp] and no --descriptors is exit 1, mcp-descriptors-missing; nothing is written" {
    try expectNoFlagsFile(&.{ "mcp-flags", "--docs", "flags.toml", "--out", "gen/f.txt" }, 1,
        "docsite: mcp-descriptors-missing: flags.toml declares `[api.mcp]` and the build gives no --descriptors (the FileDescriptorSet of `[api] protos`)\n");
}

test "mcp-flags: a docs.toml that cannot be read, is not TOML or fails its schema is exit 2; nothing is written" {
    try expectNoFlagsFile(&.{ "mcp-flags", "--docs", "none.toml", "--out", "gen/f.txt", "--descriptors", "s" }, 2, "docsite: cannot read none.toml: FileNotFound\n");
    try expectNoFlagsFile(&.{ "mcp-flags", "--docs", "docs", "--out", "gen/f.txt", "--descriptors", "s" }, 2, "docsite: cannot read docs: IsDir\n");
    try expectNoFlagsFile(&.{ "mcp-flags", "--docs", "broken.toml", "--out", "gen/f.txt", "--descriptors", "s" }, 2,
        "docsite: broken.toml:1: not TOML: expected a value\n");
    try expectNoFlagsFile(&.{ "mcp-flags", "--docs", "schema.toml", "--out", "gen/f.txt", "--descriptors", "s" }, 2,
        "docsite: schema.toml:1: home-missing: docs.toml has no `home` (docblocks manifest names every refusal)\n");
}

test "mcp-flags: a value that holds a newline is exit 2; nothing is written" {
    try expectNoFlagsFile(&.{ "mcp-flags", "--docs", "flags.toml", "--out", "gen/f.txt", "--descriptors", "a\nb" }, 2,
        "docsite: --descriptors holds a newline: the flags file holds one flag on each line\n");
    try expectNoFlagsFile(&.{ "mcp-flags", "--docs", "newline.toml", "--out", "gen/f.txt", "--descriptors", "s" }, 2,
        "docsite: --exclude holds a newline: the flags file holds one flag on each line\n");
}

test "mcp-flags: an --out that cannot be made or written is exit 2" {
    try expectNoSite(&.{ "mcp-flags", "--docs", "flags.toml", "--out", "docs/a.md/f.txt", "--descriptors", "s" }, 2, "docsite: cannot write docs/a.md/f.txt: NotDir\n");
    try expectNoSite(&.{ "mcp-flags", "--docs", "flags.toml", "--out", "docs", "--descriptors", "s" }, 2, "docsite: cannot write docs: IsDir\n");
}

test "render writes the site into --out and prints nothing, with either flag spelling" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tree(tmp.dir, ".");
    const got = try run(&arena, tmp.dir, &.{ "render", "--docs", "docs.toml", "--out", "out" });
    try t.expectEqual(@as(u8, 0), got.code);
    try t.expectEqualStrings("", got.stdout);
    const one = try tmp.dir.readFileAlloc(arena.allocator(), "out/index.html", 1 << 16);
    try t.expect(std.mem.startsWith(u8, one, "<!DOCTYPE html>\n"));
    try t.expect(std.mem.indexOf(u8, one, "<main>\n<h1 id=\"a\">A</h1>\n</main>\n") != null);
    // --out made with its parents; the same bytes.
    const again = try run(&arena, tmp.dir, &.{ "render", "--out=deep/er", "--docs=docs.toml" });
    try t.expectEqual(@as(u8, 0), again.code);
    try t.expectEqualStrings(one, try tmp.dir.readFileAlloc(arena.allocator(), "deep/er/index.html", 1 << 16));
}

test "render names the pages from the directory of --docs, and renders the fixture site" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.makePath("site/en");
    var en = try tmp.dir.openDir("site/en", .{});
    defer en.close();
    try fixture.write(en);
    // docs/index.md of the working directory does not exist: the pages are under site/en.
    const got = try run(&arena, tmp.dir, &.{ "render", "--docs", "site/en/docs.toml", "--out", "out" });
    try t.expectEqual(@as(u8, 0), got.code);
    try tmp.dir.access("out/index.html", .{});
    try tmp.dir.access("out/docs/faq/index.html", .{});
    try tmp.dir.access("out/examples/examples/site.toml", .{});
    for ([_][]const u8{ "out/404.html", "out/robots.txt", "out/sitemap.xml" }) |f| try tmp.dir.access(f, .{});
}

/// render of api.toml with its API pages and command reference into `out` of a fresh tree in `tmp`: exit 0, nothing printed.
fn renderReference(arena: *std.heap.ArenaAllocator, tmp: *std.testing.TmpDir) !void {
    try tree(tmp.dir, ".");
    const got = try run(arena, tmp.dir, &.{ "render", "--docs", "api.toml", "--out", "out", "--api", "api", "--cli=cli.md" });
    try t.expectEqualStrings("", got.stdout);
    try t.expectEqual(@as(u8, 0), got.code);
}

test "api_pages_in_llms_reference_section" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try renderReference(&arena, &tmp);
    const a = arena.allocator();
    // llms.txt: the pages of docs.toml, then one `## Reference` of the command reference and every API page in the order of their paths,
    // each by its H1 and its raw twin, with no note; and nothing after it.
    const index = try tmp.dir.readFileAlloc(a, "out/llms.txt", 1 << 16);
    const reference = "\n## Reference\n\n" ++
        "- [demo-cli command reference](https://docs.example.org/reference/cli.md)\n" ++
        "- [Greeter](https://docs.example.org/reference/api/Greeter.md)\n" ++
        "- [Greeter.Hello](https://docs.example.org/reference/api/Greeter/Hello.md)\n" ++
        "- [acme.v1](https://docs.example.org/reference/api/acme.v1.md)\n" ++
        "- [Req](https://docs.example.org/reference/api/acme.v1/Req.md)\n";
    try t.expect(std.mem.endsWith(u8, index, reference));
    try t.expectEqual(@as(usize, 1), std.mem.count(u8, index, "## Reference"));
    try t.expect(std.mem.indexOf(u8, index, "\n## S\n").? < std.mem.indexOf(u8, index, "\n## Reference\n").?);
    // llms-full.txt holds each reference page's twin after its URL, in the same order; and llms-lint finds every raw page listed.
    const full = try tmp.dir.readFileAlloc(a, "out/llms-full.txt", 1 << 16);
    var at: usize = 0;
    for ([_][]const u8{ "reference/cli.md", "reference/api/Greeter.md", "reference/api/Greeter/Hello.md", "reference/api/acme.v1.md", "reference/api/acme.v1/Req.md" }) |raw| {
        const marker = try std.fmt.allocPrint(a, "<!-- https://docs.example.org/{s} -->\n", .{raw});
        at = (std.mem.indexOfPos(u8, full, at, marker) orelse return error.TestUnexpectedResult) + marker.len;
        try t.expect(std.mem.startsWith(u8, full[at..], try tmp.dir.readFileAlloc(a, try std.mem.concat(a, u8, &.{ "out/", raw }), 1 << 16)));
    }
    const lint = try run(&arena, tmp.dir, &.{ "llms-lint", "--dist", "out" });
    try t.expectEqualStrings("", lint.stdout);
    try t.expectEqual(@as(u8, 0), lint.code);
    // Each reference page is at its URL with its raw twin, and in the sitemap.
    for ([_][]const u8{ "out/reference/cli/index.html", "out/reference/api/Greeter/index.html", "out/reference/api/Greeter/Hello/index.html", "out/reference/api/acme.v1/index.html", "out/reference/api/acme.v1/Req/index.html" }) |f| try tmp.dir.access(f, .{});
    const map = try tmp.dir.readFileAlloc(a, "out/sitemap.xml", 1 << 16);
    try t.expect(std.mem.indexOf(u8, map, "<loc>https://docs.example.org/reference/api/Greeter/Hello/</loc>") != null);
    try t.expect(std.mem.indexOf(u8, map, "<loc>https://docs.example.org/reference/api/acme.v1/Req/</loc>") != null);
    // The navigation's Reference section lists the command reference, the service and the package, and not the method or the type: the
    // service page links to the one, the package page to the other.
    const home = try tmp.dir.readFileAlloc(a, "out/index.html", 1 << 16);
    for ([_][]const u8{ "Reference", "href=\"/reference/cli/\"", "href=\"/reference/api/Greeter/\"", "href=\"/reference/api/acme.v1/\"" }) |want| {
        try t.expect(std.mem.indexOf(u8, home, want) != null);
    }
    try t.expect(std.mem.indexOf(u8, home, "/reference/api/Greeter/Hello/") == null);
    try t.expect(std.mem.indexOf(u8, home, "/reference/api/acme.v1/Req/") == null);
    const package = try tmp.dir.readFileAlloc(a, "out/reference/api/acme.v1/index.html", 1 << 16);
    try t.expect(std.mem.indexOf(u8, package, "<a href=\"/reference/api/acme.v1/Req/\">Req</a>") != null);
    const service = try tmp.dir.readFileAlloc(a, "out/reference/api/Greeter/index.html", 1 << 16);
    try t.expect(std.mem.indexOf(u8, service, "href=\"/reference/api/Greeter/Hello/\"") != null);
}

test "API pages without a command reference: no page at /reference/cli/, and the Reference sections list the API pages alone" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tree(tmp.dir, ".");
    const got = try run(&arena, tmp.dir, &.{ "render", "--docs", "apionly.toml", "--out", "out", "--api", "api" });
    try t.expectEqualStrings("", got.stdout);
    try t.expectEqual(@as(u8, 0), got.code);
    const a = arena.allocator();
    try t.expectError(error.FileNotFound, tmp.dir.access("out/reference/cli/index.html", .{}));
    const llms_txt = try tmp.dir.readFileAlloc(a, "out/llms.txt", 1 << 16);
    try t.expect(std.mem.endsWith(u8, llms_txt, "## Reference\n\n" ++
        "- [Greeter](https://docs.example.org/reference/api/Greeter.md)\n" ++
        "- [Greeter.Hello](https://docs.example.org/reference/api/Greeter/Hello.md)\n" ++
        "- [acme.v1](https://docs.example.org/reference/api/acme.v1.md)\n" ++
        "- [Req](https://docs.example.org/reference/api/acme.v1/Req.md)\n"));
    const home = try tmp.dir.readFileAlloc(a, "out/index.html", 1 << 16);
    try t.expect(std.mem.indexOf(u8, home, "href=\"/reference/api/Greeter/\"") != null);
    try t.expect(std.mem.indexOf(u8, home, "/reference/cli/") == null);
    // Without `[api] cli`, --cli is refused as when docs.toml has no `[api]` at all.
    try expectNoSite(&.{ "render", "--docs", "apionly.toml", "--out", "out", "--api", "api", "--cli", "cli.md" }, 2,
        "docsite: --cli is given exactly when apionly.toml names `[api] cli`, the program of its command reference\n");
}

test "reference_links_resolve" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try renderReference(&arena, &tmp);
    const a = arena.allocator();
    // The method page's link to its type's page, `../acme.v1/Req.md`, is that page's URL on the site and in the raw twin; the service
    // page's link to the package, `acme.v1.md`, the same.
    const method = try tmp.dir.readFileAlloc(a, "out/reference/api/Greeter/Hello/index.html", 1 << 16);
    try t.expect(std.mem.indexOf(u8, method, "<a href=\"/reference/api/acme.v1/Req/\">Req</a>") != null);
    const twin = try tmp.dir.readFileAlloc(a, "out/reference/api/Greeter/Hello.md", 1 << 16);
    try t.expect(std.mem.indexOf(u8, twin, "[Req](https://docs.example.org/reference/api/acme.v1/Req.md)") != null);
    const service = try tmp.dir.readFileAlloc(a, "out/reference/api/Greeter/index.html", 1 << 16);
    try t.expect(std.mem.indexOf(u8, service, "package: <a href=\"/reference/api/acme.v1/\">acme.v1</a>") != null);
    // check-dist holds every link and anchor of the site, and that every page is reached from the home page: nothing refused.
    const checked = try run(&arena, tmp.dir, &.{ "check-dist", "--dist", "out" });
    try t.expectEqualStrings("", checked.stdout);
    try t.expectEqual(@as(u8, 0), checked.code);
}

test "render: --api and --cli are given exactly when docs.toml names [api] protos and cli, nothing written otherwise" {
    try expectNoSite(&.{ "render", "--docs", "api.toml", "--out", "out", "--cli", "cli.md" }, 2,
        "docsite: --api is given exactly when api.toml names `[api] protos`, the protos of its API pages\n");
    try expectNoSite(&.{ "render", "--docs", "api.toml", "--out", "out", "--api", "api" }, 2,
        "docsite: --cli is given exactly when api.toml names `[api] cli`, the program of its command reference\n");
    try expectNoSite(&.{ "render", "--docs", "docs.toml", "--out", "out", "--api", "api" }, 2,
        "docsite: --api is given exactly when docs.toml names `[api] protos`, the protos of its API pages\n");
    try expectNoSite(&.{ "render", "--docs", "docs.toml", "--out", "out", "--cli", "cli.md" }, 2,
        "docsite: --cli is given exactly when docs.toml names `[api] cli`, the program of its command reference\n");
    try refused(&.{ "render", "--docs", "api.toml", "--out", "out", "--api=", "--cli", "cli.md" }, "--api needs a value");
    try refused(&.{ "render", "--docs", "api.toml", "--out", "out", "--api", "api", "--api", "api" }, "--api given twice");
}

test "render: an --api directory or --cli page that cannot be read, or an API file that is no page, is exit 2, nothing written" {
    const both = [_][]const u8{ "render", "--docs", "api.toml", "--out", "out" };
    try expectNoSite(&(both ++ [_][]const u8{ "--api", "none", "--cli", "cli.md" }), 2, "docsite: cannot read none: FileNotFound\n");
    try expectNoSite(&(both ++ [_][]const u8{ "--api", "api", "--cli", "none.md" }), 2, "docsite: cannot read none.md: FileNotFound\n");
    try expectNoSite(&(both ++ [_][]const u8{ "--api", "notmd", "--cli", "cli.md" }), 2,
        "docsite: cannot read notmd/descriptors.binpb: not a page: the API pages are `.md` files\n");
    try expectNoSite(&(both ++ [_][]const u8{ "--api", "cli.md", "--cli", "cli.md" }), 2, "docsite: cannot read cli.md: NotDir\n");
    try expectNoSite(&(both ++ [_][]const u8{ "--api", "link", "--cli", "cli.md" }), 2, "docsite: cannot read link/x.md: IsDir\n");
}

test "render: a page of docs.toml at the path or URL of a reference page is refused, exit 1, nothing written" {
    try expectNoSite(&.{ "render", "--docs", "clash.toml", "--out", "out", "--api", "api", "--cli", "cli.md" }, 1,
        "docsite: page-url-twice: reference/cli.md is a page of docs.toml and the path of a reference page the build writes\n");
    try expectNoSite(&.{ "render", "--docs", "url.toml", "--out", "out", "--api", "api", "--cli", "cli.md" }, 1,
        "docsite: page-url-twice: reference/cli/index.md and reference/cli.md are both at /reference/cli/\n");
}

test "render --skill copies the skill's tree and tarball into skills/ byte for byte, and llms.txt lists its SKILL.md under ## Skills" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tree(tmp.dir, ".");
    const got = try run(&arena, tmp.dir, &.{ "render", "--docs", "skill.toml", "--out", "out", "--skill", "bundle" });
    try t.expectEqual(@as(u8, 0), got.code);
    try t.expectEqualStrings("", got.stdout);
    for ([_][2][]const u8{
        .{ "out/skills/demo/SKILL.md", "bundle/demo/SKILL.md" },
        .{ "out/skills/demo/examples/x.toml", "bundle/demo/examples/x.toml" },
        .{ "out/skills/demo.tar.gz", "bundle/demo.tar.gz" },
    }) |pair| {
        try t.expectEqualStrings(try tmp.dir.readFileAlloc(a, pair[1], 1 << 16), try tmp.dir.readFileAlloc(a, pair[0], 1 << 16));
    }
    const llms = try tmp.dir.readFileAlloc(a, "out/llms.txt", 1 << 16);
    try t.expect(std.mem.endsWith(u8, llms, "\n## Skills\n\n- [demo](https://docs.example.org/skills/demo/SKILL.md): Use it for the demo.\n"));
    // The same with --skill=.
    try t.expectEqual(@as(u8, 0), (try run(&arena, tmp.dir, &.{ "render", "--skill=bundle", "--docs=skill.toml", "--out=again" })).code);
    try t.expectEqualStrings(llms, try tmp.dir.readFileAlloc(a, "again/llms.txt", 1 << 16));
}

test "render: --skill and [skill] given apart, a --skill that cannot be read, and an empty one are exit 2, nothing written" {
    try expectNoSite(&.{ "render", "--docs", "skill.toml", "--out", "out" }, 2,
        "docsite: docs.toml has the skill demo: render needs its bundle, the directory `skillbundle assemble` wrote it into (--skill)\n");
    try expectNoSite(&.{ "render", "--docs", "docs.toml", "--out", "out", "--skill", "bundle" }, 2,
        "docsite: a skill bundle is given (--skill), but docs.toml has no [skill]\n");
    try expectNoSite(&.{ "render", "--docs", "skill.toml", "--out", "out", "--skill", "none" }, 2, "docsite: cannot read none: FileNotFound\n");
    try expectNoSite(&.{ "render", "--docs", "skill.toml", "--out", "out", "--skill", "docs" }, 2,
        "docsite: cannot read the skill bundle demo/: FileNotFound\n");
    try refused(&.{ "render", "--docs", "skill.toml", "--out", "out", "--skill=" }, "--skill needs a value");
    try refused(&.{ "render", "--docs", "skill.toml", "--out", "out", "--skill", "a", "--skill", "b" }, "--skill given twice");
}

test "render: a docs.toml that cannot be read, is not TOML or fails its schema is exit 2, nothing written" {
    try expectNoSite(&.{ "render", "--docs", "none.toml", "--out", "out" }, 2, "docsite: cannot read none.toml: FileNotFound\n");
    try expectNoSite(&.{ "render", "--docs", "none/docs.toml", "--out", "out" }, 2, "docsite: cannot read none/docs.toml: FileNotFound\n");
    try expectNoSite(&.{ "render", "--docs", "broken.toml", "--out", "out" }, 2, "docsite: broken.toml:1: not TOML: expected a value\n");
    try expectNoSite(&.{ "render", "--docs", "schema.toml", "--out", "out" }, 2,
        "docsite: schema.toml:1: home-missing: docs.toml has no `home` (docblocks manifest names every refusal)\n");
}

test "render: a site refused is exit 1, one line per refusal, nothing written" {
    try expectNoSite(&.{ "render", "--docs", "bad.toml", "--out", "out" }, 1, "docsite: diagram: docs/bad.md: node c is in column 3, not 0 to 2\n");
    // With its skill's bundle given and opened, the same refusal and nothing written.
    try expectNoSite(&.{ "render", "--docs", "skill-bad.toml", "--out", "out", "--skill", "bundle" }, 1,
        "docsite: diagram: docs/bad.md: node c is in column 3, not 0 to 2\n");
    try expectNoSite(&.{ "render", "--docs", "twice.toml", "--out", "out" }, 1, "docsite: page-url-twice: docs/x.md and docs/x/index.md are both at /docs/x/\n");
    try expectNoSite(&.{ "render", "--docs", "escape.toml", "--out", "out" }, 1, "docsite: link-escape: docs/out.md:3: `../../x.md` climbs above the tree of docs.toml\n");
}

test "render: a page that cannot be read, an --out that cannot be made or written, is exit 2" {
    try expectNoSite(&.{ "render", "--docs", "missing.toml", "--out", "out" }, 2, "docsite: cannot read docs/none.md: FileNotFound\n");
    try expectNoSite(&.{ "render", "--docs", "docs.toml", "--out", "docs/a.md" }, 2, "docsite: cannot write docs/a.md: NotDir\n");
    // With a skill's bundle given and opened, the same.
    try expectNoSite(&.{ "render", "--docs", "skill.toml", "--out", "docs/a.md", "--skill", "bundle" }, 2, "docsite: cannot write docs/a.md: NotDir\n");
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tree(tmp.dir, ".");
    try tmp.dir.makePath("out/index.html");
    const got = try run(&arena, tmp.dir, &.{ "render", "--docs", "docs.toml", "--out", "out" });
    try t.expectEqual(@as(u8, 2), got.code);
    try t.expectEqualStrings("docsite: cannot write out/index.html: IsDir\n", got.stdout);
}

test "every allocation that fails is returned as OutOfMemory, whether or not a buffer can grow in place" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tree(tmp.dir, ".");
    try tree(tmp.dir, "s");
    {
        // A site written, for llms-lint, and a copy whose llms.txt breaks a rule.
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        try t.expectEqual(@as(u8, 0), (try run(&arena, tmp.dir, &.{ "render", "--docs", "docs.toml", "--out", "written" })).code);
        try t.expectEqual(@as(u8, 0), (try run(&arena, tmp.dir, &.{ "render", "--docs", "docs.toml", "--out", "broken" })).code);
        try tmp.dir.writeFile(.{ .sub_path = "broken/llms.txt", .data = "no H1\n" });
        try tmp.dir.makePath("empty");
        try tmp.dir.makePath("dangling");
        try tmp.dir.symLink("nowhere", "dangling/gone.html", .{});
        try tmp.dir.makePath("bad/_publish");
        try tmp.dir.writeFile(.{ .sub_path = "bad/_publish/x", .data = "x" });
        try tmp.dir.makePath("gone");
        try tmp.dir.symLink("nowhere", "gone/x.md", .{});
    }
    for ([_][]const []const u8{
        &.{ "docsite", "llms-lint", "--dist", "written" },
        &.{ "docsite", "llms-lint", "--dist", "broken" },
        &.{ "docsite", "llms-lint", "--dist", "empty" },
        &.{ "docsite", "llms-lint", "--dist", "none" },
        &.{ "docsite", "llms-lint" },
        &.{ "docsite", "llms-lint", "--dist" },
        &.{ "docsite", "llms-lint", "--dist=" },
        &.{ "docsite", "llms-lint", "--bogus=x" },
        &.{ "docsite", "llms-lint", "--dist", "written", "--bogus", "x" },
        &.{ "docsite", "llms-lint", "--dist", "a", "--dist", "b" },
        &.{ "docsite", "llms-lint", "--dist=a", "--dist=b" },
        &.{ "docsite", "llms-lint", "dist", "out" },
        &.{ "docsite", "check-dist", "--dist", "written" },
        &.{ "docsite", "check-dist", "--dist", "broken" },
        &.{ "docsite", "check-dist", "--dist", "dangling" },
        &.{ "docsite", "check-dist", "--dist", "none" },
        &.{ "docsite", "check-dist" },
        &.{ "docsite", "render", "--docs", "docs.toml", "--out", "out" },
        &.{ "docsite", "render", "--docs", "api.toml", "--out", "out-api", "--api", "api", "--cli", "cli.md" },
        &.{ "docsite", "render", "--docs", "apionly.toml", "--out", "out-apionly", "--api", "api" },
        &.{ "docsite", "render", "--docs", "api.toml", "--out", "out", "--api", "notmd", "--cli", "cli.md" },
        &.{ "docsite", "render", "--docs", "api.toml", "--out", "out", "--api", "none", "--cli", "cli.md" },
        &.{ "docsite", "render", "--docs", "api.toml", "--out", "out", "--api", "link", "--cli", "cli.md" },
        &.{ "docsite", "render", "--docs", "api.toml", "--out", "out", "--api", "api", "--cli", "none.md" },
        &.{ "docsite", "render", "--docs", "api.toml", "--out", "out", "--api", "api" },
        &.{ "docsite", "render", "--docs", "docs.toml", "--out", "out", "--api", "api" },
        &.{ "docsite", "render", "--docs", "clash.toml", "--out", "out", "--api", "api", "--cli", "cli.md" },
        &.{ "docsite", "render", "--docs", "docs.toml", "--out", "out", "--api=" },
        &.{ "docsite", "render", "--docs", "skill.toml", "--out", "out-skill", "--skill", "bundle" },
        &.{ "docsite", "render", "--docs", "skill.toml", "--out", "out" },
        &.{ "docsite", "render", "--docs", "docs.toml", "--out", "out", "--skill", "bundle" },
        &.{ "docsite", "render", "--docs", "skill.toml", "--out", "out", "--skill", "none" },
        &.{ "docsite", "render", "--docs", "skill.toml", "--out", "out", "--skill=" },
        &.{ "docsite", "render", "--docs", "skill-bad.toml", "--out", "out", "--skill", "bundle" },
        &.{ "docsite", "render", "--docs", "skill.toml", "--out", "docs/a.md", "--skill", "bundle" },
        &.{ "docsite", "render", "--docs", "bad.toml", "--out", "out" },
        &.{ "docsite", "render", "--docs", "twice.toml", "--out", "out" },
        &.{ "docsite", "render", "--docs", "missing.toml", "--out", "out" },
        &.{ "docsite", "render", "--docs", "broken.toml", "--out", "out" },
        &.{ "docsite", "render", "--docs", "none/docs.toml", "--out", "out" },
        &.{ "docsite", "render", "--docs", "none.toml", "--out", "out" },
        &.{ "docsite", "render", "--docs", "docs.toml", "--out", "docs/a.md" },
        &.{ "docsite", "render", "--docs", "docs.toml" },
        &.{ "docsite", "render", "--docs=", "--out", "out" },
        &.{ "docsite", "render", "--docs", "escape.toml", "--out", "out" },
        &.{ "docsite", "render", "--docs", "schema.toml", "--out", "out" },
        &.{ "docsite", "render", "--docs", "docs.toml", "--out=" },
        &.{ "docsite", "render", "--out", "out" },
        &.{ "docsite", "render", "--bogus=x" },
        &.{ "docsite", "render", "--docs", "docs.toml", "--bogus", "x" },
        &.{ "docsite", "render", "--docs" },
        &.{ "docsite", "render", "--docs", "a", "--docs", "b" },
        &.{ "docsite", "render" },
        &.{ "docsite", "publish" },
        &.{ "docsite", "publish-script", "--dist", "written", "--name", "demo", "--out", "pub" },
        &.{ "docsite", "publish-script", "--dist", "bad", "--name", "demo", "--out", "pub-bad" },
        &.{ "docsite", "publish-script", "--dist", "none", "--name", "demo", "--out", "pub" },
        &.{ "docsite", "publish-script", "--dist", "written", "--name", "demo", "--out", "docs/a.md" },
        &.{ "docsite", "publish-script", "--dist", "written", "--name", "Demo", "--out", "pub" },
        &.{ "docsite", "publish-script", "--dist", "written", "--name", "demo" },
        &.{ "docsite", "publish-script" },
        &.{ "docsite", "publish-script", "--dist", "gone", "--name", "demo", "--out", "pub-gone" },
        &.{ "docsite", "publish-script", "--dist" },
        &.{ "docsite", "publish-script", "--dist", "out", "--name" },
        &.{ "docsite", "publish-script", "--dist", "out", "--name", "demo", "--out" },
        &.{ "docsite", "publish-script", "--dist=", "--name", "demo", "--out", "pub" },
        &.{ "docsite", "publish-script", "--dist", "out", "--name", "demo", "--out=" },
        &.{ "docsite", "publish-script", "dist", "out" },
        &.{ "docsite", "publish-script", "--bogus=x" },
        &.{ "docsite", "publish-script", "--dist", "a", "--dist=b" },
        &.{ "docsite", "publish-script", "--out", "a", "--out", "b" },
        &.{ "docsite", "publish-script", "--dist", "out", "--out", "pub" },
        &.{ "docsite", "publish-script", "--dist", "out", "--name=", "--out", "pub" },
        &.{ "docsite", "publish-script", "--name", "a", "--name=b" },
        &.{ "docsite", "publish-script", "--dist", "out", "--name", "demo", "--out", "pub", "--target", "t" },
        &.{ "docsite", "mcp-on", "--docs", "mcp.toml" },
        &.{ "docsite", "mcp-on", "--docs", "docs.toml" },
        &.{ "docsite", "mcp-on", "--docs", "broken.toml" },
        &.{ "docsite", "mcp-on", "--docs", "schema.toml" },
        &.{ "docsite", "mcp-on", "--docs", "none.toml" },
        &.{ "docsite", "mcp-on" },
        &.{ "docsite", "mcp-on", "--docs" },
        &.{ "docsite", "mcp-on", "--docs=" },
        &.{ "docsite", "mcp-on", "--bogus=x" },
        &.{ "docsite", "mcp-on", "--docs", "mcp.toml", "--bogus", "x" },
        &.{ "docsite", "mcp-on", "--docs", "a", "--docs", "b" },
        &.{ "docsite", "mcp-on", "--docs=a", "--docs=b" },
        &.{ "docsite", "mcp-on", "docs", "mcp.toml" },
        &.{ "docsite", "mcp-flags", "--docs", "flags.toml", "--out", "gen/a/f.txt", "--descriptors", "set.pb" },
        &.{ "docsite", "mcp-flags", "--docs", "s/flags.toml", "--out", "f.txt", "--descriptors=set.pb" },
        &.{ "docsite", "mcp-flags", "--docs", "flags_min.toml", "--out", "gen/f.txt", "--descriptors", "set.pb" },
        &.{ "docsite", "mcp-flags", "--docs", "docs.toml", "--out", "gen/f.txt", "--descriptors", "set.pb" },
        &.{ "docsite", "mcp-flags", "--docs", "mcp.toml", "--out", "gen/f.txt", "--descriptors", "set.pb" },
        &.{ "docsite", "mcp-flags", "--docs", "flags.toml", "--out", "gen/f.txt" },
        &.{ "docsite", "mcp-flags", "--docs", "flags.toml", "--out", "gen/f.txt", "--descriptors", "a\nb" },
        &.{ "docsite", "mcp-flags", "--docs", "newline.toml", "--out", "gen/f.txt", "--descriptors", "set.pb" },
        &.{ "docsite", "mcp-flags", "--docs", "broken.toml", "--out", "gen/f.txt", "--descriptors", "set.pb" },
        &.{ "docsite", "mcp-flags", "--docs", "schema.toml", "--out", "gen/f.txt", "--descriptors", "set.pb" },
        &.{ "docsite", "mcp-flags", "--docs", "none.toml", "--out", "gen/f.txt", "--descriptors", "set.pb" },
        &.{ "docsite", "mcp-flags", "--docs", "flags.toml", "--out", "docs/a.md/f.txt", "--descriptors", "set.pb" },
        &.{ "docsite", "mcp-flags", "--docs", "flags.toml", "--out", "docs", "--descriptors", "set.pb" },
        &.{ "docsite", "mcp-flags" },
        &.{ "docsite", "mcp-flags", "--docs", "flags.toml" },
        &.{ "docsite", "mcp-flags", "--docs", "flags.toml", "--out", "o.txt", "--descriptors" },
        &.{ "docsite", "mcp-flags", "--docs", "flags.toml", "--out", "o.txt", "--descriptors=" },
        &.{ "docsite", "mcp-flags", "--docs", "flags.toml", "--out", "o.txt", "--descriptors", "a", "--descriptors", "b" },
        &.{ "docsite", "mcp-flags", "--docs", "flags.toml", "--out", "o.txt", "--bogus", "x" },
        &.{"docsite"},
    }) |argv| {
        // resize_fail_index 0 refuses every in-place growth, so a buffer that grows allocates a new one, and that allocation can fail.
        for ([_]usize{ std.math.maxInt(usize), 0 }) |resize_fail| {
            var n: usize = 0;
            while (true) : (n += 1) {
                var arena = std.heap.ArenaAllocator.init(t.allocator);
                defer arena.deinit();
                betweenRuns();
                var failing = t.FailingAllocator.init(arena.allocator(), .{ .fail_index = n, .resize_fail_index = resize_fail });
                if (cli.run(failing.allocator(), tmp.dir, argv)) |_| {
                    try t.expect(!failing.has_induced_failure);
                    break;
                } else |err| try t.expectEqual(error.OutOfMemory, err);
            }
        }
    }
}

test "two refusals whose lines are of every length print both, and each allocation of the printing that fails is OutOfMemory" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.makePath("docs");
    try tmp.dir.writeFile(.{ .sub_path = "docs/a.md", .data = "# A\n" });
    const bad = "# Bad\n\n```diagram\nalt: A.\nnode c 3 0 \"C\" \"c\"\n```\n";
    var pad_b: [110]u8 = undefined;
    var pad_c: [110]u8 = undefined;
    @memset(&pad_b, 'b');
    @memset(&pad_c, 'c');
    var k: usize = 1;
    while (k <= pad_b.len) : (k += 1) {
        var b_buf: [128]u8 = undefined;
        var c_buf: [128]u8 = undefined;
        var toml: [1024]u8 = undefined;
        const b = try std.fmt.bufPrint(&b_buf, "docs/{s}.md", .{pad_b[0..k]});
        const c = try std.fmt.bufPrint(&c_buf, "docs/{s}.md", .{pad_c[0..k]});
        try tmp.dir.writeFile(.{ .sub_path = b, .data = bad });
        try tmp.dir.writeFile(.{ .sub_path = c, .data = bad });
        try tmp.dir.writeFile(.{ .sub_path = "docs.toml", .data = try std.fmt.bufPrint(&toml, head ++
            "home = \"docs/a.md\"\n[pages]\nroots = [\"docs\"]\n[[section]]\nname = \"S\"\npages = [\"docs/a.md\", \"{s}\", \"{s}\"]\n", .{ b, c }) });
        const argv = [_][]const u8{ "docsite", "render", "--docs", "docs.toml", "--out", "out" };
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        var counting = t.FailingAllocator.init(arena.allocator(), .{ .resize_fail_index = 0 });
        const got = try cli.run(counting.allocator(), tmp.dir, &argv);
        try t.expectEqual(@as(u8, 1), got.code);
        try t.expectEqual(@as(usize, 2), std.mem.count(u8, got.stdout, "\n"));
        try t.expect(std.mem.startsWith(u8, got.stdout, "docsite: diagram: docs/"));
        // The printing is the last of the run: every one of its allocations is among the last few.
        const total = counting.alloc_index;
        var n = total -| 8;
        while (n < total) : (n += 1) {
            var again = std.heap.ArenaAllocator.init(t.allocator);
            defer again.deinit();
            var failing = t.FailingAllocator.init(again.allocator(), .{ .fail_index = n, .resize_fail_index = 0 });
            try t.expectError(error.OutOfMemory, cli.run(failing.allocator(), tmp.dir, &argv));
        }
        try tmp.dir.deleteFile(b);
        try tmp.dir.deleteFile(c);
    }
}

/// The coverage runner's step between runs (rules/coverage/README.md, `saturateCounters`): the sweep above runs thousands of commands in
/// one test, and a block whose count there lands on a multiple of 256 would wrap round to zero, a count that can hang on the order a
/// directory is walked in. Nothing under zig's own test runner.
fn betweenRuns() void {
    const root = @import("root");
    if (@hasDecl(root, "saturateCounters")) root.saturateCounters();
}
