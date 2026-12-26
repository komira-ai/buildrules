//! A group run over trees in memory with a scripted engine: the report line by line, each way a case fails, the copy the engine is given,
//! each refusal of the pinned files and the tables; and the program's command line, its exits and where its report goes.

const std = @import("std");
const t = std.testing;
const Allocator = std.mem.Allocator;
const runner = @import("runner.zig");
const tree = runner.tree;
const engine = runner.engine;
const kit = @import("kit_test.zig");

const print_case = "p\td\ttargets root//:\t-\t0\tstdout\tlacks\tprint me\tp.rs:1\n";
const exclusions = "x::daemon\tx.rs:5\tdaemon-only\tit restarts the daemon\nx::build\tx.rs:9\tlater:build\tthe engine has no `build` over a tree\n";

/// The group most tests run: `group_files` pinned, the case `p`, and two exclusions.
fn simpleGroup(a: Allocator, cases: []const u8) !struct { vendored: *tree.MemTree, tables: *tree.MemTree } {
    return .{ .vendored = try kit.vendored(a, &kit.group_files), .tables = try kit.tablesTree(a, cases, exclusions) };
}

test "a passing case, then each exclusion with its reason and why, the count of each reason and the totals" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const g = try simpleGroup(a, print_case);
    var s: kit.Scripted = .{ .a = a, .out = "[\n\n]\n" };
    const r = try kit.runGroup(a, g.vendored.tree(), g.tables.tree(), s.engine_());
    try t.expectEqualStrings(
        "pass p (p.rs:1)\n" ++
            "excluded x::daemon (x.rs:5): daemon-only: it restarts the daemon\n" ++
            "excluded x::build (x.rs:9): later:build: the engine has no `build` over a tree\n" ++
            "excluded as daemon-only: 1\n" ++
            "excluded as later:build: 1\n" ++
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
    try t.expect(std.mem.indexOf(u8, r.report, "\nexcluded x::build (x.rs:9): later:build: the engine has no `build` over a tree\n") != null);
    try t.expect(std.mem.indexOf(u8, r.report, "\nexcluded x::daemon (x.rs:5): daemon-only: it restarts the daemon\n") != null);
    // An excluded test is never run: the engine ran once, for the one case.
    try t.expectEqual(@as(usize, 1), s.runs);
}

test "the engine is given a copy of the data directory: the build file also at BUCK, RULES.toml beside it, the translated command" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const g = try simpleGroup(a, print_case);
    var s: kit.Scripted = .{ .a = a };
    _ = try kit.runGroup(a, g.vendored.tree(), g.tables.tree(), s.engine_());
    try t.expectEqualStrings("build_file_name = \"BUCK\"\n\n[cells]\n\"root\" = \".\"\n", s.rules_toml);
    const want = [_][]const u8{ ".buckconfig", "BUCK", "RULES.toml", "TARGETS.fixture", "golden" };
    try t.expectEqual(want.len, s.root.len);
    for (want, s.root) |w, e| try t.expectEqualStrings(w, e.name);
    try t.expectEqual(@as(usize, 2), s.args.len);
    try t.expectEqualStrings("--json", s.args[0]);
    try t.expectEqualStrings("root//:", s.args[1]);
}

