//! build: `buildrules build` against a fake runner. Each flag reaches the runner; a sub-target reaches it as the target and its
//! sub-targets; the patterns are handed in order and the default keeps going past a failure, `--no-keep-going` skips what follows it; a
//! `--config` key RULES.toml does not declare is refused with the keys it does; the lines, the summary line, `--json`, `--out` and
//! `--build-report` say and write what the runner gave; the runner's own failure is exit 3.
const std = @import("std");
const build_cmd = @import("build_cmd.zig");
const kit = @import("kit_test.zig");
const runner = @import("runner");
const t = std.testing;

const hex = "0123456789abcdef" ** 4;

fn usageErr(h: *kit.Harness, verb: build_cmd.Verb, message: []const u8) ![]const u8 {
    return std.fmt.allocPrint(h.a(), "buildrules: {s}: {s}\n{s}\n", .{ @tagName(verb), message, build_cmd.usageText(verb) });
}

test "build: each flag is read and handed to the runner, the report written as the runner gave it (defect: a flag parsed but not passed on)" {
    const h = try kit.Harness.create();
    defer h.destroy();
    const r = try h.run(.build, &.{ "//a:b", "--tree", hex, "--platform", "//cfg:linux", "--config", "jobs=8", "--config", "strip=false", "--config", "opt_level=O3", "--config", "features=a,b", "--no-keep-going", "--build-report", "report.json" });
    try t.expectEqualStrings("", r.err);
    try t.expectEqual(@as(u8, 0), r.code);
    try t.expectEqualStrings("Request: req-1\nran root//a:b\nJobs: 1 (cached: 0, ran: 1, failed: 0)\n", r.out);
    const b = try h.fake.expectBegun();
    try t.expectEqual(runner.Verb.build, b.verb);
    try t.expectEqualStrings("root//cfg:linux", (try kit.present("platform", b.platform)));
    try t.expectEqual(@as(usize, 4), b.config.len);
    try t.expectEqualStrings("jobs=int:8", b.config[0]);
    try t.expectEqualStrings("strip=bool:false", b.config[1]);
    try t.expectEqualStrings("opt_level=string:O3", b.config[2]);
    try t.expectEqualStrings("features=list:a|b", b.config[3]);
    try t.expectEqual(@as(u8, 0x01), (try kit.present("tree", b.tree))[0]);
    try t.expectEqual(@as(u8, 0xef), (try kit.present("tree", b.tree))[31]);
    try t.expectEqual(false, b.keep_going);
    try t.expectEqual(@as(usize, 1), h.fake.reports);
    try t.expectEqualStrings(h.fake.report_text, try h.read("report.json"));
    // With no flag: no platform, no config, the working directory, keep going, no report asked for.
    h.fake.reports = 0;
    _ = try h.run(.build, &.{"//a:b"});
    const d = try h.fake.expectBegun();
    try t.expectEqual(@as(?[]const u8, null), d.platform);
    try t.expectEqual(@as(usize, 0), d.config.len);
    try t.expectEqual(@as(?[32]u8, null), d.tree);
    try t.expect(d.keep_going);
    try t.expectEqual(@as(usize, 0), h.fake.reports);
}

test "build: a sub-target label reaches the runner as the target and its sub-target (defect: the sub-target dropped, or folded into the name)" {
    const h = try kit.Harness.create();
    defer h.destroy();
    const r = try h.run(.build, &.{ "pkg:bin[shared]", "other//x:y[a][b]" });
    try t.expectEqual(@as(u8, 0), r.code);
    try t.expectEqual(@as(usize, 2), h.fake.handed.items.len);
    const first = h.fake.handed.items[0];
    try t.expectEqualStrings("root//pkg:bin", (try kit.present("label", first.label)));
    try t.expectEqual(@as(usize, 1), first.sub.len);
    try t.expectEqualStrings("shared", first.sub[0]);
    const second = h.fake.handed.items[1];
    try t.expectEqualStrings("other//x:y", (try kit.present("label", second.label)));
    try t.expectEqual(@as(usize, 2), second.sub.len);
    try t.expectEqualStrings("a", second.sub[0]);
    try t.expectEqualStrings("b", second.sub[1]);
    try t.expectEqualStrings("Request: req-1\nran root//pkg:bin[shared]\nran other//x:y[a][b]\nJobs: 2 (cached: 0, ran: 2, failed: 0)\n", r.out);
}

