//! A group run over trees in memory with a scripted engine: the report line by line, each way a case fails, the copy the engine is given,
//! each refusal of the pinned files and the tables; and the program's command line, its exits and where its report goes.

const std = @import("std");
const t = std.testing;
const Allocator = std.mem.Allocator;
const runner = @import("runner.zig");
const tree = runner.tree;
const kit = @import("kit_test.zig");

const print_case = "p\td\ttargets root//:\t0\tstdout\tlacks\tprint me\tp.rs:1\n";
const exclusions = "x::daemon\tx.rs:5\tdaemon-only\nx::build\tx.rs:9\tthe engine has no `build` over a tree\n";

/// The group most tests run: `group_files` pinned, the case `p`, and two exclusions.
fn simpleGroup(a: Allocator, cases: []const u8) !struct { vendored: *tree.MemTree, tables: *tree.MemTree } {
    return .{ .vendored = try kit.vendored(a, &kit.group_files), .tables = try kit.tablesTree(a, cases, exclusions) };
}

test "a passing case, then each exclusion with its reason, the daemon-only count and the totals" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const g = try simpleGroup(a, print_case);
    var s: kit.Scripted = .{ .a = a, .out = "[\n\n]\n" };
    const r = try kit.runGroup(a, g.vendored.tree(), g.tables.tree(), s.engine_());
    try t.expectEqualStrings(
        "pass p (p.rs:1)\n" ++
            "excluded x::daemon (x.rs:5): daemon-only\n" ++
            "excluded x::build (x.rs:9): the engine has no `build` over a tree\n" ++
            "excluded as daemon-only: 1\n" ++
            "cases 1/1 excluded 2\n",
        r.report,
    );
    try t.expectEqual(runner.Summary{ .passed = 1, .cases = 1, .excluded = 2 }, r.summary.?);
}

test "an excluded case prints its reason" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const g = try simpleGroup(a, print_case);
    var s: kit.Scripted = .{ .a = a };
    const r = try kit.runGroup(a, g.vendored.tree(), g.tables.tree(), s.engine_());
    try t.expect(std.mem.indexOf(u8, r.report, "\nexcluded x::build (x.rs:9): the engine has no `build` over a tree\n") != null);
    try t.expect(std.mem.indexOf(u8, r.report, "\nexcluded x::daemon (x.rs:5): daemon-only\n") != null);
    // An excluded test is never run: the engine ran once, for the one case.
    try t.expectEqual(@as(usize, 1), s.runs);
}

test "the engine is given a copy of the data directory: the build file named BUCK, RULES.toml beside it, the translated command" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const g = try simpleGroup(a, print_case);
    var s: kit.Scripted = .{ .a = a };
    _ = try kit.runGroup(a, g.vendored.tree(), g.tables.tree(), s.engine_());
    try t.expectEqualStrings("build_file_name = \"BUCK\"\n\n[cells]\n\"root\" = \".\"\n", s.rules_toml);
    const want = [_][]const u8{ ".buckconfig", "BUCK", "RULES.toml", "golden" };
    try t.expectEqual(want.len, s.root.len);
    for (want, s.root) |w, e| try t.expectEqualStrings(w, e.name);
    try t.expectEqual(@as(usize, 2), s.args.len);
    try t.expectEqualStrings("--json", s.args[0]);
    try t.expectEqualStrings("root//:", s.args[1]);
}

test "the runner fails a case whose expected text differs by one character" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const g = try simpleGroup(a, "c\td\ttargets root//:\t0\tstdout\tcontains\troot//:hellp\tc.rs:3\n" ++
        "e\td\ttargets root//:\t0\tstdout\texact\troot//:hello\\n\\n\tc.rs:4\n" ++
        "k\td\ttargets root//:\t0\tstdout\tcontains\troot//:hello\tc.rs:5\n");
    var s: kit.Scripted = .{ .a = a, .out = "root//:hello\n" };
    const r = try kit.runGroup(a, g.vendored.tree(), g.tables.tree(), s.engine_());
    try t.expectStringStartsWith(r.report, "fail c (c.rs:3): stdout does not contain `root//:hellp`\n" ++
        "fail e (c.rs:4): stdout differs from the expected text at byte 13\n" ++
        "pass k (c.rs:5)\n");
    try t.expectEqual(@as(usize, 1), r.summary.?.passed);
}

