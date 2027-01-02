//! The shipped zig_cover executable as a process, over small packages whose coverage is known: `zig test` of this file, run as a build action by
//! `:zig_cover_exe_test`, a validation of `:zig_cover`. The cases in zig_cover_test.zig call the pure parts; these run the executable the public
//! target hands out with the pinned zig, kcov and cov_normalize (the zig_test's `env_tools`: ZIG_COVER, PINNED_ZIG and PINNED_ZIG_012 the pinned
//! zigs' directories, KCOV the distribution's directory, NORMALIZE; without them every case fails) over fixtures written into a directory of their own, and check what only a
//! run shows: which lines and blocks a test reaches and which it does not, that the code no test calls is absent, that a failing test, a leak and a
//! logged error fail the run and leave no report, and that the report names repository paths.
//!
//! Each case builds and runs one test executable, so a case costs a compile. The zig cache of the standard library is shared by the cases.

const std = @import("std");

const mini = @embedFile("fixtures/zig_cover/mini.zig");
const mini_test = @embedFile("fixtures/zig_cover/mini_test.zig");
const fail_test = @embedFile("fixtures/zig_cover/fail_test.zig");
const hang_test = @embedFile("fixtures/zig_cover/hang_test.zig");
const nondumpable_test = @embedFile("fixtures/zig_cover/nondumpable_test.zig");
const leak_test = @embedFile("fixtures/zig_cover/leak_test.zig");
const log_test = @embedFile("fixtures/zig_cover/log_test.zig");
const wrap_test = @embedFile("fixtures/zig_cover/wrap_test.zig");
const arms = @embedFile("fixtures/zig_cover/arms.zig");
const arms_test = @embedFile("fixtures/zig_cover/arms_test.zig");
const split = @embedFile("fixtures/zig_cover/split.zig");
const split_one_test = @embedFile("fixtures/zig_cover/split_one_test.zig");
const split_two_test = @embedFile("fixtures/zig_cover/split_two_test.zig");
const split_both_test = @embedFile("fixtures/zig_cover/split_both_test.zig");
const sweep_test = @embedFile("fixtures/zig_cover/sweep_test.zig");
const runner = @embedFile("zig_cov_runner.zig");

fn tool(a: std.mem.Allocator, name: []const u8) ![]const u8 {
    const v = std.process.getEnvVarOwned(a, name) catch {
        std.debug.print("the test target does not pass {s} (env_tools), so the tool cannot be run\n", .{name});
        return error.TestToolMissing;
    };
    return std.fs.cwd().realpathAlloc(a, v);
}

/// The line (1-based) of the first line of `text` holding `needle`.
fn lineOf(text: []const u8, needle: []const u8) !usize {
    var n: usize = 1;
    var it = std.mem.splitScalar(u8, text, '\n');
    while (it.next()) |l| : (n += 1) {
        if (std.mem.indexOf(u8, l, needle) != null) return n;
    }
    return error.TestUnexpectedResult;
}

const Run = struct { code: u8, stderr: []const u8, lines: ?[]const u8, blocks: ?[]const u8, counters: ?[]const u8 = null };

/// The standard library's cache of the cases, one per zig (a cache is not shared between versions).
var shared_cache = [2]?[]const u8{ null, null };

/// A fresh directory with the fixtures (`fx/mini.zig`, the test file as `fx/t_test.zig` and the runner), zig_cover run in it over
/// `fx/t_test.zig` including `fx/mini.zig` and `extra`, and what it wrote.
fn cover(a: std.mem.Allocator, zig: []const u8, test_source: []const u8, extra: []const []const u8) !Run {
    return coverCode(a, zig, "mini.zig", mini, test_source, extra);
}

