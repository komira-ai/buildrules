//! //tools/docs/docblocks:docblocks_driver: the built program end to end, as the build runs it. The program is the environment variable
//! DOCBLOCKS of the test action (`exec_tools` in the BUCK file), the fixture runner of `run` (testdata/fixture_runner.zig) is
//! FIXTURE_RUNNER and the fake Mojo compiler (testdata/fake_mojo.zig) FAKE_MOJO; the report goes to the writable directory
//! BUILDRULES_TEST_WORK, by an absolute path that must not reach the report.
//!
//! These variables are how the build rule hands a test its inputs, not settings of the tool: `zig_test` (rules/zig/zig.bzl) runs the test
//! binary with no arguments of its own and gives a built program only as `exec_tools` (an absolute path in the environment) and the
//! writable directory only as BUILDRULES_TEST_WORK (set by the launcher, rules/zig/zig_launch.zig). docblocks itself reads no environment
//! variable: every setting it takes is a flag.

const std = @import("std");
const t = std.testing;

const Ran = struct { code: u8, stdout: []const u8 };

fn docblocks(a: std.mem.Allocator, args: []const []const u8) !Ran {
    return docblocksIn(a, null, args);
}

/// The program run with `args`, in the directory `cwd` (this test's own when null).
fn docblocksIn(a: std.mem.Allocator, cwd: ?[]const u8, args: []const []const u8) !Ran {
    const tool = try std.process.getEnvVarOwned(a, "DOCBLOCKS");
    const head = [_][]const u8{tool};
    const argv = try std.mem.concat(a, []const u8, &.{ &head, args });
    const got = try std.process.Child.run(.{ .allocator = a, .argv = argv, .cwd = cwd });
    try t.expectEqualStrings("", got.stderr);
    return .{ .code = switch (got.term) {
        .Exited => |c| c,
        else => return error.NotExited,
    }, .stdout = got.stdout };
}

test "selftest_refuse_writes_the_exact_report_and_exits_1" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const work = try std.fs.cwd().realpathAlloc(a, try std.process.getEnvVarOwned(a, "BUILDRULES_TEST_WORK"));
    const out = try std.fs.path.join(a, &.{ work, "report.json" });
    const got = try docblocks(a, &.{ "selftest-refuse", "--report", out });
    try t.expectEqual(@as(u8, 1), got.code);
    try t.expectEqualStrings("tools/docs/docblocks/selftest.md:1:selftest: the refusal selftest-refuse writes\n", got.stdout);
    try t.expectEqualStrings("{\"refusals\":[{\"file\":\"tools/docs/docblocks/selftest.md\",\"line\":1,\"code\":\"selftest\"," ++
        "\"message\":\"the refusal selftest-refuse writes\"}]}\n", try std.fs.cwd().readFileAlloc(a, out, 1 << 16));
}

test "selftest_pass_writes_an_empty_report_and_exits_0_end_to_end" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const work = try std.fs.cwd().realpathAlloc(a, try std.process.getEnvVarOwned(a, "BUILDRULES_TEST_WORK"));
    const out = try std.fs.path.join(a, &.{ work, "pass.json" });
    const got = try docblocks(a, &.{ "selftest-pass", "--report", out });
    try t.expectEqual(@as(u8, 0), got.code);
    try t.expectEqualStrings("", got.stdout);
    try t.expectEqualStrings("{\"refusals\":[]}\n", try std.fs.cwd().readFileAlloc(a, out, 1 << 16));
}

test "the program exits 2 for an unknown verb and for an unknown flag" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const verb = try docblocks(a, &.{"publish"});
    try t.expectEqual(@as(u8, 2), verb.code);
    try t.expect(std.mem.startsWith(u8, verb.stdout, "docblocks: unknown verb publish\nusage: docblocks manifest --docs FILE"));
    const flag = try docblocks(a, &.{ "selftest-refuse", "--bogus", "x" });
    try t.expectEqual(@as(u8, 2), flag.code);
    try t.expect(std.mem.startsWith(u8, flag.stdout, "docblocks: unknown flag --bogus\nusage: docblocks manifest --docs FILE"));
}

