//! `check-corpus` (command.zig) over kit_test.zig's checkout, compared with what the engine itself printed for it, changed as each test
//! says: the report, its listed, unlisted and stale lines, its exit codes, each usage error and each refusal by its exact words.

const std = @import("std");
const Allocator = std.mem.Allocator;
const command = @import("command.zig");
const evaluate = @import("evaluate.zig");
const summary = @import("summary.zig");
const tree = @import("tree");
const kit = @import("kit_test.zig");
const t = std.testing;

const Run = struct { code: u8, out: []const u8, err: []const u8 };

/// What the engine prints for the fixture's checkout: Buck2's query output when the two agree.
fn printed(a: Allocator, f: *kit.Fixture) ![]const u8 {
    var why: []const u8 = "";
    const got = try evaluate.evaluate(a, .{ .gpa = a, .rules = f.rules, .resolver = f.resolver, .repository = f.repo.tree(), .external = &f.mounts }, &why);
    return got.json;
}

/// The command run over `repo` against `against`, with the page `page` when not null, and the external cell `ext` given.
fn runOver(a: Allocator, gpa: Allocator, f: *kit.Fixture, repo: tree.Tree, against: []const u8, page: ?[]const u8) Run {
    var out: std.Io.Writer.Allocating = .init(a);
    var err: std.Io.Writer.Allocating = .init(a);
    const code = command.run(.{
        .gpa = gpa,
        .out = &out.writer,
        .err = &err.writer,
        .repo = repo,
        .against = against,
        .listed = page,
        .listed_name = "p.md",
        .cells = &.{.{ .cell = "ext", .tree = f.ext.tree() }},
    });
    return .{ .code = code, .out = out.written(), .err = err.written() };
}

const head = "| kind | node | attribute | Buck2 | engine | question |\n|---|---|---|---|---|---|\n";

const Summed = struct { code: u8, out: []const u8, summary: []const u8 };

/// `runOver` with no page and a summary of the repository `owner/repo`, written to `to` (an allocating writer when null).
fn runSummed(a: Allocator, f: *kit.Fixture, against: []const u8, to: ?*std.Io.Writer) !Summed {
    var out: std.Io.Writer.Allocating = .init(a);
    var err: std.Io.Writer.Allocating = .init(a);
    var sum: std.Io.Writer.Allocating = .init(a);
    const code = command.run(.{
        .gpa = t.allocator,
        .out = &out.writer,
        .err = &err.writer,
        .repo = f.repo.tree(),
        .against = against,
        .cells = &.{.{ .cell = "ext", .tree = f.ext.tree() }},
        .summary = .{ .writer = to orelse &sum.writer, .name = "owner/repo" },
    });
    try t.expectEqualStrings("", err.written());
    return .{ .code = code, .out = out.written(), .summary = sum.written() };
}

/// The JSON `json` without the target `label`.
fn without(a: Allocator, json: []const u8, label: []const u8) ![]const u8 {
    var v = try std.json.parseFromSliceLeaky(std.json.Value, a, json, .{});
    try t.expect(v.object.orderedRemove(label));
    return std.json.Stringify.valueAlloc(a, v, .{});
}

const summary_head = "| repo | package | node | kind | attribute | Buck2 | engine | status |\n|---|---|---|---|---|---|---|---|\n";

test "check_corpus command: a checkout whose targets equal Buck2's has no difference, and exits 0" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: kit.Fixture = undefined;
    try f.init(a, &kit.files);
    const r = runOver(a, t.allocator, &f, f.repo.tree(), try printed(a, &f), head);
    try t.expectEqualStrings("", r.err);
    try t.expectEqualStrings("packages 2, nodes 2, differences 0 (listed 0, unlisted 0, stale 0)\n", r.out);
    try t.expectEqual(command.exit_ok, r.code);
}

