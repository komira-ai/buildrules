//! assemble.zig: the bundle of the design's worked example 3 against the tree written by hand, the tarball's bytes over two builds and
//! read back, each kind of link rewritten, each refusal code, each run that stops, `include` of pages, of the command reference and of API
//! pages, the front matter's values, every allocation failing, and `skillbundle validate` (validate.zig) taking each bundle assembled,
//! written and built twice, with no refusal.
//!
//! The golden fixture is testdata/assemble/tierstore (tools/docs/skillbundle/BUCK copies the directory to `assemble/` of
//! BUILDRULES_TEST_WORK, the directory the build rule hands a test; skillbundle itself reads no environment variable): a repository, and
//! `expect/tierstore/`, the bundle it must give, written by hand. Every other case is a small repository the test writes into a directory
//! of its own (`std.testing.tmpDir`; outside the checkout when a file name is not UTF-8, `repoOutside`), from a docs.toml whose lines are
//! numbered below (`head`).

const std = @import("std");
const lib = @import("docblocks_lib");
const assemble = @import("assemble.zig");
const cli_assemble = @import("cli_assemble.zig");
const tarball = @import("tarball.zig");
const validate = @import("validate.zig");
const outside_scratch = @import("outside_scratch");
const report = lib.report;
const t = std.testing;
const Allocator = std.mem.Allocator;

fn lessThan(_: void, x: []const u8, y: []const u8) bool {
    return std.mem.lessThan(u8, x, y);
}

/// The golden fixture's directory.
fn fixture(a: Allocator) !std.fs.Dir {
    const w = try std.process.getEnvVarOwned(a, "BUILDRULES_TEST_WORK");
    return std.fs.cwd().openDir(try std.fs.path.join(a, &.{ w, "assemble", "tierstore" }), .{ .iterate = true });
}

/// The input of the golden fixture.
const golden: assemble.Input = .{
    .docs = "docs.toml",
    .pages = &.{ "docs/configuration.md", "docs/configure.md", "docs/index.md" },
    .example_roots = &.{"examples"},
    .cli = "build/cli.md",
};

/// The docs.toml of a small repository, up to and with its `[skill]` table; a test adds the lines of its skill from line 22 on, then any
/// table of its own. Line 18 is `[skill]`.
const head =
    \\schema = 1
    \\name = "demo"
    \\summary = "A demo tool that shows one thing."
    \\license = "Apache-2.0"
    \\lang = "en"
    \\home = "docs/index.md"
    \\
    \\[pages]
    \\roots = ["docs", "skills", "more"]
    \\
    \\[[section]]
    \\name = "Start"
    \\pages = ["docs/index.md"]
    \\
    \\[examples]
    \\roots = ["examples"]
    \\
    \\[skill]
    \\name = "demo"
    \\use_when = "Running the demo from a script."
    \\text = "skills/demo/skill.md"
    \\
;

const text_path = "skills/demo/skill.md";

/// A file of a small repository: its path and bytes.
const F = struct { []const u8, []const u8 };

fn put(dir: std.fs.Dir, path: []const u8, data: []const u8) !void {
    if (std.fs.path.dirnamePosix(path)) |parent| try dir.makePath(parent);
    try dir.writeFile(.{ .sub_path = path, .data = data });
}

/// A directory holding `files`, and `docs.toml` of `head` and `tail`.
fn repo(a: Allocator, tail: []const u8, files: []const F) !t.TmpDir {
    return fill(t.tmpDir(.{ .iterate = true }), a, tail, files);
}

/// As `repo`, outside the checkout (tools/testkit/README.md): for `files` with a name that is not UTF-8.
fn repoOutside(a: Allocator, tail: []const u8, files: []const F) !t.TmpDir {
    return fill(try outside_scratch.tmpDir(), a, tail, files);
}

fn fill(dir: t.TmpDir, a: Allocator, tail: []const u8, files: []const F) !t.TmpDir {
    var tmp = dir;
    errdefer tmp.cleanup();
    try put(tmp.dir, "docs.toml", try std.mem.concat(a, u8, &.{ head, tail }));
    for (files) |f| try put(tmp.dir, f[0], f[1]);
    return tmp;
}

/// The input of a small repository: its pages and its example root.
fn small(pages: []const []const u8) assemble.Input {
    return .{ .docs = "docs.toml", .pages = pages, .example_roots = &.{"examples"} };
}

fn bundleOf(r: assemble.Result) !assemble.Bundle {
    switch (r) {
        .bundle => |b| return b,
        .refused => |x| {
            for (x) |f| std.debug.print("{s}:{d}:{s}: {s}\n", .{ f.file, f.line, f.code, f.message });
            return error.Refused;
        },
        .failed => |why| {
            std.debug.print("failed: {s}\n", .{why});
            return error.Failed;
        },
    }
}

/// The refusals of `r` as the report prints them, sorted.
fn refusalsOf(a: Allocator, r: assemble.Result) ![]const u8 {
    switch (r) {
        .refused => |x| {
            std.mem.sort(report.Refusal, x, {}, report.before);
            return report.lines(a, x);
        },
        .bundle => return error.NotRefused,
        .failed => |why| {
            std.debug.print("failed: {s}\n", .{why});
            return error.Failed;
        },
    }
}

fn failedOf(r: assemble.Result) ![]const u8 {
    return switch (r) {
        .failed => |why| why,
        else => error.NotFailed,
    };
}

fn fileOf(b: assemble.Bundle, path: []const u8) !assemble.File {
    for (b.files) |f| {
        if (std.mem.eql(u8, f.path, path)) return f;
    }
    std.debug.print("no {s} in the bundle\n", .{path});
    return error.Missing;
}

