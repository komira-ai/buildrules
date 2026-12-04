//! `stage blackbox`: the black-box tests labelled `blackbox-scheduled` (rules/blackbox/README.md), run with `buck2 test` on a farm whose workers include the
//! macOS ones (.github/workflows/blackbox.yml: daily, and before each release, which waits for it). The farm's machine buckconfig becomes the checkout's
//! `.buckconfig.local` as `stage farm-macos` writes it (macos_farm.zig); the labelled targets are found with a query and tested once; the run must exit 0, say
//! `local: 0`, and report every target as passed.
//!
//! Before a release, `--release-version N` names the version the release is about to make (`MAJOR.MINOR.PATCH`, decimal). It adds one argument to the one
//! `buck2 test` command, `-c buildrules.release_version=N`, the key the command line's build stamps its version with (cli/version.bzl), so the tests that run the
//! command line (cli/blackbox) run the one built in the same build with the release's version, the bytes the release will ship, and nothing published is needed.
//! Without it (every day, by hand) the command lines say their unstamped `-dev` version.
//!
//! The run is made once, and a failure is the failure, whatever its cause (a cut connection to the farm included: the tail of buck2's output says what it
//! was, and the job is re-run by hand). Nothing here reads a failure for its kind, runs buck2 again or waits for it.
const std = @import("std");
const farm = @import("farm.zig");
const macos_farm = @import("macos_farm.zig");
const io_mod = @import("io.zig");
const Io = io_mod.Io;

/// The label of the targets this tests, and the query that finds them. A query builds nothing: only the targets it names are tested.
pub const label = "blackbox-scheduled";
pub const query = "attrfilter(labels, " ++ label ++ ", //...)";

/// Said when the farm's machine buckconfig has no macOS worker set: the scheduled set holds tests that run on a Mac.
pub const no_macos_message =
    \\blackbox: the farm's machine buckconfig names no macOS worker set, and the tests labelled `blackbox-scheduled` include ones that run on a Mac. Set the
    \\repository variables FARM_DARWIN_ARM64_PROPERTIES and FARM_DARWIN_MACOS_HOSTS (RELEASING.md), which the farm-connect action is given.
    \\
;

/// The key the command line's build reads its version from (`read_config("buildrules", "release_version")`, cli/version.bzl).
pub const release_key = "buildrules.release_version";

fn usage(comptime fmt: []const u8, args: anytype) error{Usage} {
    std.debug.print("blackbox: " ++ fmt ++ "\n", args);
    return error.Usage;
}

/// Whether `part` is a decimal number with no sign and no leading zero (`0` itself is one).
fn isDecimal(part: []const u8) bool {
    if (part.len == 0 or (part.len > 1 and part[0] == '0')) return false;
    for (part) |c| {
        if (!std.ascii.isDigit(c)) return false;
    }
    return true;
}

/// The value of `--release-version`: null when it is not given, else `MAJOR.MINOR.PATCH` in decimal (three numbers with no leading zero, as the release's own
/// plan writes them); anything else is a usage error that runs nothing.
pub fn releaseVersion(raw: ?[]const u8) error{Usage}!?[]const u8 {
    const v = raw orelse return null;
    var parts = std.mem.splitScalar(u8, v, '.');
    var n: usize = 0;
    while (parts.next()) |part| : (n += 1) {
        if (!isDecimal(part)) return usage("`--release-version {s}` is not MAJOR.MINOR.PATCH in decimal", .{v});
    }
    if (n != 3) return usage("`--release-version {s}` is not MAJOR.MINOR.PATCH in decimal", .{v});
    return v;
}

/// The `-c` arguments that stamp the command lines under test with `version`: two, or none when there is no version.
pub fn configArgs(a: std.mem.Allocator, version: ?[]const u8) ![]const []const u8 {
    const v = version orelse return &.{};
    return a.dupe([]const u8, &.{ "-c", try std.fmt.allocPrint(a, release_key ++ "={s}", .{v}) });
}

/// buck2's count of the tests of a run: the line `Tests finished: [Listing Fail N. ]Pass N. Fail N. Timeout N. Fatal N. Skip N. Omit N. Infra Failure N.
/// Build failure N` it writes at the end of `buck2 test` (app/buck2_client/src/commands/test.rs).
pub const Tests = struct {
    listing_fail: u64 = 0,
    pass: u64 = 0,
    fail: u64 = 0,
    timeout: u64 = 0,
    fatal: u64 = 0,
    skip: u64 = 0,
    omit: u64 = 0,
    infra_failure: u64 = 0,
    build_failure: u64 = 0,

    /// Every test that did not pass and was not left out: failed, timed out, fatal, an infrastructure failure, a listing or a build that failed.
    pub fn bad(self: Tests) u64 {
        return self.listing_fail + self.fail + self.timeout + self.fatal + self.infra_failure + self.build_failure;
    }
};