const failing_answer = [_]kit.Answer{.{
    .pattern = "root//a:fail",
    .batch = .{ .targets = &.{.{ .label = "root//a:fail", .status = .failed, .message = "action root//a:fail exited 1" }}, .jobs = .{ .jobs = 1, .failed = 1 } },
}};

test "build: --keep-going, the default, hands every pattern to the runner past a failing sibling (defect: the build stops at the first failure)" {
    const h = try kit.Harness.create();
    defer h.destroy();
    h.fake.answers = &failing_answer;
    const r = try h.run(.build, &.{ "//a:fail", "//a:ok", "//b/..." });
    try t.expectEqual(@as(u8, 1), r.code);
    try t.expectEqualStrings("", r.err);
    try t.expectEqual(@as(usize, 3), h.fake.handed.items.len);
    try t.expectEqualStrings("root//b/...", h.fake.handed.items[2].text);
    try t.expectEqualStrings("Request: req-1\nfailed root//a:fail: action root//a:fail exited 1\nran root//a:ok\nran root//b/...\nJobs: 3 (cached: 0, ran: 2, failed: 1)\n", r.out);
    const given = try h.run(.build, &.{ "//a:fail", "//a:ok", "--keep-going" });
    try t.expectEqual(@as(usize, 5), h.fake.handed.items.len);
    try t.expectEqual(@as(u8, 1), given.code);
}

test "build: --no-keep-going hands no pattern after the one that failed, and lists each as skipped (defect: patterns after a failure built anyway, or left out of the output)" {
    const h = try kit.Harness.create();
    defer h.destroy();
    h.fake.answers = &failing_answer;
    const r = try h.run(.build, &.{ "//a:ok", "//a:fail", "//a:later", "other//c:", "--no-keep-going" });
    try t.expectEqual(@as(u8, 1), r.code);
    try t.expectEqual(@as(usize, 2), h.fake.handed.items.len);
    try t.expectEqualStrings("Request: req-1\nran root//a:ok\nfailed root//a:fail: action root//a:fail exited 1\nskipped root//a:later\nskipped other//c:\nJobs: 2 (cached: 0, ran: 1, failed: 1)\n", r.out);
}

test "build: the summary line adds up the jobs of every pattern (defect: only the last pattern's jobs counted)" {
    const h = try kit.Harness.create();
    defer h.destroy();
    const answers = [_]kit.Answer{
        .{ .pattern = "root//a:x", .batch = .{ .targets = &.{.{ .label = "root//a:x", .status = .hit }}, .jobs = .{ .jobs = 3, .cached = 2, .ran = 1 } } },
        .{ .pattern = "root//a:", .batch = .{ .targets = &.{ .{ .label = "root//a:y", .status = .ran }, .{ .label = "root//a:z", .status = .hit } }, .jobs = .{ .jobs = 4, .cached = 1, .ran = 2, .failed = 0 } } },
        .{ .pattern = "root//e:", .batch = .{ .targets = &.{}, .jobs = .{} } },
    };
    h.fake.answers = &answers;
    const r = try h.run(.build, &.{ "//a:x", "//a:", "//e:" });
    try t.expectEqual(@as(u8, 0), r.code);
    try t.expectEqualStrings("Request: req-1\nhit root//a:x\nran root//a:y\nhit root//a:z\nJobs: 7 (cached: 3, ran: 3, failed: 0)\n", r.out);
}

test "build: a --config key RULES.toml does not declare is refused with the keys it declares, and no request is opened (defect: an unknown key passed to the runner)" {
    const h = try kit.Harness.create();
    defer h.destroy();
    const r = try h.run(.build, &.{ "//a:b", "--config", "frob=1" });
    try t.expectEqual(@as(u8, 2), r.code);
    try t.expectEqualStrings("", r.out);
    try t.expectEqualStrings(try usageErr(h, .build, "--config frob: RULES.toml declares no config key frob; it declares features, jobs, opt_level and strip"), r.err);
    try t.expect(h.fake.begun == null);
    const typed = try h.run(.build, &.{ "//a:b", "--config", "jobs=x" });
    try t.expectEqual(@as(u8, 2), typed.code);
    try t.expectEqualStrings(try usageErr(h, .build, "--config jobs=x: jobs is an int in RULES.toml"), typed.err);
}