fn pathsOf(a: Allocator, b: assemble.Bundle) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (b.files) |f| try out.print(a, "{s}\n", .{f.path});
    return out.items;
}

test "golden_bundle_for_tierstore_example" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var dir = try fixture(a);
    defer dir.close();
    const b = try bundleOf(try run(a, dir, golden));
    try t.expectEqualStrings("tierstore", b.name);
    var expect = try dir.openDir("expect/tierstore", .{ .iterate = true });
    defer expect.close();
    var want: std.ArrayList([]const u8) = .empty;
    var walker = try expect.walk(a);
    defer walker.deinit();
    while (try walker.next()) |e| {
        if (e.kind != .directory) try want.append(a, try a.dupe(u8, e.path));
    }
    std.mem.sort([]const u8, want.items, {}, lessThan);
    var listed: std.ArrayList(u8) = .empty;
    for (want.items) |p| try listed.print(a, "{s}\n", .{p});
    try t.expectEqualStrings(listed.items, try pathsOf(a, b));
    for (b.files, want.items) |f, p| try t.expectEqualStrings(try expect.readFileAlloc(a, p, 1 << 20), f.data);
}

/// The golden bundle's tarball, built from an arena of its own.
fn goldenTarball(a: Allocator) ![]u8 {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var dir = try fixture(arena.allocator());
    defer dir.close();
    const b = try bundleOf(try assemble.run(arena.allocator(), dir, golden));
    return a.dupe(u8, try assemble.tarball(arena.allocator(), b));
}

/// The coverage runner's step between runs (rules/coverage/tools/zig_cov_runner.zig, `saturateCounters`): a block that runs once in
/// each of the many runs of a sweep must not count round to zero. Nothing under zig's own test runner.
fn betweenRuns() void {
    const root = @import("root");
    if (@hasDecl(root, "saturateCounters")) root.saturateCounters();
}

/// `assemble.run` on `input` in `dir`, after a sweep of the same run with its n-th allocation failing, for n = 0, 1, ... until a run
/// allocates no more than n times: each run before returns error.OutOfMemory, never a result (a result after a failed allocation
/// swallowed it). So each test's path is also each allocation on it failing. No allocation is grown in place (`resize_fail_index` 0, as
/// kit_test.zig's `everyGrowthFails`): each growth of a list is an allocation of its own, failed in its turn.
fn run(a: Allocator, dir: std.fs.Dir, input: assemble.Input) !assemble.Result {
    var n: usize = 0;
    while (true) : (n += 1) {
        defer betweenRuns();
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        var failing = std.testing.FailingAllocator.init(arena.allocator(), .{ .fail_index = n, .resize_fail_index = 0 });
        if (assemble.run(failing.allocator(), dir, input)) |_| {
            if (failing.has_induced_failure) {
                std.debug.print("allocation {d} failed and the run gave a result\n", .{n});
                return error.SwallowedOutOfMemory;
            }
            break;
        } else |e| {
            try t.expectEqual(error.OutOfMemory, e);
            // An OutOfMemory no failed allocation caused (a refused resize taken as one) would fail every run: it fails the test.
            try t.expect(failing.has_induced_failure);
        }
    }
    return assemble.run(a, dir, input);
}

/// The entries of the tarball `gz`, as validate's reader (tarball.zig) reads them.
fn entriesOf(a: Allocator, gz: []const u8) ![]const tarball.Entry {
    const tar = switch (try tarball.gunzip(a, gz)) {
        .tar => |x| x,
        .bad => |why| {
            std.debug.print("gunzip: {s}\n", .{why});
            return error.NotGzip;
        },
    };
    return switch (try tarball.parse(a, tar)) {
        .entries => |e| e,
        .bad => |why| {
            std.debug.print("parse: {s}\n", .{why});
            return error.NotTar;
        },
    };
}

/// `skillbundle validate` on the bundle of `input` in `dir`: the bundle assembled and written twice (cli_assemble.writeBundle), then the
/// first tree and tarball held to every rule and the second tarball to the first. The refusals as the report prints them, sorted; empty
/// when there are none.
fn validated(a: Allocator, dir: std.fs.Dir, input: assemble.Input) ![]const u8 {
    var out = t.tmpDir(.{ .iterate = true });
    defer out.cleanup();
    var name: []const u8 = "";
    for ([_][]const u8{ "one", "two" }) |build| {
        const b = try bundleOf(try assemble.run(a, dir, input));
        name = b.name;
        if (try cli_assemble.writeBundle(a, out.dir, build, b)) |failed| {
            std.debug.print("{s}", .{failed.stdout});
            return error.NotWritten;
        }
    }
    const checked = try validate.run(a, out.dir, .{
        .dir = try std.mem.concat(a, u8, &.{ "one/", name }),
        .tarball = try std.mem.concat(a, u8, &.{ "one/", name, ".tar.gz" }),
        .again = try std.mem.concat(a, u8, &.{ "two/", name, ".tar.gz" }),
    });
    const refusals = switch (checked) {
        .checked => |r| r,
        .unreadable => |why| {
            std.debug.print("unreadable: {s}\n", .{why});
            return error.Unreadable;
        },
    };
    std.mem.sort(report.Refusal, refusals, {}, report.before);
    return report.lines(a, refusals);
}