test "a uquery case runs over the graph in memory, then over the stored graph, and passes only when both answer what it expects" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const g = try simpleGroup(a, "u\td\tuquery //:\t-\t0\tstdout\tcontains\troot//:a\tu.rs:2\n" ++ "q\td\tquery //:\t-\t0\tstdout\tcontains\troot//:a\tu.rs:3\n");
    var both: kit.Scripted = .{ .a = a, .out = "root//:a\n" };
    const passed = try kit.runGroup(a, g.vendored.tree(), g.tables.tree(), both.engine_());
    try t.expectStringStartsWith(passed.report, "pass u (u.rs:2)\npass q (u.rs:3)\n");
    try t.expectEqual(@as(usize, 4), both.runs);
    try t.expectEqualSlices(engine.Over, &.{ .memory, .stored, .memory, .stored }, &both.overs);
    // The stored graph answering otherwise fails the case, naming that graph.
    var stored: kit.Scripted = .{ .a = a, .out = "root//:a\n", .stored_out = "root//:b\n" };
    const r = try kit.runGroup(a, g.vendored.tree(), g.tables.tree(), stored.engine_());
    try t.expectStringStartsWith(r.report, "fail u (u.rs:2): over the graph stored: stdout does not contain `root//:a`\n");
    // The graph in memory failing fails the case without a run over the stored graph.
    var memory: kit.Scripted = .{ .a = a, .out = "root//:b\n" };
    const m = try kit.runGroup(a, g.vendored.tree(), g.tables.tree(), memory.engine_());
    try t.expectStringStartsWith(m.report, "fail u (u.rs:2): over the graph memory: stdout does not contain `root//:a`\n");
    try t.expectEqual(@as(usize, 2), memory.runs);
    // Any other verb runs once.
    const other = try simpleGroup(a, print_case);
    var once: kit.Scripted = .{ .a = a };
    _ = try kit.runGroup(a, other.vendored.tree(), other.tables.tree(), once.engine_());
    try t.expectEqual(@as(usize, 1), once.runs);
}

test "the runner fails a case whose expected text differs by one character" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const g = try simpleGroup(a, "c\td\ttargets root//:\t-\t0\tstdout\tcontains\troot//:hellp\tc.rs:3\n" ++
        "e\td\ttargets root//:\t-\t0\tstdout\texact\troot//:hello\\n\\n\tc.rs:4\n" ++
        "k\td\ttargets root//:\t-\t0\tstdout\tcontains\troot//:hello\tc.rs:5\n");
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
    const g = try simpleGroup(a, print_case ++ "q2\td\ttargets root//:\t-\t0\tstderr\tcontains\tx\tp.rs:3\n");
    var s: kit.Scripted = .{ .a = a, .code = 1, .err = "boom\n" };
    const r = try kit.runGroup(a, g.vendored.tree(), g.tables.tree(), s.engine_());
    try t.expectEqual(runner.Summary{ .passed = 0, .cases = 2, .excluded = 2 }, r.summary.?);
    try t.expectEqualStrings(
        "fail p (p.rs:1): exit 1, want 0 (stderr: boom)\n" ++
            "fail q2 (p.rs:3): exit 1, want 0 (stderr: boom)\n" ++
            "excluded x::daemon (x.rs:5): daemon-only: it restarts the daemon\n" ++
            "excluded x::build (x.rs:9): later:build: the engine has no `build` over a tree\n" ++
            "excluded as daemon-only: 1\n" ++
            "excluded as later:build: 1\n" ++
            "cases 0/2 excluded 2\n",
        r.report,
    );
}

test "a case that wants any nonzero exit passes on an engine that exits 1, its stream still read" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const g = try simpleGroup(a, "q\td\ttargets root//:\t-\tnonzero\tstderr\tcontains\tboom\tp.rs:2\n" ++
        "r\td\ttargets root//:\t-\tnonzero\tstderr\tcontains\tbang\tp.rs:4\n");
    var s: kit.Scripted = .{ .a = a, .code = 1, .err = "boom\n" };
    const r = try kit.runGroup(a, g.vendored.tree(), g.tables.tree(), s.engine_());
    try t.expectStringStartsWith(r.report, "pass q (p.rs:2)\nfail r (p.rs:4): stderr does not contain `bang`\n");
}

