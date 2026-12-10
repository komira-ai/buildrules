//! cli_assemble.zig: the flag grammar of `assemble` and each refusal of it, the bundle and report a clean run writes (the fixture of the
//! design's worked example 3, against its tree written by hand), a refused run that writes its report and no bundle, the runs that stop
//! with exit 2 (a docs.toml that cannot be read, a bundle, tarball or report that cannot be written), the mode of each file written, and an
//! allocation that fails on every path.
//!
//! The fixture is testdata/assemble/tierstore (tools/docs/skillbundle/BUCK copies testdata/assemble to `assemble/` of BUILDRULES_TEST_WORK,
//! the directory the build rule hands a test; skillbundle itself reads no environment variable). It is only read: every run writes its
//! bundle and report into a directory of its own (t.tmpDir), named by an absolute path; a run whose --docs name is not UTF-8, in one outside
//! the checkout (outside_scratch.tmpDir, tools/testkit/README.md).

const std = @import("std");
const cli = @import("cli.zig");
const cli_assemble = @import("cli_assemble.zig");
const assemble = @import("assemble.zig");
const outside_scratch = @import("outside_scratch");
const t = std.testing;
const Allocator = std.mem.Allocator;

const usage_text = "usage: skillbundle assemble --docs FILE --out DIR --report FILE [--page FILE...] [--example-root DIR...] [--cli FILE] [--api DIR]\n" ++
    "       skillbundle validate DIR --tarball FILE --tarball-again FILE --report FILE\n";

const prog: []const []const u8 = &.{"skillbundle"};

/// The flags of a run on the fixture, after `--out` and `--report`.
const fixture_flags: []const []const u8 = &.{
    "--page", "docs/index.md", "docs/configure.md", "--page=docs/configuration.md",
    "--example-root", "examples", "--cli", "build/cli.md",
};

/// A repository whose skill includes `cli` while `[api]` has no `cli`: `include` is on line 15.
const refused_toml =
    \\schema = 1
    \\name = "demo"
    \\summary = "A demo tool."
    \\license = "Apache-2.0"
    \\lang = "en"
    \\home = "docs/index.md"
    \\
    \\[pages]
    \\roots = ["docs"]
    \\
    \\[skill]
    \\name = "demo"
    \\use_when = "Running the demo."
    \\text = "docs/skill.md"
    \\include = ["cli"]
    \\
;

const refused_line = "docs.toml:15:skill-include-bad: `skill.include` names `cli`, and `[api]` has no `cli`: there is no command reference to include\n";
const refused_report = "{\"refusals\":[{\"file\":\"docs.toml\",\"line\":15,\"code\":\"skill-include-bad\",\"message\":\"`skill.include` names `cli`, and `[api]` " ++
    "has no `cli`: there is no command reference to include\"}]}\n";

/// `skillbundle <args>` in `dir`; the outcome's bytes live in `arena`.
fn run(arena: *std.heap.ArenaAllocator, dir: std.fs.Dir, args: []const []const u8) !cli.Outcome {
    const a = arena.allocator();
    return cli.run(a, dir, try std.mem.concat(a, []const u8, &.{ prog, args }));
}

fn absent(dir: std.fs.Dir, path: []const u8) !void {
    try t.expectError(error.FileNotFound, dir.access(path, .{}));
}

/// `args` refused with exit 2, the reason `why` and the usage after it, and nothing written.
fn refused(args: []const []const u8, why: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const got = try run(&arena, tmp.dir, args);
    try t.expectEqual(@as(u8, 2), got.code);
    try t.expectEqualStrings(try std.mem.concat(arena.allocator(), u8, &.{ "skillbundle: ", why, "\n", usage_text }), got.stdout);
    try absent(tmp.dir, "r.json");
    try absent(tmp.dir, "out");
}

/// The fixture directory, opened to be walked.
fn fixture(a: Allocator) !std.fs.Dir {
    const work = try std.process.getEnvVarOwned(a, "BUILDRULES_TEST_WORK");
    return std.fs.cwd().openDir(try std.fs.path.join(a, &.{ work, "assemble", "tierstore" }), .{ .iterate = true });
}

/// The flags of a run on the fixture that writes into `out` and `report`.
fn fixtureArgs(a: Allocator, out: []const u8, report: []const u8) ![]const []const u8 {
    const head = [_][]const u8{ "assemble", "--docs", "docs.toml", "--out", out, "--report", report };
    return std.mem.concat(a, []const u8, &.{ &head, fixture_flags });
}