test "tarball_equal_bytes_two_builds" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const one = try goldenTarball(a);
    const two = try goldenTarball(a);
    try t.expectEqualSlices(u8, one, two);
    // The tarball unpacks to the tree: a directory entry for the bundle and each directory in it, a file entry for each file, in path
    // order, every one owned by 0 with no user or group name and time 0.
    var dir = try fixture(a);
    defer dir.close();
    const b = try bundleOf(try run(a, dir, golden));
    const entries = try entriesOf(a, one);
    var got: std.ArrayList(u8) = .empty;
    for (entries) |e| {
        try got.print(a, "{s} {s} {o}\n", .{ e.name, @tagName(e.kind), e.mode });
        try t.expectEqual(@as(u64, 0), e.uid);
        try t.expectEqual(@as(u64, 0), e.gid);
        try t.expectEqual(@as(u64, 0), e.mtime);
        try t.expectEqualStrings("", e.uname);
        try t.expectEqualStrings("", e.gname);
        if (e.kind == .file) try t.expectEqualStrings((try fileOf(b, e.name["tierstore/".len..])).data, e.bytes);
    }
    try t.expectEqualStrings(
        \\tierstore dir 755
        \\tierstore/SKILL.md file 644
        \\tierstore/examples dir 755
        \\tierstore/examples/expected.txt file 644
        \\tierstore/examples/tierstore.toml file 644
        \\tierstore/references dir 755
        \\tierstore/references/cli.md file 644
        \\tierstore/references/configuration.md file 644
        \\tierstore/references/configure.md file 644
        \\
    , got.items);
}

test "assembled_bundles_pass_validate: the golden bundle, written and built twice, gives validate no refusal" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var dir = try fixture(a);
    defer dir.close();
    try t.expectEqualStrings("", try validated(a, dir, golden));
}

test "links_rewritten_both_kinds" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = try repo(a, "", &.{
        .{ text_path,
            \\# Demo
            \\
            \\See [the file](../../examples/one/demo.toml#L2) and [the page](../../docs/guide.md#start-here).
            \\An image ![shape](<../../examples/one/my shape.svg>) and a [reference][r].
            \\[Back](skill.md) [again](skill.md#demo) [top](#demo) [site](https://example.org/x) <https://example.org/y>
            \\The file again: [demo](../../examples/one/demo.toml).
            \\
            \\[r]: ../../docs/guide.md?plain=1 "Guide"
            \\
        },
        .{ "examples/one/demo.toml", "a = 1\nb = 2\n" },
        .{ "examples/one/my shape.svg", "<svg/>\n" },
        .{ "docs/guide.md", "# Guide\n\nHow to use [the demo](index.md). More text.\n\n## Start here\n" },
    });
    defer tmp.cleanup();
    const b = try bundleOf(try run(a, tmp.dir, small(&.{ "docs/guide.md", "docs/index.md" })));
    try t.expectEqualStrings("SKILL.md\nexamples/demo.toml\nexamples/my shape.svg\nreferences/guide.md\n", try pathsOf(a, b));
    try t.expectEqualStrings(
        \\---
        \\name: demo
        \\description: Running the demo from a script.
        \\license: Apache-2.0
        \\---
        \\
        \\# Demo
        \\
        \\See [the file](examples/demo.toml#L2) and [the page](references/guide.md#start-here).
        \\An image ![shape](<examples/my%20shape.svg>) and a [reference][r].
        \\[Back](#) [again](#demo) [top](#demo) [site](https://example.org/x) <https://example.org/y>
        \\The file again: [demo](examples/demo.toml).
        \\
        \\[r]: references/guide.md "Guide"
        \\
        \\## Reference
        \\
        \\- [Guide](references/guide.md): How to use the demo.
        \\
    , (try fileOf(b, "SKILL.md")).data);
    try t.expectEqualStrings("a = 1\nb = 2\n", (try fileOf(b, "examples/demo.toml")).data);
    try t.expectEqualStrings("# Guide\n\nHow to use [the demo](index.md). More text.\n\n## Start here\n", (try fileOf(b, "references/guide.md")).data);
    // Each link rewritten is one validate takes: `examples/<file>`, `references/<file>`, or an anchor; and the link in the first sentence
    // of the guide, relative to the guide, is its text alone in `## Reference`.
    try t.expectEqualStrings("", try validated(a, tmp.dir, small(&.{ "docs/guide.md", "docs/index.md" })));
}

test "a text page of CRLF lines keeps them, its reference definition rewritten, and validate takes the bundle" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = try repo(a, "", &.{
        .{ text_path, "# Demo\r\n\r\nRead the [guide][g].\r\n\r\n[g]: ../../docs/guide.md\r\n" },
        .{ "docs/guide.md", "# Guide\n\nHow to use the demo.\n" },
    });
    defer tmp.cleanup();
    const b = try bundleOf(try run(a, tmp.dir, small(&.{"docs/guide.md"})));
    try t.expect(std.mem.indexOf(u8, (try fileOf(b, "SKILL.md")).data, "# Demo\r\n\r\nRead the [guide][g].\r\n\r\n[g]: references/guide.md\r\n") != null);
    try t.expectEqualStrings("", try validated(a, tmp.dir, small(&.{"docs/guide.md"})));
}

test "include_cli_without_api_cli_fails" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = try repo(a, "include = [\"cli\"]\n", &.{.{ text_path, "# Demo\n" }});
    defer tmp.cleanup();
    try t.expectEqualStrings("docs.toml:22:skill-include-bad: `skill.include` names `cli`, and `[api]` has no `cli`: there is no command reference to include\n", try refusalsOf(a, try run(a, tmp.dir, small(&.{}))));
    // An `[api]` with protos and no cli is no better.
    var tmp2 = try repo(a, "include = [\"cli\"]\n\n[api]\nprotos = [\"proto/demo.proto\"]\n", &.{.{ text_path, "# Demo\n" }});
    defer tmp2.cleanup();
    try t.expectEqualStrings("docs.toml:22:skill-include-bad: `skill.include` names `cli`, and `[api]` has no `cli`: there is no command reference to include\n", try refusalsOf(a, try run(a, tmp2.dir, small(&.{}))));
}

test "include of api with no protos, and of what is neither a word nor a page given, fails" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = try repo(a, "include = [\"api\", \"docs/nope.md\"]\n", &.{.{ text_path, "# Demo\n" }});
    defer tmp.cleanup();
    try t.expectEqualStrings("docs.toml:22:skill-include-bad: `skill.include` names `api`, and `[api]` has no `protos`: there are no API pages to include\n" ++
        "docs.toml:22:skill-include-bad: `skill.include` names `docs/nope.md`, which is not `cli`, `api` or a page given\n", try refusalsOf(a, try run(a, tmp.dir, small(&.{}))));
    var tmp2 = try repo(a, "include = [\"api\"]\n\n[api]\ncli = \"demo\"\n", &.{.{ text_path, "# Demo\n" }});
    defer tmp2.cleanup();
    try t.expectEqualStrings("docs.toml:22:skill-include-bad: `skill.include` names `api`, and `[api]` has no `protos`: there are no API pages to include\n", try refusalsOf(a, try run(a, tmp2.dir, small(&.{}))));
}