test "a build is judged in the fake sandbox, then in the Linux one, the default outputs it made read; a build that could not run fails whatever the case expects (defect: a sandbox's error passed as a build failure)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const cases = "o\td\tbuild //:t\t-\t0\toutput://:t\texact\thi\tb.rs:1\n" ++
        "m\td\tbuild //:t\t-\t0\tmode:root//:t\texact\t755\tb.rs:2\n" ++
        "x\td\tbuild //:t\t-\t0\toutput://:other\texact\thi\tb.rs:3\n";
    const g = try simpleGroup(a, cases);
    var s: kit.Scripted = .{ .a = a, .output = .{ .path = "buck-out/t", .what = .{ .file = .{ .mode = 0o755, .bytes = "hi" } } } };
    const r = try kit.runGroup(a, g.vendored.tree(), g.tables.tree(), s.engine_());
    try t.expectStringStartsWith(r.report, "pass o (b.rs:1)\npass m (b.rs:2)\nfail x (b.rs:3): in the fake sandbox: the build made no target //:other\n");
    try t.expectEqual(@as(usize, 5), s.runs);
    try t.expectEqualSlices(runner.engine.Sandbox, &.{ .fake, .linux, .fake, .linux }, &s.sandboxes);

    // A build that could not run: whatever the case expects, its sandbox's error is no failure of the build.
    const cases2 = "n\td\tbuild root//:x\t-\tnonzero\t-\texit\t-\tb.rs:1\n" ++
        "p\td\taudit providers root//:x\t-\tnonzero\t-\texit\t-\tb.rs:3\n";
    const g2 = try simpleGroup(a, cases2);
    var s2: kit.Scripted = .{ .a = a, .code = runner.engine.exit_error, .err = "cannot open the sandbox: NoLinuxSandbox\n" };
    const r2 = try kit.runGroup(a, g2.vendored.tree(), g2.tables.tree(), s2.engine_());
    try t.expectStringStartsWith(r2.report, "fail n (b.rs:1): in the fake sandbox: the build could not run: cannot open the sandbox: NoLinuxSandbox\npass p (b.rs:3)\n");
    // The audit, the last command, was the engine's analyze with the arguments after `providers`.
    try t.expectEqual(@as(usize, 2), s2.runs);
    try t.expectEqual(@as(usize, 1), s2.args.len);
    try t.expectEqualStrings("root//:x", s2.args[0]);
}

test "with no Linux sandbox a build case runs in the fake sandbox alone and the report says why; a group with no build says nothing (defect: a machine without user namespaces failed every build, or skipped it silently)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const g = try simpleGroup(a, "o\td\tbuild //:t\t-\t0\t-\texit\t-\tb.rs:1\n");
    var s: kit.Scripted = .{ .a = a };
    const r = try kit.runGroupWith(a, g.vendored.tree(), g.tables.tree(), s.engine_(), null);
    try t.expectStringStartsWith(r.report, "pass o (b.rs:1)\nno Linux sandbox: no Linux sandbox was given; each build case ran in the fake sandbox alone\nexcluded ");
    try t.expectEqual(@as(usize, 1), s.runs);
    try t.expectEqual(runner.engine.Sandbox.fake, s.sandboxes[0]);
    const q = try simpleGroup(a, print_case);
    const none = try kit.runGroupWith(a, q.vendored.tree(), q.tables.tree(), s.engine_(), null);
    try t.expect(std.mem.indexOf(u8, none.report, "no Linux sandbox") == null);

    // The program on a machine without user namespaces: the group passes, its report saying why the builds ran in one sandbox.
    var sys: kit.FakeSys = .{ .a = a, .paths = &.{ "vendored", "tables" }, .trees = &.{ g.vendored.tree(), g.tables.tree() }, .linux_error = error.NoUserNamespaces };
    var err: std.Io.Writer.Allocating = .init(a);
    try t.expectEqual(runner.exit_pass, runner.entry(a, t.allocator, &argv_ok, sys.sys(), s.engine_(), &err.writer));
    try t.expect(std.mem.indexOf(u8, sys.written, "no Linux sandbox: " ++ runner.no_user_namespaces ++ "; each build case ran in the fake sandbox alone\n") != null);
}