fn lessThan(_: void, x: []const u8, y: []const u8) bool {
    return std.mem.lessThan(u8, x, y);
}

/// The files under `dir`, by path, sorted.
fn files(a: Allocator, dir: std.fs.Dir) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    var walker = try dir.walk(a);
    defer walker.deinit();
    while (try walker.next()) |e| {
        if (e.kind != .directory) try out.append(a, try a.dupe(u8, e.path));
    }
    std.mem.sort([]const u8, out.items, {}, lessThan);
    return out.items;
}

/// The tree under `got` holds the files of `want`, each with its bytes, and no other.
fn expectTree(a: Allocator, want: std.fs.Dir, got: std.fs.Dir) !void {
    const w = try files(a, want);
    const g = try files(a, got);
    try t.expectEqual(w.len, g.len);
    for (w, g) |x, y| {
        try t.expectEqualStrings(x, y);
        try t.expectEqualStrings(try want.readFileAlloc(a, x, 1 << 20), try got.readFileAlloc(a, y, 1 << 20));
    }
}

/// A repository in `dir` whose run is refused with `refused_line`.
fn refusedRepo(dir: std.fs.Dir) !void {
    try dir.makePath("docs");
    try dir.writeFile(.{ .sub_path = "docs.toml", .data = refused_toml });
    try dir.writeFile(.{ .sub_path = "docs/skill.md", .data = "# Demo\n\nRun it.\n" });
}

test "assemble: the flag grammar and each refusal of it" {
    try refused(&.{"assemble"}, "--docs is required");
    try refused(&.{ "assemble", "--docs", "d.toml" }, "--out is required");
    try refused(&.{ "assemble", "--docs", "d.toml", "--out", "o" }, "--report is required");
    try refused(&.{ "assemble", "docs.toml" }, "unknown flag docs.toml");
    try refused(&.{ "assemble", "--docs" }, "--docs needs a value");
    try refused(&.{ "assemble", "--page" }, "--page needs a value");
    try refused(&.{ "assemble", "--bogus", "x" }, "unknown flag --bogus");
    try refused(&.{ "assemble", "--bogus=x" }, "unknown flag --bogus");
    try refused(&.{ "assemble", "--docs=", "--out", "o", "--report", "r.json" }, "--docs takes one value, not empty");
    try refused(&.{ "assemble", "--docs", "a", "b", "--out", "o", "--report", "r.json" }, "--docs takes one value, not empty");
    try refused(&.{ "assemble", "--docs", "a", "--docs", "b" }, "--docs given twice");
    try refused(&.{ "assemble", "--cli", "a", "--cli=b" }, "--cli given twice");
    try refused(&.{ "assemble", "--docs", "/d.toml" }, "--docs /d.toml is not a relative path of the tree");
    try refused(&.{ "assemble", "--cli", "../cli.md" }, "--cli ../cli.md is not a relative path of the tree");
    try refused(&.{ "assemble", "--api", "a//b" }, "--api a//b is not a relative path of the tree");
    try refused(&.{ "assemble", "--page", "a.md", "/b.md" }, "--page /b.md is not a relative path of the tree");
    try refused(&.{ "assemble", "--example-root=./x" }, "--example-root ./x is not a relative path of the tree");
    const base = [_][]const u8{ "assemble", "--docs", "d.toml", "--out", "o", "--report", "r.json" };
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try refused(try std.mem.concat(a, []const u8, &.{ &base, &.{ "--page", "b.md", "a.md", "--page=b.md" } }), "--page b.md given twice");
    try refused(try std.mem.concat(a, []const u8, &.{ &base, &.{ "--example-root", "x", "--example-root", "x" } }), "--example-root x given twice");
}

test "assemble: parse keeps each value, sorts the lists, takes --out and --report as any path and leaves --cli and --api out when not given" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const got = switch (try cli_assemble.parse(a, &.{ "skillbundle", "assemble", "--report=/abs/r.json", "--out", "/abs/out", "--docs", "docs.toml", "--page", "z.md", "a.md", "--example-root", "y", "x" })) {
        .args => |x| x,
        .refused => return error.Refused,
    };
    try t.expectEqualStrings("docs.toml", got.docs);
    try t.expectEqualStrings("/abs/out", got.out);
    try t.expectEqualStrings("/abs/r.json", got.report);
    try t.expectEqual(@as(usize, 2), got.pages.len);
    try t.expectEqualStrings("a.md", got.pages[0]);
    try t.expectEqualStrings("z.md", got.pages[1]);
    try t.expectEqualStrings("x", got.example_roots[0]);
    try t.expectEqualStrings("y", got.example_roots[1]);
    try t.expect(got.cli == null);
    try t.expect(got.api == null);
    const both = switch (try cli_assemble.parse(a, &.{ "skillbundle", "assemble", "--docs", "d", "--out", "o", "--report", "r", "--cli", "c.md", "--api=api" })) {
        .args => |x| x,
        .refused => return error.Refused,
    };
    try t.expectEqualStrings("c.md", both.cli.?);
    try t.expectEqualStrings("api", both.api.?);
    try t.expectEqual(@as(usize, 0), both.pages.len);
}