test "link_outside_roots_fails" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = try repo(a, "", &.{
        .{ text_path, "# Demo\n\n[licence](../../LICENSE)\n[abs](/docs/index.md)\n[up](../../../up.md)\n" },
        .{ "LICENSE", "terms\n" },
    });
    defer tmp.cleanup();
    try t.expectEqualStrings(text_path ++ ":3:skill-link-outside: the link `../../LICENSE` names `LICENSE`, which is under neither a page root nor an example root, so the " ++
        "bundle cannot carry it\n" ++
        text_path ++ ":4:skill-link-outside: the link `/docs/index.md` is absolute; a link of the skill is relative to its text page\n" ++
        text_path ++ ":5:skill-link-outside: the link `../../../up.md` climbs above the repository\n", try refusalsOf(a, try run(a, tmp.dir, small(&.{"docs/index.md"}))));
}

test "two_examples_same_basename_fails" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = try repo(a, "", &.{
        .{ text_path, "# Demo\n\n[one](../../examples/one/demo.toml) [two](../../examples/two/demo.toml)\n" },
        .{ "examples/one/demo.toml", "a = 1\n" },
        .{ "examples/two/demo.toml", "a = 2\n" },
    });
    defer tmp.cleanup();
    try t.expectEqualStrings(text_path ++ ":3:skill-example-twice: `examples/one/demo.toml` and `examples/two/demo.toml` would both be `examples/demo.toml` in the bundle\n", try refusalsOf(a, try run(a, tmp.dir, small(&.{}))));
}

test "a link to no file of the example root, to a directory there or the root itself, or to no page given is link-dead" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = try repo(a, "", &.{
        .{ text_path, "# Demo\n\n[gone](../../examples/gone.toml)\n[dir](../../examples/one)\n[page](../../docs/other.md)\n[pic](../../docs/pic.png)\n[md](../../notes.md)\n" ++
            "[root](../../examples)\n" },
        .{ "examples/one/demo.toml", "a = 1\n" },
        .{ "docs/other.md", "# Other\n" },
        .{ "docs/pic.png", "png\n" },
    });
    defer tmp.cleanup();
    try t.expectEqualStrings(text_path ++ ":3:link-dead: the link `../../examples/gone.toml` names `examples/gone.toml`, which is not a file of the example root\n" ++
        text_path ++ ":4:link-dead: the link `../../examples/one` names the directory `examples/one`; a skill copies files, so link each file it needs\n" ++
        text_path ++ ":5:link-dead: the link `../../docs/other.md` names `docs/other.md`, which is not a page\n" ++
        text_path ++ ":6:link-dead: the link `../../docs/pic.png` names `docs/pic.png`, which is not a page\n" ++
        text_path ++ ":7:link-dead: the link `../../notes.md` names `notes.md`, which is not a page\n" ++
        text_path ++ ":8:link-dead: the link `../../examples` names the directory `examples`; a skill copies files, so link each file it needs\n", try refusalsOf(a, try run(a, tmp.dir, small(&.{"docs/index.md"}))));
}

test "a link or a path that is not UTF-8 is refused with a message that is, whichever the refusal, so the report can be written" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // Line 3 is not UTF-8 once decoded, line 4 as written (a raw byte 0xFF); line 5 is under no root; line 6 is no file of the example
    // root and line 7 a directory there; line 8 links two example files of one basename.
    var tmp = try repoOutside(a, "", &.{
        .{ text_path, "# Demo\n\n[bad](../../docs/%FF.md)\n[raw](../../docs/\xff.md)\n[out](../../%FF.txt)\n[gone](../../examples/%FF.bin)\n" ++
            "[dir](../../examples/%FF)\n[one](../../examples/one/%FF.toml) [two](../../examples/two/%FF.toml)\n" },
        .{ "examples/\xff/a.toml", "a = 1\n" },
        .{ "examples/one/\xff.toml", "a = 1\n" },
        .{ "examples/two/\xff.toml", "a = 2\n" },
    });
    defer tmp.cleanup();
    const got = try refusalsOf(a, try run(a, tmp.dir, small(&.{})));
    try t.expectEqualStrings(text_path ++ ":3:link-dead: the link `../../docs/%FF.md` names `docs/\u{FFFD}.md`, which is not a page\n" ++
        text_path ++ ":4:link-dead: the link `../../docs/\u{FFFD}.md` names `docs/\u{FFFD}.md`, which is not a page\n" ++
        text_path ++ ":5:skill-link-outside: the link `../../%FF.txt` names `\u{FFFD}.txt`, which is under neither a page root nor an example root, so the " ++
        "bundle cannot carry it\n" ++
        text_path ++ ":6:link-dead: the link `../../examples/%FF.bin` names `examples/\u{FFFD}.bin`, which is not a file of the example root\n" ++
        text_path ++ ":7:link-dead: the link `../../examples/%FF` names the directory `examples/\u{FFFD}`; a skill copies files, so link each file it needs\n" ++
        text_path ++ ":8:skill-example-twice: `examples/one/\u{FFFD}.toml` and `examples/two/\u{FFFD}.toml` would both be `examples/\u{FFFD}.toml` in the bundle\n", got);
    try t.expect(std.unicode.utf8ValidateSlice(got));
}