/// A group with one case for each way a case fails without the engine's answer being judged, and a golden case.
const failing_files = kit.group_files ++ [_][2][]const u8{
    .{ "bundled/nano/prelude.bzl", "stub = 1\n" },
    .{ "bundled/nano/sub/defs.bzl", "" },
    .{ "bundled/other/x.bzl", "" },
    .{ "g/bund/.buckconfig", "[cells]\nroot = .\nnano = some/nano\n[cell_aliases]\nprelude = nano\n[external_cells]\nnano = bundled\n" },
    .{ "g/taken/.buckconfig", "[cells]\nroot = .\nnano = nano\n[external_cells]\nnano = bundled\n" },
    .{ "g/taken/nano/prelude.bzl", "" },
    .{ "g/nobc/BUCK", "" },
    .{ "g/bad/.buckconfig", "[cells]\nroot = .\n[buck2]\nx = 1\n" },
    .{ "g/both/.buckconfig", kit.buckconfig },
    .{ "g/both/BUCK", "" },
    .{ "g/both/TARGETS.fixture", "" },
    .{ "g/rules/.buckconfig", "[cells]\nroot = .\n" },
    .{ "g/rules/RULES.toml", "" },
};
const failing_cases =
    "gold\td\ttargets root//:\t-\t0\tstdout\tgolden\tgolden/out.golden.txt\tf.rs:1\n" ++
    "verb\td\trun root//:\t-\t0\tstdout\tcontains\tx\tf.rs:2\n" ++
    "nobc\tnobc\ttargets //:\t-\t0\tstdout\tcontains\tx\tf.rs:3\n" ++
    "bad\tbad\ttargets //:\t-\t0\tstdout\tcontains\tx\tf.rs:4\n" ++
    "both\tboth\ttargets //:\t-\t0\tstdout\tcontains\tx\tf.rs:5\n" ++
    "rules\trules\ttargets //:\t-\t0\tstdout\tcontains\tx\tf.rs:6\n" ++
    "setup\td\ttargets root//:\t.buckconfig+=[project]\\nignore = q\\n\t0\tstdout\tcontains\tprint me\tf.rs:7\n" ++
    "bund\tbund\ttargets root//:\t-\t0\t-\texit\t-\tf.rs:8\n" ++
    "taken\ttaken\ttargets root//:\t-\t0\t-\texit\t-\tf.rs:9\n";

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
            "fail verb (f.rs:2): the engine has no `run` over a tree\n" ++
            "fail nobc (f.rs:3): the data directory has no .buckconfig\n" ++
            "fail bad (f.rs:4): .buckconfig:4: [buck2] has no RULES.toml translation\n" ++
            "fail both (f.rs:5): BUCK is in the data directory already: the copy writes RULES.toml, copies each build file to BUCK and puts each bundled cell at its path\n" ++
            "fail rules (f.rs:6): RULES.toml is in the data directory already: the copy writes RULES.toml, copies each build file to BUCK and puts each bundled cell at its path\n" ++
            "pass setup (f.rs:7)\n" ++
            "pass bund (f.rs:8)\n" ++
            "fail taken (f.rs:9): nano/prelude.bzl is in the data directory already: the copy writes RULES.toml, copies each build file to BUCK and puts each bundled cell at its path\n" ++
            "cases 3/9 excluded 0\n",
        r.report,
    );
    // Only the golden, setup and bundled cases reached the engine.
    try t.expectEqual(@as(usize, 3), s.runs);
}