test "a stub engine that exits 1 gives 0 passes" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const g = try simpleGroup(a, print_case ++ "q2\td\ttargets root//:\t0\tstderr\tcontains\tx\tp.rs:3\n");
    var s: kit.Scripted = .{ .a = a, .code = 1, .err = "boom\n" };
    const r = try kit.runGroup(a, g.vendored.tree(), g.tables.tree(), s.engine_());
    try t.expectEqual(runner.Summary{ .passed = 0, .cases = 2, .excluded = 2 }, r.summary.?);
    try t.expectEqualStrings(
        "fail p (p.rs:1): exit 1, want 0 (stderr: boom)\n" ++
            "fail q2 (p.rs:3): exit 1, want 0 (stderr: boom)\n" ++
            "excluded x::daemon (x.rs:5): daemon-only\n" ++
            "excluded x::build (x.rs:9): the engine has no `build` over a tree\n" ++
            "excluded as daemon-only: 1\n" ++
            "cases 0/2 excluded 2\n",
        r.report,
    );
}

test "a case that wants any nonzero exit passes on an engine that exits 1, its stream still read" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const g = try simpleGroup(a, "q\td\ttargets root//:\tnonzero\tstderr\tcontains\tboom\tp.rs:2\n" ++
        "r\td\ttargets root//:\tnonzero\tstderr\tcontains\tbang\tp.rs:4\n");
    var s: kit.Scripted = .{ .a = a, .code = 1, .err = "boom\n" };
    const r = try kit.runGroup(a, g.vendored.tree(), g.tables.tree(), s.engine_());
    try t.expectStringStartsWith(r.report, "pass q (p.rs:2)\nfail r (p.rs:4): stderr does not contain `bang`\n");
}

/// A group with one case for each way a case fails without the engine's answer being judged, and a golden case.
const failing_files = kit.group_files ++ [_][2][]const u8{
    .{ "g/nobc/BUCK", "" },
    .{ "g/bad/.buckconfig", "[cells]\nroot = .\n[buck2]\nx = 1\n" },
    .{ "g/both/.buckconfig", kit.buckconfig },
    .{ "g/both/BUCK", "" },
    .{ "g/both/TARGETS.fixture", "" },
    .{ "g/rules/.buckconfig", "[cells]\nroot = .\n" },
    .{ "g/rules/RULES.toml", "" },
};
const failing_cases =
    "gold\td\ttargets root//:\t0\tstdout\tgolden\tgolden/out.golden.txt\tf.rs:1\n" ++
    "verb\td\tbuild root//:\t0\tstdout\tcontains\tx\tf.rs:2\n" ++
    "nobc\tnobc\ttargets //:\t0\tstdout\tcontains\tx\tf.rs:3\n" ++
    "bad\tbad\ttargets //:\t0\tstdout\tcontains\tx\tf.rs:4\n" ++
    "both\tboth\ttargets //:\t0\tstdout\tcontains\tx\tf.rs:5\n" ++
    "rules\trules\ttargets //:\t0\tstdout\tcontains\tx\tf.rs:6\n";

test "a case the engine cannot run fails with the reason: another verb, no .buckconfig, an untranslatable one, a name the copy takes" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const v = try kit.vendored(a, &failing_files);
    const tb = try kit.tablesTree(a, failing_cases, "");
    var s: kit.Scripted = .{ .a = a, .out = "print me\n" };
    const r = try kit.runGroup(a, v.tree(), tb.tree(), s.engine_());
    try t.expectEqualStrings(
        "pass gold (f.rs:1)\n" ++
            "fail verb (f.rs:2): the engine has no `build` over a tree\n" ++
            "fail nobc (f.rs:3): the data directory has no .buckconfig\n" ++
            "fail bad (f.rs:4): .buckconfig:4: [buck2] has no RULES.toml translation\n" ++
            "fail both (f.rs:5): BUCK is in the data directory already: the copy writes RULES.toml and names each build file BUCK\n" ++
            "fail rules (f.rs:6): RULES.toml is in the data directory already: the copy writes RULES.toml and names each build file BUCK\n" ++
            "excluded as daemon-only: 0\n" ++
            "cases 1/6 excluded 0\n",
        r.report,
    );
    // Only the golden case reached the engine.
    try t.expectEqual(@as(usize, 1), s.runs);
}

