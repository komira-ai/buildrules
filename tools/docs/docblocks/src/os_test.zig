// SPDX-License-Identifier: Apache-2.0
//! //tools/docs/docblocks:run_integration: `docblocks run` with the kernel (os.zig) and the fixture runner (testdata/fixture_runner.zig),
//! on the farm. Each block here is a real process in a real sandbox; the unit tests (sandbox_test.zig, run_test.zig) drive the same code
//! through fakes for every path.
//!
//! The fixture runner is the environment variable FIXTURE_RUNNER of the test action (`exec_tools` in the BUCK file), the fake Mojo
//! compiler (testdata/fake_mojo.zig) is FAKE_MOJO, and the fixture pages are in the writable directory BUILDRULES_TEST_WORK (`data`),
//! where each test also makes its own work directory. The variables are how the build rule hands a test its inputs (main_test.zig says
//! why), not settings of the tool.

const std = @import("std");
const os = @import("os.zig");
const run = @import("run.zig");
const results = @import("results.zig");
const t = std.testing;

const Env = struct { root: []const u8, fixture: []const u8 };

fn env(a: std.mem.Allocator) !Env {
    return .{
        .root = try std.fs.cwd().realpathAlloc(a, try std.process.getEnvVarOwned(a, "BUILDRULES_TEST_WORK")),
        .fixture = try std.process.getEnvVarOwned(a, "FIXTURE_RUNNER"),
    };
}

const Page = struct {
    report: results.Report,
    /// The absolute path of the page's work directory.
    work: []const u8,
};

/// Runs `text` as the page `docs/p.md` in the work directory `name` of this test action, with the fixture runner as the language
/// `fixture`, a runner that does not exist as `absent`, and `text`, which is only shown.
fn runPage(a: std.mem.Allocator, name: []const u8, text: []const u8, timeout_secs: u32, require: bool) !Page {
    const e = try env(a);
    const table = [_]run.Runner{
        .{ .lang = "fixture", .run = &.{e.fixture}, .check = &.{ e.fixture, "--check" } },
        .{ .lang = "absent", .run = &.{try std.fs.path.join(a, &.{ e.root, "no-such-runner" })} },
        .{ .lang = "text" },
    };
    return runWith(a, name, text, timeout_secs, require, &table);
}

/// Runs `text` as `runPage` does, with the runner table `table`.
fn runWith(a: std.mem.Allocator, name: []const u8, text: []const u8, timeout_secs: u32, require: bool, table: []const run.Runner) !Page {
    const e = try env(a);
    const work_path = try std.fs.path.join(a, &.{ e.root, name });
    try std.fs.cwd().makePath(work_path);
    var work = try std.fs.cwd().openDir(work_path, .{});
    defer work.close();
    const host: os.Host = .{ .cwd = e.root };
    const outcome = try run.run(a, host.spawner(), .{
        .page = "docs/p.md",
        .text = text,
        .table = table,
        .timeout_secs = timeout_secs,
        .require = require,
        .work = work,
        .work_path = work_path,
    });
    return .{ .report = outcome.report, .work = work_path };
}

fn expectPass(row: results.Row) !void {
    if (row.diff) |d| {
        std.debug.print("line {d} failed: {s}\n", .{ row.line, d });
        return error.TestRowFailed;
    }
    try t.expectEqual(results.Class.ran, row.class);
}