test "the setup is made in the copy before the translation: a file appended to, a file written, a file added" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const v = try kit.vendored(a, &kit.group_files);
    const appended = try kit.tablesTree(a, "s\td\ttargets root//:\t.buckconfig+=[project]\\nignore = a}\\n\t0\t-\texit\t-\ts.rs:1\n", "");
    var s: kit.Scripted = .{ .a = a, .probe = ".buckconfig" };
    _ = try kit.runGroup(a, v.tree(), appended.tree(), s.engine_());
    try t.expectEqualStrings("build_file_name = \"BUCK\"\nignore = [\"a}\"]\n\n[cells]\n\"root\" = \".\"\n", s.rules_toml);
    try t.expectEqualStrings(kit.buckconfig ++ "[project]\nignore = a}\n", s.probed);
    const written = try kit.tablesTree(a, "s\td\ttargets root//:\tTARGETS.fixture=x = 1\t0\t-\texit\t-\ts.rs:1\n", "");
    var w: kit.Scripted = .{ .a = a, .probe = "BUCK" };
    _ = try kit.runGroup(a, v.tree(), written.tree(), w.engine_());
    try t.expectEqualStrings("x = 1", w.probed);
    const added = try kit.tablesTree(a, "s\td\ttargets root//:\tsub/new.txt+=hi\t0\t-\texit\t-\ts.rs:1\n", "");
    var n: kit.Scripted = .{ .a = a, .probe = "sub/new.txt" };
    _ = try kit.runGroup(a, v.tree(), added.tree(), n.engine_());
    try t.expectEqualStrings("hi", n.probed);
    // The vendored files are not changed: the next case reads them as pinned.
    try t.expectEqual(@as(usize, 1), (try kit.runGroup(a, v.tree(), (try kit.tablesTree(a, print_case, "")).tree(), n.engine_())).summary.?.passed);
}

test "a bundled cell's files are copied to the cell's path, and its prelude.bzl is the globals" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const v = try kit.vendored(a, &failing_files);
    const tb = try kit.tablesTree(a, "bund\tbund\ttargets root//:\t-\t0\t-\texit\t-\tf.rs:8\n", "");
    var s: kit.Scripted = .{ .a = a, .probe = "some/nano/sub/defs.bzl" };
    const r = try kit.runGroup(a, v.tree(), tb.tree(), s.engine_());
    try t.expectEqualStrings("pass bund (f.rs:8)\ncases 1/1 excluded 0\n", r.report);
    try t.expectEqualStrings("", s.probed_failure);
    try t.expectStringStartsWith(s.rules_toml, "build_file_name = \"BUCK\"\nglobals = \"some/nano/prelude.bzl\"\n");
    // Only the cell the .buckconfig names is copied.
    var other: kit.Scripted = .{ .a = a, .probe = "some/other/x.bzl" };
    _ = try kit.runGroup(a, v.tree(), tb.tree(), other.engine_());
    try t.expect(other.probed_failure.len > 0);
}

test "a group whose every test is excluded has no case, runs nothing and passes" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const g = try simpleGroup(a, "");
    var s: kit.Scripted = .{ .a = a };
    const r = try kit.runGroup(a, g.vendored.tree(), g.tables.tree(), s.engine_());
    try t.expectEqual(runner.Summary{ .passed = 0, .cases = 0, .excluded = 2 }, r.summary.?);
    try t.expectEqualStrings(
        "excluded x::daemon (x.rs:5): daemon-only: it restarts the daemon\n" ++
            "excluded x::build (x.rs:9): later:build: the engine has no `build` over a tree\n" ++
            "excluded as daemon-only: 1\n" ++
            "excluded as later:build: 1\n" ++
            "cases 0/0 excluded 2\n",
        r.report,
    );
    try t.expectEqual(@as(usize, 0), s.runs);
}

test "the counts of the reasons follow the closed list's order, whatever the order of the rows" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const v = try kit.vendored(a, &kit.group_files);
    const rows = "a\ta.rs:1\tlater:targets\tw\nb\tb.rs:1\trage/log-only\tw\nc\tc.rs:1\tlater:query\tw\nd\td.rs:1\tconsole-only\tw\ne\te.rs:1\tlater:query\tw\n";
    var s: kit.Scripted = .{ .a = a };
    const r = try kit.runGroup(a, v.tree(), (try kit.tablesTree(a, "", rows)).tree(), s.engine_());
    try t.expect(std.mem.endsWith(u8, r.report, "excluded as console-only: 1\nexcluded as rage/log-only: 1\nexcluded as later:query: 2\nexcluded as later:targets: 1\ncases 0/0 excluded 5\n"));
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