/// The vendored files of the bundled cell: two `.bzl` files that are copied, and a build file, a readme, a nested `.bzl` and another
/// directory's `.bzl` that are not.
const bundle_files = [_][2][]const u8{
    .{ "e2e_util/nano_prelude/prelude.bzl", "# the prelude\n" },
    .{ "e2e_util/nano_prelude/asserts.bzl", "# asserts\n" },
    .{ "e2e_util/nano_prelude/BUCK", "" },
    .{ "e2e_util/nano_prelude/README.md", "" },
    .{ "e2e_util/nano_prelude/deep/more.bzl", "" },
    .{ "e2e_util/other/prelude.bzl", "" },
};
const nano_config = "[cells]\n  root = .\n  nano_prelude = nano_prelude\n[cell_aliases]\n  prelude = nano_prelude\n[external_cells]\n  nano_prelude = bundled\n";
const nano_case = "n\td\ttargets root//:\t0\tstdout\tcontains\tx\tn.rs:1\n";

const nano_root_config = "[cells]\n  root = .\n  nano_prelude = .\n[external_cells]\n  nano_prelude = bundled\n";

fn nanoFiles(comptime config: []const u8) [3][2][]const u8 {
    return .{ .{ "g/d/.buckconfig", config }, .{ "g/d/BUCK", "" }, .{ "g/d/data.txt", "x" } };
}

const nano_all = nanoFiles(nano_config) ++ bundle_files;
const nano_root_all = nanoFiles(nano_root_config) ++ bundle_files;
const nano_missing = nanoFiles(nano_config) ++ [_][2][]const u8{.{ "e2e_util/nano_prelude/README.md", "" }};
const nano_taken = nano_all ++ [_][2][]const u8{.{ "g/d/nano_prelude/asserts.bzl", "" }};

fn names(a: Allocator, entries: []const tree.Entry) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (entries) |e| try out.print(a, "{s};", .{e.name});
    return out.items;
}

test "a case naming the bundled cell is given its vendored .bzl files at the cell's path, and its prelude.bzl is the globals" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const v = try kit.vendored(a, &nano_all);
    const tb = try kit.tablesTree(a, nano_case, "");
    var s: kit.Scripted = .{ .a = a, .out = "x", .watch = "nano_prelude" };
    const r = try kit.runGroup(a, v.tree(), tb.tree(), s.engine_());
    try t.expectEqualStrings("pass n (n.rs:1)\nexcluded as daemon-only: 0\ncases 1/1 excluded 0\n", r.report);
    try t.expectStringStartsWith(s.rules_toml, "build_file_name = \"BUCK\"\nglobals = \"nano_prelude/prelude.bzl\"\n");
    try t.expectEqualStrings("asserts.bzl;prelude.bzl;", try names(a, s.watched));
    try t.expectEqualStrings("# the prelude\n", s.watched_prelude);
    // The vendored tree's other files are not the case's.
    try t.expectEqualStrings(".buckconfig;BUCK;RULES.toml;data.txt;nano_prelude;", try names(a, s.root));
}

test "a bundled cell at the root puts its files beside the data directory's" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const v = try kit.vendored(a, &nano_root_all);
    const tb = try kit.tablesTree(a, nano_case, "");
    var s: kit.Scripted = .{ .a = a, .out = "x" };
    const r = try kit.runGroup(a, v.tree(), tb.tree(), s.engine_());
    try t.expectEqual(@as(usize, 1), r.summary.?.passed);
    try t.expectEqualStrings(".buckconfig;BUCK;RULES.toml;asserts.bzl;data.txt;prelude.bzl;", try names(a, s.root));
}

test "a case naming the bundled cell fails clearly when the vendored files have none, or the data directory has a file of the cell" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const tb = try kit.tablesTree(a, nano_case, "");
    var s: kit.Scripted = .{ .a = a, .out = "x" };
    const missing = try kit.vendored(a, &nano_missing);
    const r = try kit.runGroup(a, missing.tree(), tb.tree(), s.engine_());
    try t.expectEqualStrings(
        "fail n (n.rs:1): .buckconfig:7: nano_prelude = bundled, and the vendored files have no e2e_util/nano_prelude/*.bzl to copy there\n" ++
            "excluded as daemon-only: 0\ncases 0/1 excluded 0\n",
        r.report,
    );
    const taken = try kit.vendored(a, &nano_taken);
    const r2 = try kit.runGroup(a, taken.tree(), tb.tree(), s.engine_());
    try t.expectStringStartsWith(r2.report, "fail n (n.rs:1): nano_prelude/asserts.bzl: the bundled cell's file is in the data directory already\n");
    try t.expectEqual(@as(usize, 0), s.runs);
}