const marker = "Tests finished: ";

/// `line` without the escapes a terminal colours with (`ESC [ ... m`).
fn plain(a: std.mem.Allocator, line: []const u8) ![]const u8 {
    var out = std.ArrayList(u8).empty;
    var i: usize = 0;
    while (i < line.len) : (i += 1) {
        if (line[i] == 0x1b and i + 1 < line.len and line[i + 1] == '[') {
            i += 2;
            while (i < line.len and line[i] != 'm') i += 1;
            continue;
        }
        try out.append(a, line[i]);
    }
    return out.items;
}

/// The last `Tests finished:` line of `text`, read; null when there is none, or one of its counts is not `Label N` with a label buck2 writes.
pub fn parseTests(a: std.mem.Allocator, text: []const u8) !?Tests {
    var last: ?[]const u8 = null;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |raw| {
        const l = try plain(a, raw);
        if (std.mem.indexOf(u8, l, marker)) |at| last = l[at + marker.len ..];
    }
    const counts = last orelse return null;
    var r = Tests{};
    var seen_pass = false;
    var items = std.mem.splitSequence(u8, std.mem.trim(u8, counts, " \r."), ". ");
    while (items.next()) |item| {
        const sp = std.mem.lastIndexOfScalar(u8, item, ' ') orelse return null;
        const n = std.fmt.parseInt(u64, item[sp + 1 ..], 10) catch return null;
        const name = item[0..sp];
        var known = false;
        inline for (columns) |col| {
            if (std.mem.eql(u8, name, col[1])) {
                @field(r, col[0]) = n;
                known = true;
            }
        }
        if (!known) return null;
        if (std.mem.eql(u8, name, "Pass")) seen_pass = true;
    }
    if (!seen_pass) return null;
    return r;
}

/// Each count of `Tests`, and the label buck2 writes it with.
const columns = [_]struct { []const u8, []const u8 }{
    .{ "listing_fail", "Listing Fail" },
    .{ "pass", "Pass" },
    .{ "fail", "Fail" },
    .{ "timeout", "Timeout" },
    .{ "fatal", "Fatal" },
    .{ "skip", "Skip" },
    .{ "omit", "Omit" },
    .{ "infra_failure", "Infra Failure" },
    .{ "build_failure", "Build failure" },
};

pub const Options = struct {
    /// The checkout: where `.buckconfig.local` is written and buck2 runs.
    root: []const u8,
    buck2: []const u8,
    /// The `.buckconfig.local` to write (`macos_farm.macosConfig`).
    config: []const u8,
    /// The release's version (`releaseVersion` has checked it), or null for the daily run.
    release_version: ?[]const u8 = null,
};

pub const Result = struct {
    targets: []const []const u8,
    summary: farm.Summary,
    tests: Tests,
    release_version: ?[]const u8,
};

/// Says what `t` counted, on one line: `Pass 3, Fail 0, ...`.
fn countsLine(a: std.mem.Allocator, x: Tests) ![]const u8 {
    return std.fmt.allocPrint(a, "Pass {d}, Fail {d}, Timeout {d}, Fatal {d}, Skip {d}, Omit {d}, Infra Failure {d}, Build failure {d}, Listing Fail {d}", .{ x.pass, x.fail, x.timeout, x.fatal, x.skip, x.omit, x.infra_failure, x.build_failure, x.listing_fail });
}

