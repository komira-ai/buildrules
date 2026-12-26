//! `npm_test` and `npm_build` (rules/npm/defs.bzl) as the engine builds and tests them: each BUCK file evaluated (its package.json's
//! script read by `npm_script`), each target built by the target job with its dependencies built before it, and `npm_test` run by the
//! runner (docs/design/npm-from-package-lock.md, section 4, Running a script in the tree; section 10, step 7). The sandboxes are the kit's
//! fakes: they see the one `npm_run` command each target gives and answer as the test picks, so these tests hold what the rules hand the
//! sandbox and what the engine makes of its answer. rules/npm/run_test.zig holds what `npm_run` does with the command.

const std = @import("std");
const Allocator = std.mem.Allocator;
const executor = @import("job").executor;
const kit = @import("kit_test.zig");
const tst = @import("test_record.zig");
const t = std.testing;

/// RULES.toml: the kit's, with the cell `buildrules` that holds rules/npm.
const rules_src =
    \\execution_platforms = ["exec"]
    \\globals = "prelude/prelude.bzl"
    \\
    \\[cells]
    \\root = "."
    \\buildrules = "buildrules"
    \\
    \\[platforms]
    \\exec = "root//cfg:exec"
    \\linux = "root//cfg:linux"
    \\
;

/// A tool whose `RunInfo` is its own name: what `npm_run` and node are to the rules here.
const tools_bzl =
    \\def _tool(ctx):
    \\    return [DefaultInfo(), RunInfo(args = cmd_args(ctx.label.name))]
    \\tool = rule(impl = _tool, attrs = {})
    \\
;

/// The tools the rules name by their default labels.
const npm_build_file =
    \\load("@root//tools:defs.bzl", "tool")
    \\tool(name = "node", visibility = ["PUBLIC"])
    \\tool(name = "npm_run", visibility = ["PUBLIC"])
    \\
;

const web_build =
    \\load("@buildrules//rules/npm:defs.bzl", "npm_build", "npm_modules", "npm_test")
    \\
    \\npm_modules(name = "modules", lockfile = "package-lock.json")
    \\
    \\npm_test(name = "test", script = "test", modules = ":modules", srcs = ["package.json", "lib/a.js"])
    \\
    \\npm_build(name = "dist", script = "build", out = "dist", modules = ":modules", srcs = ["package.json", "lib/a.js"])
    \\
;

/// A lockfile with no package: its tree is built in-process, with no download.
const lock = "{\"name\": \"web\", \"lockfileVersion\": 3, \"requires\": true, \"packages\": {\"\": {\"name\": \"web\"}}}";

const web_package_json =
    \\{"name": "web", "version": "1.0.0", "scripts": {
    \\  "pretest": "node gen.js",
    \\  "test": "A=1 jest --ci 'a b' && node check.js",
    \\  "posttest": "node report.js",
    \\  "build": "tsc -p .",
    \\  "postbuild": "node copy.js",
    \\  "bad": "jest > log"
    \\}}
;

/// A file of the tests' data directory (BUILDRULES_TEST_WORK; engine/test/BUCK stages rules/npm/defs.bzl below `npm/`).
fn data(a: Allocator, path: []const u8) ![]const u8 {
    const work = try std.process.getEnvVarOwned(a, "BUILDRULES_TEST_WORK");
    return std.fs.cwd().readFileAlloc(a, try std.fs.path.join(a, &.{ work, "npm", path }), 1 << 20);
}

/// The repository of these tests, with `more` files beside the package `web`.
fn files(a: Allocator, more: []const [2][]const u8) ![]const [2][]const u8 {
    var fs: std.ArrayList([2][]const u8) = .empty;
    try fs.appendSlice(a, &.{
        .{ "RULES.toml", rules_src },
        .{ "prelude/prelude.bzl", kit.prelude_bzl },
        .{ "cfg/RULES", kit.cfg_build },
        .{ "tools/defs.bzl", tools_bzl },
        .{ "buildrules/rules/npm/defs.bzl", try data(a, "defs.bzl") },
        .{ "buildrules/rules/npm/RULES", npm_build_file },
        .{ "web/RULES", web_build },
        .{ "web/package-lock.json", lock },
        .{ "web/package.json", web_package_json },
        .{ "web/lib/a.js", "module.exports = 1;\n" },
    });
    try fs.appendSlice(a, more);
    return fs.items;
}

