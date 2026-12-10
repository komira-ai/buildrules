// SPDX-License-Identifier: Apache-2.0
//! //tools/docs/docblocks:bound_integration: runners a repository binds (bound.zig, run.zig), with the kernel (os.zig), on the farm.
//! Each test runs a page of testdata/bound with `docblocks run` (cli.zig, in this process), the runner of sql being the binding
//! `fixture-sql` of its docs.toml, bound with `--bind` to the fixture runner (testdata/fixture_runner.zig, run as `RUNNER FILE DIR`), to
//! a path that is not there, or to a file that is not executable. What each report must hold is written here by hand.
//!
//! The fixture runner is the environment variable FIXTURE_RUNNER of the test action (`exec_tools` in the BUCK file), and the fixtures
//! are in the writable directory BUILDRULES_TEST_WORK (`data`), where each test also makes its own work directory. The variables are
//! how the build rule hands a test its inputs (os_test.zig says the same), not settings of the tool.

const std = @import("std");
const cli = @import("cli.zig");
const os = @import("os.zig");
const t = std.testing;

/// The report's rows as JSON, the keys this test reads.
const Row = struct { line: u32, lang: []const u8, class: []const u8, exit: ?u8 = null, reason: ?[]const u8 = null, diff: ?[]const u8 = null };
const Refusal = struct { file: []const u8, line: u32, code: []const u8, message: []const u8 };
const Report = struct { rows: []const Row, refusals: []const Refusal };

const Ran = struct { code: u8, stdout: []const u8, report: Report, root: []const u8, work: []const u8 };

/// The directory of the fixtures, an absolute path.
fn root(a: std.mem.Allocator) ![]const u8 {
    const work = try std.fs.cwd().realpathAlloc(a, try std.process.getEnvVarOwned(a, "BUILDRULES_TEST_WORK"));
    return std.fs.path.join(a, &.{ work, "bound" });
}

/// Runs the page `page` of the fixtures in the work directory `work-<tag>`, with `fixture-sql` bound to `program`.
fn runPage(a: std.mem.Allocator, tag: []const u8, page: []const u8, program: []const u8) !Ran {
    const dir_path = try root(a);
    var dir = try std.fs.cwd().openDir(dir_path, .{});
    defer dir.close();
    const work = try std.fs.path.join(a, &.{ dir_path, try std.fmt.allocPrint(a, "work-{s}", .{tag}) });
    const report_path = try std.fmt.allocPrint(a, "report-{s}.json", .{tag});
    const bind = try std.fmt.allocPrint(a, "fixture-sql={s}", .{program});
    const argv: []const []const u8 = &.{ "docblocks", "run", "--docs", "docs.toml", "--page", page, "--work", work, "--report", report_path, "--bind", bind };
    const host: os.Host = .{ .cwd = dir_path };
    const got = try cli.run(a, dir, argv, .{ .cwd = dir_path, .spawner = host.spawner() });
    if (got.code == 2) {
        std.debug.print("{s}: docblocks run exited 2: {s}\n", .{ tag, got.stdout });
        return error.TestRunRefused;
    }
    const bytes = try dir.readFileAlloc(a, report_path, 1 << 20);
    const report = try std.json.parseFromSliceLeaky(Report, a, bytes, .{ .ignore_unknown_fields = true });
    return .{ .code = got.code, .stdout = got.stdout, .report = report, .root = dir_path, .work = work };
}

fn fixture(a: std.mem.Allocator) ![]const u8 {
    return std.process.getEnvVarOwned(a, "FIXTURE_RUNNER");
}

test "bound_runner_pass: the bound runner exits 0 and prints what the output fence holds" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const r = try runPage(a, "pass", "pass.md", try fixture(a));
    try t.expectEqual(@as(u8, 0), r.code);
    try t.expectEqual(@as(usize, 1), r.report.rows.len);
    const row = r.report.rows[0];
    try t.expectEqual(@as(u32, 5), row.line);
    try t.expectEqualStrings("ran", row.class);
    try t.expectEqual(@as(?u8, 0), row.exit);
    try t.expect(row.diff == null);
    try t.expectEqual(@as(usize, 0), r.report.refusals.len);
}

test "bound_runner_fail: the bound runner exits 1, and the failure holds its stderr" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const r = try runPage(a, "fail", "fail.md", try fixture(a));
    try t.expectEqual(@as(u8, 1), r.code);
    const row = r.report.rows[0];
    try t.expectEqualStrings("ran", row.class);
    try t.expectEqual(@as(?u8, 1), row.exit);
    try t.expectEqualStrings("exit 1, expected 0\nstderr:\nno column x\n", row.diff.?);
    try t.expectEqualStrings("fail.md:5: exit 1, expected 0\nstderr:\nno column x\n", r.stdout);
    try t.expectEqual(@as(usize, 0), r.report.refusals.len);
}

/// The row of a runner that did not run the block to its end, and the page's refusal runner-failed: each says `why`.
fn expectRunnerFailed(r: Ran, why: []const u8) !void {
    var buf: [256]u8 = undefined;
    const what = try std.fmt.bufPrint(&buf, "the runner `fixture-sql` of `sql` failed: {s}", .{why});
    try t.expectEqual(@as(u8, 1), r.code);
    const row = r.report.rows[0];
    try t.expectEqual(@as(u32, 5), row.line);
    try t.expectEqualStrings("refused", row.class);
    try t.expect(row.exit == null);
    try t.expectEqualStrings(why, row.reason.?);
    try t.expectEqual(@as(usize, 1), r.report.refusals.len);
    const x = r.report.refusals[0];
    try t.expectEqual(@as(u32, 5), x.line);
    try t.expectEqualStrings("runner-failed", x.code);
    try t.expectEqualStrings(what, x.message);
}

test "bound_runner_absent: a bound program that is not there is refused, and the page fails with runner-failed" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const r = try runPage(a, "absent", "pass.md", try std.fs.path.join(a, &.{ try root(a), "no-such-runner" }));
    try expectRunnerFailed(r, "exec: ENOENT");
}

test "bound_runner_not_executable: a bound program without the execute bit is refused, and the page fails with runner-failed" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const program = try std.fs.path.join(a, &.{ try root(a), "not-executable" });
    try std.fs.cwd().writeFile(.{ .sub_path = program, .data = "out 1\n", .flags = .{ .mode = 0o644 } });
    const r = try runPage(a, "not_executable", "pass.md", program);
    try expectRunnerFailed(r, "exec: EACCES");
}

test "bound_runner_over_limit: a bound runner that prints past the limit is killed and refused, and the page fails with runner-failed" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const r = try runPage(a, "over_limit", "flood.md", try fixture(a));
    try expectRunnerFailed(r, "output-too-big: printed more than 1048576 bytes, stdout and stderr together, and was killed");
}

test "runner_gets_file_and_dir_args: the bound runner's arguments are the path of the block's text and the block's directory" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const r = try runPage(a, "argv", "argv.md", try fixture(a));
    try t.expectEqual(@as(u8, 0), r.code);
    // The fixture runner wrote its arguments after its name, a line each, to argv.txt in its working directory, the block's directory.
    const got = try std.fs.cwd().readFileAlloc(a, try std.fs.path.join(a, &.{ r.work, "dirs/b5/argv.txt" }), 1 << 16);
    const want = try std.fmt.allocPrint(a, "{s}/text/5.sql\n{s}/dirs/b5\n", .{ r.work, r.work });
    try t.expectEqualStrings(want, got);
}
