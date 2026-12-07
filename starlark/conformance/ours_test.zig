//! `--mode ours` (ours.zig): the second suite, the scripts that follow starlark-rust's Rust tests, read from PORTED.tsv, checked, split and
//! run as the interpreter contract says; the report and its exit status; every refusal of the table, of a script's header and of a module
//! chunk; and the repository's own suite, starlark/tests/ours, whose every script is a row of its table.

const std = @import("std");
const t = std.testing;
const kit = @import("testkit.zig");
const runner = @import("runner.zig");
const tables = @import("tables.zig");
const text = @import("text.zig");

const head_a = "# Catches: a thing\n# SPDX-License-Identifier: Apache-2.0\n# Follows starlark-rust src/a.rs, test_a.\n";

const a_star = head_a ++
    \\x = 1
    \\---
    \\# module helper.star
    \\def f():
    \\    return 1
    \\---
    \\fail("no") ### "no$"
    \\
;

const b_star = "# Catches: b\n# SPDX-License-Identifier: Apache-2.0\n# Follows starlark-rust src/b.rs, test_b.\nok = 1\n";

const ported =
    "# file\tfunction\tscript\treason\n" ++
    "src/a.rs\ttest_a\ta.star\t-\n" ++
    "src/b.rs\ttest_b\tb.star\t-\n" ++
    "src/a.rs\ttest_c\t-\tneeds the heap\n";

const Paths = struct { tests: []const u8, asserts: []const u8, work: []const u8, out: []const u8 };

/// A tests directory of `table` (PORTED.tsv) and `scripts` (name, text), and asserts.star beside it.
fn suite(c: *kit.Case, table: []const u8, scripts: []const [2][]const u8) !Paths {
    const a = c.alloc();
    try c.put("tests/PORTED.tsv", table);
    for (scripts) |s| try c.put(try std.fmt.allocPrint(a, "tests/{s}", .{s[0]}), s[1]);
    try c.put("asserts.star", "asserts = None\n");
    return .{ .tests = try c.at("tests"), .asserts = try c.at("asserts.star"), .work = try c.at("work"), .out = try c.at("report.txt") };
}

fn args(a: std.mem.Allocator, p: Paths, extra: []const []const u8) ![]const []const u8 {
    var l: std.ArrayList([]const u8) = .empty;
    try l.appendSlice(a, &.{ "--mode", "ours", "--interp", "the-interp", "--tests", p.tests, "--asserts", p.asserts, "--work", p.work });
    try l.appendSlice(a, extra);
    return l.items;
}

fn expectRefusal(r: kit.Result, message: []const u8) !void {
    try t.expectEqualStrings("", r.out);
    try t.expectEqualStrings(message, r.err);
    try t.expectEqual(@as(u8, 2), r.status);
}

test "ours: every script passes: a line per chunk run and per script, the counts per upstream file, ours N/M, the tests not ported, exit 0" {
    var c = kit.Case.init();
    defer c.deinit();
    const a = c.alloc();
    const p = try suite(&c, ported, &.{ .{ "a.star", a_star }, .{ "b.star", b_star } });
    var s = kit.Scripted{ .rows = &.{.{ .id = "a/3", .outcome = .{ .exited = 1, .stderr = "error: fail: no\n" } }} };
    const r = kit.run(a, s.sys(), try args(a, p, &.{ "--out", p.out }));
    const want =
        \\a.star chunk 1 (line 1) PASS
        \\a.star chunk 3 (line 10) PASS
        \\a.star 2/2 PASS
        \\b.star chunk 1 (line 1) PASS
        \\b.star 1/1 PASS
        \\src/a.rs ported 1 of 2
        \\src/b.rs ported 1 of 1
        \\ours 2/2
        \\not ported 1 (PORTED.tsv)
        \\
    ;
    try t.expectEqualStrings("", r.err);
    try t.expectEqualStrings(want, r.out);
    try t.expectEqual(@as(u8, 0), r.status);
    try t.expectEqualStrings(want, try c.read("report.txt"));
    // The interpreter contract: each chunk that runs, at its number, with the script's own module directory; the module chunk is not run.
    try t.expectEqual(@as(usize, 3), s.runs.items.len);
    const modules = try std.fmt.allocPrint(a, "{s}/ours/a/modules", .{p.work});
    try kit.expectLines(s.runs.items[0], &.{ "the-interp", "run", "--dialect", "bzl", "--module-dir", modules, try std.fmt.allocPrint(a, "{s}/ours/a/1.star", .{p.work}) });
    try t.expectEqualStrings(try std.fmt.allocPrint(a, "{s}/ours/a/3.star", .{p.work}), s.runs.items[1][6]);
    try t.expectEqualStrings(try std.fmt.allocPrint(a, "{s}/ours/b/modules", .{p.work}), s.runs.items[2][5]);
    try t.expectEqualStrings("# module helper.star\ndef f():\n    return 1\n", try c.read("work/ours/a/modules/helper.star"));
    try t.expectEqualStrings("asserts = None\n", try c.read("work/ours/a/modules/asserts.star"));
    try t.expectEqualStrings("asserts = None\n", try c.read("work/ours/b/modules/asserts.star"));
    try t.expectEqualStrings("fail(\"no\") ### \"no$\"\n", try c.read("work/ours/a/3.star"));
    try t.expect(!c.exists("work/ours/a/2.star"));
    // --dialect is passed as it is.
    var b = kit.Scripted{ .rows = s.rows };
    try t.expectEqual(@as(u8, 0), kit.run(a, b.sys(), try args(a, p, &.{ "--dialect", "standard" })).status);
    try t.expectEqualStrings("standard", b.runs.items[0][3]);
}