test "check_corpus command: a difference the page lists passes, one it does not list and a row that lists none fail, each on its own line" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: kit.Fixture = undefined;
    try f.init(a, &kit.files);
    const ours = try printed(a, &f);
    const changed = try std.mem.replaceOwned(u8, a, ours, "\"out\": \"x\"", "\"out\": \"y\"");
    try t.expect(!std.mem.eql(u8, ours, changed));
    const row = "| attribute | `root//:a` | `out` | `\"y\"` | `\"x\"` |";
    const stale = "| extra node | `root//:q` |  | `absent` | `present` |";

    const both = runOver(a, t.allocator, &f, f.repo.tree(), changed, head ++ row ++ " Is it? |\n" ++ stale ++ " Gone? |\n");
    try t.expectEqualStrings("listed: " ++ row ++ "\nstale: " ++ stale ++ " Gone? |\npackages 2, nodes 2, differences 1 (listed 1, unlisted 0, stale 1)\n", both.out);
    try t.expectEqual(command.exit_fail, both.code);

    const listed_only = runOver(a, t.allocator, &f, f.repo.tree(), changed, head ++ row ++ " Is it? |\n");
    try t.expectEqualStrings("listed: " ++ row ++ "\npackages 2, nodes 2, differences 1 (listed 1, unlisted 0, stale 0)\n", listed_only.out);
    try t.expectEqual(command.exit_ok, listed_only.code);

    const no_page = runOver(a, t.allocator, &f, f.repo.tree(), changed, null);
    try t.expectEqualStrings("unlisted: " ++ row ++ "\npackages 2, nodes 2, differences 1 (listed 0, unlisted 1, stale 0)\n", no_page.out);
    try t.expectEqual(command.exit_fail, no_page.code);
}

test "check_corpus command: zero differences pass, and the summary names the repository and says `No differences.`" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: kit.Fixture = undefined;
    try f.init(a, &kit.files);
    const r = try runSummed(a, &f, try printed(a, &f), null);
    try t.expectEqualStrings("packages 2, nodes 2, differences 0 (listed 0, unlisted 0, stale 0)\n", r.out);
    try t.expectEqualStrings("### Target nodes of `owner/repo`: the build engine against Buck2\n\npackages 2, nodes 2, differences 0 (listed 0, unlisted 0, stale 0)\n\nNo differences.\n\n", r.summary);
    try t.expectEqual(command.exit_ok, r.code);
}

test "check_corpus command: a node missing on the engine's side turns the run red, and the summary gives its repository, package and node, and an attribute's name" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: kit.Fixture = undefined;
    try f.init(a, &kit.files);
    const ours = try printed(a, &f);
    // Buck2 printed a target of `root//pkg` the engine did not; the other targets are as the engine printed them.
    const missing = try std.mem.concat(a, u8, &.{ "{\n  \"root//pkg:gone\": {},", ours[1..] });
    const alone = try runSummed(a, &f, missing, null);
    try t.expectEqualStrings("unlisted: | missing node | `root//pkg:gone` |  | `present` | `absent` |\npackages 2, nodes 3, differences 1 (listed 0, unlisted 1, stale 0)\n", alone.out);
    try t.expectEqual(command.exit_fail, alone.code);
    try t.expectEqualStrings("### Target nodes of `owner/repo`: the build engine against Buck2\n\npackages 2, nodes 3, differences 1 (listed 0, unlisted 1, stale 0)\n\n" ++
        summary_head ++ "| `owner/repo` | `root//pkg` | `root//pkg:gone` | missing node |  | `present` | `absent` | unlisted |\n\n", alone.summary);

    // With an attribute that differs too, each is its own row, in the report's order.
    const both = try runSummed(a, &f, try std.mem.replaceOwned(u8, a, missing, "\"out\": \"x\"", "\"out\": \"y\""), null);
    try t.expectEqual(command.exit_fail, both.code);
    try t.expectEqualStrings("### Target nodes of `owner/repo`: the build engine against Buck2\n\npackages 2, nodes 3, differences 2 (listed 0, unlisted 2, stale 0)\n\n" ++
        summary_head ++
        "| `owner/repo` | `root//pkg` | `root//pkg:gone` | missing node |  | `present` | `absent` | unlisted |\n" ++
        "| `owner/repo` | `root//` | `root//:a` | attribute | `out` | `\"y\"` | `\"x\"` | unlisted |\n\n", both.summary);
}

test "check_corpus command: a node missing on Buck2's side turns the run red, and the summary gives it as an extra node" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: kit.Fixture = undefined;
    try f.init(a, &kit.files);
    const r = try runSummed(a, &f, try without(a, try printed(a, &f), "root//pkg:b"), null);
    try t.expectEqualStrings("unlisted: | extra node | `root//pkg:b` |  | `absent` | `present` |\npackages 2, nodes 1, differences 1 (listed 0, unlisted 1, stale 0)\n", r.out);
    try t.expectEqual(command.exit_fail, r.code);
    try t.expectEqualStrings("### Target nodes of `owner/repo`: the build engine against Buck2\n\npackages 2, nodes 1, differences 1 (listed 0, unlisted 1, stale 0)\n\n" ++
        summary_head ++ "| `owner/repo` | `root//pkg` | `root//pkg:b` | extra node |  | `absent` | `present` | unlisted |\n\n", r.summary);
}

