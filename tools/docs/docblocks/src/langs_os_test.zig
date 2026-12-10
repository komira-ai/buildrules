// SPDX-License-Identifier: Apache-2.0
//! //tools/docs/docblocks:langs_integration: the language runners (langs.zig) with the kernel (os.zig), on the farm. Each fixture of
//! testdata/langs is a page run by `docblocks run` (cli.zig, in this process) with the pinned busybox as `--sh`, the pinned CPython as
//! `--python` and the tool keycheck (testdata/keycheck.zig) as `--tool keycheck=...`, and its report is held to the hand-written
//! `expect.txt` beside the page: for each block, its line, class, exit status, whether it passed, and a text its failure holds.
//!
//! The programs are environment variables of the test action (`exec_tools` in the BUCK file: BUSYBOX, PYTHON, the directory of the
//! unpacked CPython, KEYCHECK and KEYCHECK_ACCEPTS_ALL), and the fixtures are in the writable directory BUILDRULES_TEST_WORK (`data`),
//! where each test also makes its own work directory. These variables are how the build rule hands a test its inputs (os_test.zig and
//! main_test.zig say the same), not settings of the tool.

const std = @import("std");
const cli = @import("cli.zig");
const langs = @import("langs.zig");
const os = @import("os.zig");
const t = std.testing;

const Env = struct { root: []const u8, sh_program: []const u8, python: []const u8, keycheck: []const u8, accepts_all: []const u8 };

fn env(a: std.mem.Allocator) !Env {
    const work = try std.fs.cwd().realpathAlloc(a, try std.process.getEnvVarOwned(a, "BUILDRULES_TEST_WORK"));
    return .{
        .root = try std.fs.path.join(a, &.{ work, "langs" }),
        .sh_program = try std.process.getEnvVarOwned(a, "BUSYBOX"),
        .python = try std.fs.path.join(a, &.{ try std.process.getEnvVarOwned(a, "PYTHON"), "bin/python3.12" }),
        .keycheck = try std.process.getEnvVarOwned(a, "KEYCHECK"),
        .accepts_all = try std.process.getEnvVarOwned(a, "KEYCHECK_ACCEPTS_ALL"),
    };
}

/// The report's rows as JSON, the keys this test reads.
const Row = struct { line: u32, class: []const u8, exit: ?u8 = null, diff: ?[]const u8 = null };
const Report = struct { rows: []const Row, refusals: []const std.json.Value };

/// A row of `expect.txt`: `<line> <class> <exit or -> <pass or fail> [a text the failure holds]`.
const Want = struct { line: u32, class: []const u8, exit: ?u8, pass: bool, holds: []const u8 };

fn parseWant(a: std.mem.Allocator, text: []const u8) ![]const Want {
    var out: std.ArrayList(Want) = .empty;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        if (line.len == 0 or line[0] == '#') continue;
        var words = std.mem.splitScalar(u8, line, ' ');
        const n = try std.fmt.parseInt(u32, words.next().?, 10);
        const class = words.next().?;
        const exit = words.next().?;
        const verdict = words.next().?;
        if (!std.mem.eql(u8, verdict, "pass") and !std.mem.eql(u8, verdict, "fail")) return error.BadExpectLine;
        try out.append(a, .{
            .line = n,
            .class = class,
            .exit = if (std.mem.eql(u8, exit, "-")) null else try std.fmt.parseInt(u8, exit, 10),
            .pass = std.mem.eql(u8, verdict, "pass"),
            .holds = words.rest(),
        });
    }
    return out.items;
}

const Keycheck = enum { refuses_bad, accepts_all };