test "assemble: a clean run on the fixture writes the tree written by hand, the tarball and the report of none, prints nothing, exit 0; validate takes what it wrote" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var fix = try fixture(a);
    defer fix.close();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const root = try tmp.dir.realpathAlloc(a, ".");
    const out = try std.fs.path.join(a, &.{ root, "out" });
    const report = try std.fs.path.join(a, &.{ root, "r.json" });
    const got = try cli.run(a, fix, try std.mem.concat(a, []const u8, &.{ prog, try fixtureArgs(a, out, report) }));
    try t.expectEqual(@as(u8, 0), got.code);
    try t.expectEqualStrings("", got.stdout);
    try t.expectEqualStrings("{\"refusals\":[]}\n", try tmp.dir.readFileAlloc(a, "r.json", 1 << 16));
    var want = try fix.openDir("expect/tierstore", .{ .iterate = true });
    defer want.close();
    var tree = try tmp.dir.openDir("out/tierstore", .{ .iterate = true });
    defer tree.close();
    try expectTree(a, want, tree);
    const tgz = try tmp.dir.readFileAlloc(a, "out/tierstore.tar.gz", 1 << 20);
    try t.expect(std.mem.startsWith(u8, tgz, &.{ 0x1f, 0x8b }));
    // The fixture's own tree is only read: nothing is written beside it.
    try absent(fix, "tierstore");
    try absent(fix, "r.json");
    // A second build, and `skillbundle validate` on the two: the bundle passes every rule it holds a bundle to.
    const again = try cli.run(a, fix, try std.mem.concat(a, []const u8, &.{ prog, try fixtureArgs(a, try std.fs.path.join(a, &.{ root, "again" }), report) }));
    try t.expectEqual(@as(u8, 0), again.code);
    const checked = try cli.run(a, tmp.dir, &.{ "skillbundle", "validate", "out/tierstore", "--tarball", "out/tierstore.tar.gz", "--tarball-again", "again/tierstore.tar.gz", "--report", "v.json" });
    try t.expectEqualStrings("", checked.stdout);
    try t.expectEqual(@as(u8, 0), checked.code);
    try t.expectEqualStrings("{\"refusals\":[]}\n", try tmp.dir.readFileAlloc(a, "v.json", 1 << 16));
}

test "assemble: a refused run prints its refusals, writes the report and no bundle, exit 1" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try refusedRepo(tmp.dir);
    const got = try run(&arena, tmp.dir, &.{ "assemble", "--docs", "docs.toml", "--out", "out", "--report", "r.json" });
    try t.expectEqual(@as(u8, 1), got.code);
    try t.expectEqualStrings(refused_line, got.stdout);
    try t.expectEqualStrings(refused_report, try tmp.dir.readFileAlloc(a, "r.json", 1 << 16));
    try absent(tmp.dir, "out");
}

test "assemble: a refusal the report cannot hold (a --docs name that is not UTF-8) is exit 2 and no report" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    // Outside the checkout: the name is not UTF-8 (tools/testkit/README.md).
    var tmp = try outside_scratch.tmpDir();
    defer tmp.cleanup();
    try refusedRepo(tmp.dir);
    try tmp.dir.rename("docs.toml", "d\xff.toml");
    const got = try run(&arena, tmp.dir, &.{ "assemble", "--docs", "d\xff.toml", "--out", "out", "--report", "r.json" });
    try t.expectEqual(@as(u8, 2), got.code);
    try t.expectEqualStrings("skillbundle: the report cannot be written: InvalidUtf8\n", got.stdout);
    try absent(tmp.dir, "r.json");
    try absent(tmp.dir, "out");
}