/// `cover` with another code under test: `code_source` written as `fx/<code_name>`, which the test file imports, and the one file included.
fn coverCode(a: std.mem.Allocator, zig: []const u8, code_name: []const u8, code_source: []const u8, test_source: []const u8, extra: []const []const u8) !Run {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.makePath("fx");
    const code_path = try std.fmt.allocPrint(a, "fx/{s}", .{code_name});
    try tmp.dir.writeFile(.{ .sub_path = code_path, .data = code_source });
    try tmp.dir.writeFile(.{ .sub_path = "fx/t_test.zig", .data = test_source });
    // The root as a zig argument file that links libc, for a run given `--root @fx/libc.args`.
    try tmp.dir.writeFile(.{ .sub_path = "fx/libc.args", .data = "-lc\nfx/t_test.zig\n" });
    try tmp.dir.writeFile(.{ .sub_path = "zig_cov_runner.zig", .data = runner });
    const root = try tmp.dir.realpathAlloc(a, ".");
    const which: usize = if (std.mem.eql(u8, zig, "PINNED_ZIG")) 0 else 1;
    if (shared_cache[which] == null) {
        const here = try std.fs.cwd().realpathAlloc(std.heap.page_allocator, ".");
        shared_cache[which] = try std.fmt.allocPrint(std.heap.page_allocator, "{s}/.zig-cache-shared-{d}", .{ here, which });
    }
    var argv = std.ArrayList([]const u8).empty;
    try argv.appendSlice(a, &.{
        try tool(a, "ZIG_COVER"),
        "--zig",
        try tool(a, zig),
        "--target",
        "x86_64-linux-musl",
        "--root",
        "fx/t_test.zig",
        "--kcov",
        try tool(a, "KCOV"),
        "--normalize",
        try tool(a, "NORMALIZE"),
        "--out-lines",
        "out/lines.xml",
        "--must-contain",
        code_path,
        "--limit-s",
        "600",
        "--label",
        "//fx:coverage (t)",
        "--include",
        code_path,
    });
    try argv.appendSlice(a, extra);
    var env = std.process.EnvMap.init(a);
    try env.put("PATH", "/usr/bin:/bin");
    try env.put("HOME", root);
    try env.put("ZIG_GLOBAL_CACHE_DIR", shared_cache[which].?);
    try env.put("ZIG_LOCAL_CACHE_DIR", try std.fs.path.join(a, &.{ root, ".zig-cache" }));
    try tmp.dir.makePath("out");
    const r = try std.process.Child.run(.{ .allocator = a, .argv = argv.items, .cwd_dir = tmp.dir, .env_map = &env, .max_output_bytes = 1 << 22 });
    const code: u8 = switch (r.term) {
        .Exited => |c| c,
        else => {
            std.debug.print("zig_cover did not exit: {any}; stderr:\n{s}\n", .{ r.term, r.stderr });
            return error.TestUnexpectedResult;
        },
    };
    return .{
        .code = code,
        .stderr = r.stderr,
        .lines = tmp.dir.readFileAlloc(a, "out/lines.xml", 1 << 20) catch null,
        .blocks = tmp.dir.readFileAlloc(a, "out/blocks", 1 << 20) catch null,
        .counters = tmp.dir.readFileAlloc(a, "out/counters", 1 << 22) catch null,
    };
}

const BLOCKS = [_][]const u8{ "--runner", "zig_cov_runner.zig", "--out-blocks", "out/blocks" };

/// A share's options: its counters in place of the block report.
const COUNTERS = [_][]const u8{ "--runner", "zig_cov_runner.zig", "--out-counters", "out/counters" };

/// The `<class>` of `file` in a normalized report.
fn classOf(xml: []const u8, file: []const u8) ![]const u8 {
    var buf: [128]u8 = undefined;
    const needle = try std.fmt.bufPrint(&buf, "filename=\"{s}\">", .{file});
    const at = std.mem.indexOf(u8, xml, needle) orelse return error.TestUnexpectedResult;
    const rest = xml[at..];
    return rest[0 .. std.mem.indexOf(u8, rest, "</class>") orelse return error.TestUnexpectedResult];
}

fn lineHits(xml: []const u8, line: usize) ?[]const u8 {
    var buf: [48]u8 = undefined;
    const needle = std.fmt.bufPrint(&buf, "<line number=\"{d}\" hits=\"", .{line}) catch unreachable;
    const at = std.mem.indexOf(u8, xml, needle) orelse return null;
    const rest = xml[at + needle.len ..];
    return rest[0..std.mem.indexOfScalar(u8, rest, '"').?];
}

/// A row of a blocks file: `# blocks v3` rows have a `k`, `# blocks v2` rows are read as `k` 0.
const Row = struct { line: usize, column: usize, k: usize, hit: usize, total: usize };