test "two pages of one basename, and a page named cli.md beside the command reference, are skill-invalid" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = try repo(a, "include = [\"docs/cli.md\", \"cli\"]\n\n[api]\ncli = \"demo\"\n", &.{
        .{ text_path, "# Demo\n\n[a](../../docs/a.md) [b](../../more/a.md)\n" },
        .{ "docs/a.md", "# A\n" },
        .{ "more/a.md", "# Other A\n" },
        .{ "docs/cli.md", "# Not the reference\n" },
        .{ "build/cli.md", "# demo command reference\n" },
    });
    defer tmp.cleanup();
    var input = small(&.{ "docs/a.md", "docs/cli.md", "more/a.md" });
    input.cli = "build/cli.md";
    try t.expectEqualStrings("docs.toml:22:skill-invalid: `docs/cli.md` and `build/cli.md` would both be `references/cli.md` in the bundle\n" ++
        text_path ++ ":3:skill-invalid: `docs/a.md` and `more/a.md` would both be `references/a.md` in the bundle\n", try refusalsOf(a, try run(a, tmp.dir, input)));
}

test "include copies pages once, the command reference and the API pages with their index, and lists each in Reference" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = try repo(a,
        \\include = ["docs/keys.md", "docs/guide.md", "cli", "api"]
        \\compatibility = "Needs: a demo binary on PATH."
        \\
        \\[api]
        \\cli = "demo"
        \\protos = ["proto/demo.proto"]
        \\
    , &.{
        .{ text_path, "# Demo\n\nRead [the guide](../../docs/guide.md) and [the API](../../docs/guide.md#api)." },
        .{ "docs/guide.md", "# Guide\n\nHow to use the demo.\n" },
        .{ "docs/keys.md", "# Keys [all]\n\n| key | default |\n" },
        .{ "build/cli.md", "# demo command reference\n\nEach command of `demo` and the help it prints with `--help`.\n" },
        .{ "build/api/Demo.md", "# Demo\n\n`demo.v1.Demo` runs the demo.\n" },
        .{ "build/api/Demo/Run.md", "# Demo.Run\n\nRuns it once.\n" },
        .{ "build/api/notes", "no heading\n" },
    });
    defer tmp.cleanup();
    var input = small(&.{ "docs/guide.md", "docs/keys.md" });
    input.cli = "build/cli.md";
    input.api = "build/api";
    const b = try bundleOf(try run(a, tmp.dir, input));
    try t.expectEqualStrings("SKILL.md\nreferences/api/Demo.md\nreferences/api/Demo/Run.md\nreferences/api/index.md\nreferences/api/notes\n" ++
        "references/cli.md\nreferences/guide.md\nreferences/keys.md\n", try pathsOf(a, b));
    try t.expectEqualStrings(
        \\# API reference
        \\
        \\The pages of the API, one for each service and method.
        \\
        \\- [Demo](Demo.md)
        \\- [Demo.Run](Demo/Run.md)
        \\- [notes](notes)
        \\
    , (try fileOf(b, "references/api/index.md")).data);
    try t.expectEqualStrings(
        \\---
        \\name: demo
        \\description: Running the demo from a script.
        \\license: Apache-2.0
        \\compatibility: "Needs: a demo binary on PATH."
        \\---
        \\
        \\# Demo
        \\
        \\Read [the guide](references/guide.md) and [the API](references/guide.md#api).
        \\
        \\## Reference
        \\
        \\- [API reference](references/api/index.md): The pages of the API, one for each service and method.
        \\- [demo command reference](references/cli.md): Each command of `demo` and the help it prints with `--help`.
        \\- [Guide](references/guide.md): How to use the demo.
        \\- [Keys \[all\]](references/keys.md)
        \\
    , (try fileOf(b, "SKILL.md")).data);
    // validate takes it: `references/api/index.md` is the one link one level further down it allows, and the API pages are only files.
    try t.expectEqualStrings("", try validated(a, tmp.dir, input));
}

test "a page with no H1 on its first line, at the top of the repository, is listed in Reference by its file name, with no sentence" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = try repo(a, "include = [\"plain.md\"]\n", &.{
        .{ text_path, "# Demo\n" },
        .{ "plain.md", "Just text.\n" },
    });
    defer tmp.cleanup();
    const b = try bundleOf(try run(a, tmp.dir, small(&.{"plain.md"})));
    try t.expectEqualStrings("---\nname: demo\ndescription: Running the demo from a script.\nlicense: Apache-2.0\n---\n\n# Demo\n\n## Reference\n\n" ++
        "- [plain.md](references/plain.md)\n", (try fileOf(b, "SKILL.md")).data);
}

test "an empty text page gives a SKILL.md of the front matter alone" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = try repo(a, "", &.{.{ text_path, "" }});
    defer tmp.cleanup();
    const b = try bundleOf(try run(a, tmp.dir, small(&.{})));
    try t.expectEqualStrings("---\nname: demo\ndescription: Running the demo from a script.\nlicense: Apache-2.0\n---\n\n", (try fileOf(b, "SKILL.md")).data);
}