/// The refusal of a run of `vendored_tree` with `tables_tree` (the scripted engine is never reached).
fn refusalOf(a: Allocator, vendored_tree: tree.Tree, tables_tree: tree.Tree) ![]const u8 {
    var s: kit.Scripted = .{ .a = a };
    const r = try kit.runGroup(a, vendored_tree, tables_tree, s.engine_());
    try t.expectEqual(null, r.summary);
    try t.expectEqualStrings("", r.report);
    try t.expectEqual(@as(usize, 0), s.runs);
    return r.refusal;
}

test "a data dir with an unlisted extra file is flagged" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const g = try simpleGroup(a, print_case);
    try g.vendored.addFile("g/d/extra.txt", "x");
    try t.expectEqualStrings(
        "g/d/extra.txt is not pinned in PINS.tsv: every file here is Buck2's, copied byte for byte, and has a row",
        try refusalOf(a, g.vendored.tree(), g.tables.tree()),
    );
}

test "a pinned file that differs, is missing, or is a symlink is refused before any case runs" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const tb = try kit.tablesTree(a, print_case, "");
    var pins: std.ArrayList(u8) = .empty;
    for (kit.group_files) |f| try pins.appendSlice(a, try kit.pinRow(a, f[0], f[1]));

    var changed = try kit.memTree(a, &.{ .{ "PINS.tsv", pins.items }, kit.group_files[0], kit.group_files[2] });
    try changed.addFile("g/d/TARGETS.fixture", "print(\"print mf\")\n");
    try t.expectEqualStrings(
        try std.fmt.allocPrint(a, "g/d/TARGETS.fixture has sha256 {s}, and PINS.tsv:2 pins {s}: it is not the upstream file", .{
            &std.fmt.bytesToHex(tree.sha256("print(\"print mf\")\n"), .lower),
            &std.fmt.bytesToHex(tree.sha256(kit.group_files[1][1]), .lower),
        }),
        try refusalOf(a, changed.tree(), tb.tree()),
    );

    const gone = try kit.memTree(a, &.{ .{ "PINS.tsv", try std.mem.concat(a, u8, &.{ pins.items, try kit.pinRow(a, "g/d/gone", "") }) }, kit.group_files[0], kit.group_files[1], kit.group_files[2] });
    try t.expectEqualStrings("PINS.tsv:4 pins g/d/gone, which is not in the directory", try refusalOf(a, gone.tree(), tb.tree()));

    // A `-` row pins a file that is not copied: its absence is not refused.
    const dash = try std.mem.concat(a, u8, &.{ pins.items, "-\to/r:x\t", "0" ** 40, "\t", "0" ** 64, "\t1\n" });
    const with_dash = try kit.memTree(a, &.{ .{ "PINS.tsv", dash }, kit.group_files[0], kit.group_files[1], kit.group_files[2] });
    var s: kit.Scripted = .{ .a = a };
    try t.expectEqual(@as(usize, 1), (try kit.runGroup(a, with_dash.tree(), tb.tree(), s.engine_())).summary.?.passed);

    const linked = try kit.vendored(a, &kit.group_files);
    try linked.addSymlink("g/d/link", "TARGETS.fixture");
    try t.expectEqualStrings("g/d/link is a symlink: the data holds files and directories only", try refusalOf(a, linked.tree(), tb.tree()));
}

test "a table or directory that cannot be read is refused, naming it" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const g = try simpleGroup(a, print_case);
    const empty = try kit.memTree(a, &.{});
    try t.expectStringStartsWith(try refusalOf(a, empty.tree(), g.tables.tree()), "cannot read PINS.tsv: ");
    const no_cases = try kit.memTree(a, &.{.{ "exclusions.tsv", "" }});
    try t.expectStringStartsWith(try refusalOf(a, g.vendored.tree(), no_cases.tree()), "cannot read cases.tsv: ");
    const no_exclusions = try kit.memTree(a, &.{.{ "cases.tsv", print_case }});
    try t.expectStringStartsWith(try refusalOf(a, g.vendored.tree(), no_exclusions.tree()), "cannot read exclusions.tsv: ");
    var unlistable: kit.Broken = .{ .inner = g.vendored.tree(), .broken = "g/d" };
    try t.expectEqualStrings("g/d cannot be read", try refusalOf(a, unlistable.tree_(), g.tables.tree()));
    var unreadable: kit.Broken = .{ .inner = g.vendored.tree(), .broken = "g/d/.buckconfig" };
    try t.expectEqualStrings("g/d/.buckconfig cannot be read", try refusalOf(a, unreadable.tree_(), g.tables.tree()));
}