test "check_corpus command: the summary gives a listed difference and a stale row their status" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: kit.Fixture = undefined;
    try f.init(a, &kit.files);
    const changed = try std.mem.replaceOwned(u8, a, try printed(a, &f), "\"out\": \"x\"", "\"out\": \"y\"");
    const row = "| attribute | `root//:a` | `out` | `\"y\"` | `\"x\"` |";
    const stale = "| extra node | `root//:q` |  | `absent` | `present` |";
    var out: std.Io.Writer.Allocating = .init(a);
    var err: std.Io.Writer.Allocating = .init(a);
    var sum: std.Io.Writer.Allocating = .init(a);
    const code = command.run(.{
        .gpa = t.allocator,
        .out = &out.writer,
        .err = &err.writer,
        .repo = f.repo.tree(),
        .against = changed,
        .listed = head ++ row ++ " Is it? |\n" ++ stale ++ " Gone? |\n",
        .listed_name = "p.md",
        .cells = &.{.{ .cell = "ext", .tree = f.ext.tree() }},
        .summary = .{ .writer = &sum.writer, .name = "r" },
    });
    try t.expectEqual(command.exit_fail, code);
    try t.expectEqualStrings("### Target nodes of `r`: the build engine against Buck2\n\npackages 2, nodes 2, differences 1 (listed 1, unlisted 0, stale 1)\n\n" ++
        summary_head ++
        "| `r` | `root//` | `root//:a` | attribute | `out` | `\"y\"` | `\"x\"` | listed |\n" ++
        "| `r` | `root//` | `root//:q` | extra node |  | `absent` | `present` | stale |\n\n", sum.written());
}

test "check_corpus command: a summary that cannot be written keeps the comparison's exit code and its report" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: kit.Fixture = undefined;
    try f.init(a, &kit.files);
    const ours = try printed(a, &f);
    var buf: [4]u8 = undefined;
    var fails = kit.failingWriter(&buf);
    const ok = try runSummed(a, &f, ours, &fails);
    try t.expectEqual(command.exit_ok, ok.code);
    try t.expectEqualStrings("packages 2, nodes 2, differences 0 (listed 0, unlisted 0, stale 0)\n", ok.out);
    var fails_too = kit.failingWriter(&buf);
    const red = try runSummed(a, &f, try without(a, ours, "root//pkg:b"), &fails_too);
    try t.expectEqual(command.exit_fail, red.code);
}

test "check_corpus command: a package the engine cannot evaluate is reported with its error, and its targets are not missing" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: kit.Fixture = undefined;
    try f.init(a, &(kit.files ++ [_][2][]const u8{.{ "bad/BUCK", "fail(\"bad\")\n" }}));
    const ours = try printed(a, &f);
    // Buck2 printed a target of the package; the engine's output is an object whose first line is its `{`.
    const against = try std.mem.concat(a, u8, &.{ "{\n  \"root//bad:t\": {},", ours[1..] });
    const r = runOver(a, t.allocator, &f, f.repo.tree(), against, null);
    try t.expect(std.mem.startsWith(u8, r.out, "unlisted: | package | `root//bad` |  | `1 targets` | ``"));
    try t.expect(std.mem.indexOf(u8, r.out, "Error evaluating build file: `root//bad") != null);
    try t.expect(std.mem.endsWith(u8, r.out, "packages 3, nodes 3, differences 1 (listed 0, unlisted 1, stale 0)\n"));
    try t.expectEqual(command.exit_fail, r.code);
}

/// The command run over a checkout of `repo_files` against `against`, without a page, with `--allow-empty` when `allow_empty`.
fn runEmpty(a: Allocator, gpa: Allocator, repo_files: []const [2][]const u8, against: []const u8, allow_empty: bool) !Run {
    var f: kit.Fixture = undefined;
    try f.init(a, repo_files);
    var out: std.Io.Writer.Allocating = .init(a);
    var err: std.Io.Writer.Allocating = .init(a);
    const code = command.run(.{
        .gpa = gpa,
        .out = &out.writer,
        .err = &err.writer,
        .repo = f.repo.tree(),
        .against = against,
        .cells = &.{.{ .cell = "ext", .tree = f.ext.tree() }},
        .allow_empty = allow_empty,
    });
    return .{ .code = code, .out = out.written(), .err = err.written() };
}