/// Writes the config, finds the labelled targets, tests them on the farm once, and stops buck2 at the end whatever happened.
pub fn run(a: std.mem.Allocator, io: Io, o: Options) !Result {
    if (!macos_farm.macosConfigured(o.config)) {
        std.debug.print("{s}", .{no_macos_message});
        return error.MacosNotConfigured;
    }
    var root = try std.fs.cwd().openDir(o.root, .{});
    defer root.close();
    // A checkout has no .buckconfig.local: one that is there is someone's, and replacing it would test with other settings than theirs.
    if (root.access(".buckconfig.local", .{})) |_| {
        std.debug.print("blackbox: {s}/.buckconfig.local exists; this writes the farm's, and runs in a fresh checkout only\n", .{o.root});
        return error.ConfigExists;
    } else |_| {}
    try root.writeFile(.{ .sub_path = ".buckconfig.local", .data = o.config });
    io_mod.say("blackbox: wrote .buckconfig.local (the farm, with its linux and macOS worker sets)\n", .{});
    defer {
        const k = io.run(a, o.root, &.{ o.buck2, "kill" }) catch null;
        if (k) |r| {
            if (r.code != 0) std.debug.print("blackbox: buck2 kill exited {d}\n", .{r.code});
        }
    }

    const q = try io.run(a, o.root, &.{ o.buck2, "uquery", query });
    if (q.code != 0) {
        std.debug.print("blackbox: the query `{s}` failed\n{s}\n", .{ query, io_mod.tail(q.stderr, 30) });
        return error.QueryFailed;
    }
    const targets = try macos_farm.targetsOf(a, q.stdout);
    if (targets.len == 0) {
        std.debug.print("blackbox: no target is labelled `{s}`: there is nothing to test, and an empty run would pass\n", .{label});
        return error.NoTargets;
    }
    for (targets) |x| io_mod.say("blackbox: {s}\n", .{x});
    if (o.release_version) |v| io_mod.say("blackbox: release version {s}: the command lines under test are built with it stamped in ({s}={s})\n", .{ v, release_key, v });

    var argv = std.ArrayList([]const u8).empty;
    try argv.appendSlice(a, &.{ o.buck2, "test", "--console", "simple", "-v", "2" });
    try argv.appendSlice(a, try configArgs(a, o.release_version));
    try argv.appendSlice(a, targets);
    const r = try io.run(a, o.root, argv.items);
    const counted = try parseTests(a, r.stderr);
    if (r.code != 0) {
        if (counted) |x| std.debug.print("blackbox: buck2 test exited {d}: {s}\n", .{ r.code, try countsLine(a, x) }) else std.debug.print("blackbox: buck2 test exited {d}\n", .{r.code});
        std.debug.print("{s}\n", .{io_mod.tail(r.stderr, 60)});
        return error.TestsFailed;
    }
    // No `Commands:` line and no `Cache hits:` line: nothing was built or run (every input was there already); anything that ran prints both.
    const s = farm.parseSummary(r.stderr) orelse blk: {
        if (std.mem.indexOf(u8, r.stderr, "Commands: ") == null and std.mem.indexOf(u8, r.stderr, "Cache hits:") == null) break :blk farm.Summary{ .total = 0, .cached = 0, .remote = 0, .local = 0 };
        std.debug.print("blackbox: the run printed no `Commands:` summary, so it cannot be shown to have run on the farm\n{s}\n", .{io_mod.tail(r.stderr, 30)});
        return error.NoSummary;
    };
    if (s.local != 0) {
        std.debug.print("blackbox: {d} action(s) ran on this machine; a farm run must say `local: 0`\n", .{s.local});
        return error.RanLocally;
    }
    const x = counted orelse {
        std.debug.print("blackbox: buck2 test exited 0 and printed no `{s}` line, so no test can be shown to have passed\n{s}\n", .{ std.mem.trimRight(u8, marker, " "), io_mod.tail(r.stderr, 30) });
        return error.NoTestResult;
    };
    // Every labelled target is one test, and each must have passed: a skipped or omitted one is a test that did not run.
    if (x.bad() != 0 or x.pass != targets.len) {
        std.debug.print("blackbox: {d} target(s) labelled `{s}`, and buck2 counted {s}: each target must pass\n", .{ targets.len, label, try countsLine(a, x) });
        return error.NotAllPassed;
    }
    return .{ .targets = targets, .summary = s, .tests = x, .release_version = o.release_version };
}

/// The lines of the job's summary: the count, the `Commands:` line, the release version when there is one, then one line per target.
pub fn summary(a: std.mem.Allocator, res: Result) ![]u8 {
    var md = std.ArrayList(u8).empty;
    try md.print(a, "- blackbox: {d} test(s) passed on the farm; `Commands: {d} (cached: {d}, remote: {d}, local: {d})`\n", .{ res.tests.pass, res.summary.total, res.summary.cached, res.summary.remote, res.summary.local });
    if (res.release_version) |v| try md.print(a, "  - the command lines under test were built with version `{s}` stamped in (`{s}={s}`)\n", .{ v, release_key, v });
    for (res.targets) |x| try md.print(a, "  - `{s}`\n", .{x});
    return md.toOwnedSlice(a);
}