test "build: a usage error prints the message and the verb's usage, exit 2 (defect: an unknown flag taken, or refused without the usage)" {
    const h = try kit.Harness.create();
    defer h.destroy();
    const r = try h.run(.build, &.{ "//a:b", "--frob" });
    try t.expectEqual(@as(u8, 2), r.code);
    try t.expectEqualStrings(try usageErr(h, .build, "unknown argument --frob"), r.err);
    const tr = try h.run(.@"test", &.{ "//a:b", "--out", "x" });
    try t.expectEqualStrings(try usageErr(h, .@"test", "unknown argument --out"), tr.err);
    const rr = try h.run(.run, &.{});
    try t.expectEqualStrings(try usageErr(h, .run, "run takes one TARGET, not 0"), rr.err);
    try t.expect(h.fake.begun == null);
}

test "build: a RULES.toml that is missing or refused, or a pattern that is refused, is exit 1 with the reason (defect: a build opened without the repository's cells)" {
    const h = try kit.Harness.create();
    defer h.destroy();
    const bad = try h.run(.build, &.{"nope//a:b"});
    try t.expectEqual(@as(u8, 1), bad.code);
    try t.expect(std.mem.startsWith(u8, bad.err, "buildrules: build: Error parsing target pattern `nope//a:b`: unknown cell alias: `nope`"));
    try h.put("RULES.toml", "[cells]\nsub = \"sub\"\n");
    const refused = try h.run(.build, &.{"//a:b"});
    try t.expectEqual(@as(u8, 1), refused.code);
    try t.expectEqualStrings("buildrules: build: No cell name for the root path, add an entry for `.`\n", refused.err);
    try h.tmp.dir.deleteFile("RULES.toml");
    const missing = try h.run(.build, &.{"//a:b"});
    try t.expectEqual(@as(u8, 1), missing.code);
    try t.expectEqualStrings("buildrules: build: cannot read RULES.toml in the working directory: FileNotFound\n", missing.err);
    try t.expect(h.fake.begun == null);
}

test "build: an error of the runner is exit 3 with its name, and a runner that is none says so, exit 1 (defect: the runner's failure read as a failed target, or as success)" {
    const h = try kit.Harness.create();
    defer h.destroy();
    h.fake.fail_begin = error.ConnectionRefused;
    const begin = try h.run(.build, &.{"//a:b"});
    try t.expectEqual(@as(u8, 3), begin.code);
    try t.expectEqualStrings("buildrules: build: the runner failed (ConnectionRefused)\n", begin.err);
    try t.expectEqualStrings("", begin.out);
    h.fake.fail_begin = error.NoRunner;
    const none = try h.run(.run, &.{"//a:b"});
    try t.expectEqual(@as(u8, 1), none.code);
    try t.expectEqualStrings("buildrules: run: this buildrules has no runner to build with\n", none.err);
    h.fake.fail_begin = null;
    h.fake.fail_build = error.StoreUnavailable;
    const build = try h.run(.@"test", &.{"//a:b"});
    try t.expectEqual(@as(u8, 3), build.code);
    try t.expectEqualStrings("buildrules: test: the runner failed (StoreUnavailable)\n", build.err);
    h.fake.fail_build = null;
    h.fake.fail_report = error.StoreUnavailable;
    const report = try h.run(.build, &.{ "//a:b", "--build-report", "r.json" });
    try t.expectEqual(@as(u8, 3), report.code);
    try t.expectEqualStrings("buildrules: build: the runner failed (StoreUnavailable)\n", report.err);
    try t.expectEqualStrings("Request: req-1\nran root//a:b\nJobs: 1 (cached: 0, ran: 1, failed: 0)\n", report.out);
    try t.expect(!h.has("r.json"));
}