/// The checkout of no package: its one build file is in the cell `lib`, which check-corpus does not evaluate.
const no_package = [_][2][]const u8{.{ "lib/BUCK", "fail(\"another cell\")\n" }};
/// The checkout of one package that declares no target.
const no_target = [_][2][]const u8{.{ "BUCK", "x = 1\n" }};

fn refusedEmpty(comptime counts: []const u8) []const u8 {
    return "buildrules: check-corpus: the run compared no node (" ++ counts ++ "): Buck2's output names no target; give --allow-empty when the checkout is meant to have none\n";
}

test "check_corpus command: a run that compares no node is refused with its counts and exits 1, and passes with --allow-empty" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // No package and an empty query output: the report, then the refusal.
    const none = try runEmpty(a, t.allocator, &no_package, "{}", false);
    try t.expectEqualStrings("packages 0, nodes 0, differences 0 (listed 0, unlisted 0, stale 0)\n", none.out);
    try t.expectEqualStrings(refusedEmpty("packages 0, nodes 0, differences 0"), none.err);
    try t.expectEqual(command.exit_fail, none.code);
    const none_ok = try runEmpty(a, t.allocator, &no_package, "{}", true);
    try t.expectEqualStrings("packages 0, nodes 0, differences 0 (listed 0, unlisted 0, stale 0)\n", none_ok.out);
    try t.expectEqualStrings("", none_ok.err);
    try t.expectEqual(command.exit_ok, none_ok.code);
    // A package with no target: evaluated, and still nothing compared.
    const empty = try runEmpty(a, t.allocator, &no_target, "{}", false);
    try t.expectEqualStrings("packages 1, nodes 0, differences 0 (listed 0, unlisted 0, stale 0)\n", empty.out);
    try t.expectEqualStrings(refusedEmpty("packages 1, nodes 0, differences 0"), empty.err);
    try t.expectEqual(command.exit_fail, empty.code);
    const empty_ok = try runEmpty(a, t.allocator, &no_target, "{}", true);
    try t.expectEqualStrings("", empty_ok.err);
    try t.expectEqual(command.exit_ok, empty_ok.code);
}

test "check_corpus command: a run that compares no node says so on its summary, and with --allow-empty it does not" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const heading = "### Target nodes of `owner/repo`: the build engine against Buck2\n\npackages 1, nodes 0, differences 0 (listed 0, unlisted 0, stale 0)\n\n";
    for ([_]bool{ false, true }) |allow_empty| {
        var f: kit.Fixture = undefined;
        try f.init(a, &no_target);
        var out: std.Io.Writer.Allocating = .init(a);
        var err: std.Io.Writer.Allocating = .init(a);
        var sum: std.Io.Writer.Allocating = .init(a);
        const code = command.run(.{
            .gpa = t.allocator,
            .out = &out.writer,
            .err = &err.writer,
            .repo = f.repo.tree(),
            .against = "{}",
            .summary = .{ .writer = &sum.writer, .name = "owner/repo" },
            .allow_empty = allow_empty,
        });
        if (allow_empty) {
            try t.expectEqual(command.exit_ok, code);
            try t.expectEqualStrings("", err.written());
            try t.expectEqualStrings(heading ++ "No differences.\n\n", sum.written());
        } else {
            try t.expectEqual(command.exit_fail, code);
            try t.expectEqualStrings(refusedEmpty("packages 1, nodes 0, differences 0"), err.written());
            try t.expectEqualStrings(heading ++ summary.no_node_line ++ "\n\nNo differences.\n\n", sum.written());
        }
    }
}

test "check_corpus command: an empty query output over a checkout with targets is refused by its counts, and --allow-empty does not pass its extra nodes" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const report =
        \\unlisted: | extra node | `root//:a` |  | `absent` | `present` |
        \\unlisted: | extra node | `root//pkg:b` |  | `absent` | `present` |
        \\packages 2, nodes 0, differences 2 (listed 0, unlisted 2, stale 0)
        \\
    ;
    const r = try runEmpty(a, t.allocator, &kit.files, "{}", false);
    try t.expectEqualStrings(report, r.out);
    try t.expectEqualStrings(refusedEmpty("packages 2, nodes 0, differences 2"), r.err);
    try t.expectEqual(command.exit_fail, r.code);
    const ok = try runEmpty(a, t.allocator, &kit.files, "{}", true);
    try t.expectEqualStrings(report, ok.out);
    try t.expectEqualStrings("", ok.err);
    try t.expectEqual(command.exit_fail, ok.code);
    // One node compared: no refusal, whatever the flag.
    const one = try runEmpty(a, t.allocator, &no_target, "{\"root//:gone\": {}}", false);
    try t.expectEqualStrings("unlisted: | missing node | `root//:gone` |  | `present` | `absent` |\npackages 1, nodes 1, differences 1 (listed 0, unlisted 1, stale 0)\n", one.out);
    try t.expectEqualStrings("", one.err);
    try t.expectEqual(command.exit_fail, one.code);
    const one_flag = try runEmpty(a, t.allocator, &no_target, "{\"root//:gone\": {}}", true);
    try t.expectEqualStrings(one.out, one_flag.out);
    try t.expectEqualStrings("", one_flag.err);
    try t.expectEqual(command.exit_fail, one_flag.code);
}