test "ours: a chunk that fails, or is killed, fails its script: its line says why, stderr names the script, exit 1, no --out" {
    var c = kit.Case.init();
    defer c.deinit();
    const a = c.alloc();
    const p = try suite(&c, ported, &.{ .{ "a.star", a_star }, .{ "b.star", b_star } });
    var s = kit.Scripted{ .rows = &.{
        .{ .id = "a/1", .outcome = .{ .exited = 1, .stderr = "error: wrong\n" } },
        .{ .id = "a/3", .outcome = .{ .exited = 0, .stderr = "" } },
        .{ .id = "b/1", .outcome = .{ .exited = null, .stderr = "" } },
    } };
    const r = kit.run(a, s.sys(), try args(a, p, &.{ "--out", p.out }));
    try t.expectEqualStrings(
        \\a.star chunk 1 (line 1) FAIL: exited 1, want 0: error: wrong
        \\a.star chunk 3 (line 10) FAIL: exited 0, want an error matching "no$"
        \\a.star 0/2 FAIL
        \\b.star chunk 1 (line 1) FAIL: killed by a signal: (nothing on stderr)
        \\b.star 0/1 FAIL
        \\src/a.rs ported 1 of 2
        \\src/b.rs ported 1 of 1
        \\ours 0/2
        \\not ported 1 (PORTED.tsv)
        \\
    , r.out);
    try t.expectEqualStrings("starlark_conformance: ours: a.star failed\nstarlark_conformance: ours: b.star failed\n", r.err);
    try t.expectEqual(@as(u8, 1), r.status);
    try t.expect(!c.exists("report.txt"));
}

test "ours: PORTED.tsv refused: a test listed twice, a script named twice, a reason and a script both or neither -, a script that is not a .star file name, no ported test, unreadable" {
    var c = kit.Case.init();
    defer c.deinit();
    const a = c.alloc();
    const cases = [_][2][]const u8{
        .{ "f\tt\ta.star\t-\nf\tt\tb.star\t-\n", "PORTED.tsv:2: f, t is listed on line 1 already" },
        .{ "f\tt\ta.star\t-\ng\tt\ta.star\t-\n", "PORTED.tsv:2: the script a.star follows the test of line 1 already" },
        .{ "f\tt\ta.star\tbecause\n", "PORTED.tsv:1: a ported test has the reason -, a test not ported has the script - and a reason" },
        .{ "f\tt\t-\t-\n", "PORTED.tsv:1: a ported test has the reason -, a test not ported has the script - and a reason" },
        .{ "f\tt\ta.txt\t-\n", "PORTED.tsv:1: the script a.txt is not a file name ending in .star" },
        .{ "f\tt\tx/a.star\t-\n", "PORTED.tsv:1: the script x/a.star is not a file name ending in .star" },
        .{ "f\tt\t-\theap\ng\tt\t-\theap\n", "PORTED.tsv ports no test: no row names a script" },
        .{ "f\tt\ta.star\n", "PORTED.tsv:1: 3 fields, want 4, separated by tabs" },
    };
    for (cases) |k| {
        const p = try suite(&c, k[0], &.{});
        var s = kit.Scripted{};
        try expectRefusal(kit.run(a, s.sys(), try args(a, p, &.{})), try std.fmt.allocPrint(a, "starlark_conformance: {s}\n", .{k[1]}));
        try t.expectEqual(@as(usize, 0), s.runs.items.len);
    }
    // Two tests not ported, of different files, and a ported one: fine.
    var d = text.Diag{};
    const ps = try tables.ports(a, "f\tt\t-\theap\ng\tt\t-\theap\nf\tu\ta.star\t-\n", &d);
    try t.expectEqual(@as(usize, 3), ps.len);
    try t.expectEqual(@as(?[]const u8, null), ps[0].script);
    try t.expectEqualStrings("heap", ps[0].reason.?);
    try t.expectEqual(@as(?[]const u8, null), ps[2].reason);
    try c.tmp.dir.deleteFile("tests/PORTED.tsv");
    var s = kit.Scripted{};
    const p = Paths{ .tests = try c.at("tests"), .asserts = try c.at("asserts.star"), .work = try c.at("work"), .out = try c.at("report.txt") };
    try expectRefusal(kit.run(a, s.sys(), try args(a, p, &.{})), try std.fmt.allocPrint(a, "starlark_conformance: cannot read {s}/PORTED.tsv: FileNotFound\n", .{p.tests}));
}