test "an API directory of three pages: each is copied and the index lists them in path order" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = try repo(a, "include = [\"api\"]\n\n[api]\nprotos = [\"proto/demo.proto\"]\n", &.{
        .{ text_path, "# Demo\n" },
        .{ "build/api/C.md", "# C\n" },
        .{ "build/api/A.md", "# A\n" },
        .{ "build/api/B.md", "# B\n" },
    });
    defer tmp.cleanup();
    var input = small(&.{});
    input.api = "build/api";
    const b = try bundleOf(try run(a, tmp.dir, input));
    try t.expectEqualStrings("SKILL.md\nreferences/api/A.md\nreferences/api/B.md\nreferences/api/C.md\nreferences/api/index.md\n", try pathsOf(a, b));
    try t.expectEqualStrings("# API reference\n\nThe pages of the API, one for each service and method.\n\n- [A](A.md)\n- [B](B.md)\n- [C](C.md)\n",
        (try fileOf(b, "references/api/index.md")).data);
}

test "the Reference list is the same after a text page of any length up to some hundreds of bytes, each allocation on the way failing in turn" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = try repo(a, "include = [\"docs/a.md\", \"docs/b.md\", \"docs/c.md\", \"docs/d.md\"]\n", &.{
        .{ "docs/a.md", "# Page A\n\nA sentence about A that runs for a while.\n" },
        .{ "docs/b.md", "# Page B\n\nA sentence about B that runs for a while.\n" },
        .{ "docs/c.md", "# Page C\n\nA sentence about C that runs for a while.\n" },
        .{ "docs/d.md", "# Page D\n\nA sentence about D that runs for a while.\n" },
    });
    defer tmp.cleanup();
    const list = "\n## Reference\n\n" ++
        "- [Page A](references/a.md): A sentence about A that runs for a while.\n" ++
        "- [Page B](references/b.md): A sentence about B that runs for a while.\n" ++
        "- [Page C](references/c.md): A sentence about C that runs for a while.\n" ++
        "- [Page D](references/d.md): A sentence about D that runs for a while.\n";
    // The body is written into a list as long as the edited page, and the Reference list grows it: as the page grows a byte at a time,
    // the growth falls on each append of an entry (its link, its sentence, its newline), and `run` fails each growth.
    for (0..200) |pad| {
        const filler = try a.alloc(u8, pad);
        @memset(filler, 'x');
        const page = try std.mem.concat(a, u8, &.{ "# Demo\n\n", filler, "\n" });
        try put(tmp.dir, text_path, page);
        const b = try bundleOf(try run(a, tmp.dir, small(&.{ "docs/a.md", "docs/b.md", "docs/c.md", "docs/d.md" })));
        const skill = (try fileOf(b, "SKILL.md")).data;
        try t.expectEqualStrings(try std.mem.concat(a, u8, &.{ page, list }), skill[std.mem.indexOf(u8, skill, "# Demo\n").?..]);
    }
}

test "an API directory that holds index.md already is skill-invalid" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = try repo(a, "include = [\"api\"]\n\n[api]\nprotos = [\"proto/demo.proto\"]\n", &.{
        .{ text_path, "# Demo\n" },
        .{ "build/api/index.md", "# Index\n" },
    });
    defer tmp.cleanup();
    var input = small(&.{});
    input.api = "build/api";
    try t.expectEqualStrings("docs.toml:22:skill-invalid: `build/api/index.md` and `the index of the API pages` would both be `references/api/index.md` in the bundle\n", try refusalsOf(a, try run(a, tmp.dir, input)));
}

test "the front matter: a repo is metadata.source, a value that would not read back is quoted, a text with no links has no Reference" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const toml =
        \\schema = 1
        \\name = "demo"
        \\summary = "A demo tool that shows one thing."
        \\repo = "https://github.com/example/demo"
        \\license = "MIT OR Apache-2.0"
        \\lang = "en"
        \\home = "docs/index.md"
        \\
        \\[pages]
        \\roots = ["docs"]
        \\
        \\[skill]
        \\name = "demo"
        \\use_when = "Use when: the \"demo\" runs # always.\tOr now."
        \\text = "docs/skill.md"
        \\compatibility = "Linux"
        \\
    ;
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try put(tmp.dir, "docs.toml", toml);
    try put(tmp.dir, "docs/skill.md", "# Demo\n\nNo links, and no last line ending.");
    const b = try bundleOf(try run(a, tmp.dir, .{ .docs = "docs.toml" }));
    try t.expectEqualStrings(
        \\---
        \\name: demo
        \\description: "Use when: the \"demo\" runs # always.\tOr now."
        \\license: MIT OR Apache-2.0
        \\compatibility: Linux
        \\metadata:
        \\  source: https://github.com/example/demo
        \\---
        \\
        \\# Demo
        \\
        \\No links, and no last line ending.
        \\
    , (try fileOf(b, "SKILL.md")).data);
    // validate reads each value back as docs.toml has it, quoted or plain.
    try t.expectEqualStrings("", try validated(a, tmp.dir, .{ .docs = "docs.toml" }));
}

test "a value of the front matter holding a control character no escape writes is skill-invalid at its line of docs.toml" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = try repo(a, "compatibility = \"Linux\\u0001 or macOS\"\n", &.{.{ text_path, "# Demo\n" }});
    defer tmp.cleanup();
    try t.expectEqualStrings("docs.toml:22:skill-invalid: `skill.compatibility` holds a control character other than a tab and a newline, which the front " ++
        "matter of SKILL.md has no escape for\n", try refusalsOf(a, try run(a, tmp.dir, small(&.{}))));
}