test "manifest_end_to_end: a clean run writes the empty report and the marker; a refused one the report, exit 1, and no marker" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const work = try std.fs.cwd().realpathAlloc(a, try std.process.getEnvVarOwned(a, "BUILDRULES_TEST_WORK"));
    const root = try std.fs.path.join(a, &.{ work, "repo" });
    try std.fs.cwd().makePath(try std.fs.path.join(a, &.{ root, "docs" }));
    var dir = try std.fs.cwd().openDir(root, .{});
    defer dir.close();
    try dir.writeFile(.{ .sub_path = "docs.toml", .data = "schema = 1\nname = \"demo\"\nsummary = \"A demo.\"\nlicense = \"MIT\"\nlang = \"en\"\n" ++
        "home = \"docs/index.md\"\n\n[pages]\nroots = [\"docs\"]\n\n[[section]]\nname = \"Start\"\npages = [\"docs/index.md\"]\n" });
    try dir.writeFile(.{ .sub_path = "docs/index.md", .data = "# Demo\n" });
    const args: []const []const u8 = &.{ "manifest", "--docs", "docs.toml", "--report", "r.json", "--page", "docs/index.md" };
    const clean = try docblocksIn(a, root, args);
    try t.expectEqual(@as(u8, 0), clean.code);
    try t.expectEqualStrings("", clean.stdout);
    try t.expectEqualStrings("{\"refusals\":[]}\n", try dir.readFileAlloc(a, "r.json", 1 << 16));
    const marker = try dir.readFileAlloc(a, "r.json.sha256", 1 << 16);
    try t.expectEqual(@as(usize, 65), marker.len);

    try dir.writeFile(.{ .sub_path = "docs/index.md", .data = "# Demo\n<div>\n" });
    const refused = try docblocksIn(a, root, args);
    try t.expectEqual(@as(u8, 1), refused.code);
    try t.expectEqualStrings("docs/index.md:2:page-raw-html: raw HTML `<div>`; a page is Markdown, with no HTML but comments, `details`, " ++
        "`summary`, `br` and `kbd`\n", refused.stdout);
    try t.expectError(error.FileNotFound, dir.access("r.json.sha256", .{}));
}

test "links_end_to_end: a clean run writes the report with the listed external link; a dead link is exit 1, its line and the report" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const work = try std.fs.cwd().realpathAlloc(a, try std.process.getEnvVarOwned(a, "BUILDRULES_TEST_WORK"));
    const root = try std.fs.path.join(a, &.{ work, "links-repo" });
    try std.fs.cwd().makePath(try std.fs.path.join(a, &.{ root, "docs" }));
    try std.fs.cwd().makePath(try std.fs.path.join(a, &.{ root, "examples" }));
    var dir = try std.fs.cwd().openDir(root, .{});
    defer dir.close();
    try dir.writeFile(.{ .sub_path = "docs.toml", .data = "schema = 1\nname = \"demo\"\nsummary = \"A demo.\"\nlicense = \"MIT\"\nlang = \"en\"\n" ++
        "home = \"docs/index.md\"\n\n[pages]\nroots = [\"docs\"]\n\n[examples]\nroots = [\"examples\"]\n\n" ++
        "[[section]]\nname = \"Start\"\npages = [\"docs/index.md\"]\n" });
    try dir.writeFile(.{ .sub_path = "examples/sample.txt", .data = "one\n" });
    try dir.writeFile(.{ .sub_path = "docs/index.md", .data = "# Demo\n\n<https://example.com/a>\n\n[sample](../examples/sample.txt#L1)\n" });
    const args: []const []const u8 = &.{
        "links", "--docs", "docs.toml", "--report", "r.json", "--page", "docs/index.md", "--example-root", "examples",
    };
    const clean = try docblocksIn(a, root, args);
    try t.expectEqual(@as(u8, 0), clean.code);
    try t.expectEqualStrings("", clean.stdout);
    try t.expectEqualStrings("{\"refusals\":[],\"listed\":[{\"file\":\"docs/index.md\",\"line\":3,\"code\":\"link-external-listed\"," ++
        "\"message\":\"https://example.com/a\"}]}\n", try dir.readFileAlloc(a, "r.json", 1 << 16));

    try dir.writeFile(.{ .sub_path = "docs/index.md", .data = "# Demo\n\n[gone](gone.md)\n" });
    const refused = try docblocksIn(a, root, args);
    try t.expectEqual(@as(u8, 1), refused.code);
    try t.expectEqualStrings("docs/index.md:3:link-dead: the link `gone.md` names `docs/gone.md`, which is not a page\n", refused.stdout);
    try t.expectEqualStrings("{\"refusals\":[{\"file\":\"docs/index.md\",\"line\":3,\"code\":\"link-dead\",\"message\":\"the link `gone.md` names " ++
        "`docs/gone.md`, which is not a page\"}],\"listed\":[]}\n", try dir.readFileAlloc(a, "r.json", 1 << 16));
}