test "the tables are refused: a malformed row, no case, an id in both tables, an unknown data directory, a missing golden" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const v = try kit.vendored(a, &kit.group_files);
    const refusals = [_]struct { cases: []const u8, exclusions: []const u8, want: []const u8 }{
        .{ .cases = "p\n", .exclusions = "", .want = "cases.tsv:2: 1 fields, want 8, separated by tabs" },
        .{ .cases = print_case, .exclusions = "x\n", .want = "exclusions.tsv:2: 1 fields, want 3, separated by tabs" },
        .{ .cases = "", .exclusions = exclusions, .want = "cases.tsv has no case" },
        .{ .cases = print_case, .exclusions = "p\tp.rs:1\tdaemon-only\n", .want = "exclusions.tsv:2: p is the id of cases.tsv:2" },
        .{ .cases = "p\tnope\ttargets\t0\tstdout\tlacks\tx\tp.rs:1\n", .exclusions = "", .want = "cases.tsv:2: nope is no data directory of g" },
        // A directory is matched with its `/`: `d/gold` is not the start of `d/golden`.
        .{ .cases = "p\td/gold\ttargets\t0\tstdout\tlacks\tx\tp.rs:1\n", .exclusions = "", .want = "cases.tsv:2: d/gold is no data directory of g" },
        .{ .cases = "p\td\ttargets\t0\tstdout\tgolden\tgolden/none.txt\tp.rs:1\n", .exclusions = "", .want = "cases.tsv:2: the golden golden/none.txt is not in d" },
    };
    for (refusals) |r| {
        const tb = try kit.tablesTree(a, r.cases, r.exclusions);
        try t.expectEqualStrings(r.want, try refusalOf(a, v.tree(), tb.tree()));
    }
}

test "a group run answers OutOfMemory, never a wrong report, when an allocation fails" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const v = try kit.vendored(a, &failing_files);
    const tb = try kit.tablesTree(a, failing_cases, exclusions);
    var fa = kit.Failing.init();
    defer fa.deinit();
    while (true) {
        var s: kit.Scripted = .{ .a = a, .out = "print me\n" };
        const r = kit.runGroup(fa.allocator(), v.tree(), tb.tree(), s.engine_()) catch continue;
        try t.expect(std.mem.endsWith(u8, r.report, "\ncases 1/6 excluded 2\n"));
        break;
    }
}

const Program = struct { code: u8, err: []const u8, sys: *kit.FakeSys };

/// Runs the program with `argv` over the machine where `v` and `t` are the trees, `vendored` and `tables`.
fn program(a: Allocator, argv: []const []const u8, v: tree.Tree, tb: tree.Tree, s: *kit.Scripted, fail_write: bool) !Program {
    const sys = try a.create(kit.FakeSys);
    sys.* = .{ .a = a, .paths = &.{ "vendored", "tables" }, .trees = try a.dupe(tree.Tree, &.{ v, tb }), .fail_write = fail_write };
    var err: std.Io.Writer.Allocating = .init(a);
    const code = runner.entry(a, t.allocator, argv, sys.sys(), s.engine_(), &err.writer);
    return .{ .code = code, .err = err.written(), .sys = sys };
}

const argv_ok = [_][]const u8{ "--vendored", "vendored", "--tables", "tables", "--group", "g", "--out", "report.txt" };

test "the program writes the report to --out and exits 0 when every case passes; else the report to stderr, exit 1" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const g = try simpleGroup(a, print_case);
    var pass: kit.Scripted = .{ .a = a };
    const ok = try program(a, &argv_ok, g.vendored.tree(), g.tables.tree(), &pass, false);
    try t.expectEqual(runner.exit_pass, ok.code);
    try t.expectEqualStrings("", ok.err);
    try t.expectEqualStrings("report.txt", ok.sys.written_path);
    try t.expect(std.mem.endsWith(u8, ok.sys.written, "\ncases 1/1 excluded 2\n"));
    var stub: kit.Scripted = .{ .a = a, .code = 1 };
    const failed = try program(a, &argv_ok, g.vendored.tree(), g.tables.tree(), &stub, false);
    try t.expectEqual(runner.exit_fail, failed.code);
    try t.expectStringStartsWith(failed.err, "fail p (p.rs:1): exit 1, want 0\n");
    try t.expect(std.mem.endsWith(u8, failed.err, "\ncases 0/1 excluded 2\n"));
    try t.expectEqualStrings("", failed.sys.written);
    // The flags in another order are the same command.
    const reordered = [_][]const u8{ "--out", "r", "--group", "g", "--tables", "tables", "--vendored", "vendored" };
    try t.expectEqual(runner.exit_pass, (try program(a, &reordered, g.vendored.tree(), g.tables.tree(), &pass, false)).code);
}