test "an example file anyone may run keeps mode 0755 in the bundle and the tarball; any other is 0644" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = try repo(a, "", &.{
        .{ text_path, "# Demo\n\n[run](../../examples/run) [data](../../examples/data.toml)\n" },
        .{ "examples/data.toml", "a = 1\n" },
    });
    defer tmp.cleanup();
    try tmp.dir.writeFile(.{ .sub_path = "examples/run", .data = "demo --check\n", .flags = .{ .mode = 0o755 } });
    const b = try bundleOf(try run(a, tmp.dir, small(&.{})));
    try t.expect((try fileOf(b, "examples/run")).exec);
    try t.expect(!(try fileOf(b, "examples/data.toml")).exec);
    var modes: std.ArrayList(u8) = .empty;
    for (try entriesOf(a, try assemble.tarball(a, b))) |e| try modes.print(a, "{s} {o}\n", .{ e.name, e.mode });
    try t.expectEqualStrings("demo 755\ndemo/SKILL.md 644\ndemo/examples 755\ndemo/examples/data.toml 644\ndemo/examples/run 755\n", modes.items);
    try t.expectEqualStrings("", try validated(a, tmp.dir, small(&.{})));
}

/// A text page whose SKILL.md body is `lines` lines as validate counts them: the blank line under the front matter, the H1 and `x` lines.
fn bodyOf(a: Allocator, lines: usize) ![]const u8 {
    var page: std.ArrayList(u8) = .empty;
    try page.appendSlice(a, "# Demo\n");
    for (0..lines - 2) |_| try page.appendSlice(a, "x\n");
    return page.items;
}

test "a body of the lines validate takes is a bundle validate takes; one line more is skill-invalid" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var at = try repo(a, "", &.{.{ text_path, try bodyOf(a, validate.max_body_lines) }});
    defer at.cleanup();
    try t.expectEqualStrings("", try validated(a, at.dir, small(&.{})));
    var past = try repo(a, "", &.{.{ text_path, try bodyOf(a, validate.max_body_lines + 1) }});
    defer past.cleanup();
    try t.expectEqualStrings(text_path ++ ":1:skill-invalid: the body of SKILL.md would have 401 lines; a skill has at most 400: shorten the text page or " ++
        "include fewer pages\n", try refusalsOf(a, try run(a, past.dir, small(&.{}))));
}

test "a path too long for the tarball is skill-invalid" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const name = "n" ** 120;
    var tmp = try repo(a, "", &.{
        .{ text_path, "# Demo\n\n[long](../../examples/" ++ name ++ ")\n" },
        .{ "examples/" ++ name, "a\n" },
    });
    defer tmp.cleanup();
    try t.expectEqualStrings("docs.toml:18:skill-invalid: the bundle path `demo/examples/" ++ name ++ "` is too long for the tarball: at most 100 bytes after its last " ++
        "`/` and 155 before it\n", try refusalsOf(a, try run(a, tmp.dir, small(&.{}))));
    // A path that is not UTF-8 is shown with U+FFFD for the byte, so the report can be written.
    var raw = try repoOutside(a, "", &.{
        .{ text_path, "# Demo\n\n[long](../../examples/%FF" ++ name ++ ")\n" },
        .{ "examples/\xff" ++ name, "a\n" },
    });
    defer raw.cleanup();
    try t.expectEqualStrings("docs.toml:18:skill-invalid: the bundle path `demo/examples/\u{FFFD}" ++ name ++ "` is too long for the tarball: at most 100 bytes after " ++
        "its last `/` and 155 before it\n", try refusalsOf(a, try run(a, raw.dir, small(&.{}))));
}

test "a run stops, with no report, on a docs.toml it cannot read or decode, no [skill], other example roots, or a file it cannot read" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var empty = t.tmpDir(.{});
    defer empty.cleanup();
    try t.expectEqualStrings("cannot read --docs docs.toml: FileNotFound", try failedOf(try run(a, empty.dir, small(&.{}))));
    try put(empty.dir, "docs.toml", "schema = = 1\n");
    try t.expectEqualStrings("docs.toml does not pass its schema; `docblocks manifest` reports why", try failedOf(try run(a, empty.dir, small(&.{}))));
    try put(empty.dir, "docs.toml", "schema = 2\n");
    try t.expectEqualStrings("docs.toml does not pass its schema; `docblocks manifest` reports why", try failedOf(try run(a, empty.dir, small(&.{}))));
    const no_skill = head[0..std.mem.indexOf(u8, head, "[skill]").?];
    try put(empty.dir, "docs.toml", no_skill);
    try t.expectEqualStrings("docs.toml has no `[skill]`: there is no skill to assemble", try failedOf(try run(a, empty.dir, small(&.{}))));
    try put(empty.dir, "docs.toml", head);
    try t.expectEqualStrings("--example-root other is not one of the `[examples] roots` of docs.toml", try failedOf(try run(a, empty.dir, .{ .docs = "docs.toml", .example_roots = &.{"other"} })));
    try t.expectEqualStrings("cannot read the skill text skills/demo/skill.md: FileNotFound", try failedOf(try run(a, empty.dir, small(&.{}))));
    try put(empty.dir, text_path, "# Demo\n\n[a](../../docs/a.md)\n");
    try t.expectEqualStrings("cannot read --page docs/a.md: FileNotFound", try failedOf(try run(a, empty.dir, small(&.{"docs/a.md"}))));
}