// ---- tests ------------------------------------------------------------------------------------------------------------------------------

const t = std.testing;
const beta = @import("beta.zig");

const k_re = "[" ++ "kom" ++ "ira_re]";
const farm_with_mac = "[buck2_re_client]\n  engine_address = grpc://example.invalid:1\n" ++ k_re ++ "\n  linux_x86_64_properties = a=b\n  darwin_arm64_properties = os=macos\n  darwin_macos_hosts = h1 h2\n";
const farm_linux_only = "[buck2_re_client]\n  engine_address = grpc://example.invalid:1\n" ++ k_re ++ "\n  linux_x86_64_properties = a=b\n";

/// What buck2 test writes at the end of a run of two tests that passed on the farm.
const finished_two = "Tests finished: Pass 2. Fail 0. Timeout 0. Fatal 0. Skip 0. Omit 0. Infra Failure 0. Build failure 0\n";
const passed = beta.okOut("", "Cache hits: 0%\nCommands: 5 (cached: 1, remote: 4, local: 0)\n" ++ finished_two);
const found = beta.okOut("root//rules/blackbox/tests:toy\nroot//rules/blackbox/tests:toy_macos\n", "");

test "the tests line is read as buck2 writes it, coloured or not, and a line that is not one is not a count" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqual(Tests{ .pass = 2 }, (try parseTests(a, finished_two)).?);
    const all = "Tests finished: Listing Fail 1. Pass 2. Fail 3. Timeout 4. Fatal 5. Skip 6. Omit 7. Infra Failure 8. Build failure 9\n";
    const got = (try parseTests(a, all)).?;
    try t.expectEqual(Tests{ .listing_fail = 1, .pass = 2, .fail = 3, .timeout = 4, .fatal = 5, .skip = 6, .omit = 7, .infra_failure = 8, .build_failure = 9 }, got);
    try t.expectEqual(@as(u64, 1 + 3 + 4 + 5 + 8 + 9), got.bad());
    // with the colours of a terminal, and a timestamp before it
    try t.expectEqual(Tests{ .pass = 1, .fail = 1 }, (try parseTests(a, "[2026-11-30T05:00:00.000-00:00] Tests finished: \x1b[32mPass 1\x1b[0m. \x1b[31mFail 1\x1b[0m. Timeout 0. Fatal 0. Skip 0. Omit 0. Infra Failure 0. \x1b[31mBuild failure 0\x1b[0m\n")).?);
    // the last line counts
    try t.expectEqual(@as(u64, 7), (try parseTests(a, "Tests finished: Pass 1. Fail 0\nTests finished: Pass 7. Fail 0\n")).?.pass);
    try t.expect((try parseTests(a, "BUILD SUCCEEDED\n")) == null);
    try t.expect((try parseTests(a, "Tests finished: Pass x. Fail 0\n")) == null);
    try t.expect((try parseTests(a, "Tests finished: Passed 1. Fail 0\n")) == null);
    try t.expect((try parseTests(a, "Tests finished: Pass\n")) == null);
    try t.expect((try parseTests(a, "Tests finished: Fail 0. Timeout 0\n")) == null);
    // an escape cut off at the end of a line is dropped, not read
    try t.expectEqual(Tests{ .pass = 3 }, (try parseTests(a, "Tests finished: Pass 3\x1b[0")).?);
}

test "release version: MAJOR.MINOR.PATCH in decimal is taken as given, and none given is none" {
    try t.expect((try releaseVersion(null)) == null);
    try t.expectEqualStrings("1.2.3", (try releaseVersion("1.2.3")).?);
    try t.expectEqualStrings("0.0.97", (try releaseVersion("0.0.97")).?);
    try t.expectEqualStrings("10.200.3000", (try releaseVersion("10.200.3000")).?);
}

test "release version: anything that is not three decimal numbers is a usage error" {
    for ([_][]const u8{ "", "1", "1.2", "1.2.3.4", "1.2.", ".1.2", "1..3", "1.2.x", "v1.2.3", "1.2.3-dev", "01.2.3", "1.02.3", "1.2.03", "-1.2.3", "1.2.-3", " 1.2.3", "1.2.3\n", "1.2.3 " }) |bad| {
        try t.expectError(error.Usage, releaseVersion(bad));
    }
}

test "the version reaches buck2 as one -c argument of the key the command line's build reads, and no version adds none" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const args = try configArgs(a, "1.2.3");
    try t.expectEqual(@as(usize, 2), args.len);
    try t.expectEqualStrings("-c", args[0]);
    try t.expectEqualStrings("buildrules.release_version=1.2.3", args[1]);
    try t.expectEqual(@as(usize, 0), (try configArgs(a, null)).len);
}