test "ours: a script's header refused, line by line: no defect named, no licence, the upstream test not the row's; a script too short; a script that cannot be read" {
    var c = kit.Case.init();
    defer c.deinit();
    const a = c.alloc();
    const table = "src/a.rs\ttest_a\ta.star\t-\n";
    const spdx = "# SPDX-License-Identifier: Apache-2.0\n";
    const follows = "# Follows starlark-rust src/a.rs, test_a.\n";
    const first = "starlark_conformance: a.star:1: the first line is not `# Catches: <the defect the script catches>`\n";
    const third = "starlark_conformance: a.star:3: the third line is not `# Follows starlark-rust src/a.rs, test_a.` (PORTED.tsv:1)\n";
    const cases = [_][2][]const u8{
        .{ "# catches: x\n" ++ spdx ++ follows ++ "x = 1\n", first },
        .{ "# Catches:  \n" ++ spdx ++ follows ++ "x = 1\n", first },
        .{ "# Catches: x\n# SPDX-License-Identifier: MIT\n" ++ follows ++ "x = 1\n", "starlark_conformance: a.star:2: the second line is not `# SPDX-License-Identifier: Apache-2.0`\n" },
        .{ "# Catches: x\n" ++ spdx ++ "# Follows starlark-rust src/a.rs, test_b.\n", third },
        .{ "# Catches: x\r\n" ++ spdx, third },
        // Two lines and no newline after the second: the third line is not there at all.
        .{ "# Catches: x\n# SPDX-License-Identifier: Apache-2.0", third },
    };
    for (cases) |k| {
        const p = try suite(&c, table, &.{.{ "a.star", k[0] }});
        var s = kit.Scripted{};
        try expectRefusal(kit.run(a, s.sys(), try args(a, p, &.{})), k[1]);
        try t.expectEqual(@as(usize, 0), s.runs.items.len);
    }
    // The same header with carriage returns is read as the lines it is.
    const crlf = try suite(&c, table, &.{.{ "a.star", "# Catches: x\r\n# SPDX-License-Identifier: Apache-2.0\r\n# Follows starlark-rust src/a.rs, test_a.\r\nx = 1\r\n" }});
    var ok = kit.Scripted{};
    try t.expectEqual(@as(u8, 0), kit.run(a, ok.sys(), try args(a, crlf, &.{})).status);
    try c.tmp.dir.deleteFile("tests/a.star");
    var s = kit.Scripted{};
    try expectRefusal(kit.run(a, s.sys(), try args(a, crlf, &.{})), try std.fmt.allocPrint(a, "starlark_conformance: cannot read {s}/a.star: FileNotFound\n", .{crlf.tests}));
}