/// A kit over the repository with `more`, the tools and `//web:modules` built.
fn kitWith(a: Allocator, more: []const [2][]const u8) !*kit.Kit {
    const k = try kit.Kit.empty(a, try files(a, more), null);
    try k.buildOn("buildrules//rules/npm:node", "//cfg:exec", "tool", &.{}, &.{});
    try k.buildOn("buildrules//rules/npm:npm_run", "//cfg:exec", "tool", &.{}, &.{});
    try k.build("//web:modules", "_npm_modules", &.{}, &.{});
    return k;
}

/// The path of the tree `//web:modules` built: the directory the rules hand `npm_run` as `--tree`.
fn treePath(k: *const kit.Kit) []const u8 {
    return k.node("//web:modules").outputs[0][0].path;
}

fn expectArgv(want: []const []const u8, got: []const []const u8) !void {
    for (want, 0..) |w, i| {
        if (i >= got.len or !std.mem.eql(u8, w, got[i])) {
            std.debug.print("argv[{d}]: want `{s}`, got:\n", .{ i, w });
            for (got) |g| std.debug.print("  {s}\n", .{g});
            return error.TestUnexpectedResult;
        }
    }
    try t.expectEqual(want.len, got.len);
}

/// Whether `req` has an input at `path` of the kind `kind`.
fn hasInput(req: executor.Request, path: []const u8, kind: std.meta.Tag(executor.Input.What)) bool {
    for (req.inputs) |in| if (std.mem.eql(u8, in.path, path) and in.what == kind) return true;
    return false;
}

// ---- npm_build -------------------------------------------------------------------------------------------------------------------------

const dist: executor.Produced = .{ .directory = .{ .entries = &.{.{ .name = "index.js", .node = .{ .file = .{ .mode = 0o644, .bytes = "built\n" } } }} } };

/// A run that exits 0 having written the directory `dist` at its one output.
fn writesDist(_: *kit.Fake, _: executor.Request) executor.Finished {
    return .{ .status = .{ .exited = 0 }, .outputs = &.{dist} };
}

/// A run that exits 0 having written nothing at its one output.
fn writesNothing(_: *kit.Fake, _: executor.Request) executor.Finished {
    return .{ .status = .{ .exited = 0 }, .outputs = &.{.missing} };
}

test "npm_build: the script, its pre script and its post script run as one npm_run command, each command in order, with package.json, the srcs and the tree as inputs and out as the output" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const k = try kitWith(arena.allocator(), &.{});
    k.builds.behave = writesDist;
    const runs = k.builds.runs;
    try k.build("//web:dist", "_npm_build", &.{"//web:modules"}, &.{});
    try t.expectEqual(runs + 1, k.builds.runs);
    const req = k.builds.last.?;
    try t.expectEqual(1, req.outputs.len);
    const out = req.outputs[0].path;
    try t.expect(std.mem.endsWith(u8, out, "/dist"));
    try expectArgv(&.{
        "npm_run",
        "--node",         "node",
        "--tree",         treePath(k),
        "--package-json", "web/package.json",
        "--script",       "build",
        "--out",          "dist", out,
        "--src",          "web/package.json",
        "--src",          "web/lib/a.js",
        "--command",      "build", "0", "3", "tsc", "-p", ".",
        "--command",      "postbuild", "0", "2", "node", "copy.js",
    }, req.argv);
    try t.expect(hasInput(req, "web/package.json", .file));
    try t.expect(hasInput(req, "web/lib/a.js", .file));
    try t.expect(hasInput(req, treePath(k), .directory));
    // The target's output is the directory the command wrote.
    const built = k.node("//web:dist").outputs[0];
    try t.expectEqual(1, built.len);
    try t.expectEqualStrings(out, built[0].path);
}

test "npm_build: a script that does not write out fails the build at out, and the target has no result" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const k = try kitWith(arena.allocator(), &.{});
    k.builds.behave = writesNothing;
    const results = k.m.count("ns/shared/tr/");
    const o = try k.job("//web:dist", "//cfg:linux");
    try t.expect(o == .refused);
    try kit.expectContains(o.refused.message, ": action `npm_build build`: OutputMissing `");
    try t.expect(std.mem.endsWith(u8, o.refused.message, "/dist`"));
    try t.expectEqual(results, k.m.count("ns/shared/tr/"));
}