/// A checkout with no .buckconfig.local, and the macOS config.
const Env = struct {
    tmp: std.testing.TmpDir,
    root: []u8,
    cfg: []u8,

    fn make(a: std.mem.Allocator) !Env {
        var tmp = t.tmpDir(.{});
        return .{ .root = try tmp.dir.realpathAlloc(a, "."), .cfg = try macos_farm.macosConfig(a, farm_with_mac), .tmp = tmp };
    }

    fn opts(self: Env) Options {
        return .{ .root = self.root, .buck2 = "/b/buck2", .config = self.cfg };
    }
};

/// The run of `rules` (the buck2 query, test and kill) in a fresh checkout: its result, or its error.
fn runWith(a: std.mem.Allocator, rules: []beta.Fake.Rule, fake: *beta.Fake) !Result {
    var env = try Env.make(a);
    defer env.tmp.cleanup();
    fake.* = .{ .a = a, .rules = rules };
    return run(a, fake.io(), env.opts());
}

test "blackbox: writes the farm's config, tests every labelled target once on the farm with the release version stamped in, says local: 0, and stops buck2" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var env = try Env.make(a);
    defer env.tmp.cleanup();
    var rules = [_]beta.Fake.Rule{
        .{ .needle = "uquery " ++ query, .out = found },
        .{ .needle = "/b/buck2 test --console simple -v 2 -c buildrules.release_version=1.2.3 root//rules/blackbox/tests:toy root//rules/blackbox/tests:toy_macos", .out = passed },
        .{ .needle = "/b/buck2 kill" },
    };
    var fake = beta.Fake{ .a = a, .rules = &rules };
    var o = env.opts();
    o.release_version = "1.2.3";
    const res = try run(a, fake.io(), o);
    try t.expectEqual(@as(usize, 2), res.targets.len);
    try t.expectEqual(farm.Summary{ .total = 5, .cached = 1, .remote = 4, .local = 0 }, res.summary);
    try t.expectEqual(Tests{ .pass = 2 }, res.tests);
    try t.expectEqualStrings(env.cfg, try env.tmp.dir.readFileAlloc(a, ".buckconfig.local", 1 << 12));
    for (fake.cwds.items) |c| try t.expectEqualStrings(env.root, c);
    try t.expectEqual(@as(usize, 3), fake.calls.items.len);
    try t.expectEqualStrings("/b/buck2 kill", fake.calls.items[2]);
    try t.expectEqualStrings(
        "- blackbox: 2 test(s) passed on the farm; `Commands: 5 (cached: 1, remote: 4, local: 0)`\n" ++
            "  - the command lines under test were built with version `1.2.3` stamped in (`buildrules.release_version=1.2.3`)\n" ++
            "  - `root//rules/blackbox/tests:toy`\n  - `root//rules/blackbox/tests:toy_macos`\n",
        try summary(a, res),
    );
}

test "blackbox: with no release version nothing is stamped, and a run that built nothing (no Commands line) passes on its count" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var rules = [_]beta.Fake.Rule{
        .{ .needle = "uquery", .out = found },
        .{ .needle = "/b/buck2 test --console simple -v 2 root//rules/blackbox/tests:toy root//rules/blackbox/tests:toy_macos", .out = beta.okOut("", finished_two) },
        .{ .needle = " kill" },
    };
    var fake: beta.Fake = undefined;
    const res = try runWith(a, &rules, &fake);
    try t.expectEqual(@as(u64, 0), res.summary.total);
    try t.expectEqual(@as(usize, 0), fake.count("-c "));
    try t.expectEqual(@as(usize, 0), fake.count("release_version"));
    try t.expect(res.release_version == null);
}

test "blackbox: a failing test, a cut connection, or a red run with no count is red at once, never run again, and buck2 is still stopped" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const red = "Action failed: root//rules/blackbox/tests:toy_macos (test)\nTests finished: Pass 1. Fail 1. Timeout 0. Fatal 0. Skip 0. Omit 0. Infra Failure 0. Build failure 0\n1 TESTS FAILED\n";
    // a cut connection is a failure as any other: the run is not made again
    for ([_][]const u8{ red, "Error: something else\n", farm.sample_cut }) |stderr| {
        var rules = [_]beta.Fake.Rule{
            .{ .needle = "uquery", .out = found },
            .{ .needle = " test ", .out = beta.failOut(stderr) },
            .{ .needle = " kill" },
        };
        var fake: beta.Fake = undefined;
        try t.expectError(error.TestsFailed, runWith(a, &rules, &fake));
        try t.expectEqual(@as(usize, 1), fake.count(" test "));
        try t.expectEqual(@as(usize, 1), fake.count(" kill"));
    }
}