fn rowsOf(a: std.mem.Allocator, blocks: []const u8) ![]Row {
    var out = std.ArrayList(Row).empty;
    var it = std.mem.splitScalar(u8, blocks, '\n');
    const with_k = std.mem.eql(u8, it.next() orelse return error.TestUnexpectedResult, "# blocks v3");
    while (it.next()) |row| {
        if (row.len == 0) continue;
        var f = std.mem.splitScalar(u8, row, '\t');
        _ = f.next();
        var fields: [5]usize = .{ 0, 0, 0, 0, 0 };
        for (&fields, 0..) |*v, i| {
            if (i == 2 and !with_k) continue;
            v.* = try std.fmt.parseInt(usize, f.next() orelse return error.TestUnexpectedResult, 10);
        }
        try out.append(a, .{ .line = fields[0], .column = fields[1], .k = fields[2], .hit = fields[3], .total = fields[4] });
    }
    return out.toOwnedSlice(a);
}

/// Blocks that ran, and blocks.
const Count = struct { hit: usize, total: usize };

/// The blocks that ran and the blocks there are, over the rows of the blocks file.
fn blockTotals(blocks: []const u8) !Count {
    return blocksWhere(blocks, null);
}

/// The blocks on `line` that ran and the blocks there are, over all its rows.
fn blocksOn(blocks: []const u8, line: usize) !Count {
    return blocksWhere(blocks, line);
}

fn blocksWhere(blocks: []const u8, line: ?usize) !Count {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    var hit: usize = 0;
    var total: usize = 0;
    for (try rowsOf(arena.allocator(), blocks)) |r| {
        if (line != null and r.line != line.?) continue;
        hit += r.hit;
        total += r.total;
    }
    return .{ .hit = hit, .total = total };
}

/// The number of rows of the blocks file on `line`.
fn rowsOn(blocks: []const u8, line: usize) usize {
    var rows: usize = 0;
    var it = std.mem.splitScalar(u8, blocks, '\n');
    while (it.next()) |row| {
        var f = std.mem.splitScalar(u8, row, '\t');
        _ = f.next() orelse continue;
        const l = std.fmt.parseInt(usize, f.next() orelse continue, 10) catch continue;
        if (l == line) rows += 1;
    }
    return rows;
}

test "a passing run: the arms the tests reach are hit, the arm they do not is not, in lines and in blocks, in repository paths" {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const r = try cover(a, "PINNED_ZIG", mini_test, &BLOCKS);
    if (r.code != 0) {
        std.debug.print("exit {d}; stderr:\n{s}\n", .{ r.code, r.stderr });
        return error.TestUnexpectedResult;
    }
    const whole = r.lines orelse return error.TestUnexpectedResult;
    const xml = try classOf(whole, "fx/mini.zig");
    const blocks = r.blocks orelse return error.TestUnexpectedResult;

    // Lines: kcov's, mapped to the repository path, clamped to 0 or 1.
    try std.testing.expect(std.mem.indexOf(u8, whole, "<class name=\"fx/mini.zig\" filename=\"fx/mini.zig\">") != null);
    try std.testing.expectEqualStrings("1", lineHits(xml, try lineOf(mini, "return \"negative\"")) orelse "missing");
    try std.testing.expectEqualStrings("1", lineHits(xml, try lineOf(mini, "return \"positive\"")) orelse "missing");
    try std.testing.expectEqualStrings("0", lineHits(xml, try lineOf(mini, "return \"zero\"")) orelse "missing");
    // No absolute path of the run is in the report. (kcov is told the top-level directories of the included files, so the test file beside them is listed too; the summary
    // counts only the package's own sources.)
    try std.testing.expect(std.mem.indexOf(u8, whole, "/tmp") == null and std.mem.indexOf(u8, whole, ".zig-cache") == null and std.mem.indexOf(u8, whole, "filename=\"/") == null);

    // Blocks: the compiler's, counted per position. classify has five: the entry, and the two arms of each of its two conditions; the one the
    // tests do not reach is the arm of `n == 0` that returns "zero".
    try std.testing.expect(std.mem.startsWith(u8, blocks, "# blocks v3\n"));
    var it = std.mem.splitScalar(u8, blocks, '\n');
    _ = it.next();
    while (it.next()) |row| {
        if (row.len == 0) continue;
        try std.testing.expect(std.mem.startsWith(u8, row, "fx/mini.zig\t"));
    }
    const totals = try blockTotals(blocks);
    try std.testing.expectEqual(@as(usize, 5), totals.total);
    try std.testing.expectEqual(@as(usize, 4), totals.hit);
    // The function nothing calls was never compiled: neither report has a row for it.
    const never = try lineOf(mini, "return n + 1");
    try std.testing.expect(lineHits(xml, never) == null);
    try std.testing.expectEqual(@as(usize, 0), rowsOn(blocks, never));
}