/// The refusal the command gives over the fixture's files with RULES.toml `rules_text` (null: none), against `against`, the page `page`.
fn refusal(a: Allocator, rules_text: ?[]const u8, against: []const u8, page: ?[]const u8, cell: []const u8, broken: bool) ![]const u8 {
    var f: kit.Fixture = undefined;
    try f.init(a, &kit.files);
    var repo = try tree.MemTree.init(a);
    if (rules_text) |text| try repo.addFile("RULES.toml", text);
    for (kit.files) |x| try repo.addFile(x[0], x[1]);
    var fails: kit.ListFails = .{ .inner = repo.tree() };
    var out: std.Io.Writer.Allocating = .init(a);
    var err: std.Io.Writer.Allocating = .init(a);
    const code = command.run(.{
        .gpa = t.allocator,
        .out = &out.writer,
        .err = &err.writer,
        .repo = if (broken) fails.asTree() else repo.tree(),
        .against = against,
        .listed = page,
        .listed_name = "p.md",
        .cells = &.{.{ .cell = cell, .tree = f.ext.tree() }},
    });
    try t.expectEqual(command.exit_fail, code);
    try t.expectEqualStrings("", out.written());
    return err.written();
}

test "check_corpus command: a checkout, a query output or a page the command cannot read is refused with the reason, and exits 1" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const rules = try kit.rulesText(a);
    const p = "buildrules: check-corpus: ";
    try t.expectEqualStrings(p ++ "cannot read RULES.toml: `RULES.toml` does not exist in the tree\n", try refusal(a, null, "{}", null, "ext", false));
    try t.expect(std.mem.startsWith(u8, try refusal(a, "x = \n", "{}", null, "ext", false), p ++ "RULES.toml:1"));
    try t.expectEqualStrings(p ++ "No cell name for the root path, add an entry for `.`\n", try refusal(a, "[cells]\nlib = \"lib\"\n", "{}", null, "ext", false));
    try t.expectEqualStrings(p ++ "--cell-dir names `lib`, which is not an external cell of RULES.toml\n", try refusal(a, rules, "{}", null, "lib", false));
    try t.expectEqualStrings(p ++ "the uquery output is not JSON: SyntaxError\n", try refusal(a, rules, "nope", null, "ext", false));
    try t.expectEqualStrings(p ++ "p.md:2: a row has 6 cells, and this one has 1\n", try refusal(a, rules, "{}", "|---|\n| x |\n", "ext", false));
    try t.expectEqualStrings(p ++ "cannot list ``: the directory cannot be listed\n", try refusal(a, rules, "{}", null, "ext", true));
    try t.expectEqualStrings(p ++ "the uquery output is not an object of targets\n", try refusal(a, rules, "[]", null, "ext", false));
}

test "check_corpus command: a report that cannot be written keeps the comparison's exit code, and a run with no memory exits 1" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: kit.Fixture = undefined;
    try f.init(a, &kit.files);
    const against = try printed(a, &f);
    var buf: [4]u8 = undefined;
    var out = kit.failingWriter(&buf);
    var err: std.Io.Writer.Allocating = .init(a);
    try t.expectEqual(command.exit_ok, command.run(.{ .gpa = t.allocator, .out = &out, .err = &err.writer, .repo = f.repo.tree(), .against = against, .cells = &.{.{ .cell = "ext", .tree = f.ext.tree() }} }));
    try t.expectEqualStrings("", err.written());
    // A report that fits the writer's buffer fails only when the buffer is flushed.
    var big: [4096]u8 = undefined;
    var out_big = kit.failingWriter(&big);
    try t.expectEqual(command.exit_ok, command.run(.{ .gpa = t.allocator, .out = &out_big, .err = &err.writer, .repo = f.repo.tree(), .against = against, .cells = &.{.{ .cell = "ext", .tree = f.ext.tree() }} }));
    try t.expectEqualStrings("", err.written());
    var out_unlisted = kit.failingWriter(&buf);
    try t.expectEqual(command.exit_fail, command.run(.{ .gpa = t.allocator, .out = &out_unlisted, .err = &err.writer, .repo = f.repo.tree(), .against = "{\"root//:gone\": {}}", .cells = &.{.{ .cell = "ext", .tree = f.ext.tree() }} }));

    var empty: [0]u8 = undefined;
    var none = kit.failingWriter(&empty);
    try t.expectEqual(command.exit_fail, command.run(.{ .gpa = t.failing_allocator, .out = &none, .err = &err.writer, .repo = f.repo.tree(), .against = against }));
    try t.expectEqualStrings("buildrules: check-corpus: out of memory\n", err.written());
}