test "the program refuses a malformed command line, a directory it cannot open, refused data, and a report it cannot write: exit 2" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const g = try simpleGroup(a, print_case);
    var s: kit.Scripted = .{ .a = a };
    const u = runner.usage_text;
    const cases = [_]struct { argv: []const []const u8, want: []const u8 }{
        .{ .argv = &.{ "--x", "y" }, .want = "buck2_cases: unknown argument --x\n" ++ u },
        .{ .argv = argv_ok[0..7], .want = "buck2_cases: no value for --out\n" ++ u },
        .{ .argv = &(argv_ok ++ [_][]const u8{ "--group", "h" }), .want = "buck2_cases: given twice: --group\n" ++ u },
        .{ .argv = argv_ok[0..6], .want = "buck2_cases: missing --out\n" ++ u },
        .{ .argv = &.{}, .want = "buck2_cases: missing --vendored\n" ++ u },
        .{ .argv = &.{ "--vendored", "nope", "--tables", "tables", "--group", "g", "--out", "o" }, .want = "buck2_cases: cannot open nope: FileNotFound\n" },
        .{ .argv = &.{ "--vendored", "vendored", "--tables", "nope", "--group", "g", "--out", "o" }, .want = "buck2_cases: cannot open nope: FileNotFound\n" },
        .{ .argv = &.{ "--vendored", "vendored", "--tables", "tables", "--group", "other", "--out", "o" }, .want = "buck2_cases: cases.tsv:2: d is no data directory of other\n" },
    };
    for (cases) |c| {
        const r = try program(a, c.argv, g.vendored.tree(), g.tables.tree(), &s, false);
        try t.expectEqual(runner.exit_error, r.code);
        try t.expectEqualStrings(c.want, r.err);
        try t.expectEqualStrings("", r.sys.written);
    }
    const unwritable = try program(a, &argv_ok, g.vendored.tree(), g.tables.tree(), &s, true);
    try t.expectEqual(runner.exit_error, unwritable.code);
    try t.expectEqualStrings("buck2_cases: cannot write report.txt: AccessDenied\n", unwritable.err);
}

test "the program's exits do not depend on an error stream that refuses its writes" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const g = try simpleGroup(a, print_case);
    var sys: kit.FakeSys = .{ .a = a, .paths = &.{ "vendored", "tables" }, .trees = &.{ g.vendored.tree(), g.tables.tree() } };
    var no_room: [0]u8 = undefined;
    var full: std.Io.Writer = .fixed(&no_room);
    var s: kit.Scripted = .{ .a = a };
    try t.expectEqual(runner.exit_error, runner.entry(a, t.allocator, &.{"--x"}, sys.sys(), s.engine_(), &full));
    var stub: kit.Scripted = .{ .a = a, .code = 1 };
    try t.expectEqual(runner.exit_fail, runner.entry(a, t.allocator, &argv_ok, sys.sys(), stub.engine_(), &full));
}

test "the program answers exit 2, out of memory, when an allocation fails, and otherwise passes" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const g = try simpleGroup(a, print_case);
    var fa = kit.Failing.init();
    defer fa.deinit();
    while (true) {
        var sys: kit.FakeSys = .{ .a = a, .paths = &.{ "vendored", "tables" }, .trees = &.{ g.vendored.tree(), g.tables.tree() } };
        var s: kit.Scripted = .{ .a = a };
        var err: std.Io.Writer.Allocating = .init(a);
        const code = runner.entry(fa.allocator(), t.allocator, &argv_ok, sys.sys(), s.engine_(), &err.writer);
        if (code == runner.exit_error) {
            try t.expectEqualStrings("buck2_cases: out of memory\n", err.written());
            continue;
        }
        try t.expectEqual(runner.exit_pass, code);
        break;
    }
}