test "run_end_to_end: the built program runs a page's block with the fixture runner, writes the report and prints what failed" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const work = try std.fs.cwd().realpathAlloc(a, try std.process.getEnvVarOwned(a, "BUILDRULES_TEST_WORK"));
    const root = try std.fs.path.join(a, &.{ work, "runrepo" });
    try std.fs.cwd().makePath(try std.fs.path.join(a, &.{ root, "docs" }));
    var dir = try std.fs.cwd().openDir(root, .{});
    defer dir.close();
    try dir.writeFile(.{ .sub_path = "docs.toml", .data = "schema = 1\nname = \"demo\"\nsummary = \"A demo.\"\nlicense = \"MIT\"\nlang = \"en\"\n" ++
        "home = \"docs/index.md\"\n\n[pages]\nroots = [\"docs\"]\n\n[[section]]\nname = \"Start\"\npages = [\"docs/index.md\"]\nblocks = \"run\"\n" });
    try dir.writeFile(.{ .sub_path = "docs/index.md", .data = "# Demo\n\n```fixture\nout hi\n```\n\n```output\nhi\n```\n" });
    const runner = try std.mem.concat(a, u8, &.{ "fixture=", try std.process.getEnvVarOwned(a, "FIXTURE_RUNNER") });
    const clean = try docblocksIn(a, root, &.{ "run", "--docs", "docs.toml", "--page", "docs/index.md", "--work", "w1", "--report", "r.json", "--runner", runner });
    try t.expectEqualStrings("", clean.stdout);
    try t.expectEqual(@as(u8, 0), clean.code);
    try t.expectEqualStrings("{\"page\":\"docs/index.md\",\"counts\":{\"blocks\":1,\"failed\":0,\"ran\":1,\"hang\":0,\"output-too-big\":0,\"signal\":0," ++
        "\"oom\":0,\"refused\":0,\"ignored\":0,\"written\":0,\"shown\":0,\"checked\":0,\"skipped\":0,\"refusals\":0},\"rows\":[{\"line\":3,\"lang\":\"fixture\",\"class\":\"ran\"," ++
        "\"exit\":0}],\"refusals\":[]}\n", try dir.readFileAlloc(a, "r.json", 1 << 16));

    try dir.writeFile(.{ .sub_path = "docs/index.md", .data = "# Demo\n\n```fixture\nout ho\n```\n\n```output\nhi\n```\n" });
    const failed = try docblocksIn(a, root, &.{ "run", "--docs", "docs.toml", "--page", "docs/index.md", "--work", "w2", "--report", "r.json", "--runner", runner });
    try t.expectEqual(@as(u8, 1), failed.code);
    try t.expectEqualStrings("docs/index.md:3: output differs\ndocs/index.md:8: the first line that differs\n-hi\n+ho\n" ++
        "the whole output, 3 bytes:\nho\n", failed.stdout);
}

