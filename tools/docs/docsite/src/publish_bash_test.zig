//! //tools/docs/docsite:publish_integration: the held script `docsite publish-script` writes, run as the owner runs it. Each test makes
//! bundles with the built docsite (`publish-script`), runs their publish_demo.sh with the pinned bash, and gives it a fake `aws`
//! (fake_aws.zig) by its --aws flag: a bucket and a distribution in files of the test's own directory, and a log of every call. The
//! script runs with a PATH that holds nothing, so it reaches no program but bash's builtins and the fake; no test reaches an account.
//!
//! bash_n_clean, refuses_without_go, order_assets_html_raw_llms_invalidate, failed_upload_leaves_old_pages and
//! rollback_with_older_manifest, then the boundaries: nothing to publish, the live manifest that cannot be read, 3000 paths to
//! invalidate and one more, and each refusal of a flag, a target file and a manifest, each with what it prints and that it calls
//! nothing. never_uses_force_flag and no_secret_or_endpoint_in_script scan the script's text: publish_test.zig.
//!
//! The programs are environment variables of the test action (`exec_tools` in the BUCK file): DOCSITE, FAKE_AWS, and BASH_DIR,
//! READLINE_DIR and NCURSES_DIR, the unpacked conda-forge packages (conda.bzl); bash finds the two libraries by the LD_LIBRARY_PATH
//! this test gives it. The tests write under BUILDRULES_TEST_WORK, each in a directory of its own. These variables are how the build
//! rule hands a test its inputs, not settings of the tool or the script, which read none.

const std = @import("std");
const t = std.testing;

const Ran = struct { code: u8, stdout: []const u8, stderr: []const u8 };

/// A site: its files, path and bytes.
const Site = []const [2][]const u8;

/// The site first published: a file of every step. docs/old/ is gone from `site_b`, and so are the style sheet and zz.bin.
const site_a: Site = &.{
    .{ "404.html", "<h1>404</h1>\n" },
    .{ "assets/aaaa/site.css", "body{}\n" },
    .{ "docs/a.md", "# A\n" },
    .{ "docs/a/index.html", "<h1>A</h1>\n" },
    .{ "docs/old/index.html", "<h1>Old</h1>\n" },
    .{ "examples/x.toml", "x = 1\n" },
    .{ "index.html", "<h1>Home</h1>\n" },
    .{ "index.md", "# Home\n" },
    .{ "llms-full.txt", "# Demo\n\n# A\n" },
    .{ "llms.txt", "# Demo\n" },
    .{ "robots.txt", "User-agent: *\n" },
    .{ "sitemap.xml", "<urlset/>\n" },
    .{ "skills/s/SKILL.md", "# S\n" },
    .{ "zz.bin", "\x00\x01" },
};

/// The next site: a style sheet under a new hash, a new page and its twin, four files changed, three gone, the rest the same.
const site_b: Site = &.{
    .{ "404.html", "<h1>404</h1>\n" },
    .{ "assets/bbbb/site.css", "body{b}\n" },
    .{ "docs/a.md", "# A 2\n" },
    .{ "docs/a/index.html", "<h1>A</h1>\n" },
    .{ "docs/b.md", "# B\n" },
    .{ "docs/b/index.html", "<h1>B</h1>\n" },
    .{ "examples/x.toml", "x = 1\n" },
    .{ "index.html", "<h1>Home 2</h1>\n" },
    .{ "index.md", "# Home\n" },
    .{ "llms-full.txt", "# Demo\n\n# A\n" },
    .{ "llms.txt", "# Demo 2\n" },
    .{ "robots.txt", "User-agent: *\n" },
    .{ "sitemap.xml", "<urlset>b</urlset>\n" },
    .{ "skills/s/SKILL.md", "# S\n" },
};

const usage_line = "usage: publish_demo.sh --target FILE [--aws PROGRAM] [--manifest FILE] [--first] [--go]\n";