test "assemble: a run that stops writes nothing, exit 2" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const got = try run(&arena, tmp.dir, &.{ "assemble", "--docs", "docs.toml", "--out", "out", "--report", "r.json" });
    try t.expectEqual(@as(u8, 2), got.code);
    try t.expectEqualStrings("skillbundle: cannot read --docs docs.toml: FileNotFound\n", got.stdout);
    try absent(tmp.dir, "r.json");
    try absent(tmp.dir, "out");
}

test "assemble: a report that cannot be written is exit 2" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try refusedRepo(tmp.dir);
    try tmp.dir.writeFile(.{ .sub_path = "blocked", .data = "" });
    const got = try run(&arena, tmp.dir, &.{ "assemble", "--docs", "docs.toml", "--out", "out", "--report", "blocked/r.json" });
    try t.expectEqual(@as(u8, 2), got.code);
    try t.expect(std.mem.startsWith(u8, got.stdout, "skillbundle: cannot write blocked/r.json: "));
}

test "assemble: a bundle that cannot be written is exit 2 and no report: a directory that cannot be made, a file that cannot be written" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var fix = try fixture(a);
    defer fix.close();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const root = try tmp.dir.realpathAlloc(a, ".");
    const report = try std.fs.path.join(a, &.{ root, "r.json" });
    // --out is a regular file: the tree's directory cannot be made under it.
    try tmp.dir.writeFile(.{ .sub_path = "blocked", .data = "" });
    const blocked = try std.fs.path.join(a, &.{ root, "blocked" });
    const made = try cli.run(a, fix, try std.mem.concat(a, []const u8, &.{ prog, try fixtureArgs(a, blocked, report) }));
    try t.expectEqual(@as(u8, 2), made.code);
    try t.expect(std.mem.startsWith(u8, made.stdout, try std.mem.concat(a, u8, &.{ "skillbundle: cannot make ", blocked, "/tierstore: " })));
    try absent(tmp.dir, "r.json");
    // SKILL.md is a directory already: the file cannot be written.
    try tmp.dir.makePath("out/tierstore/SKILL.md");
    const out = try std.fs.path.join(a, &.{ root, "out" });
    const written = try cli.run(a, fix, try std.mem.concat(a, []const u8, &.{ prog, try fixtureArgs(a, out, report) }));
    try t.expectEqual(@as(u8, 2), written.code);
    try t.expect(std.mem.startsWith(u8, written.stdout, try std.mem.concat(a, u8, &.{ "skillbundle: cannot write ", out, "/tierstore/SKILL.md: " })));
    try absent(tmp.dir, "r.json");
}

test "writeBundle: a path the tarball cannot hold is exit 2 and nothing written; a program is written 0755 and any other file 0644" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const long = [_]assemble.File{.{ .path = "a" ** 120, .data = "x" }};
    const failed = (try cli_assemble.writeBundle(a, tmp.dir, "out", .{ .name = "demo", .files = &long })).?;
    try t.expectEqual(@as(u8, 2), failed.code);
    try t.expectEqualStrings("skillbundle: cannot make the tarball of demo: PathTooLong\n", failed.stdout);
    try absent(tmp.dir, "out");
    const two = [_]assemble.File{
        .{ .path = "SKILL.md", .data = "# Demo\n" },
        .{ .path = "examples/run", .data = "run\n", .exec = true },
    };
    try t.expect((try cli_assemble.writeBundle(a, tmp.dir, "out", .{ .name = "demo", .files = &two })) == null);
    const program = try tmp.dir.statFile("out/demo/examples/run");
    try t.expect((program.mode & 0o100) != 0);
    const page = try tmp.dir.statFile("out/demo/SKILL.md");
    try t.expect((page.mode & 0o111) == 0);
    try t.expectEqualStrings("# Demo\n", try tmp.dir.readFileAlloc(a, "out/demo/SKILL.md", 1 << 16));
    const tgz = try tmp.dir.statFile("out/demo.tar.gz");
    try t.expect((tgz.mode & 0o111) == 0);
}

/// The coverage runner's step between runs (rules/coverage/tools/zig_cov_runner.zig, `saturateCounters`): a block that runs once in
/// each of the many runs of a sweep must not count round to zero. Nothing under zig's own test runner.
fn betweenRuns() void {
    const root = @import("root");
    if (@hasDecl(root, "saturateCounters")) root.saturateCounters();
}