test "check_corpus command: a message the error stream cannot take is dropped, and the exit code still says what happened" {
    var empty: [0]u8 = undefined;
    var none = kit.failingWriter(&empty);
    try t.expectEqual(command.exit_fail, command.fail(&none, &.{ "a", "b" }));
    try t.expectEqual(command.exit_usage, command.usage(&none, "why"));
}

test "check_corpus command: a usage error is said, then the usage, and exits 2" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var err: std.Io.Writer.Allocating = .init(a);
    try t.expectEqual(command.exit_usage, command.usage(&err.writer, "unknown argument -x"));
    try t.expectEqualStrings("buildrules: check-corpus: unknown argument -x\n" ++ command.usage_text, err.written());
}

/// What `parse` says of `argv`: the usage error, or the arguments, one per line.
fn parsed(a: Allocator, argv: []const []const u8) ![]const u8 {
    switch (try command.parse(a, argv)) {
        .usage => |why| return std.mem.concat(a, u8, &.{ "usage: ", why }),
        .args => |x| {
            var out: std.Io.Writer.Allocating = .init(a);
            try out.writer.print("repo {s}\nagainst {s}\nlisted {s}\n", .{ x.repo, x.against, x.listed orelse "-" });
            if (x.summary) |p| try out.writer.print("summary {s}\n", .{p});
            if (x.name) |n| try out.writer.print("name {s}\n", .{n});
            for (x.config) |c| try out.writer.print("config {s} {s} {s}\n", .{ c.section, c.key, c.value });
            for (x.cell_dirs) |c| try out.writer.print("cell {s} {s}\n", .{ c.cell, c.dir });
            if (x.allow_empty) try out.writer.print("allow-empty\n", .{});
            return out.written();
        },
    }
}

test "check_corpus command: the arguments are read in any order, --config and --cell-dir as often as given" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings(
        \\repo r
        \\against q.json
        \\listed p.md
        \\config buildrules_re mode local
        \\config a b.c d=e
        \\cell prelude /x/prelude
        \\cell ext d=e
        \\
    , try parsed(a, &.{ "--config", "buildrules_re.mode=local", "--against", "q.json", "--cell-dir", "prelude=/x/prelude", "--repo", "r", "--listed", "p.md", "--config", "a.b.c=d=e", "--cell-dir", "ext=d=e" }));
    try t.expectEqualStrings("repo r\nagainst q\nlisted -\nconfig s k \n", try parsed(a, &.{ "--repo", "r", "--against", "q", "--config", "s.k=" }));
    try t.expectEqualStrings("repo r\nagainst q\nlisted -\nsummary s.md\nname owner/repo\n", try parsed(a, &.{ "--name", "owner/repo", "--repo", "r", "--summary", "s.md", "--against", "q" }));
    // --allow-empty takes no value: the argument after it is read as a flag of its own.
    try t.expectEqualStrings("repo r\nagainst q\nlisted -\nallow-empty\n", try parsed(a, &.{ "--allow-empty", "--repo", "r", "--against", "q" }));
    try t.expectEqualStrings("repo r\nagainst q\nlisted -\nallow-empty\n", try parsed(a, &.{ "--repo", "r", "--against", "q", "--allow-empty" }));
}