test "npm_build: a command that exits other than 0 fails the build, its status and logs kept, and the target has no result" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const k = try kitWith(arena.allocator(), &.{});
    k.builds.behave = kit.fails;
    const results = k.m.count("ns/shared/tr/");
    const o = try k.job("//web:dist", "//cfg:linux");
    try t.expect(o == .failed);
    try t.expectEqualStrings("npm_build build", o.failed.action);
    try t.expectEqual(executor.Status{ .exited = 1 }, o.failed.status);
    try t.expectEqual(results, k.m.count("ns/shared/tr/"));
}

test "npm_build: an out that is not a directory below package.json fails the load, naming it" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_][]const u8{ "", ".", "..", "../x", "/abs", "a/../b", "a//b", "dist/", "./dist" }) |out| {
        const build = try std.fmt.allocPrint(a, "load(\"@buildrules//rules/npm:defs.bzl\", \"npm_build\")\n" ++
            "npm_build(name = \"d\", script = \"build\", out = \"{s}\", modules = \"//web:modules\", srcs = [])\n", .{out});
        const k = try kitWith(a, &.{ .{ "o/RULES", build }, .{ "o/package.json", web_package_json } });
        const o = try k.job("//o:d", "//cfg:linux");
        try t.expect(o == .refused);
        try kit.expectContains(o.refused.message, try std.fmt.allocPrint(a, "npm_build: out `{s}` is not a directory below package.json", .{out}));
    }
}

// ---- npm_test --------------------------------------------------------------------------------------------------------------------------

test "npm_test: the runner runs one npm_run command, the pre script, each command of the script and the post script in order, with the srcs and the tree as inputs" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const k = try kitWith(arena.allocator(), &.{});
    try k.build("//web:test", "_npm_test", &.{"//web:modules"}, &.{});
    const rep = try k.report(kit.trusted, &.{"//web:test"});
    try t.expect(rep.ok());
    const d = try kit.doneOf(rep.results[0]);
    try t.expectEqual(tst.Status.pass, d.record.status);
    const req = k.fake.last.?;
    try expectArgv(&.{
        "npm_run",
        "--node",         "node",
        "--tree",         treePath(k),
        "--package-json", "web/package.json",
        "--script",       "test",
        "--src",          "web/package.json",
        "--src",          "web/lib/a.js",
        "--command",      "pretest", "0", "2", "node", "gen.js",
        "--command",      "test", "1", "3", "A=1", "jest", "--ci", "a b",
        "--command",      "test", "0", "2", "node", "check.js",
        "--command",      "posttest", "0", "2", "node", "report.js",
    }, req.argv);
    try t.expectEqual(0, req.outputs.len);
    try t.expect(hasInput(req, "web/package.json", .file));
    try t.expect(hasInput(req, "web/lib/a.js", .file));
    try t.expect(hasInput(req, treePath(k), .directory));
}

test "npm_test: a script that fails fails the test, and the request that ran it fails" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const k = try kitWith(arena.allocator(), &.{});
    try k.build("//web:test", "_npm_test", &.{"//web:modules"}, &.{});
    k.fake.behave = kit.fails;
    const rep = try k.report(kit.trusted, &.{"//web:test"});
    try t.expect(!rep.ok());
    const d = try kit.doneOf(rep.results[0]);
    try t.expectEqual(tst.Status.fail, d.record.status);
    try t.expectEqual(tst.End{ .exited = 1 }, d.record.end);
}

// ---- The load ----------------------------------------------------------------------------------------------------------------------------

test "npm_test, npm_build: a script that needs a shell, or one package.json does not have, fails the load with its message" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const cases = [_][2][]const u8{
        .{ "npm_test(name = \"t\", script = \"bad\", modules = \"//web:modules\", srcs = [])", "the script \"jest > log\" cannot be run without a shell: a redirection at byte 5" },
        .{ "npm_build(name = \"t\", script = \"bad\", out = \"dist\", modules = \"//web:modules\", srcs = [])", "the script \"jest > log\" cannot be run without a shell: a redirection at byte 5" },
        .{ "npm_test(name = \"t\", script = \"lint\", modules = \"//web:modules\", srcs = [])", "package.json has no script \"lint\"" },
    };
    for (cases) |c| {
        const build = try std.mem.concat(a, u8, &.{ "load(\"@buildrules//rules/npm:defs.bzl\", \"npm_build\", \"npm_test\")\n", c[0], "\n" });
        const k = try kitWith(a, &.{ .{ "b/RULES", build }, .{ "b/package.json", web_package_json } });
        const o = try k.job("//b:t", "//cfg:linux");
        try t.expect(o == .refused);
        try kit.expectContains(o.refused.message, c[1]);
    }
}