/// Runs the fixture `<fixture>/page.md` (`<lang>/<case>`) with keycheck bound to the build `keycheck`, in work directory `work-<tag>`,
/// and holds its report to `<fixture>/<expect>`. Each call gives its own `tag`, so no two runs share a directory.
fn expectCase(tag: []const u8, fixture: []const u8, expect: []const u8, keycheck: Keycheck) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const e = try env(a);
    var root = try std.fs.cwd().openDir(e.root, .{});
    defer root.close();
    const page = try std.fs.path.join(a, &.{ fixture, "page.md" });
    const work = try std.fs.path.join(a, &.{ e.root, try std.fmt.allocPrint(a, "work-{s}", .{tag}) });
    const report_path = try std.fmt.allocPrint(a, "report-{s}.json", .{tag});
    const tool = try std.fmt.allocPrint(a, "keycheck={s}", .{if (keycheck == .refuses_bad) e.keycheck else e.accepts_all});
    const argv: []const []const u8 = &.{ "docblocks", "run", "--docs", "docs.toml", "--page", page, "--work", work, "--report", report_path, "--sh", e.sh_program, "--python", e.python, "--tool", tool };
    const host: os.Host = .{ .cwd = e.root };
    const got = try cli.run(a, root, argv, .{ .cwd = e.root, .spawner = host.spawner() });
    if (got.code == 2) {
        std.debug.print("{s}: docblocks run exited 2: {s}\n", .{ tag, got.stdout });
        return error.TestRunRefused;
    }
    const bytes = try root.readFileAlloc(a, report_path, 1 << 20);
    errdefer std.debug.print("{s}: {s} with keycheck {s}: exit {d}\n{s}\nreport: {s}\n", .{ tag, fixture, @tagName(keycheck), got.code, got.stdout, bytes });
    const report = try std.json.parseFromSliceLeaky(Report, a, bytes, .{ .ignore_unknown_fields = true });
    const want = try parseWant(a, try root.readFileAlloc(a, try std.fs.path.join(a, &.{ fixture, expect }), 1 << 16));
    try t.expectEqual(@as(usize, 0), report.refusals.len);
    try t.expectEqual(want.len, report.rows.len);
    var failed = false;
    for (want, report.rows) |w, r| {
        try t.expectEqual(w.line, r.line);
        try t.expectEqualStrings(w.class, r.class);
        try t.expectEqual(w.exit, r.exit);
        try t.expectEqual(w.pass, r.diff == null);
        if (w.holds.len > 0) try t.expect(std.mem.indexOf(u8, r.diff.?, w.holds) != null);
        failed = failed or !w.pass;
    }
    try t.expectEqual(@as(u8, @intFromBool(failed)), got.code);
}

test "sh_pass" {
    try expectCase("sh_pass", "sh/pass", "expect.txt", .refuses_bad);
}

test "sh_syntax_error" {
    try expectCase("sh_syntax_error", "sh/syntax_error", "expect.txt", .refuses_bad);
}

test "sh_run_error" {
    try expectCase("sh_run_error", "sh/run_error", "expect.txt", .refuses_bad);
}

test "sh_no_run_syntax_only" {
    try expectCase("sh_no_run_syntax_only", "sh/no_run", "expect.txt", .refuses_bad);
}

test "sh_tools_on_path_only_bound_names" {
    try expectCase("sh_tools_on_path_only_bound_names", "sh/tools_on_path", "expect.txt", .refuses_bad);
}

test "block_goes_red_when_tool_refuses" {
    // The page says keycheck refuses `bad`: with keycheck the block that claims `bad` is accepted is red, and with the build of
    // keycheck that accepts every key the block that says the refusal is red instead.
    try expectCase("tool-refuses", "sh/tool_refuses", "expect.txt", .refuses_bad);
    try expectCase("tool-accepts-all", "sh/tool_refuses", "expect_accepts_all.txt", .accepts_all);
}

test "py_pass" {
    try expectCase("py_pass", "python/pass", "expect.txt", .refuses_bad);
}

test "py_syntax_error" {
    try expectCase("py_syntax_error", "python/syntax_error", "expect.txt", .refuses_bad);
}

test "py_run_error" {
    try expectCase("py_run_error", "python/run_error", "expect.txt", .refuses_bad);
}

test "py_no_run_compiles_only" {
    try expectCase("py_no_run_compiles_only", "python/no_run", "expect.txt", .refuses_bad);
}

test "py_isolated_mode_ignores_cwd_module" {
    try expectCase("py_isolated_mode_ignores_cwd_module", "python/isolated", "expect.txt", .refuses_bad);
}

test "every language of the table gives the expected report on its pass, syntax error and run error fixtures" {
    for (langs.table) |l| {
        for ([_][]const u8{ "pass", "syntax_error", "run_error" }) |case| {
            var tag: [64]u8 = undefined;
            var fixture: [64]u8 = undefined;
            try expectCase(try std.fmt.bufPrint(&tag, "table-{s}-{s}", .{ l.name, case }), try std.fmt.bufPrint(&fixture, "{s}/{s}", .{ l.name, case }), "expect.txt", .refuses_bad);
        }
    }
}