/// Runs `args` in `dir` with the n-th allocation failing, for every n until the run succeeds with `code`: each failure is returned as
/// `error.OutOfMemory`, never a crash or a different outcome.
fn everyAllocationFails(dir: std.fs.Dir, args: []const []const u8, code: u8) !void {
    var n: usize = 0;
    while (true) : (n += 1) {
        defer betweenRuns();
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        const argv = try std.mem.concat(arena.allocator(), []const u8, &.{ prog, args });
        var failing = std.testing.FailingAllocator.init(arena.allocator(), .{ .fail_index = n });
        if (cli.run(failing.allocator(), dir, argv)) |got| {
            try t.expectEqual(code, got.code);
            return;
        } else |e| {
            try t.expectEqual(error.OutOfMemory, e);
        }
    }
}

test "every allocation that fails is returned as OutOfMemory, on every path" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try everyAllocationFails(tmp.dir, &.{}, 2);
    try everyAllocationFails(tmp.dir, &.{"validate"}, 2);
    try everyAllocationFails(tmp.dir, &.{"assemble"}, 2);
    try everyAllocationFails(tmp.dir, &.{ "assemble", "x" }, 2);
    try everyAllocationFails(tmp.dir, &.{ "assemble", "--docs" }, 2);
    try everyAllocationFails(tmp.dir, &.{ "assemble", "--docs=/d" }, 2);
    try everyAllocationFails(tmp.dir, &.{ "assemble", "--docs", "a", "b" }, 2);
    try everyAllocationFails(tmp.dir, &.{ "assemble", "--docs", "a", "--docs", "b" }, 2);
    try everyAllocationFails(tmp.dir, &.{ "assemble", "--page", "/a" }, 2);
    try everyAllocationFails(tmp.dir, &.{ "assemble", "--other", "a" }, 2);
    try everyAllocationFails(tmp.dir, &.{ "assemble", "--docs", "d", "--out", "o", "--report", "r", "--page", "a", "a" }, 2);
    try everyAllocationFails(tmp.dir, &.{ "assemble", "--docs", "docs.toml", "--out", "out", "--report", "r.json" }, 2);
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var repo = t.tmpDir(.{});
    defer repo.cleanup();
    try refusedRepo(repo.dir);
    try everyAllocationFails(repo.dir, &.{ "assemble", "--docs", "docs.toml", "--out", "out", "--report", "r.json" }, 1);
    try repo.dir.writeFile(.{ .sub_path = "blocked", .data = "" });
    try everyAllocationFails(repo.dir, &.{ "assemble", "--docs", "docs.toml", "--out", "out", "--report", "blocked/r.json" }, 2);
    var fix = try fixture(a);
    defer fix.close();
    const root = try tmp.dir.realpathAlloc(a, ".");
    const out = try std.fs.path.join(a, &.{ root, "out" });
    const report = try std.fs.path.join(a, &.{ root, "r.json" });
    try everyAllocationFails(fix, try fixtureArgs(a, out, report), 0);
    try tmp.dir.writeFile(.{ .sub_path = "blocked", .data = "" });
    try everyAllocationFails(fix, try fixtureArgs(a, try std.fs.path.join(a, &.{ root, "blocked" }), report), 2);
    // A file of the bundle that cannot be written: SKILL.md is a directory already.
    try tmp.dir.makePath("unwritable/tierstore/SKILL.md");
    try everyAllocationFails(fix, try fixtureArgs(a, try std.fs.path.join(a, &.{ root, "unwritable" }), report), 2);
    // A refusal the report cannot hold: a --docs name that is not UTF-8.
    var odd = try outside_scratch.tmpDir();
    defer odd.cleanup();
    try refusedRepo(odd.dir);
    try odd.dir.rename("docs.toml", "d\xff.toml");
    try everyAllocationFails(odd.dir, &.{ "assemble", "--docs", "d\xff.toml", "--out", "out", "--report", "r.json" }, 2);
    var big = t.tmpDir(.{});
    defer big.cleanup();
    const long = [_]assemble.File{.{ .path = "a" ** 120, .data = "x" }};
    var n: usize = 0;
    while (true) : (n += 1) {
        var round = std.heap.ArenaAllocator.init(t.allocator);
        defer round.deinit();
        var failing = std.testing.FailingAllocator.init(round.allocator(), .{ .fail_index = n });
        if (cli_assemble.writeBundle(failing.allocator(), big.dir, "out", .{ .name = "demo", .files = &long })) |got| {
            try t.expectEqual(@as(u8, 2), got.?.code);
            break;
        } else |e| {
            try t.expectEqual(error.OutOfMemory, e);
        }
    }
}