test "class_for_each_of_six_results" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const page = try runPage(a, "classes", "# P\n\n```fixture\nout hi\n```\n\n```output\nhi\n```\n\n```fixture\nflood 1048577\n```\n\n" ++
        "```fixture\nsignal 15\n```\n\n```fixture\nsignal 9\n```\n\n```absent\nout hi\n```\n", 60, false);
    const rows = page.report.rows;
    try t.expectEqual(@as(usize, 5), rows.len);
    try expectPass(rows[0]);
    try t.expectEqual(@as(?u8, 0), rows[0].exit);
    const want = [_]results.Class{ .@"output-too-big", .signal, .oom, .refused };
    for (want, rows[1..]) |class, row| {
        try t.expectEqual(class, row.class);
        // Every class but ran is a failure.
        try t.expect(row.diff != null);
        try t.expectEqual(@as(?u8, null), row.exit);
    }
    try t.expectEqual(@as(?u32, 15), rows[2].signal);
    try t.expectEqualStrings("exec: ENOENT", rows[4].reason.?);
    // The sixth, hang, has its own page: a timeout of one second, and a block that never ends, so nothing races it.
    const hang = try runPage(a, "classes-hang", "# P\n\n```fixture\nout started\nhang\n```\n", 1, false);
    try t.expectEqual(results.Class.hang, hang.report.rows[0].class);
    try t.expect(hang.report.rows[0].diff != null);
}

test "hang_is_not_exit_124" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const page = try runPage(arena.allocator(), "hang", "# P\n\n```fixture exit=124\nhang\n```\n", 1, false);
    const row = page.report.rows[0];
    try t.expectEqual(results.Class.hang, row.class);
    try t.expectEqual(@as(?u8, null), row.exit);
    // Even a block that expects 124 fails when it hangs: a hang is its own class, never a status.
    try t.expectEqualStrings("hang: ran past timeout_secs 1 and was killed; a hang has no exit status", row.diff.?);
}

test "one_byte_more_or_less_fails_output_compare" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const page = try runPage(arena.allocator(), "compare", "# P\n\n" ++
        "```fixture\nout hello\n```\n\n```output\nhello\n```\n\n" ++
        "```fixture\nout hello\n```\n\n```output\nhell\n```\n\n" ++
        "```fixture\nout hello\n```\n\n```output\nhello!\n```\n\n" ++
        "```fixture\nout hello\n```\n\n```output\nhello\n\n```\n\n" ++
        "```fixture\nout hello\nout\n```\n\n```output\nhello\n```\n\n" ++
        "```fixture\n```\n\n```output\n```\n\n" ++
        "```fixture\nout\n```\n\n```output\n```\n", 60, false);
    const rows = page.report.rows;
    try expectPass(rows[0]);
    for (rows[1..5]) |row| {
        try t.expect(std.mem.startsWith(u8, row.diff.?, "output differs\n"));
    }
    // An empty output fence means no output: a block that prints nothing passes, one that prints a newline does not.
    try expectPass(rows[5]);
    try t.expect(std.mem.startsWith(u8, rows[6].diff.?, "output differs\n"));
}

test "group_blocks_share_one_directory_in_order" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const page = try runPage(arena.allocator(), "group", "# P\n\n" ++
        "```fixture group=a\nwrite one 1\n```\n\n" ++
        "```fixture\nls\n```\n\n```output\n```\n\n" ++
        "```fixture group=a\nls\n```\n\n```output\none\n```\n\n" ++
        "```fixture group=a\nwrite two 2\ncat one\n```\n\n```output\n1\n```\n\n" ++
        "```fixture group=a\nls\n```\n\n```output\none\ntwo\n```\n", 60, false);
    for (page.report.rows) |row| try expectPass(row);
}

test "file_block_written_not_run" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const page = try runPage(a, "file", "# P\n\n" ++
        "```fixture group=g file=conf/steps.txt\nwrite ran yes\n```\n\n" ++
        "```fixture group=g\ncat conf/steps.txt\nls\n```\n\n```output\nwrite ran yes\nconf\n```\n\n" ++
        "```fixture file=bad.txt\nnot a command\n```\n", 60, false);
    const rows = page.report.rows;
    try t.expectEqualStrings("conf/steps.txt", rows[0].file.?);
    try expectPass(rows[0]);
    try expectPass(rows[1]);
    const dir = try std.fs.path.join(a, &.{ page.work, "dirs/g-g" });
    var d = try std.fs.cwd().openDir(dir, .{});
    defer d.close();
    try t.expectEqualStrings("write ran yes\n", try d.readFileAlloc(a, "conf/steps.txt", 1 << 10));
    try t.expectError(error.FileNotFound, d.access("ran", .{}));
    // The check of the language still reads a file block: an unknown command fails it.
    try t.expectEqualStrings("exit 1, expected 0\nstderr:\nline 1: unknown command not\n", rows[2].diff.?);
}