test "check_corpus command: an unknown argument, a flag without its value, a malformed --config or --cell-dir, a flag twice, or a missing one is a usage error" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings("usage: unknown argument -x", try parsed(a, &.{"-x"}));
    try t.expectEqualStrings("usage: --repo needs a value", try parsed(a, &.{"--repo"}));
    try t.expectEqualStrings("usage: --config takes SECTION.KEY=VALUE, not sk=v", try parsed(a, &.{ "--config", "sk=v" }));
    try t.expectEqualStrings("usage: --config takes SECTION.KEY=VALUE, not s.k", try parsed(a, &.{ "--config", "s.k" }));
    try t.expectEqualStrings("usage: --config takes SECTION.KEY=VALUE, not .k=v", try parsed(a, &.{ "--config", ".k=v" }));
    try t.expectEqualStrings("usage: --config takes SECTION.KEY=VALUE, not s.=v", try parsed(a, &.{ "--config", "s.=v" }));
    try t.expectEqualStrings("usage: --cell-dir takes CELL=DIR, not d", try parsed(a, &.{ "--cell-dir", "d" }));
    try t.expectEqualStrings("usage: --cell-dir takes CELL=DIR, not =d", try parsed(a, &.{ "--cell-dir", "=d" }));
    try t.expectEqualStrings("usage: --cell-dir takes CELL=DIR, not c=", try parsed(a, &.{ "--cell-dir", "c=" }));
    try t.expectEqualStrings("usage: --cell-dir names the cell c twice", try parsed(a, &.{ "--cell-dir", "c=d", "--cell-dir", "c=e" }));
    try t.expectEqualStrings("usage: --repo given twice", try parsed(a, &.{ "--repo", "r", "--repo", "s" }));
    try t.expectEqualStrings("usage: --against given twice", try parsed(a, &.{ "--against", "r", "--against", "s" }));
    try t.expectEqualStrings("usage: --listed given twice", try parsed(a, &.{ "--listed", "r", "--listed", "s" }));
    try t.expectEqualStrings("usage: --summary given twice", try parsed(a, &.{ "--summary", "r", "--summary", "s" }));
    try t.expectEqualStrings("usage: --name given twice", try parsed(a, &.{ "--name", "r", "--name", "s" }));
    try t.expectEqualStrings("usage: --summary needs a value", try parsed(a, &.{"--summary"}));
    try t.expectEqualStrings("usage: --cell-dir needs a value", try parsed(a, &.{"--cell-dir"}));
    try t.expectEqualStrings("usage: --allow-empty given twice", try parsed(a, &.{ "--allow-empty", "--repo", "r", "--allow-empty" }));
    try t.expectEqualStrings("usage: unknown argument --allow-empty=yes", try parsed(a, &.{ "--allow-empty=yes", "--repo", "r" }));
    try t.expectEqualStrings("usage: give the checkout: --repo DIR", try parsed(a, &.{ "--against", "q" }));
    try t.expectEqualStrings("usage: give what Buck2's query printed: --against FILE", try parsed(a, &.{ "--repo", "r" }));
}

const Swept = struct {
    fn run(_: void, a: Allocator, refused: bool) !void {
        var f: kit.Fixture = undefined;
        try f.init(a, &kit.files);
        const ours = try printed(a, &f);
        const changed = try std.mem.replaceOwned(u8, a, ours, "\"out\": \"x\"", "\"out\": \"y\"");
        const row = "| attribute | `root//:a` | `out` | `\"y\"` | `\"x\"` |";
        const stale = "| extra node | `root//:q` |  | `absent` | `present` |";
        const r = runOver(a, a, &f, f.repo.tree(), changed, head ++ row ++ " Is it? |\n" ++ stale ++ " Gone? |\n");
        // Out of memory, the command says so, or a report it could not write: exit 1 either way.
        if (refused) return t.expectEqual(command.exit_fail, r.code);
        try t.expectEqualStrings("listed: " ++ row ++ "\nstale: " ++ stale ++ " Gone? |\npackages 2, nodes 2, differences 1 (listed 1, unlisted 0, stale 1)\n", r.out);
        try t.expectEqual(command.exit_fail, r.code);
    }
};

test "check_corpus command: with each allocation refused in turn, the command runs out of memory, says so and exits 1, or gives its report" {
    try kit.sweep({}, Swept.run);
}

