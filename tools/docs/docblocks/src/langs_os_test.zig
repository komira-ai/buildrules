// SPDX-License-Identifier: Apache-2.0
//! //tools/docs/docblocks:langs_integration: the language runners (langs.zig) with the kernel (os.zig), on the farm. Each fixture of
//! testdata/langs is a page run by `docblocks run` (cli.zig, in this process) with the pinned toolchains, and its report is held to
//! the hand-written `expect.txt` beside the page: for each block, its line, class, exit status, whether it passed, and a text its
//! failure holds. The flags of every run:
//!
//!     --sh       the pinned busybox
//!     --python   the pinned CPython (python.bzl)
//!     --rustc    the pinned rustc of rules/rust (toolchains//:sysroot), through its launcher rules/rust/rustc_launch.zig, which links
//!                with the zig of the toolchain (toolchains//:zig)
//!     --zig      the pinned zig 0.15.2 of rules/pins (zig_next), the one docblocks is built with
//!     --node     the pinned node of rules/node, with the C++ runtime of its conda packages
//!     --tsc      lib/tsc.js of the typescript package the browser scripts pin (tools/docs/browser/pins.lock.bzl)
//!     --tool     keycheck=testdata/keycheck.zig
//!
//! The launcher of rustc takes the sysroot and the zig before rustc's arguments, and node loads the C++ runtime through LD_LIBRARY_PATH,
//! which the runner contract does not pass: each is bound as a copy of testdata/launch.zig, made in the test's directory beside the
//! `.cfg` that says what it adds.
//!
//! The programs are environment variables of the test action (`exec_tools` in the BUCK file: BUSYBOX, PYTHON, the directory of the
//! unpacked CPython, KEYCHECK, KEYCHECK_ACCEPTS_ALL, LAUNCH, RUSTC_LAUNCH, RUST_SYSROOT, RUST_ZIG, ZIG, NODE, NODE_LIBS and
//! TYPESCRIPT), and the fixtures are in the writable directory BUILDRULES_TEST_WORK (`data`), where each test also makes its own work
//! directory. These variables are how the build rule hands a test its inputs (os_test.zig and main_test.zig say the same), not
//! settings of the tool.

const std = @import("std");
const cli = @import("cli.zig");
const langs = @import("langs.zig");
const os = @import("os.zig");
const t = std.testing;

const Env = struct {
    root: []const u8,
    sh_program: []const u8,
    python: []const u8,
    keycheck: []const u8,
    accepts_all: []const u8,
    launch: []const u8,
    rustc_launch: []const u8,
    rust_sysroot: []const u8,
    rust_zig: []const u8,
    zig: []const u8,
    node: []const u8,
    node_libs: []const u8,
    tsc: []const u8,
};

fn env(a: std.mem.Allocator) !Env {
    const work = try std.fs.cwd().realpathAlloc(a, try std.process.getEnvVarOwned(a, "BUILDRULES_TEST_WORK"));
    return .{
        .root = try std.fs.path.join(a, &.{ work, "langs" }),
        .sh_program = try std.process.getEnvVarOwned(a, "BUSYBOX"),
        .python = try std.fs.path.join(a, &.{ try std.process.getEnvVarOwned(a, "PYTHON"), "bin/python3.12" }),
        .keycheck = try std.process.getEnvVarOwned(a, "KEYCHECK"),
        .accepts_all = try std.process.getEnvVarOwned(a, "KEYCHECK_ACCEPTS_ALL"),
        .launch = try std.process.getEnvVarOwned(a, "LAUNCH"),
        .rustc_launch = try std.process.getEnvVarOwned(a, "RUSTC_LAUNCH"),
        .rust_sysroot = try std.process.getEnvVarOwned(a, "RUST_SYSROOT"),
        .rust_zig = try std.process.getEnvVarOwned(a, "RUST_ZIG"),
        .zig = try std.fs.path.join(a, &.{ try std.process.getEnvVarOwned(a, "ZIG"), "zig" }),
        .node = try std.fs.path.join(a, &.{ try std.process.getEnvVarOwned(a, "NODE"), "bin/node" }),
        .node_libs = try std.fs.path.join(a, &.{ try std.process.getEnvVarOwned(a, "NODE_LIBS"), "lib" }),
        .tsc = try std.fs.path.join(a, &.{ try std.process.getEnvVarOwned(a, "TYPESCRIPT"), "lib/tsc.js" }),
    };
}