test "build: a build report that cannot be written is exit 1, and a failed build still writes it (defect: the report lost, or its failure hidden)" {
    const h = try kit.Harness.create();
    defer h.destroy();
    try h.tmp.dir.makePath("rep");
    const r = try h.run(.build, &.{ "//a:b", "--build-report", "rep" });
    try t.expectEqual(@as(u8, 1), r.code);
    try t.expectEqualStrings("buildrules: build: cannot write the build report rep: IsDir\n", r.err);
    h.fake.answers = &failing_answer;
    const failed = try h.run(.build, &.{ "//a:fail", "--build-report", "f.json" });
    try t.expectEqual(@as(u8, 1), failed.code);
    try t.expectEqualStrings(h.fake.report_text, try h.read("f.json"));
}

test "build: the runner that is none fails every call with NoRunner (defect: a binary with no runner that claims to build)" {
    const none = build_cmd.noRunner();
    try t.expectError(error.NoRunner, none.begin(t.allocator, &.{ .verb = .build }));
    try t.expectError(error.NoRunner, none.build(t.allocator, .{ .recursive = .{ .cell = "root", .path = "" } }));
    try t.expectError(error.NoRunner, none.testPattern(t.allocator, .{ .recursive = .{ .cell = "root", .path = "" } }));
    try t.expectError(error.NoRunner, none.end(t.allocator));
    try t.expectError(error.NoRunner, none.report(t.allocator));
    try t.expectEqual(@as(?build_cmd.Verb, .@"test"), build_cmd.verbOf("test"));
    try t.expectEqual(@as(?build_cmd.Verb, .run), build_cmd.verbOf("run"));
    try t.expectEqual(@as(?build_cmd.Verb, null), build_cmd.verbOf("log"));
    try t.expect(std.mem.startsWith(u8, build_cmd.usageText(.build), "usage: buildrules build TARGET..."));
    try t.expect(std.mem.startsWith(u8, build_cmd.usageText(.@"test"), "usage: buildrules test TARGET..."));
    try t.expect(std.mem.startsWith(u8, build_cmd.usageText(.run), "usage: buildrules run TARGET"));
}

test "build: the request carries --jobs, --store and the resolved patterns, and without the flags one job and no store (defect: a flag parsed but not handed to the runner, or a default other than 1)" {
    const h = try kit.Harness.create();
    defer h.destroy();
    for ([_]build_cmd.Verb{ .build, .@"test", .run }) |verb| {
        const r = try h.run(verb, &.{ "//a:b", "--jobs", "8", "--store", "cache/dir" });
        try t.expectEqualStrings("", if (verb == .run) "" else r.err);
        const b = try h.fake.expectBegun();
        try t.expectEqual(@as(u32, 8), b.jobs);
        try t.expectEqualStrings("cache/dir", (try kit.present("store", b.store)));
        try t.expectEqual(@as(usize, 1), b.patterns.len);
        try t.expectEqualStrings("root//a:b", b.patterns[0]);
        _ = try h.run(verb, &.{"//a:b"});
        try t.expectEqual(@as(u32, 1), (try h.fake.expectBegun()).jobs);
        try t.expectEqual(@as(?[]const u8, null), (try h.fake.expectBegun()).store);
    }
    _ = try h.run(.build, &.{ "other//x:y[s]", "//p/...", "//q:" });
    const p = (try h.fake.expectBegun()).patterns;
    try t.expectEqual(@as(usize, 3), p.len);
    try t.expectEqualStrings("other//x:y[s]", p[0]);
    try t.expectEqualStrings("root//p/...", p[1]);
    try t.expectEqualStrings("root//q:", p[2]);
}