test "exit_n_expected_nonzero_passes" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const page = try runPage(arena.allocator(), "exit", "# P\n\n```fixture exit=3\nexit 3\n```\n\n```fixture exit=3\nexit 0\n```\n", 60, false);
    try expectPass(page.report.rows[0]);
    try t.expectEqual(@as(?u8, 3), page.report.rows[0].exit);
    try t.expectEqualStrings("exit 0, expected 3\n", page.report.rows[1].diff.?);
}

test "environment_is_exactly_the_contract" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const e = try env(a);
    const work = try std.fs.path.join(a, &.{ e.root, "environment" });
    // Written by hand: the four variables of the contract and nothing else, HOME the block's directory, then where it runs.
    const expected = try std.mem.concat(a, u8, &.{
        "HOME=",      work, "/dirs/b3\n",
        "LC_ALL=C\n", "NO_COLOR=1\n",
        "PATH=",      work, "/bin\n",
        work,         "/dirs/b3\n",
    });
    const text = try std.mem.concat(a, u8, &.{ "# P\n\n```fixture\nenv\npwd\nls\n```\n\n```output\n", expected, "```\n" });
    const page = try runPage(a, "environment", text, 60, false);
    try expectPass(page.report.rows[0]);
}

test "require_blocks_with_only_text_fences_fails" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const page = try runPage(arena.allocator(), "require", "# P\n\n```text\nonly shown\n```\n", 60, true);
    try t.expectEqual(@as(usize, 1), page.report.refusals.len);
    try t.expectEqualStrings("blocks-none", page.report.refusals[0].code);
    try t.expectEqual(@as(u8, 1), results.exitCode(page.report));
}

test "run_cannot_write_outside_dir" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const e = try env(a);
    const work = try std.fs.path.join(a, &.{ e.root, "outside" });
    const text = try std.mem.concat(a, u8, &.{
        "# P\n\n",
        "```fixture\nwrite mine kept\ncat mine\n```\n\n```output\nkept\n```\n\n",
        "```fixture exit=1\nwrite ../b3/theirs x\n```\n\n",
        "```fixture exit=1\nwrite ../../text/16.fixture x\n```\n\n",
        "```fixture exit=1\nwrite ",
        e.root,
        "/escaped x\n```\n\n",
        // /dev/null is the one file outside it a block may write, for `2>/dev/null`.
        "```fixture\nwrite /dev/null x\n```\n",
    });
    const page = try runPage(a, "outside", text, 60, false);
    for (page.report.rows) |row| try expectPass(row);
    var w = try std.fs.cwd().openDir(work, .{});
    defer w.close();
    try t.expectError(error.FileNotFound, w.access("dirs/b3/theirs", .{}));
    // The block's own text is outside its directory too: it reads it and cannot change it.
    try t.expectEqualStrings("write ../../text/16.fixture x\n", try w.readFileAlloc(a, "text/16.fixture", 1 << 10));
    var root = try std.fs.cwd().openDir(e.root, .{});
    defer root.close();
    try t.expectError(error.FileNotFound, root.access("escaped", .{}));
}

test "the report of a fixture page equals the hand-written expect.json byte for byte" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const e = try env(a);
    var data = try std.fs.cwd().openDir(try std.fs.path.join(a, &.{ e.root, "run" }), .{});
    defer data.close();
    const page = try runPage(a, "report", try data.readFileAlloc(a, "page.md", 1 << 16), 60, true);
    try t.expectEqualStrings(try data.readFileAlloc(a, "expect.json", 1 << 16), try results.render(a, page.report));
}

// ---- Mojo, with the fake compiler ------------------------------------------------------------------------------------------------------