test "a failing test fails the run with the test's status and leaves no report" {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const r = try cover(arena.allocator(), "PINNED_ZIG", fail_test, &BLOCKS);
    try std.testing.expect(r.code != 0);
    try std.testing.expect(std.mem.indexOf(u8, r.stderr, "FAIL (TestExpectedEqual)") != null);
    try std.testing.expect(r.lines == null and r.blocks == null);
}

test "a test that never ends is stopped at --limit-s: exit 125, the hang line naming --label, the processes of the run with tracer and wchan, the run's output, and no report" {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    // The test blocks for ever, so the run cannot end by itself and the outcome does not depend on how long anything takes. A later --limit-s wins.
    const r = try cover(arena.allocator(), "PINNED_ZIG", hang_test, &(BLOCKS ++ [_][]const u8{ "--limit-s", "1" }));
    try std.testing.expectEqual(@as(u8, 125), r.code);
    try std.testing.expect(std.mem.startsWith(u8, r.stderr, "hang limit: //fx:coverage (t) did not finish within 1 s and was stopped; a test never waits on time, so this means it hung (an event that never came)\n"));
    try std.testing.expect(std.mem.indexOf(u8, r.stderr, "zig_cover: the processes of the run at the limit, below the one zig_cover started (pid ppid state tracer wchan name):\n") != null);
    // kcov is the process zig_cover started; nothing traces it.
    const row = std.mem.indexOf(u8, r.stderr, "zig_cover:   ") orelse return error.TestUnexpectedResult;
    const line = r.stderr[row..][0..std.mem.indexOfScalar(u8, r.stderr[row..], '\n').?];
    try std.testing.expect(std.mem.indexOf(u8, line, " tracer 0 wchan ") != null);
    try std.testing.expect(std.mem.endsWith(u8, line, " kcov"));
    try std.testing.expect(std.mem.indexOf(u8, r.stderr, "zig_cover: the last output of the run:\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, r.stderr, "kcov (or the test under it) exited") == null);
    try std.testing.expect(r.lines == null and r.blocks == null);
}

/// The case of nondumpable_test.zig that cannot run under kcov, by the name the runner gives it, as a package lists it in `not_under_kcov`.
const nondumpable_case = "t_test.test.a child that makes itself not dumpable runs code no test has run";

test "a test whose forked child makes itself not dumpable (as the sandbox's init does) ends within its limit, and the other tests of its file are measured" {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // The options the rule gives a test with a case in not_under_kcov.
    const r = try cover(a, "PINNED_ZIG", nondumpable_test, &(BLOCKS ++ [_][]const u8{ "--limit-s", "120", "--skip", nondumpable_case }));
    if (r.code != 0) {
        std.debug.print("exit {d}; stderr:\n{s}\n", .{ r.code, r.stderr });
        return error.TestUnexpectedResult;
    }
    const xml = try classOf(r.lines orelse return error.TestUnexpectedResult, "fx/mini.zig");
    try std.testing.expectEqualStrings("1", lineHits(xml, try lineOf(mini, "return \"zero\"")) orelse "missing");
    // The listed case did not run under kcov, and says so; the arm only it reaches is not counted as run.
    try std.testing.expect(std.mem.indexOf(u8, r.stderr, "1/2 " ++ nondumpable_case ++ "...NOT UNDER KCOV\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, r.stderr, "1 not run under kcov (the coverage rule's not_under_kcov says why).\n") != null);
    try std.testing.expectEqualStrings("0", lineHits(xml, try lineOf(mini, "return \"negative\"")) orelse "missing");
}

test "a --skip that names no case of the program fails the run before any case runs, naming it, with no report" {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const r = try cover(arena.allocator(), "PINNED_ZIG", mini_test, &(BLOCKS ++ [_][]const u8{ "--skip", "t_test.test.renamed long ago" }));
    try std.testing.expectEqual(@as(u8, 2), r.code);
    try std.testing.expect(std.mem.indexOf(u8, r.stderr, "zig_cov_runner: --skip=t_test.test.renamed long ago names no case of this program: correct or remove the entry of not_under_kcov\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, r.stderr, "...OK") == null);
    try std.testing.expect(r.lines == null and r.blocks == null);
}

test "a test that leaks memory fails the run, as zig's own runner fails it" {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const r = try cover(arena.allocator(), "PINNED_ZIG", leak_test, &BLOCKS);
    try std.testing.expect(r.code != 0);
    try std.testing.expect(std.mem.indexOf(u8, r.stderr, "1 tests leaked memory") != null);
    try std.testing.expect(r.lines == null and r.blocks == null);
}

test "an error logged by a test that passes fails the run, as zig's own runner fails it" {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const r = try cover(arena.allocator(), "PINNED_ZIG", log_test, &BLOCKS);
    try std.testing.expect(r.code != 0);
    try std.testing.expect(std.mem.indexOf(u8, r.stderr, "1 errors were logged") != null);
    try std.testing.expect(r.lines == null and r.blocks == null);
}

test "--no-blocks, for a test built by zig 0.12: lines only, and the block report is not taken" {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const r = try cover(a, "PINNED_ZIG_012", mini_test, &.{"--no-blocks"});
    if (r.code != 0) {
        std.debug.print("exit {d}; stderr:\n{s}\n", .{ r.code, r.stderr });
        return error.TestUnexpectedResult;
    }
    try std.testing.expectEqualStrings("0", lineHits(r.lines orelse return error.TestUnexpectedResult, try lineOf(mini, "return \"zero\"")) orelse "missing");
    try std.testing.expect(r.blocks == null);
}

test "a file asked for that the executable holds no code of is refused, with no report" {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    // `--must-contain` names mini.zig, which is included; the block report of a run that has no block of an included file is refused.
    const r = try cover(arena.allocator(), "PINNED_ZIG", "const std = @import(\"std\");\ntest \"nothing of mini.zig is reached\" {\n    try std.testing.expect(true);\n}\n", &BLOCKS);
    try std.testing.expect(r.code != 0);
    try std.testing.expect(r.lines == null and r.blocks == null);
}

test "a block that ran 256 times, over several tests, is a block that ran (the 8-bit counters wrap; the runner keeps them from wrapping to zero)" {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const r = try cover(arena.allocator(), "PINNED_ZIG", wrap_test, &BLOCKS);
    if (r.code != 0) {
        std.debug.print("exit {d}; stderr:\n{s}\n", .{ r.code, r.stderr });
        return error.TestUnexpectedResult;
    }
    const totals = try blockTotals(r.blocks orelse return error.TestUnexpectedResult);
    // The same five blocks and the same four hit as in the passing run of mini_test.zig: the zero arm is the one that did not run.
    try std.testing.expectEqual(@as(usize, 5), totals.total);
    try std.testing.expectEqual(@as(usize, 4), totals.hit);
}

test "a block is placed at the statement its arm runs, not at the code compiled before it: an error arm a test runs reads as run, the arms no test runs stay missed" {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try expectArms(try coverCode(a, "PINNED_ZIG", "arms.zig", arms, arms_test, &BLOCKS));
}

test "with libc linked (a root argument file with -lc, as a package with C libraries has): the runner builds and places the blocks the same way" {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try expectArms(try coverCode(a, "PINNED_ZIG", "arms.zig", arms, arms_test, &(BLOCKS ++ [_][]const u8{ "--root", "@fx/libc.args" })));
}

/// The blocks of a run of `arms_test.zig`: the two arms no test runs are missed, each on its own line, and nothing else is.
fn expectArms(r: Run) !void {
    if (r.code != 0) {
        std.debug.print("exit {d}; stderr:\n{s}\n", .{ r.code, r.stderr });
        return error.TestUnexpectedResult;
    }
    const blocks = r.blocks orelse return error.TestUnexpectedResult;
    std.debug.print("blocks of arms.zig:\n{s}", .{blocks});
    // Two arms do not run: `lookup`'s error for 9, and the error arm of `try lookup(x)` in `resolve`. Every other block ran.
    const totals = try blockTotals(blocks);
    try std.testing.expectEqual(@as(usize, 2), totals.total - totals.hit);
    // The line that returns the error of `check`, which the first test runs, has no block that did not run. Placed at the address of its first
    // instruction, the error arm of `try` on the line before read as this line's.
    const returned = try blocksOn(blocks, try lineOf(arms, "return check(p);"));
    try std.testing.expectEqual(returned.total, returned.hit);
    // The two arms that do not run are on their own lines.
    const tried = try blocksOn(blocks, try lineOf(arms, "const p = try lookup(x)"));
    try std.testing.expectEqual(@as(usize, 1), tried.total - tried.hit);
    const nine = try blocksOn(blocks, try lineOf(arms, "if (x == 9)"));
    try std.testing.expectEqual(@as(usize, 1), nine.total - nine.hit);
}

/// cov_summary over the line and block reports of `runs`, in a directory of its own: its `branches total` line.
fn branchTotal(a: std.mem.Allocator, runs: []const Run) ![]const u8 {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var argv = std.ArrayList([]const u8).empty;
    try argv.appendSlice(a, &.{ try tool(a, "COV_SUMMARY"), "--out", "coverage.txt", "--expect", "fx/split.zig" });
    var reports = std.ArrayList([]const u8).empty;
    for (runs, 0..) |r, i| {
        const lines_name = try std.fmt.allocPrint(a, "lines{d}.xml", .{i});
        const blocks_name = try std.fmt.allocPrint(a, "blocks{d}", .{i});
        try tmp.dir.writeFile(.{ .sub_path = lines_name, .data = r.lines orelse return error.TestUnexpectedResult });
        try tmp.dir.writeFile(.{ .sub_path = blocks_name, .data = r.blocks orelse return error.TestUnexpectedResult });
        try argv.appendSlice(a, &.{ "--blocks", blocks_name });
        try reports.append(a, lines_name);
    }
    try argv.appendSlice(a, reports.items);
    const r = try std.process.Child.run(.{ .allocator = a, .argv = argv.items, .cwd_dir = tmp.dir });
    if (r.term != .Exited or r.term.Exited != 0) {
        std.debug.print("cov_summary: {any}; stderr:\n{s}\n", .{ r.term, r.stderr });
        return error.TestUnexpectedResult;
    }
    const text = try tmp.dir.readFileAlloc(a, "coverage.txt", 1 << 20);
    const at = std.mem.indexOf(u8, text, "branches total ") orelse return error.TestUnexpectedResult;
    const rest = text[at..];
    return rest[0 .. std.mem.indexOfScalar(u8, rest, '\n') orelse rest.len];
}

test "the reports of two tests, each running one of two blocks at one source position, count both: the package's figure is that of one executable running both" {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var runs: [3]Run = undefined;
    for (&runs, [_][]const u8{ split_one_test, split_two_test, split_both_test }) |*r, source| {
        r.* = try coverCode(a, "PINNED_ZIG", "split.zig", split, source, &BLOCKS);
        if (r.code != 0) {
            std.debug.print("exit {d}; stderr:\n{s}\n", .{ r.code, r.stderr });
            return error.TestUnexpectedResult;
        }
    }
    for (runs, [_][]const u8{ "one name", "two names", "both" }) |r, name| std.debug.print("blocks of split.zig, {s}:\n{s}", .{ name, r.blocks.? });
    // The case is the one it is meant to be: at one position, each of the two tests ran a block the other did not, and a test of both ran both.
    const one = try rowsOf(a, runs[0].blocks.?);
    const two = try rowsOf(a, runs[1].blocks.?);
    const both = try rowsOf(a, runs[2].blocks.?);
    var shared = false;
    for (both) |b| {
        const there = countAt(both, b.line, b.column);
        const hit_one = countAt(one, b.line, b.column).hit;
        const hit_two = countAt(two, b.line, b.column).hit;
        shared = shared or (there.total >= 2 and hit_one > 0 and hit_two > 0 and hit_one < there.hit and hit_two < there.hit);
    }
    try std.testing.expect(shared);
    try std.testing.expectEqualStrings(try branchTotal(a, runs[2..3]), try branchTotal(a, runs[0..2]));
}

test "--test-filter: of two tests in one file the run is that of the one it keeps, and a filter that keeps none is refused, no block being recorded" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const kept = try coverCode(a, "PINNED_ZIG", "split.zig", split, split_both_test, &(BLOCKS ++ [_][]const u8{ "--test-filter", "t_test.test.the first of two" }));
    const alone = try coverCode(a, "PINNED_ZIG", "split.zig", split, split_two_test, &BLOCKS);
    for ([_]Run{ kept, alone }) |r| if (r.code != 0) {
        std.debug.print("exit {d}; stderr:\n{s}\n", .{ r.code, r.stderr });
        return error.TestUnexpectedResult;
    };
    try std.testing.expectEqualStrings(alone.blocks.?, kept.blocks.?);
    const none = try coverCode(a, "PINNED_ZIG", "split.zig", split, split_both_test, &(BLOCKS ++ [_][]const u8{ "--test-filter", "another_file." }));
    try std.testing.expect(none.code != 0);
    try std.testing.expect(none.blocks == null);
}

/// The blocks at `line`:`column` that ran and the blocks there, over the rows there (every `k`).
fn countAt(rows: []const Row, line: usize, column: usize) Count {
    var hit: usize = 0;
    var total: usize = 0;
    for (rows) |r| {
        if (r.line != line or r.column != column) continue;
        hit += r.hit;
        total += r.total;
    }
    return .{ .hit = hit, .total = total };
}

/// The shares `runs` of one program, each run by `coverCode` with `flag` k/n (`--shard` or `--sweep-share`); a share that fails fails the case.
fn coverShares(a: std.mem.Allocator, code_name: []const u8, code: []const u8, test_source: []const u8, flag: []const u8, runs: []Run) !void {
    for (runs, 1..) |*r, k| {
        const share = try std.fmt.allocPrint(a, "{d}/{d}", .{ k, runs.len });
        r.* = try coverCode(a, "PINNED_ZIG", code_name, code, test_source, &(COUNTERS ++ [_][]const u8{ flag, share }));
        if (r.code != 0 or r.counters == null or r.blocks != null) {
            std.debug.print("share {s}: exit {d}; stderr:\n{s}\n", .{ share, r.code, r.stderr });
            return error.TestUnexpectedResult;
        }
    }
}

/// `zig_cover merge` over the counters of `runs`, in a directory of its own: its exit status, stderr and block report.
fn mergeRuns(a: std.mem.Allocator, runs: []const Run, include: []const u8) !Run {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var argv = std.ArrayList([]const u8).empty;
    try argv.appendSlice(a, &.{ try tool(a, "ZIG_COVER"), "merge", "--out-blocks", "merged", "--include", include });
    for (runs, 0..) |r, i| {
        const name = try std.fmt.allocPrint(a, "share{d}.counters", .{i});
        try tmp.dir.writeFile(.{ .sub_path = name, .data = r.counters orelse return error.TestUnexpectedResult });
        try argv.append(a, name);
    }
    const r = try std.process.Child.run(.{ .allocator = a, .argv = argv.items, .cwd_dir = tmp.dir });
    return .{ .code = if (r.term == .Exited) r.term.Exited else 255, .stderr = r.stderr, .lines = null, .blocks = tmp.dir.readFileAlloc(a, "merged", 1 << 20) catch null };
}

/// The line numbers `<line number=... hits=...>` of `file`'s class in a normalized report, each with whether it was hit.
fn lineTable(a: std.mem.Allocator, xml: []const u8, file: []const u8) ![]const [2]usize {
    const class = try classOf(xml, file);
    var out = std.ArrayList([2]usize).empty;
    var at: usize = 0;
    const needle = "<line number=\"";
    while (std.mem.indexOfPos(u8, class, at, needle)) |i| {
        const rest = class[i + needle.len ..];
        const line = try std.fmt.parseInt(usize, rest[0 .. std.mem.indexOfScalar(u8, rest, '"') orelse return error.TestUnexpectedResult], 10);
        const hits = lineHits(class, line) orelse return error.TestUnexpectedResult;
        try out.append(a, .{ line, @intFromBool(!std.mem.eql(u8, hits, "0")) });
        at = i + needle.len;
    }
    return out.toOwnedSlice(a);
}

/// The line report of `shares` taken together, as cov_summary counts several reports (a line is hit when any report hit it), is the line report
/// of `whole`: the same lines of `file`, each hit or not alike.
fn expectLinesOfWhole(a: std.mem.Allocator, whole: Run, shares: []const Run, file: []const u8) !void {
    const want = try lineTable(a, whole.lines orelse return error.TestUnexpectedResult, file);
    try std.testing.expect(want.len > 0);
    const got = try a.dupe([2]usize, try lineTable(a, shares[0].lines orelse return error.TestUnexpectedResult, file));
    for (shares[1..]) |s| {
        const more = try lineTable(a, s.lines orelse return error.TestUnexpectedResult, file);
        try std.testing.expectEqual(got.len, more.len);
        for (got, more) |*g, m| {
            try std.testing.expectEqual(g[0], m[0]);
            g[1] |= m[1];
        }
    }
    try std.testing.expectEqualSlices([2]usize, want, got);
}

test "a program run in shares of its cases (--shard), merged, counts what one run of it counts, in lines and in blocks, where two block reports merged by position would count one of two" {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const whole = try coverCode(a, "PINNED_ZIG", "split.zig", split, split_both_test, &BLOCKS);
    if (whole.code != 0) {
        std.debug.print("exit {d}; stderr:\n{s}\n", .{ whole.code, whole.stderr });
        return error.TestUnexpectedResult;
    }
    var shares: [2]Run = undefined;
    try coverShares(a, "split.zig", split, split_both_test, "--shard", &shares);
    // Each share ran one of the two cases.
    for (shares, [_][]const u8{ "1/2 t_test.test.one name is not kept...OK", "2/2 t_test.test.the first of two names is kept...OK" }) |s, ran| {
        try std.testing.expect(std.mem.indexOf(u8, s.stderr, ran) != null);
        try std.testing.expect(std.mem.indexOf(u8, s.stderr, "All 1 tests passed.") != null);
    }
    const merged = try mergeRuns(a, &shares, "fx/split.zig");
    if (merged.code != 0) {
        std.debug.print("merge exit {d}; stderr:\n{s}\n", .{ merged.code, merged.stderr });
        return error.TestUnexpectedResult;
    }
    std.debug.print("blocks of split.zig, whole:\n{s}merged:\n{s}", .{ whole.blocks.?, merged.blocks.? });
    try std.testing.expectEqualStrings(whole.blocks.?, merged.blocks.?);
    // The position both cases reach, each one of its two blocks, reads two of two.
    const at = try blocksOn(merged.blocks.?, try lineOf(split, "if (names.len < 2) return;"));
    try std.testing.expect(at.total >= 2);
    try std.testing.expectEqual(at.total, at.hit);
    try expectLinesOfWhole(a, whole, &shares, "fx/split.zig");
}

test "a program run in shares of its sweeps (--sweep-share) makes a bounded share of the runs in each, and merged counts what one run of it counts, in lines and in blocks" {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const whole = try cover(a, "PINNED_ZIG", sweep_test, &BLOCKS);
    if (whole.code != 0) {
        std.debug.print("exit {d}; stderr:\n{s}\n", .{ whole.code, whole.stderr });
        return error.TestUnexpectedResult;
    }
    try std.testing.expect(std.mem.indexOf(u8, whole.stderr, "runs made: 10\n") != null);
    var shares: [3]Run = undefined;
    try coverShares(a, "mini.zig", mini, sweep_test, "--sweep-share", &shares);
    // The runs 0, 3, 6 and 9; 1, 4 and 7; 2, 5 and 8: ten in all, none twice, and no share more than a third of them rounded up.
    for (shares, [_][]const u8{ "runs made: 4\n", "runs made: 3\n", "runs made: 3\n" }) |s, made| try std.testing.expect(std.mem.indexOf(u8, s.stderr, made) != null);
    // The first share alone makes neither run 2 nor run 7: it misses the negative and the zero arm, which the others make.
    const first = try classOf(shares[0].lines.?, "fx/mini.zig");
    try std.testing.expectEqualStrings("0", lineHits(first, try lineOf(mini, "return \"negative\"")) orelse "missing");
    try std.testing.expectEqualStrings("0", lineHits(first, try lineOf(mini, "return \"zero\"")) orelse "missing");
    const merged = try mergeRuns(a, &shares, "fx/mini.zig");
    if (merged.code != 0) {
        std.debug.print("merge exit {d}; stderr:\n{s}\n", .{ merged.code, merged.stderr });
        return error.TestUnexpectedResult;
    }
    try std.testing.expectEqualStrings(whole.blocks.?, merged.blocks.?);
    // Every block of classify ran in the whole sweep: its entry and the two arms of each of its two conditions.
    const totals = try blockTotals(merged.blocks.?);
    try std.testing.expectEqual(@as(usize, 5), totals.total);
    try std.testing.expectEqual(@as(usize, 5), totals.hit);
    try expectLinesOfWhole(a, whole, &shares, "fx/mini.zig");
}

test "merge refuses the counters of shares of two programs, naming the files, and writes no report" {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var one: [2]Run = undefined;
    try coverShares(a, "split.zig", split, split_both_test, "--shard", &one);
    var other: [2]Run = undefined;
    try coverShares(a, "mini.zig", mini, sweep_test, "--sweep-share", &other);
    const merged = try mergeRuns(a, &.{ one[0], other[1] }, "fx/split.zig");
    try std.testing.expectEqual(@as(u8, 1), merged.code);
    try std.testing.expect(std.mem.indexOf(u8, merged.stderr, "share1.counters") != null);
    try std.testing.expect(std.mem.indexOf(u8, merged.stderr, "the shares did not build one executable") != null);
    try std.testing.expect(merged.blocks == null);
}