const SweptIn = struct {
    fn run(_: void, a: Allocator, refused: bool) !void {
        var f: kit.Fixture = undefined;
        try f.init(a, &kit.files);
        const ours = try printed(a, &f);
        const changed = try std.mem.replaceOwned(u8, a, ours, "\"out\": \"x\"", "\"out\": \"y\"");
        const row = "| attribute | `root//:a` | `out` | `\"y\"` | `\"x\"` |";
        const stale = "| extra node | `root//:q` |  | `absent` | `present` |";
        var out: std.Io.Writer.Allocating = .init(a);
        var err: std.Io.Writer.Allocating = .init(a);
        const code = try command.runIn(a, .{
            .gpa = a,
            .out = &out.writer,
            .err = &err.writer,
            .repo = f.repo.tree(),
            .against = changed,
            .listed = head ++ row ++ " Is it? |\n" ++ stale ++ " Gone? |\n",
            .listed_name = "p.md",
            .cells = &.{.{ .cell = "ext", .tree = f.ext.tree() }},
        });
        // A report the writer could not grow for is cut short; the exit code still says what happened.
        try t.expectEqual(command.exit_fail, code);
        if (refused) return;
        try t.expectEqualStrings("listed: " ++ row ++ "\nstale: " ++ stale ++ " Gone? |\npackages 2, nodes 2, differences 1 (listed 1, unlisted 0, stale 1)\n", out.written());
    }
};

test "check_corpus command: with each of the command's own allocations refused in turn, it runs out of memory or gives its report" {
    try kit.sweep({}, SweptIn.run);
}

const SweptSummary = struct {
    fn run(_: void, a: Allocator, refused: bool) !void {
        var f: kit.Fixture = undefined;
        try f.init(a, &kit.files);
        const ours = try printed(a, &f);
        const missing = try std.mem.concat(a, u8, &.{ "{\n  \"root//pkg:gone\": {},", ours[1..] });
        var out: std.Io.Writer.Allocating = .init(a);
        var err: std.Io.Writer.Allocating = .init(a);
        var sum: std.Io.Writer.Allocating = .init(a);
        const code = try command.runIn(a, .{
            .gpa = a,
            .out = &out.writer,
            .err = &err.writer,
            .repo = f.repo.tree(),
            .against = missing,
            .cells = &.{.{ .cell = "ext", .tree = f.ext.tree() }},
            .summary = .{ .writer = &sum.writer, .name = "owner/repo" },
        });
        // A summary the writer could not grow for is cut short; the exit code still says what happened.
        try t.expectEqual(command.exit_fail, code);
        if (refused) return;
        try t.expectEqualStrings("### Target nodes of `owner/repo`: the build engine against Buck2\n\npackages 2, nodes 3, differences 1 (listed 0, unlisted 1, stale 0)\n\n" ++
            summary_head ++ "| `owner/repo` | `root//pkg` | `root//pkg:gone` | missing node |  | `present` | `absent` | unlisted |\n\n", sum.written());
    }
};

test "check_corpus command: with each of the command's own allocations refused in turn, it runs out of memory or writes the summary whole" {
    try kit.sweep({}, SweptSummary.run);
}

const SweptParse = struct {
    fn run(_: void, a: Allocator, _: bool) !void {
        try t.expectEqualStrings("repo r\nagainst q\nlisted -\nconfig s k v\ncell c d\n", try parsed(a, &.{ "--repo", "r", "--against", "q", "--config", "s.k=v", "--cell-dir", "c=d" }));
        try t.expectEqualStrings("usage: unknown argument -x", try parsed(a, &.{"-x"}));
        try t.expectEqualStrings("usage: --repo needs a value", try parsed(a, &.{"--repo"}));
        try t.expectEqualStrings("usage: --config takes SECTION.KEY=VALUE, not s", try parsed(a, &.{ "--config", "s" }));
        try t.expectEqualStrings("usage: --cell-dir takes CELL=DIR, not d", try parsed(a, &.{ "--cell-dir", "d" }));
        try t.expectEqualStrings("usage: --cell-dir names the cell c twice", try parsed(a, &.{ "--cell-dir", "c=d", "--cell-dir", "c=e" }));
        try t.expectEqualStrings("usage: --repo given twice", try parsed(a, &.{ "--repo", "r", "--repo", "s" }));
    }
};

const SweptEmpty = struct {
    fn run(_: void, a: Allocator, refused: bool) !void {
        const r = try runEmpty(a, a, &no_target, "{}", false);
        // Out of memory, the command says so, or a refusal it could not write: exit 1 either way.
        try t.expectEqual(command.exit_fail, r.code);
        if (refused) return;
        try t.expectEqualStrings(refusedEmpty("packages 1, nodes 0, differences 0"), r.err);
    }
};

test "check_corpus command: with each allocation refused in turn, a run that compares no node runs out of memory or is refused" {
    try kit.sweep({}, SweptEmpty.run);
}

test "check_corpus command: with each allocation refused in turn, reading the arguments runs out of memory or gives them" {
    try kit.sweep({}, SweptParse.run);
}