/// The zig spelling of the glibc target the rustc launcher links for (rules/rust/pins.bzl, ZIG_CC_TARGET).
const glibc_target = "x86_64-linux-gnu.2.34";

/// A copy of testdata/launch.zig at `<dir>/<name>`, and its `.cfg` of `lines`: the path to bind.
fn launcher(a: std.mem.Allocator, e: Env, dir: []const u8, name: []const u8, lines: []const []const u8) ![]const u8 {
    const path = try std.fs.path.join(a, &.{ dir, name });
    try std.fs.copyFileAbsolute(e.launch, path, .{});
    var cfg: std.ArrayList(u8) = .empty;
    for (lines) |l| try cfg.appendSlice(a, try std.fmt.allocPrint(a, "{s}\n", .{l}));
    try std.fs.cwd().writeFile(.{ .sub_path = try std.fmt.allocPrint(a, "{s}.cfg", .{path}), .data = cfg.items });
    return path;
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
    const progs = try std.fs.path.join(a, &.{ e.root, try std.fmt.allocPrint(a, "progs-{s}", .{tag}) });
    try std.fs.cwd().makePath(progs);
    const rustc = try launcher(a, e, progs, "rustc", &.{
        try std.fmt.allocPrint(a, "arg {s}", .{e.rustc_launch}),
        try std.fmt.allocPrint(a, "arg {s}", .{e.rust_sysroot}),
        try std.fmt.allocPrint(a, "arg {s}", .{e.rust_zig}),
        "arg " ++ glibc_target,
        "arg --",
    });
    const node = try launcher(a, e, progs, "node", &.{
        try std.fmt.allocPrint(a, "env LD_LIBRARY_PATH={s}", .{e.node_libs}),
        try std.fmt.allocPrint(a, "arg {s}", .{e.node}),
    });
    const head: []const []const u8 = &.{ "docblocks", "run", "--docs", "docs.toml", "--page", page, "--work", work, "--report", report_path };
    const programs: []const []const u8 = &.{ "--sh", e.sh_program, "--python", e.python, "--rustc", rustc, "--zig", e.zig, "--node", node, "--tsc", e.tsc };
    const argv = try std.mem.concat(a, []const u8, &.{ head, programs, &.{ "--tool", tool } });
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

test "rust_pass" {
    try expectCase("rust_pass", "rust/pass", "expect.txt", .refuses_bad);
}

test "rust_syntax_error" {
    try expectCase("rust_syntax_error", "rust/syntax_error", "expect.txt", .refuses_bad);
}

test "rust_run_error" {
    try expectCase("rust_run_error", "rust/run_error", "expect.txt", .refuses_bad);
}

test "rust_no_run_compiles_only" {
    try expectCase("rust_no_run_compiles_only", "rust/no_run", "expect.txt", .refuses_bad);
}

test "zig_pass" {
    try expectCase("zig_pass", "zig/pass", "expect.txt", .refuses_bad);
}

test "zig_syntax_error" {
    try expectCase("zig_syntax_error", "zig/syntax_error", "expect.txt", .refuses_bad);
}

test "zig_run_error" {
    try expectCase("zig_run_error", "zig/run_error", "expect.txt", .refuses_bad);
}

test "zig_no_run_ast_check_only" {
    try expectCase("zig_no_run_ast_check_only", "zig/no_run", "expect.txt", .refuses_bad);
}

test "ts_pass" {
    try expectCase("ts_pass", "typescript/pass", "expect.txt", .refuses_bad);
}

test "ts_syntax_error" {
    try expectCase("ts_syntax_error", "typescript/syntax_error", "expect.txt", .refuses_bad);
}

test "ts_type_error" {
    try expectCase("ts_type_error", "typescript/type_error", "expect.txt", .refuses_bad);
}

test "ts_run_error" {
    try expectCase("ts_run_error", "typescript/run_error", "expect.txt", .refuses_bad);
}

test "ts_no_run_type_checks_only" {
    try expectCase("ts_no_run_type_checks_only", "typescript/no_run", "expect.txt", .refuses_bad);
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