test "blackbox: a green exit is red when an action ran on the runner, the summary is missing, no count was printed, or a target did not pass" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const cases = [_]struct { stderr: []const u8, err: anyerror }{
        .{ .stderr = "Commands: 5 (cached: 1, remote: 3, local: 1)\n" ++ finished_two, .err = error.RanLocally },
        .{ .stderr = "Cache hits: 100%\n" ++ finished_two, .err = error.NoSummary },
        .{ .stderr = "Commands: 5 (cached: 1, remote: 4, local: 0)\n", .err = error.NoTestResult },
        // one of the two was skipped, or not run at all
        .{ .stderr = "Tests finished: Pass 1. Fail 0. Timeout 0. Fatal 0. Skip 1. Omit 0. Infra Failure 0. Build failure 0\n", .err = error.NotAllPassed },
        .{ .stderr = "Tests finished: Pass 1. Fail 0\n", .err = error.NotAllPassed },
        // more passed than were labelled: not the run of these targets
        .{ .stderr = "Tests finished: Pass 3. Fail 0\n", .err = error.NotAllPassed },
        // a green exit beside a count that is not all passes
        .{ .stderr = "Tests finished: Pass 2. Fail 0. Timeout 0. Fatal 0. Skip 0. Omit 0. Infra Failure 1. Build failure 0\n", .err = error.NotAllPassed },
    };
    for (cases) |c| {
        var rules = [_]beta.Fake.Rule{
            .{ .needle = "uquery", .out = found },
            .{ .needle = " test ", .out = beta.okOut("", c.stderr) },
            .{ .needle = " kill", .out = beta.failOut("no daemon") },
        };
        var fake: beta.Fake = undefined;
        try t.expectError(c.err, runWith(a, &rules, &fake));
        try t.expectEqual(@as(usize, 1), fake.count(" kill"));
    }
}

test "blackbox: no labelled target, or a query that fails, is red before anything is tested" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var rules = [_]beta.Fake.Rule{
        .{ .needle = "uquery", .out = beta.okOut("\n", "") },
        .{ .needle = " kill" },
    };
    var fake: beta.Fake = undefined;
    try t.expectError(error.NoTargets, runWith(a, &rules, &fake));
    try t.expectEqual(@as(usize, 0), fake.count(" test "));
    var rules2 = [_]beta.Fake.Rule{
        .{ .needle = "uquery", .out = beta.failOut("Error evaluating build file") },
        .{ .needle = " kill" },
    };
    try t.expectError(error.QueryFailed, runWith(a, &rules2, &fake));
    try t.expectEqual(@as(usize, 0), fake.count(" test "));
    try t.expectEqual(@as(usize, 1), fake.count(" kill"));
}

test "blackbox: no macOS worker set, or a .buckconfig.local already there, is red before anything runs and writes nothing" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var env = try Env.make(a);
    defer env.tmp.cleanup();
    var rules = [_]beta.Fake.Rule{};
    var fake = beta.Fake{ .a = a, .rules = &rules };
    var o = env.opts();
    o.config = try macos_farm.macosConfig(a, farm_linux_only);
    try t.expectError(error.MacosNotConfigured, run(a, fake.io(), o));
    try t.expectError(error.FileNotFound, env.tmp.dir.access(".buckconfig.local", .{}));
    try env.tmp.dir.writeFile(.{ .sub_path = ".buckconfig.local", .data = "mine\n" });
    try t.expectError(error.ConfigExists, run(a, fake.io(), env.opts()));
    try t.expectEqualStrings("mine\n", try env.tmp.dir.readFileAlloc(a, ".buckconfig.local", 1 << 10));
    try t.expectEqual(@as(usize, 0), fake.calls.items.len);
}

test "blackbox: a buck2 kill that cannot start is not the run's failure" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var rules = [_]beta.Fake.Rule{
        .{ .needle = "uquery", .out = found },
        .{ .needle = " test ", .out = passed },
    };
    var fake: beta.Fake = undefined;
    _ = try runWith(a, &rules, &fake);
    try t.expectEqual(@as(usize, 1), fake.count(" kill"));
}