/// The directory of one test, under BUILDRULES_TEST_WORK: `aws` (a link to the fake), `target` (the bucket site-bucket and the
/// distribution EDIST1, with a comment and a blank line), the bundles it makes and the fake's files.
const Case = struct {
    a: std.mem.Allocator,
    root: []const u8,
    dir: std.fs.Dir,
    bash: []const u8,
    libs: []const u8,
    docsite: []const u8,
    aws: []const u8,

    fn init(a: std.mem.Allocator, tag: []const u8) !Case {
        const work = try std.fs.cwd().realpathAlloc(a, try std.process.getEnvVarOwned(a, "BUILDRULES_TEST_WORK"));
        const root = try std.fs.path.join(a, &.{ work, tag });
        try std.fs.cwd().makePath(root);
        const dir = try std.fs.cwd().openDir(root, .{});
        try dir.symLink(try std.process.getEnvVarOwned(a, "FAKE_AWS"), "aws", .{});
        try dir.writeFile(.{ .sub_path = "target", .data = "# the bucket and the distribution of the tests\n\nbucket=site-bucket\ndistribution=EDIST1\n" });
        return .{
            .a = a,
            .root = root,
            .dir = dir,
            .bash = try std.fs.path.join(a, &.{ try std.process.getEnvVarOwned(a, "BASH_DIR"), "bin/bash" }),
            .libs = try std.mem.concat(a, u8, &.{
                try std.process.getEnvVarOwned(a, "READLINE_DIR"), "/lib:", try std.process.getEnvVarOwned(a, "NCURSES_DIR"), "/lib",
            }),
            .docsite = try std.process.getEnvVarOwned(a, "DOCSITE"),
            .aws = try std.fs.path.join(a, &.{ root, "aws" }),
        };
    }

    fn deinit(c: *Case) void {
        c.dir.close();
    }

    /// The program `argv` run in the test's directory with `env`: what it printed and its exit status.
    fn spawn(c: Case, argv: []const []const u8, env: ?*const std.process.EnvMap) !Ran {
        const got = try std.process.Child.run(.{ .allocator = c.a, .argv = argv, .cwd = c.root, .env_map = env, .max_output_bytes = 4 << 20 });
        return .{ .code = switch (got.term) {
            .Exited => |code| code,
            else => return error.NotExited,
        }, .stdout = got.stdout, .stderr = got.stderr };
    }

    /// The bundle of `site` in the directory `name` (from the site written to `<name>-dist`), by the built docsite.
    fn bundle(c: Case, name: []const u8, site: Site) !void {
        const dist = try std.mem.concat(c.a, u8, &.{ name, "-dist" });
        for (site) |f| {
            const path = try std.fs.path.join(c.a, &.{ dist, f[0] });
            try c.dir.makePath(std.fs.path.dirname(path).?);
            try c.dir.writeFile(.{ .sub_path = path, .data = f[1] });
        }
        const got = try c.spawn(&.{ c.docsite, "publish-script", "--dist", dist, "--name", "demo", "--out", name }, null);
        try t.expectEqualStrings("", got.stdout);
        try t.expectEqual(@as(u8, 0), got.code);
    }

    /// bash with `args`, PATH a directory that is not there and the libraries of bash on LD_LIBRARY_PATH, and nothing else.
    fn run(c: Case, args: []const []const u8) !Ran {
        var env = std.process.EnvMap.init(c.a);
        try env.put("PATH", try std.fs.path.join(c.a, &.{ c.root, "no-programs" }));
        try env.put("LD_LIBRARY_PATH", c.libs);
        return c.spawn(try std.mem.concat(c.a, []const u8, &.{ &.{c.bash}, args }), &env);
    }

    /// The script of the bundle `name` with the test's target and fake, then `args`.
    fn script(c: Case, name: []const u8, args: []const []const u8) !Ran {
        const sh = try std.fs.path.join(c.a, &.{ name, "publish_demo.sh" });
        return c.run(try std.mem.concat(c.a, []const u8, &.{ &.{ sh, "--target", "target", "--aws", c.aws }, args }));
    }

    /// The fake's log since the last `forget`, and forgets it.
    fn log(c: Case) ![]const u8 {
        const got = c.dir.readFileAlloc(c.a, "log", 1 << 22) catch |e| switch (e) {
            error.FileNotFound => return "",
            else => return e,
        };
        try c.dir.deleteFile("log");
        return got;
    }

    /// Every object of the bucket site-bucket, key and bytes, in the order of the keys.
    fn bucket(c: Case) ![]const [2][]const u8 {
        return files(c.a, c.dir, "s3/site-bucket");
    }

    /// What the bucket holds after `name` was published: its site and its manifest, the live one.
    fn published(c: Case, name: []const u8) ![]const [2][]const u8 {
        var want: std.ArrayList([2][]const u8) = .empty;
        try want.append(c.a, .{ "_publish/manifest.tsv", try c.dir.readFileAlloc(c.a, try std.fs.path.join(c.a, &.{ name, "manifest.tsv" }), 1 << 20) });
        try want.appendSlice(c.a, try files(c.a, c.dir, try std.fs.path.join(c.a, &.{ name, "site" })));
        std.mem.sort([2][]const u8, want.items, {}, byPath);
        return want.items;
    }
};