test "--cli and --api are given exactly when the skill includes them, and are read" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = try repo(a, "include = [\"cli\", \"api\"]\n\n[api]\ncli = \"demo\"\nprotos = [\"proto/demo.proto\"]\n", &.{.{ text_path, "# Demo\n" }});
    defer tmp.cleanup();
    var input = small(&.{});
    try t.expectEqualStrings("the skill includes `cli`; give the command reference as --cli", try failedOf(try run(a, tmp.dir, input)));
    input.cli = "build/cli.md";
    try t.expectEqualStrings("the skill includes `api`; give the directory of the API pages as --api", try failedOf(try run(a, tmp.dir, input)));
    input.api = "build/api";
    try t.expectEqualStrings("cannot read --cli build/cli.md: FileNotFound", try failedOf(try run(a, tmp.dir, input)));
    try put(tmp.dir, "build/cli.md", "# demo command reference\n");
    try t.expectEqualStrings("cannot read --api build/api: FileNotFound", try failedOf(try run(a, tmp.dir, input)));
    var none = try repo(a, "", &.{.{ text_path, "# Demo\n" }});
    defer none.cleanup();
    try t.expectEqualStrings("--cli is given, and the skill does not include `cli` (or `[api]` has no `cli`)", try failedOf(try run(a, none.dir, .{ .docs = "docs.toml", .example_roots = &.{"examples"}, .cli = "build/cli.md" })));
    try t.expectEqualStrings("--api is given, and the skill does not include `api` (or `[api]` has no `protos`)", try failedOf(try run(a, none.dir, .{ .docs = "docs.toml", .example_roots = &.{"examples"}, .api = "build/api" })));
}

test "an API page that cannot be read stops the run" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = try repo(a, "include = [\"api\"]\n\n[api]\nprotos = [\"proto/demo.proto\"]\n", &.{.{ text_path, "# Demo\n" }});
    defer tmp.cleanup();
    try tmp.dir.makePath("build/api");
    try tmp.dir.symLink("../../missing.md", "build/api/Gone.md", .{});
    var input = small(&.{});
    input.api = "build/api";
    try t.expectEqualStrings("cannot read --api build/api/Gone.md: FileNotFound", try failedOf(try run(a, tmp.dir, input)));
}

test "an example file that cannot be read stops the run" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = try repo(a, "", &.{.{ text_path, "# Demo\n\n[big](../../examples/big.bin)\n" }});
    defer tmp.cleanup();
    // A sparse file past the longest file read: it takes no space, and reading it is FileTooBig.
    try tmp.dir.makePath("examples");
    var big = try tmp.dir.createFile("examples/big.bin", .{});
    try big.setEndPos(assemble.max_file + 1);
    big.close();
    try t.expectEqualStrings("cannot read the example file examples/big.bin: FileTooBig", try failedOf(try run(a, tmp.dir, small(&.{}))));
}

test "a directory of the API pages whose name the tarball cannot hold is skill-invalid" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const long = "d" ** 120;
    var tmp = try repo(a, "include = [\"api\"]\n\n[api]\nprotos = [\"proto/demo.proto\"]\n", &.{
        .{ text_path, "# Demo\n" },
        .{ "build/api/" ++ long ++ "/One.md", "# One\n" },
        .{ "build/api/" ++ long ++ "/Two.md", "# Two\n" },
    });
    defer tmp.cleanup();
    var input = small(&.{});
    input.api = "build/api";
    // The files split into the prefix and name fields; their directory, `<long>/` in the name field, does not, and is refused once.
    try t.expectEqualStrings("docs.toml:18:skill-invalid: the bundle path `demo/references/api/" ++ long ++ "/` is too long for the tarball: at most 100 " ++
        "bytes after its last `/` and 155 before it\n", try refusalsOf(a, try run(a, tmp.dir, input)));
}

/// The include, command reference and API case of this file, run under `alloc`.
fn includeWith(alloc: Allocator, dir: std.fs.Dir) !void {
    var arena = std.heap.ArenaAllocator.init(alloc);
    defer arena.deinit();
    var input = small(&.{ "docs/guide.md", "docs/keys.md" });
    input.cli = "build/cli.md";
    input.api = "build/api";
    switch (try assemble.run(arena.allocator(), dir, input)) {
        .bundle => |b| _ = try assemble.tarball(arena.allocator(), b),
        else => return error.NotBundle,
    }
}

test "every allocation that fails on the way of include, the command reference and the API pages is returned as OutOfMemory" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var tmp = try repo(arena.allocator(),
        \\include = ["docs/keys.md", "cli", "api"]
        \\
        \\[api]
        \\cli = "demo"
        \\protos = ["proto/demo.proto"]
        \\
    , &.{
        .{ text_path, "# Demo\n\nRead [the guide](../../docs/guide.md) and [run](../../examples/run.toml).\n" },
        .{ "docs/guide.md", "# Guide\n\nHow to use the demo.\n" },
        .{ "docs/keys.md", "# Keys\n\nEvery key.\n" },
        .{ "examples/run.toml", "a = 1\n" },
        .{ "build/cli.md", "# demo command reference\n\nEach command.\n" },
        .{ "build/api/Demo/Run.md", "# Demo.Run\n\nRuns it once.\n" },
    });
    defer tmp.cleanup();
    try t.checkAllAllocationFailures(t.allocator, includeWith, .{tmp.dir});
}

fn goldenWith(alloc: Allocator, dir: std.fs.Dir) !void {
    var arena = std.heap.ArenaAllocator.init(alloc);
    defer arena.deinit();
    switch (try assemble.run(arena.allocator(), dir, golden)) {
        .bundle => |b| _ = try assemble.tarball(arena.allocator(), b),
        else => return error.NotBundle,
    }
}

test "every allocation that fails is returned as OutOfMemory" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var dir = try fixture(arena.allocator());
    defer dir.close();
    try t.checkAllAllocationFailures(t.allocator, goldenWith, .{dir});
}