test "build: --jobs that is not a number from 1 to 1024, or given twice, is a usage error that names the flag, and no request is opened (defect: 0, a negative, text or a huge count reaching the runner)" {
    const h = try kit.Harness.create();
    defer h.destroy();
    for ([_][]const u8{ "0", "-1", "many", "", "1025", "4294967296", "1.5" }) |bad| {
        const r = try h.run(.build, &.{ "//a:b", "--jobs", bad });
        try t.expectEqual(@as(u8, 2), r.code);
        try t.expectEqualStrings(try usageErr(h, .build, try std.fmt.allocPrint(h.a(), "--jobs takes a number from 1 to 1024, not {s}", .{bad})), r.err);
    }
    const twice = try h.run(.@"test", &.{ "//a:b", "--jobs", "2", "--jobs", "3" });
    try t.expectEqual(@as(u8, 2), twice.code);
    try t.expectEqualStrings(try usageErr(h, .@"test", "--jobs given twice"), twice.err);
    const store = try h.run(.run, &.{ "//a:b", "--store", "x", "--store", "y" });
    try t.expectEqual(@as(u8, 2), store.code);
    try t.expectEqualStrings(try usageErr(h, .run, "--store given twice"), store.err);
    try t.expect(h.fake.begun == null);
    const top = try h.run(.build, &.{ "//a:b", "--jobs", "1024" });
    try t.expectEqual(@as(u8, 0), top.code);
    try t.expectEqual(@as(u32, 1024), (try h.fake.expectBegun()).jobs);
}

fn expectCalls(h: *kit.Harness, want: []const []const u8) !void {
    try t.expectEqual(want.len, h.fake.calls.items.len);
    for (want, h.fake.calls.items) |w, got| try t.expectEqualStrings(w, got);
}

test "build: the runner is opened, given each pattern, ended once, and only then asked for the report (defect: end missing, called per pattern, or after the report)" {
    const h = try kit.Harness.create();
    defer h.destroy();
    const r = try h.run(.build, &.{ "//a:b", "//a:c", "--build-report", "r.json" });
    try t.expectEqual(@as(u8, 0), r.code);
    try expectCalls(h, &.{ "begin", "build", "build", "end", "report" });
    try t.expectEqual(@as(usize, 1), h.fake.ends);
    h.fake.calls.clearRetainingCapacity();
    _ = try h.run(.@"test", &.{"//a:b"});
    try expectCalls(h, &.{ "begin", "testPattern", "end" });
    h.fake.calls.clearRetainingCapacity();
    _ = try h.run(.run, &.{ "//a:b", "--build-report", "r2.json" });
    try expectCalls(h, &.{ "begin", "build", "end", "report" });
}

test "build: a failed pattern with --no-keep-going still ends the request after the skipped ones (defect: a stopped request never ended, so a reader waits for it)" {
    const h = try kit.Harness.create();
    defer h.destroy();
    h.fake.answers = &failing_answer;
    const r = try h.run(.build, &.{ "//a:fail", "//a:later", "--no-keep-going", "--build-report", "r.json" });
    try t.expectEqual(@as(u8, 1), r.code);
    try expectCalls(h, &.{ "begin", "build", "end", "report" });
}

test "build: an error of end is the runner failing, exit 3, and no report or output is written (defect: the failure of closing the request ignored)" {
    const h = try kit.Harness.create();
    defer h.destroy();
    h.fake.fail_end = error.StoreUnavailable;
    const r = try h.run(.build, &.{ "//a:b", "--build-report", "r.json" });
    try t.expectEqual(@as(u8, 3), r.code);
    try t.expectEqualStrings("buildrules: build: the runner failed (StoreUnavailable)\n", r.err);
    try t.expectEqualStrings("", r.out);
    try t.expect(!h.has("r.json"));
    h.fake.fail_end = error.NoRunner;
    const none = try h.run(.@"test", &.{"//a:b"});
    try t.expectEqual(@as(u8, 1), none.code);
    try t.expectEqualStrings("buildrules: test: this buildrules has no runner to build with\n", none.err);
}

test "build: the usage of build, test and run names --jobs and --store (defect: a flag the command takes that its usage does not say)" {
    for ([_]build_cmd.Verb{ .build, .@"test", .run }) |verb| {
        const text = build_cmd.usageText(verb);
        try t.expect(kit.contains(text, "[--jobs N] [--store DIR]"));
        try t.expect(kit.contains(text, "\n  --jobs N             how many target jobs run at once, each its own process above 1"));
        try t.expect(kit.contains(text, "\n  --store DIR          the directory the runner keeps its results in (default ~/.cache/buildrules for the local runner)\n"));
    }
}