test "the tables are refused: a malformed row, no row at all, an id in both tables, an unknown data directory, a missing golden" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const v = try kit.vendored(a, &kit.group_files);
    const refusals = [_]struct { cases: []const u8, exclusions: []const u8, want: []const u8 }{
        .{ .cases = "p\n", .exclusions = "", .want = "cases.tsv:2: 1 fields, want 9, separated by tabs" },
        .{ .cases = print_case, .exclusions = "x\n", .want = "exclusions.tsv:2: 1 fields, want 4, separated by tabs" },
        .{ .cases = "", .exclusions = "", .want = "the tables of g have no row: every test of the group is a case or an exclusion" },
        .{ .cases = print_case, .exclusions = "p\tp.rs:1\tdaemon-only\tw\n", .want = "exclusions.tsv:2: p is the id of cases.tsv:2" },
        .{ .cases = "p\tnope\ttargets\t-\t0\tstdout\tlacks\tx\tp.rs:1\n", .exclusions = "", .want = "cases.tsv:2: nope is no data directory of g" },
        // A directory is matched with its `/`: `d/gold` is not the start of `d/golden`.
        .{ .cases = "p\td/gold\ttargets\t-\t0\tstdout\tlacks\tx\tp.rs:1\n", .exclusions = "", .want = "cases.tsv:2: d/gold is no data directory of g" },
        .{ .cases = "p\td\ttargets\t-\t0\tstdout\tgolden\tgolden/none.txt\tp.rs:1\n", .exclusions = "", .want = "cases.tsv:2: the golden golden/none.txt is not in d" },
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
    var whole: kit.Scripted = .{ .a = a, .out = "print me\n" };
    const want = (try kit.runGroup(a, v.tree(), tb.tree(), whole.engine_())).report;
    try t.expect(std.mem.endsWith(u8, want, "\ncases 3/9 excluded 2\n"));
    var fa = kit.Failing.init();
    defer fa.deinit();
    while (true) {
        var s: kit.Scripted = .{ .a = a, .out = "print me\n" };
        // The report is written to memory from the same allocator: its failure is the writer's WriteFailed.
        const r = kit.runGroup(fa.allocator(), v.tree(), tb.tree(), s.engine_()) catch |e| {
            try t.expect(e == error.OutOfMemory or e == error.WriteFailed);
            continue;
        };
        // The first run with memory enough is the whole report, line for line: no failure was taken for another answer.
        try t.expectEqualStrings(want, r.report);
        break;
    }
}