test "ours: a module chunk refused: no name, a name with a slash, an expected error, a name twice; the header chunk always runs" {
    var c = kit.Case.init();
    defer c.deinit();
    const a = c.alloc();
    const cases = [_][2][]const u8{
        .{ "x = 1\n---\n# module \n", "a.star:6: the module name  is not a file name" },
        .{ "x = 1\n---\n# module m/n.star\n", "a.star:6: the module name m/n.star is not a file name" },
        .{ "x = 1\n---\n# module m.star\nfail() ### \"x\"\n", "a.star:6: the module m.star has an expected error: only a chunk that runs can" },
        .{ "x = 1\n---\n# module m.star\n---\n# module m.star\n", "a.star:8: the module m.star is written twice" },
    };
    for (cases) |k| {
        const p = try suite(&c, "src/a.rs\ttest_a\ta.star\t-\n", &.{.{ "a.star", try std.mem.concat(a, u8, &.{ head_a, k[0] }) }});
        var s = kit.Scripted{};
        try expectRefusal(kit.run(a, s.sys(), try args(a, p, &.{})), try std.fmt.allocPrint(a, "starlark_conformance: {s}\n", .{k[1]}));
        try t.expectEqual(@as(usize, 0), s.runs.items.len);
    }
    // The first chunk holds the header, so it runs even when every other chunk is a module.
    const only = try suite(&c, "src/a.rs\ttest_a\ta.star\t-\n", &.{.{ "a.star", head_a ++ "---\n# module m.star\n---\n# module n.star\n" }});
    var r = kit.Scripted{};
    try t.expectEqual(@as(u8, 0), kit.run(a, r.sys(), try args(a, only, &.{})).status);
    try t.expectEqual(@as(usize, 1), r.runs.items.len);
}

test "ours: the command line: --tests required, the chunk mode's --data and --expected-pass refused, --tests refused in the other modes, an unknown mode" {
    var c = kit.Case.init();
    defer c.deinit();
    const a = c.alloc();
    var s = kit.Scripted{};
    const u = runner.usage ++ "\n";
    try expectRefusal(kit.run(a, s.sys(), &.{ "--mode", "ours", "--interp", "i", "--asserts", "f", "--work", "w" }), "starlark_conformance: --tests is required\n" ++ u);
    try expectRefusal(kit.run(a, s.sys(), &.{ "--mode", "ours", "--interp", "i", "--tests", "d" }), "starlark_conformance: --asserts is required\n" ++ u);
    for ([_][]const u8{ "--data", "--expected-pass" }) |flag| {
        try expectRefusal(
            kit.run(a, s.sys(), &.{ "--mode", "ours", "--interp", "i", "--tests", "d", "--asserts", "f", "--work", "w", flag, "x" }),
            try std.fmt.allocPrint(a, "starlark_conformance: {s} is not a flag of --mode ours\n" ++ u, .{flag}),
        );
    }
    try expectRefusal(
        kit.run(a, s.sys(), &.{ "--interp", "i", "--data", "d", "--asserts", "f", "--expected-pass", "e", "--work", "w", "--tests", "x" }),
        "starlark_conformance: --tests is not a flag of --mode chunks\n" ++ u,
    );
    try expectRefusal(kit.run(a, s.sys(), &.{ "--mode", "syntax", "--interp", "i", "--data", "d", "--tests", "x" }), "starlark_conformance: --tests is not a flag of --mode syntax\n" ++ u);
    try expectRefusal(kit.run(a, s.sys(), &.{ "--mode", "lint", "--interp", "i" }), "starlark_conformance: --mode lint: want chunks, syntax or ours\n");
    try t.expectEqual(@as(usize, 0), s.runs.items.len);
}

test "ours: asserts.star unreadable, a module directory, a module, a chunk or the report that cannot be written, an interpreter that does not start" {
    var c = kit.Case.init();
    defer c.deinit();
    const a = c.alloc();
    const p = try suite(&c, ported, &.{ .{ "a.star", a_star }, .{ "b.star", b_star } });
    var s = kit.Scripted{};
    // The work directory's ours is a file: the module directory cannot be made.
    try c.put("work/ours", "a file\n");
    try expectRefusal(kit.run(a, s.sys(), try args(a, p, &.{})), try std.fmt.allocPrint(a, "starlark_conformance: cannot write {s}/ours/a/modules/asserts.star: NotDir\n", .{p.work}));
    try c.tmp.dir.deleteFile("work/ours");
    // The module's name is a directory already.
    try c.tmp.dir.makePath("work/ours/a/modules/helper.star");
    try expectRefusal(kit.run(a, s.sys(), try args(a, p, &.{})), try std.fmt.allocPrint(a, "starlark_conformance: cannot write {s}/ours/a/modules/helper.star: IsDir\n", .{p.work}));
    try c.tmp.dir.deleteTree("work/ours/a/modules/helper.star");
    try c.tmp.dir.makePath("work/ours/a/1.star");
    try expectRefusal(kit.run(a, s.sys(), try args(a, p, &.{})), try std.fmt.allocPrint(a, "starlark_conformance: cannot write {s}/ours/a/1.star: IsDir\n", .{p.work}));
    try c.tmp.dir.deleteTree("work/ours/a/1.star");
    try t.expectEqual(@as(usize, 0), s.runs.items.len);
    var rows = kit.Scripted{ .rows = &.{.{ .id = "a/3", .outcome = .{ .exited = 1, .stderr = "no\n" } }} };
    const out = try c.at("tests/PORTED.tsv/report.txt");
    // The report is on stdout before --out is written.
    const w = kit.run(a, rows.sys(), try args(a, p, &.{ "--out", out }));
    try t.expectEqual(@as(u8, 2), w.status);
    try t.expectEqualStrings(try std.fmt.allocPrint(a, "starlark_conformance: cannot write {s}: NotDir\n", .{out}), w.err);
    var refusing = kit.Scripted{ .refuse = error.AccessDenied };
    try expectRefusal(kit.run(a, refusing.sys(), try args(a, p, &.{})), "starlark_conformance: cannot run the interpreter the-interp: AccessDenied\n");
    try c.tmp.dir.deleteFile("asserts.star");
    try expectRefusal(kit.run(a, s.sys(), try args(a, p, &.{})), try std.fmt.allocPrint(a, "starlark_conformance: cannot read {s}: FileNotFound\n", .{p.asserts}));
}