fn byPath(_: void, x: [2][]const u8, y: [2][]const u8) bool {
    return std.mem.lessThan(u8, x[0], y[0]);
}

/// Every file under `root` of `dir`, path and bytes, in the order of the paths.
fn files(a: std.mem.Allocator, dir: std.fs.Dir, root: []const u8) ![]const [2][]const u8 {
    var d = try dir.openDir(root, .{ .iterate = true });
    defer d.close();
    var walker = try d.walk(a);
    defer walker.deinit();
    var out: std.ArrayList([2][]const u8) = .empty;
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

fn expectFiles(want: []const [2][]const u8, got: []const [2][]const u8) !void {
    for (want, 0..) |w, i| {
        if (i >= got.len) return error.TestExpectedMoreFiles;
        try t.expectEqualStrings(w[0], got[i][0]);
        try t.expectEqualStrings(w[1], got[i][1]);
    }
    try t.expectEqual(want.len, got.len);
}

fn expectRan(want_code: u8, want_stdout: []const u8, want_stderr: []const u8, got: Ran) !void {
    try t.expectEqualStrings(want_stderr, got.stderr);
    try t.expectEqualStrings(want_stdout, got.stdout);
    try t.expectEqual(want_code, got.code);
}

/// The fake's log of the first publish of site_a, --first: every upload in the order of the steps, `/*` invalidated, then the record.
const log_first_a =
    \\s3 cp a/site/assets/aaaa/site.css s3://site-bucket/assets/aaaa/site.css --only-show-errors --content-type text/css; charset=utf-8
    \\s3 cp a/site/examples/x.toml s3://site-bucket/examples/x.toml --only-show-errors
    \\s3 cp a/site/zz.bin s3://site-bucket/zz.bin --only-show-errors
    \\s3 cp a/site/404.html s3://site-bucket/404.html --only-show-errors --content-type text/html; charset=utf-8
    \\s3 cp a/site/docs/a/index.html s3://site-bucket/docs/a/index.html --only-show-errors --content-type text/html; charset=utf-8
    \\s3 cp a/site/docs/old/index.html s3://site-bucket/docs/old/index.html --only-show-errors --content-type text/html; charset=utf-8
    \\s3 cp a/site/index.html s3://site-bucket/index.html --only-show-errors --content-type text/html; charset=utf-8
    \\s3 cp a/site/docs/a.md s3://site-bucket/docs/a.md --only-show-errors --content-type text/markdown; charset=utf-8
    \\s3 cp a/site/index.md s3://site-bucket/index.md --only-show-errors --content-type text/markdown; charset=utf-8
    \\s3 cp a/site/llms-full.txt s3://site-bucket/llms-full.txt --only-show-errors --content-type text/plain; charset=utf-8
    \\s3 cp a/site/llms.txt s3://site-bucket/llms.txt --only-show-errors --content-type text/plain; charset=utf-8
    \\s3 cp a/site/robots.txt s3://site-bucket/robots.txt --only-show-errors --content-type text/plain; charset=utf-8
    \\s3 cp a/site/sitemap.xml s3://site-bucket/sitemap.xml --only-show-errors --content-type application/xml
    \\s3 cp a/site/skills/s/SKILL.md s3://site-bucket/skills/s/SKILL.md --only-show-errors --content-type text/markdown; charset=utf-8
    \\cloudfront create-invalidation --distribution-id EDIST1 --paths /* --query Invalidation.Id --output text
    \\s3 cp a/manifest.tsv s3://site-bucket/_publish/manifest.tsv --only-show-errors --content-type text/plain; charset=utf-8
    \\
;

/// The bundles a and b, and site_a published with --first, its log checked and forgotten.
fn publishedA(c: *Case) !void {
    try c.bundle("a", site_a);
    try c.bundle("b", site_b);
    try expectRan(0,
        \\publish_demo: publishing a/manifest.tsv to s3://site-bucket and distribution EDIST1
        \\upload assets/aaaa/site.css
        \\upload examples/x.toml
        \\upload zz.bin
        \\upload 404.html
        \\upload docs/a/index.html
        \\upload docs/old/index.html
        \\upload index.html
        \\upload docs/a.md
        \\upload index.md
        \\upload llms-full.txt
        \\upload llms.txt
        \\upload robots.txt
        \\upload sitemap.xml
        \\upload skills/s/SKILL.md
        \\invalidate /*
        \\I1
        \\record a/manifest.tsv as the live manifest
        \\publish_demo: published: 14 added, 0 replaced, 0 deleted, 1 invalidated
        \\
    , "", try c.script("a", &.{ "--first", "--go" }));
    try t.expectEqualStrings(log_first_a, try c.log());
    try expectFiles(try c.published("a"), try c.bucket());
}

const read_live = "s3 cp s3://site-bucket/_publish/manifest.tsv -\n";

test "bash_n_clean: bash -n reads the script without a complaint, and complains of a script that is not whole" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var c = try Case.init(arena.allocator(), "bash-n");
    defer c.deinit();
    try c.bundle("a", site_a);
    try expectRan(0, "", "", try c.run(&.{ "-n", "a/publish_demo.sh" }));
    // The check can fail: the same script with an `if` left open.
    const sh = try c.dir.readFileAlloc(c.a, "a/publish_demo.sh", 1 << 20);
    try c.dir.writeFile(.{ .sub_path = "open.sh", .data = try std.mem.concat(c.a, u8, &.{ sh, "if true; then\n" }) });
    const open = try c.run(&.{ "-n", "open.sh" });
    try t.expect(open.code != 0);
    try t.expect(std.mem.indexOf(u8, open.stderr, "syntax error") != null);
}

test "refuses_without_go: a dry run prints the plan, reads the live manifest and nothing else, and changes nothing" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var c = try Case.init(arena.allocator(), "dry-run");
    defer c.deinit();
    try c.bundle("a", site_a);
    // The first publish, without --go: no call at all, not even the read.
    try expectRan(0,
        \\publish_demo: the plan for s3://site-bucket and distribution EDIST1, from a/manifest.tsv
        \\add assets/aaaa/site.css
        \\add examples/x.toml
        \\add zz.bin
        \\add 404.html
        \\add docs/a/index.html
        \\add docs/old/index.html
        \\add index.html
        \\add docs/a.md
        \\add index.md
        \\add llms-full.txt
        \\add llms.txt
        \\add robots.txt
        \\add sitemap.xml
        \\add skills/s/SKILL.md
        \\invalidate /*
        \\publish_demo: dry run: 14 to add, 0 to replace, 0 to delete, 1 to invalidate; nothing was changed. Run again with --go to publish.
        \\
    , "", try c.script("a", &.{"--first"}));
    try t.expectEqualStrings("", try c.log());
    try t.expectError(error.FileNotFound, c.dir.access("s3", .{}));
    // site_b over the live site_a: each file to add, replace and delete, each path to invalidate; one read, and the bucket as it was.
    try publishedA(&c);
    const before = try c.bucket();
    try expectRan(0,
        \\publish_demo: the plan for s3://site-bucket and distribution EDIST1, from b/manifest.tsv
        \\add assets/bbbb/site.css
        \\add docs/b/index.html
        \\replace index.html
        \\replace docs/a.md
        \\add docs/b.md
        \\replace llms.txt
        \\replace sitemap.xml
        \\delete assets/aaaa/site.css
        \\delete docs/old/index.html
        \\delete zz.bin
        \\invalidate /index.html
        \\invalidate /
        \\invalidate /docs/a.md
        \\invalidate /llms.txt
        \\invalidate /sitemap.xml
        \\invalidate /assets/aaaa/site.css
        \\invalidate /docs/old/index.html
        \\invalidate /docs/old/
        \\invalidate /zz.bin
        \\publish_demo: dry run: 3 to add, 4 to replace, 3 to delete, 9 to invalidate; nothing was changed. Run again with --go to publish.
        \\
    , "", try c.script("b", &.{}));
    try t.expectEqualStrings(read_live, try c.log());
    try expectFiles(before, try c.bucket());
}

test "order_assets_html_raw_llms_invalidate: --go uploads the assets, the HTML, the raw pages, the llms files and skills, then deletes, invalidates and records" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var c = try Case.init(arena.allocator(), "order");
    defer c.deinit();
    try publishedA(&c);
    try expectRan(0,
        \\publish_demo: publishing b/manifest.tsv to s3://site-bucket and distribution EDIST1
        \\upload assets/bbbb/site.css
        \\upload docs/b/index.html
        \\upload index.html
        \\upload docs/a.md
        \\upload docs/b.md
        \\upload llms.txt
        \\upload sitemap.xml
        \\delete assets/aaaa/site.css
        \\delete docs/old/index.html
        \\delete zz.bin
        \\invalidate /index.html / /docs/a.md /llms.txt /sitemap.xml /assets/aaaa/site.css /docs/old/index.html /docs/old/ /zz.bin
        \\I1
        \\record b/manifest.tsv as the live manifest
        \\publish_demo: published: 3 added, 4 replaced, 3 deleted, 9 invalidated
        \\
    , "", try c.script("b", &.{"--go"}));
    try t.expectEqualStrings(read_live ++
        \\s3 cp b/site/assets/bbbb/site.css s3://site-bucket/assets/bbbb/site.css --only-show-errors --content-type text/css; charset=utf-8
        \\s3 cp b/site/docs/b/index.html s3://site-bucket/docs/b/index.html --only-show-errors --content-type text/html; charset=utf-8
        \\s3 cp b/site/index.html s3://site-bucket/index.html --only-show-errors --content-type text/html; charset=utf-8
        \\s3 cp b/site/docs/a.md s3://site-bucket/docs/a.md --only-show-errors --content-type text/markdown; charset=utf-8
        \\s3 cp b/site/docs/b.md s3://site-bucket/docs/b.md --only-show-errors --content-type text/markdown; charset=utf-8
        \\s3 cp b/site/llms.txt s3://site-bucket/llms.txt --only-show-errors --content-type text/plain; charset=utf-8
        \\s3 cp b/site/sitemap.xml s3://site-bucket/sitemap.xml --only-show-errors --content-type application/xml
        \\s3 rm s3://site-bucket/assets/aaaa/site.css --only-show-errors
        \\s3 rm s3://site-bucket/docs/old/index.html --only-show-errors
        \\s3 rm s3://site-bucket/zz.bin --only-show-errors
        \\cloudfront create-invalidation --distribution-id EDIST1 --paths /index.html / /docs/a.md /llms.txt /sitemap.xml /assets/aaaa/site.css /docs/old/index.html /docs/old/ /zz.bin --query Invalidation.Id --output text
        \\s3 cp b/manifest.tsv s3://site-bucket/_publish/manifest.tsv --only-show-errors --content-type text/plain; charset=utf-8
        \\
    , try c.log());
    try expectFiles(try c.published("b"), try c.bucket());
}

test "failed_upload_leaves_old_pages: the third upload fails, nothing is deleted or invalidated, and a second run finishes" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var c = try Case.init(arena.allocator(), "failed-upload");
    defer c.deinit();
    try publishedA(&c);
    try c.dir.deleteFile("uploads");
    try c.dir.writeFile(.{ .sub_path = "fail-upload", .data = "3\n" });
    try expectRan(1,
        \\publish_demo: publishing b/manifest.tsv to s3://site-bucket and distribution EDIST1
        \\upload assets/bbbb/site.css
        \\upload docs/b/index.html
        \\upload index.html
        \\
    ,
        \\fake aws: upload 3 fails, as the test asked
        \\publish_demo: stopped: upload index.html failed, and no step after it ran; a second run finishes the publish
        \\
    , try c.script("b", &.{"--go"}));
    try t.expectEqualStrings(read_live ++
        \\s3 cp b/site/assets/bbbb/site.css s3://site-bucket/assets/bbbb/site.css --only-show-errors --content-type text/css; charset=utf-8
        \\s3 cp b/site/docs/b/index.html s3://site-bucket/docs/b/index.html --only-show-errors --content-type text/html; charset=utf-8
        \\s3 cp b/site/index.html s3://site-bucket/index.html --only-show-errors --content-type text/html; charset=utf-8
        \\
    , try c.log());
    // Every file of site_a is still there with its bytes, the live manifest is still a's, and the two uploads that succeeded are new
    // files no page of site_a names.
    var want: std.ArrayList([2][]const u8) = .empty;
    try want.appendSlice(c.a, try c.published("a"));
    try want.append(c.a, .{ "assets/bbbb/site.css", "body{b}\n" });
    try want.append(c.a, .{ "docs/b/index.html", "<h1>B</h1>\n" });
    std.mem.sort([2][]const u8, want.items, {}, struct {
        fn lt(_: void, x: [2][]const u8, y: [2][]const u8) bool {
            return std.mem.lessThan(u8, x[0], y[0]);
        }
    }.lt);
    try expectFiles(want.items, try c.bucket());
    // The cause gone, the same command publishes site_b whole.
    try c.dir.deleteFile("fail-upload");
    try t.expectEqual(@as(u8, 0), (try c.script("b", &.{"--go"})).code);
    try expectFiles(try c.published("b"), try c.bucket());
}

test "rollback_with_older_manifest: --manifest of the earlier bundle puts its site back, and deletes and invalidates what it lacks" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var c = try Case.init(arena.allocator(), "rollback");
    defer c.deinit();
    try publishedA(&c);
    try t.expectEqual(@as(u8, 0), (try c.script("b", &.{"--go"})).code);
    _ = try c.log();
    try expectFiles(try c.published("b"), try c.bucket());
    // b's own script, given a's manifest.
    const back = try c.script("b", &.{ "--manifest", "a/manifest.tsv", "--go" });
    try t.expectEqualStrings("", back.stderr);
    try t.expectEqual(@as(u8, 0), back.code);
    try t.expectEqualStrings(read_live ++
        \\s3 cp a/site/assets/aaaa/site.css s3://site-bucket/assets/aaaa/site.css --only-show-errors --content-type text/css; charset=utf-8
        \\s3 cp a/site/zz.bin s3://site-bucket/zz.bin --only-show-errors
        \\s3 cp a/site/docs/old/index.html s3://site-bucket/docs/old/index.html --only-show-errors --content-type text/html; charset=utf-8
        \\s3 cp a/site/index.html s3://site-bucket/index.html --only-show-errors --content-type text/html; charset=utf-8
        \\s3 cp a/site/docs/a.md s3://site-bucket/docs/a.md --only-show-errors --content-type text/markdown; charset=utf-8
        \\s3 cp a/site/llms.txt s3://site-bucket/llms.txt --only-show-errors --content-type text/plain; charset=utf-8
        \\s3 cp a/site/sitemap.xml s3://site-bucket/sitemap.xml --only-show-errors --content-type application/xml
        \\s3 rm s3://site-bucket/assets/bbbb/site.css --only-show-errors
        \\s3 rm s3://site-bucket/docs/b.md --only-show-errors
        \\s3 rm s3://site-bucket/docs/b/index.html --only-show-errors
        \\cloudfront create-invalidation --distribution-id EDIST1 --paths /index.html / /docs/a.md /llms.txt /sitemap.xml /assets/bbbb/site.css /docs/b.md /docs/b/index.html /docs/b/ --query Invalidation.Id --output text
        \\s3 cp a/manifest.tsv s3://site-bucket/_publish/manifest.tsv --only-show-errors --content-type text/plain; charset=utf-8
        \\
    , try c.log());
    try expectFiles(try c.published("a"), try c.bucket());
}

test "nothing to publish when the live manifest is the bundle's, with or without --go: one read, exit 0" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var c = try Case.init(arena.allocator(), "nothing");
    defer c.deinit();
    try publishedA(&c);
    for ([_][]const []const u8{ &.{}, &.{"--go"} }) |args| {
        try expectRan(0, "publish_demo: nothing to publish: s3://site-bucket holds the files of a/manifest.tsv already\n", "", try c.script("a", args));
        try t.expectEqualStrings(read_live, try c.log());
    }
}

test "a live manifest that cannot be read is exit 1 without --first, and one that is not a manifest is exit 2; nothing else is called" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var c = try Case.init(arena.allocator(), "no-live");
    defer c.deinit();
    try c.bundle("a", site_a);
    try expectRan(1, "",
        \\fake aws: s3://site-bucket/_publish/manifest.tsv: no such object
        \\publish_demo: cannot read the live manifest s3://site-bucket/_publish/manifest.tsv; give --first to publish to a bucket that has none
        \\
    , try c.script("a", &.{"--go"}));
    try t.expectEqualStrings(read_live, try c.log());
    try c.dir.makePath("s3/site-bucket/_publish");
    try c.dir.writeFile(.{ .sub_path = "s3/site-bucket/_publish/manifest.tsv", .data = "<html>\n" });
    try expectRan(2, "", "publish_demo: s3://site-bucket/_publish/manifest.tsv:1: not PATH<TAB>SIZE<TAB>SHA256\n", try c.script("a", &.{"--go"}));
    try t.expectEqualStrings(read_live, try c.log());
}

test "3000 paths to invalidate are each listed; one more and the invalidation is /*" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var c = try Case.init(arena.allocator(), "many");
    defer c.deinit();
    // 1500 pages live, each replaced: its file and its URL, 3000 paths. Then x.html live too, and replaced: 3001.
    const zeros = "0" ** 64;
    var pages: std.ArrayList([2][]const u8) = .empty;
    var live: std.ArrayList(u8) = .empty;
    for (0..1500) |i| {
        const path = try std.fmt.allocPrint(c.a, "p/{d}/index.html", .{i});
        try pages.append(c.a, .{ path, "b" });
        try live.print(c.a, "{s}\t1\t{s}\n", .{ path, zeros });
    }
    try c.bundle("many", pages.items);
    try pages.append(c.a, .{ "x.html", "b" });
    try c.bundle("more", pages.items);
    try c.dir.makePath("s3/site-bucket/_publish");

    try c.dir.writeFile(.{ .sub_path = "s3/site-bucket/_publish/manifest.tsv", .data = live.items });
    const many = try c.script("many", &.{});
    try t.expectEqualStrings("", many.stderr);
    try t.expectEqual(@as(u8, 0), many.code);
    try t.expectEqual(@as(usize, 3000), std.mem.count(u8, many.stdout, "\ninvalidate /p/"));
    try t.expect(std.mem.indexOf(u8, many.stdout, "\ninvalidate /p/1499/index.html\ninvalidate /p/1499/\n") != null);
    try t.expect(std.mem.endsWith(u8, many.stdout, "dry run: 0 to add, 1500 to replace, 0 to delete, 3000 to invalidate; nothing was changed. Run again with --go to publish.\n"));

    try live.print(c.a, "x.html\t1\t{s}\n", .{zeros});
    try c.dir.writeFile(.{ .sub_path = "s3/site-bucket/_publish/manifest.tsv", .data = live.items });
    const more = try c.script("more", &.{});
    try t.expectEqualStrings("", more.stderr);
    try t.expectEqual(@as(u8, 0), more.code);
    try t.expectEqual(@as(usize, 0), std.mem.count(u8, more.stdout, "\ninvalidate /p/"));
    try t.expect(std.mem.endsWith(u8, more.stdout, "\ninvalidate /*\npublish_demo: dry run: 0 to add, 1501 to replace, 0 to delete, 1 to invalidate; nothing was changed. Run again with --go to publish.\n"));
    try t.expectEqualStrings(read_live ++ read_live, try c.log());
}

test "each flag refused, exit 2 with the usage, and nothing called" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var c = try Case.init(arena.allocator(), "flags");
    defer c.deinit();
    try c.bundle("a", site_a);
    for ([_]struct { args: []const []const u8, why: []const u8 }{
        .{ .args = &.{}, .why = "--target is required" },
        .{ .args = &.{"--go"}, .why = "--target is required" },
        .{ .args = &.{"--force"}, .why = "unknown argument --force" },
        .{ .args = &.{ "--target=target", "--go" }, .why = "unknown argument --target=target" },
        .{ .args = &.{"--target"}, .why = "--target needs a value" },
        .{ .args = &.{ "--target", "" }, .why = "--target needs a value" },
        .{ .args = &.{ "--target", "target", "--aws" }, .why = "--aws needs a value" },
        .{ .args = &.{ "--target", "target", "--target", "target" }, .why = "--target given twice" },
        .{ .args = &.{ "--go", "--target", "target", "--go" }, .why = "--go given twice" },
        .{ .args = &.{ "--first", "--first" }, .why = "--first given twice" },
        .{ .args = &.{ "--manifest", "a/manifest.tsv", "--manifest", "a/manifest.tsv" }, .why = "--manifest given twice" },
    }) |case| {
        const got = try c.run(try std.mem.concat(c.a, []const u8, &.{ &.{"a/publish_demo.sh"}, case.args }));
        try expectRan(2, "", try std.mem.concat(c.a, u8, &.{ "publish_demo: ", case.why, "\n", usage_line }), got);
    }
    try t.expectEqualStrings("", try c.log());
}

test "each target file refused, exit 2, named with its line; one without a last newline is read" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var c = try Case.init(arena.allocator(), "targets");
    defer c.deinit();
    try c.bundle("a", site_a);
    for ([_][2][]const u8{
        .{ "", "cannot read the target file t" },
        .{ "bucket=site-bucket\nregion=x\n", "t:2: unknown key region (the keys are bucket and distribution)" },
        .{ "bucket site-bucket\n", "t:1: not KEY=VALUE" },
        .{ "bucket=site-bucket\ndistribution=EDIST1\nbucket=site-bucket\n", "t:3: bucket given twice" },
        .{ "distribution=EDIST1\ndistribution=EDIST1\n", "t:2: distribution given twice" },
        .{ "bucket=Site_Bucket\ndistribution=EDIST1\n", "t: no bucket=NAME, or not the name of a bucket: 'Site_Bucket'" },
        .{ "bucket=ab\ndistribution=EDIST1\n", "t: no bucket=NAME, or not the name of a bucket: 'ab'" },
        .{ "distribution=EDIST1\n", "t: no bucket=NAME, or not the name of a bucket: ''" },
        .{ "bucket=site-bucket\n", "t: no distribution=ID, or not the id of a distribution: ''" },
        .{ "bucket=site-bucket\ndistribution=edist1\n", "t: no distribution=ID, or not the id of a distribution: 'edist1'" },
    }, 0..) |case, i| {
        // The first case has no file t at all.
        if (i > 0) try c.dir.writeFile(.{ .sub_path = "t", .data = case[0] });
        const sh = "a/publish_demo.sh";
        try expectRan(2, "", try std.mem.concat(c.a, u8, &.{ "publish_demo: ", case[1], "\n" }), try c.run(&.{ sh, "--target", "t", "--aws", c.aws, "--first" }));
    }
    try t.expectEqualStrings("", try c.log());
    // The smallest bucket name, three bytes, and a file whose last line has no newline.
    try c.dir.writeFile(.{ .sub_path = "t", .data = "bucket=a1b\ndistribution=EDIST1" });
    const read = try c.run(&.{ "a/publish_demo.sh", "--target", "t", "--aws", c.aws, "--first" });
    try t.expectEqualStrings("", read.stderr);
    try t.expectEqual(@as(u8, 0), read.code);
    try t.expect(std.mem.startsWith(u8, read.stdout, "publish_demo: the plan for s3://a1b and distribution EDIST1, from a/manifest.tsv\n"));
}

test "each manifest refused, exit 2, named with its line, before anything is called" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var c = try Case.init(arena.allocator(), "manifests");
    defer c.deinit();
    try c.bundle("a", site_a);
    const sum = "8383e8b86eca6525672857be2e6d22dd1d070e1df89e469b9460a18ca32cbaad";
    const row = "index.html\t11\t" ++ sum ++ "\n";
    for ([_][3][]const u8{
        .{ "m0", "", "cannot read the manifest m0/manifest.tsv" },
        .{ "m1", "index.html 11 " ++ sum ++ "\n", "m1/manifest.tsv:1: not PATH<TAB>SIZE<TAB>SHA256" },
        .{ "m2", row ++ "docs/../index.html\t11\t" ++ sum ++ "\n", "m2/manifest.tsv:2: docs/../index.html is not a path of a site" },
        .{ "m3", "./index.html\t11\t" ++ sum ++ "\n", "m3/manifest.tsv:1: ./index.html is not a path of a site" },
        .{ "m4", "_publish/manifest.tsv\t11\t" ++ sum ++ "\n", "m4/manifest.tsv:1: _publish/manifest.tsv is not a path of a site" },
        .{ "m5", row ++ row, "m5/manifest.tsv:2: index.html is listed twice" },
        .{ "m6", "docs//a.md\t4\t" ++ sum ++ "\n", "m6/manifest.tsv:1: not PATH<TAB>SIZE<TAB>SHA256" },
        .{ "m7", "index.html\t11\t" ++ sum[0..63] ++ "\n", "m7/manifest.tsv:1: not PATH<TAB>SIZE<TAB>SHA256" },
        .{ "m8", "", "m8/manifest.tsv: lists no file" },
        .{ "m9", "docs/a.md\t4\t" ++ sum ++ "\n", "m9/manifest.tsv: m9/site/docs/a.md is not there" },
    }) |case| {
        try c.dir.makePath(try std.fs.path.join(c.a, &.{ case[0], "site" }));
        try c.dir.writeFile(.{ .sub_path = try std.fs.path.join(c.a, &.{ case[0], "site/index.html" }), .data = "<h1>A</h1>\n" });
        // m0 has no manifest; every other has the rows of its case.
        if (!std.mem.eql(u8, case[0], "m0")) try c.dir.writeFile(.{ .sub_path = try std.fs.path.join(c.a, &.{ case[0], "manifest.tsv" }), .data = case[1] });
        const m = try std.fs.path.join(c.a, &.{ case[0], "manifest.tsv" });
        try expectRan(2, "", try std.mem.concat(c.a, u8, &.{ "publish_demo: ", case[2], "\n" }), try c.script("a", &.{ "--manifest", m, "--go" }));
    }
    try t.expectEqualStrings("", try c.log());
}