test "a group of uquery cases with a build file and a .buckconfig of a subdirectory and a file added answers OutOfMemory, never a wrong report, when an allocation fails" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // The data directory `c` has the cell `sub`, whose own .buckconfig names the build file, as the root's does.
    const v = try kit.vendored(a, &[_][2][]const u8{
        .{ "g/c/.buckconfig", "[cells]\n  root = .\n  sub = sub\n\n[buildfile]\n  name = TARGETS.fixture\n" },
        .{ "g/c/TARGETS.fixture", "" },
        .{ "g/c/sub/.buckconfig", "[buildfile]\n  name = TARGETS.fixture\n" },
        .{ "g/c/sub/TARGETS.fixture", "" },
    });
    const cases =
        "uq\tc\tuquery root//:\t-\t0\tstdout\tcontains\tprint me\tf.rs:1\n" ++
        "uqf\tc\tuquery root//:\t-\t0\tstdout\tcontains\tnope\tf.rs:2\n" ++
        "add\tc\ttargets root//:\tsub/new.txt+=hi\t0\tstdout\tcontains\tprint me\tf.rs:3\n";
    const tb = try kit.tablesTree(a, cases, "");
    var whole: kit.Scripted = .{ .a = a, .out = "print me\n" };
    const want = (try kit.runGroup(a, v.tree(), tb.tree(), whole.engine_())).report;
    try t.expectEqualStrings(
        "pass uq (f.rs:1)\n" ++
            "fail uqf (f.rs:2): over the graph memory: stdout does not contain `nope`\n" ++
            "pass add (f.rs:3)\n" ++
            "cases 2/3 excluded 0\n",
        want,
    );
    var fa = kit.Failing.init();
    defer fa.deinit();
    while (true) {
        var s: kit.Scripted = .{ .a = a, .out = "print me\n" };
        const r = kit.runGroup(fa.allocator(), v.tree(), tb.tree(), s.engine_()) catch |e| {
            try t.expect(e == error.OutOfMemory or e == error.WriteFailed);
            continue;
        };
        try t.expectEqualStrings(want, r.report);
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

const argv_ok = [_][]const u8{ "--vendored", "vendored", "--tables", "tables", "--group", "g", "--out", "report.txt", "--toolbox", "toolbox", "--scratch", "scratch" };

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
    const reordered = [_][]const u8{ "--scratch", "s", "--out", "r", "--group", "g", "--toolbox", "tb", "--tables", "tables", "--vendored", "vendored" };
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
        .{ .argv = &.{ "--vendored", "nope", "--tables", "tables", "--group", "g", "--out", "o", "--toolbox", "tb", "--scratch", "s" }, .want = "buck2_cases: cannot open nope: FileNotFound\n" },
        .{ .argv = &.{ "--vendored", "vendored", "--tables", "nope", "--group", "g", "--out", "o", "--toolbox", "tb", "--scratch", "s" }, .want = "buck2_cases: cannot open nope: FileNotFound\n" },
        .{ .argv = &.{ "--vendored", "vendored", "--tables", "tables", "--group", "other", "--out", "o", "--toolbox", "tb", "--scratch", "s" }, .want = "buck2_cases: cases.tsv:2: d is no data directory of other\n" },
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
    // The toolbox is handed to the machine's Linux sandbox as given; one it refuses is the program's refusal.
    try t.expectEqualStrings("toolbox", unwritable.sys.toolbox);
    try t.expectEqualStrings("scratch", unwritable.sys.scratch);
    var no_linux: kit.FakeSys = .{ .a = a, .paths = &.{ "vendored", "tables" }, .trees = &.{ g.vendored.tree(), g.tables.tree() }, .linux_error = error.FileNotFound };
    var err: std.Io.Writer.Allocating = .init(a);
    try t.expectEqual(runner.exit_error, runner.entry(a, t.allocator, &argv_ok, no_linux.sys(), s.engine_(), &err.writer));
    try t.expectEqualStrings("buck2_cases: cannot use the toolbox toolbox: FileNotFound\n", err.written());
    try t.expectEqualStrings("", no_linux.written);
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

test "a group of build cases with no Linux sandbox answers OutOfMemory, never a wrong report, when an allocation fails: a pass, a failure in the fake sandbox, a build that could not run" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const groups = [_]struct { cases: []const u8, code: u8 }{
        .{ .cases = "o\td\tbuild //:t\t-\t0\t-\texit\t-\tb.rs:1\nf\td\tbuild //:t\t-\t0\tstdout\tcontains\tnope\tb.rs:2\n", .code = 0 },
        .{ .cases = "e\td\tbuild //:t\t-\t0\t-\texit\t-\tb.rs:3\n", .code = runner.engine.exit_error },
    };
    for (groups) |gr| {
        const g = try simpleGroup(a, gr.cases);
        var whole: kit.Scripted = .{ .a = a, .code = gr.code, .err = "no sandbox\n" };
        const want = (try kit.runGroupWith(a, g.vendored.tree(), g.tables.tree(), whole.engine_(), null)).report;
        try t.expect(std.mem.indexOf(u8, want, "no Linux sandbox: ") != null);
        var fa = kit.Failing.init();
        defer fa.deinit();
        while (fa.i < 1_000_000) {
            var s: kit.Scripted = .{ .a = a, .code = gr.code, .err = "no sandbox\n" };
            const r = kit.runGroupWith(fa.allocator(), g.vendored.tree(), g.tables.tree(), s.engine_(), null) catch |e| {
                try t.expect(e == error.OutOfMemory or e == error.WriteFailed);
                continue;
            };
            try t.expectEqualStrings(want, r.report);
            break;
        } else return error.TestNeverHadMemoryEnough;
    }
}