test "ours: memory that runs out at any allocation ends the run with status 2" {
    var c = kit.Case.init();
    defer c.deinit();
    const p = try suite(&c, ported, &.{ .{ "a.star", a_star }, .{ "b.star", b_star } });
    // b.star fails, so the list of failed scripts is grown too.
    var s = kit.Scripted{ .rows = &.{ .{ .id = "a/3", .outcome = .{ .exited = 1, .stderr = "no\n" } }, .{ .id = "b/1", .outcome = .{ .exited = 1, .stderr = "no\n" } } } };
    const argv = try args(c.alloc(), p, &.{});
    var i: usize = 0;
    while (true) : (i += 1) {
        var backing = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        defer backing.deinit();
        var failing = std.testing.FailingAllocator.init(backing.allocator(), .{ .fail_index = i, .resize_fail_index = 0 });
        const r = kit.runWith(c.alloc(), failing.allocator(), s.sys(), argv);
        if (!failing.has_induced_failure) {
            try t.expectEqual(@as(u8, 1), r.status);
            return;
        }
        try t.expectEqual(@as(u8, 2), r.status);
    }
}

test "ours: the repository's suite, starlark/tests/ours: its table reads, every script in it is a row's and every ported row's script is in it, and every script is read, checked and run" {
    var c = kit.Case.init();
    defer c.deinit();
    const a = c.alloc();
    const dir = try std.fmt.allocPrint(a, "{s}/starlark/tests/ours", .{try kit.env(a, "BUILDRULES_TEST_WORK")});
    var d = text.Diag{};
    const ps = try tables.ports(a, try std.fs.cwd().readFileAlloc(a, try std.fmt.allocPrint(a, "{s}/PORTED.tsv", .{dir}), 1 << 20), &d);
    var files: std.ArrayList([]const u8) = .empty;
    var it = (try std.fs.cwd().openDir(dir, .{ .iterate = true })).iterate();
    while (try it.next()) |e| {
        if (std.mem.endsWith(u8, e.name, ".star")) try files.append(a, try a.dupe(u8, e.name));
    }
    var n: usize = 0;
    for (ps) |p| {
        const name = p.script orelse continue;
        n += 1;
        const found = for (files.items) |f| {
            if (std.mem.eql(u8, f, name)) break true;
        } else false;
        if (!found) std.debug.print("PORTED.tsv:{d}: {s} is not in starlark/tests/ours\n", .{ p.line, name });
        try t.expect(found);
    }
    // Every file is a row's (the rows are distinct scripts, so as many files as rows is every file).
    try t.expectEqual(n, files.items.len);
    try c.put("asserts.star", "asserts = None\n");
    // Every chunk the scripted interpreter runs exits 0, so a chunk that expects an error fails: the run is read and run to its end (not
    // refused as data, exit 2), and the report counts every ported script.
    var s = kit.Scripted{};
    const r = kit.run(a, s.sys(), &.{ "--mode", "ours", "--interp", "i", "--tests", dir, "--asserts", try c.at("asserts.star"), "--work", try c.at("work") });
    if (r.status == 2) std.debug.print("the suite was refused: {s}", .{r.err});
    try t.expect(r.status != 2);
    const ours = try kit.linesOf(a, r.out, "ours ");
    try t.expectEqual(@as(usize, 1), ours.len);
    try t.expect(std.mem.endsWith(u8, ours[0], try std.fmt.allocPrint(a, "/{d}", .{n})));
}