/// Runs `text` as `docs/p.md` with the fake Mojo compiler as `mojo` (run.mojoRunner).
fn runMojo(a: std.mem.Allocator, name: []const u8, text: []const u8, require: bool) !Page {
    const table = [_]run.Runner{try run.mojoRunner(a, try std.process.getEnvVarOwned(a, "FAKE_MOJO"))};
    return runWith(a, name, text, 60, require, &table);
}

test "mojo_wrapper_wraps_in_main" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    // Statements at the top of a module do not compile: these run because they are in main.
    const page = try runMojo(arena.allocator(), "mojo-wrapper", "# P\n\n```mojo\nvar x = 1\nprint(\"in main\")\n```\n\n```output\nin main\n```\n", false);
    try expectPass(page.report.rows[0]);
}

test "mojo_module_is_whole_program" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    // A struct compiles only at module scope: this runs because the module is not put in a main.
    const page = try runMojo(arena.allocator(), "mojo-module", "# P\n\n```mojo module\nstruct S:\n    var x: Int\n\ndef main():\n    print(\"module\")\n```\n\n" ++
        "```output\nmodule\n```\n", false);
    try expectPass(page.report.rows[0]);
}

test "hidden_lines_run_but_are_not_in_raw_twin_text_changes" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const e = try env(a);
    const text = "# P\n\n<!-- mojo-hidden print(\"hidden before\") -->\n```mojo\nprint(\"shown\")\n```\n\n```output\nhidden before\nshown\n```\n\n" ++
        "```mojo exit=1\nprint(\"shown too\")\n```\n<!-- mojo-hidden\nraise Error(\"hidden after\")\n-->\n";
    const file = try std.fs.path.join(a, &.{ e.root, "hidden.md" });
    try std.fs.cwd().writeFile(.{ .sub_path = file, .data = text });
    const page = try runMojo(a, "mojo-hidden", try std.fs.cwd().readFileAlloc(a, file, 1 << 16), false);
    // The hidden line before printed; the one after raised, so the block ends with the exit it expects.
    try expectPass(page.report.rows[0]);
    try expectPass(page.report.rows[1]);
    try t.expectEqual(@as(?u8, 1), page.report.rows[1].exit);
    // The page on disk is the bytes it was, its comments in it.
    try t.expectEqualStrings(text, try std.fs.cwd().readFileAlloc(a, file, 1 << 16));
}

test "error_on_line_41_reports_page_line_41" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const text = "# P\n\n" ++ "prose\n" ** 32 ++ "\n<!-- mojo-hidden\nfrom std.testing import assert_equal\n-->\n```mojo\nvar x = 1\n" ++
        "assert_equal(undefined_name, x)\n```\n";
    const page = try runMojo(arena.allocator(), "mojo-line-41", text, false);
    try t.expectEqualStrings("exit 1, expected 0\nstderr:\ndocs/p.md:41:18: error: use of unknown declaration 'undefined_name'\n", page.report.rows[0].diff.?);
}

test "mojo_no_run_compile_only" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const page = try runMojo(a, "mojo-no-run", "# P\n\n```mojo no_run\nraise Error(\"never runs\")\n```\n", true);
    // Built, not run: it passes, the build wrote its file in the block's directory, and no block ran.
    try expectPass(page.report.rows[0]);
    try std.fs.cwd().access(try std.fs.path.join(a, &.{ page.work, "dirs/b3/docblocks-check.out" }), .{});
    try t.expectEqualStrings("blocks-none", page.report.refusals[0].code);
}

test "two_blocks_one_group_share_a_file" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const page = try runMojo(arena.allocator(), "mojo-group", "# P\n\n```mojo module group=g file=greet.mojo\ndef hello():\n    pass\n```\n\n" ++
        "```mojo group=g\nfrom greet import hello\nprint(\"imported\")\n```\n\n```output\nimported\n```\n\n" ++
        "```mojo exit=1\nfrom greet import hello\n```\n", false);
    const rows = page.report.rows;
    try t.expectEqual(results.Class.written, rows[0].class);
    try expectPass(rows[1]);
    // A block of no group has a directory of its own, where the group's file is not.
    try expectPass(rows[2]);
}