test "run_mojo_end_to_end: the built program runs a Mojo block with the compiler of --mojo, and an error on line 41 of README.md is README.md:41" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const work = try std.fs.cwd().realpathAlloc(a, try std.process.getEnvVarOwned(a, "BUILDRULES_TEST_WORK"));
    const root = try std.fs.path.join(a, &.{ work, "mojorepo" });
    try std.fs.cwd().makePath(root);
    var dir = try std.fs.cwd().openDir(root, .{});
    defer dir.close();
    try dir.writeFile(.{ .sub_path = "docs.toml", .data = "schema = 1\nname = \"demo\"\nsummary = \"A demo.\"\nlicense = \"MIT\"\nlang = \"en\"\n" ++
        "home = \"README.md\"\n\n[pages]\nroots = [\"docs\"]\n\n[[section]]\nname = \"Start\"\npages = [\"README.md\"]\n" });
    const mojo = try std.process.getEnvVarOwned(a, "FAKE_MOJO");
    try dir.writeFile(.{ .sub_path = "README.md", .data = "# Demo\n\n" ++ "prose\n" ** 32 ++ "\n<!-- mojo-hidden\nfrom std.testing import assert_equal\n-->\n" ++
        "```mojo\nvar x = 1\nassert_equal(undefined_name, x)\n```\n" });
    const failed = try docblocksIn(a, root, &.{ "run", "--docs", "docs.toml", "--page", "README.md", "--work", "w1", "--report", "r.json", "--mojo", mojo });
    try t.expectEqual(@as(u8, 1), failed.code);
    try t.expectEqualStrings("README.md:39: exit 1, expected 0\nstderr:\nREADME.md:41:18: error: use of unknown declaration 'undefined_name'\n", failed.stdout);

    try dir.writeFile(.{ .sub_path = "README.md", .data = "# Demo\n\n```mojo\nprint(\"hi\")\n```\n\n```output\nhi\n```\n" });
    const clean = try docblocksIn(a, root, &.{ "run", "--docs", "docs.toml", "--page", "README.md", "--work", "w2", "--report", "r.json", "--mojo", mojo });
    try t.expectEqualStrings("", clean.stdout);
    try t.expectEqual(@as(u8, 0), clean.code);
}

test "examples_end_to_end: a file under an example root that no target lists is exit 1 and its line; listed, exit 0" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const work = try std.fs.cwd().realpathAlloc(a, try std.process.getEnvVarOwned(a, "BUILDRULES_TEST_WORK"));
    const root = try std.fs.path.join(a, &.{ work, "examples_repo" });
    try std.fs.cwd().makePath(root);
    var dir = try std.fs.cwd().openDir(root, .{});
    defer dir.close();
    try dir.writeFile(.{ .sub_path = "docs.toml", .data = "schema = 1\nname = \"demo\"\nsummary = \"A demo.\"\nlicense = \"MIT\"\nlang = \"en\"\n" ++
        "home = \"docs/index.md\"\n\n[pages]\nroots = [\"docs\"]\n\n[examples]\nroots = [\"examples\"]\n" });
    const head: []const []const u8 = &.{ "examples", "--docs", "docs.toml", "--report", "r.json", "--file", "examples/a.conf", "examples/b.conf", "--listed", "examples/a.conf" };
    const red = try docblocksIn(a, root, head);
    try t.expectEqual(@as(u8, 1), red.code);
    try t.expectEqualStrings("examples/b.conf:1:example-untested: no doc_examples target lists this file, which is under the example root " ++
        "`examples` (docs.toml:12): list it in the `srcs` of the doc_examples target whose run tests it\n", red.stdout);
    const green = try docblocksIn(a, root, try std.mem.concat(a, []const u8, &.{ head, &.{"examples/b.conf"} }));
    try t.expectEqual(@as(u8, 0), green.code);
    try t.expectEqualStrings("{\"refusals\":[]}\n", try dir.readFileAlloc(a, "r.json", 1 << 16));
}

test "digest_end_to_end: the marker is 64 hex digits and a newline, and another src is another marker" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const work = try std.fs.cwd().realpathAlloc(a, try std.process.getEnvVarOwned(a, "BUILDRULES_TEST_WORK"));
    const root = try std.fs.path.join(a, &.{ work, "digest_repo" });
    try std.fs.cwd().makePath(root);
    var dir = try std.fs.cwd().openDir(root, .{});
    defer dir.close();
    try dir.writeFile(.{ .sub_path = "a.conf", .data = "name = \"world\"\n" });
    const args: []const []const u8 = &.{ "digest", "--out", "m.sha256", "--src", "a.conf" };
    const first = try docblocksIn(a, root, args);
    try t.expectEqual(@as(u8, 0), first.code);
    try t.expectEqualStrings("", first.stdout);
    const marker = try dir.readFileAlloc(a, "m.sha256", 1 << 16);
    try t.expectEqual(@as(usize, 65), marker.len);
    try t.expectEqual(@as(u8, '\n'), marker[64]);
    for (marker[0..64]) |c| try t.expect(std.ascii.isDigit(c) or (c >= 'a' and c <= 'f'));
    try dir.writeFile(.{ .sub_path = "a.conf", .data = "name = \"moon\"\n" });
    try t.expectEqual(@as(u8, 0), (try docblocksIn(a, root, args)).code);
    try t.expect(!std.mem.eql(u8, marker, try dir.readFileAlloc(a, "m.sha256", 1 << 16)));
}
