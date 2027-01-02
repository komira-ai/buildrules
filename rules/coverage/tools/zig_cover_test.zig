//! Unit tests of zig_cover.zig: its command line, the commands it builds, and the reduction of the runner's block rows to the report.
//! The run itself (zig, kcov, the runner) is held by zig_cover_exe_test.zig.
const std = @import("std");
const Z = @import("zig_cover.zig");
const t = std.testing;

const BASE = [_][]const u8{
    "--zig",       "/z",         "--runner",     "r.zig",       "--target", "x86_64-linux-musl", "--root",         "pkg/a_test.zig",
    "--kcov",      "/k",         "--normalize",  "/n",          "--out-lines", "o.xml",          "--out-blocks",   "o.blocks",
    "--must-contain", "pkg/a.zig", "--limit-s",   "600",         "--label",  "//pkg:coverage (a)",
    "--include",   "pkg/a.zig",
};

fn parseWith(a: std.mem.Allocator, extra: []const []const u8, diag: *[]const u8) !Z.Args {
    return Z.parse(a, try std.mem.concat(a, []const u8, &.{ &BASE, extra }), diag);
}

test "parse: the whole command line" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var d: []const u8 = "";
    const r = try parseWith(a, &.{ "--include", "pkg/b.zig" }, &d);
    try t.expectEqualStrings("/z", r.zig);
    try t.expectEqualStrings("r.zig", r.runner);
    try t.expectEqualStrings("x86_64-linux-musl", r.target);
    try t.expectEqualStrings("pkg/a_test.zig", r.root);
    try t.expectEqualStrings("o.blocks", r.out_blocks);
    try t.expectEqualStrings("pkg/a.zig", r.must_contain);
    try t.expectEqual(@as(u64, 600), r.limit_s);
    try t.expectEqualStrings("//pkg:coverage (a)", r.label);
    try t.expectEqual(@as(usize, 2), r.includes.len);
    try t.expectEqualStrings("pkg/b.zig", r.includes[1]);
}

test "parse: every refusal names its option" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var d: []const u8 = "";
    // An include kcov would split, a path outside the tree, an absolute path.
    for ([_][]const u8{ "a,b", "a:b", "a b", "../x", "x/../y", "/abs/x", "" }) |bad| {
        try t.expectError(error.Usage, parseWith(a, &.{ "--include", bad }, &d));
        try t.expect(std.mem.indexOf(u8, d, "must be a clean relative path") != null);
    }
    try t.expectError(error.Usage, parseWith(a, &.{"--bogus"}, &d));
    try t.expectEqualStrings("--bogus needs a value", d);
    try t.expectError(error.Usage, parseWith(a, &.{ "--bogus", "1" }, &d));
    try t.expectEqualStrings("unknown option --bogus", d);
    // Each required option, left out in turn.
    var i: usize = 0;
    while (i < BASE.len) : (i += 2) {
        if (std.mem.eql(u8, BASE[i], "--include")) continue;
        const without = try std.mem.concat(a, []const u8, &.{ BASE[0..i], BASE[i + 2 ..] });
        try t.expectError(error.Usage, Z.parse(a, without, &d));
        if (std.mem.eql(u8, BASE[i], "--limit-s")) {
            try t.expectEqualStrings("--limit-s is required: a run under kcov that hangs must end, and say where", d);
        } else if (std.mem.eql(u8, BASE[i], "--out-blocks")) {
            // The report, or in its place the counters of a share.
            try t.expectEqualStrings("give one of --out-blocks and --out-counters: the report, or the counters of a share", d);
        } else {
            try t.expectEqualStrings(try std.fmt.allocPrint(a, "{s} is required", .{BASE[i]}), d);
        }
    }
    // No include: nothing would be measured.
    try t.expectError(error.Usage, Z.parse(a, BASE[0 .. BASE.len - 2], &d));
    try t.expect(std.mem.indexOf(u8, d, "at least one --include") != null);
}

test "parse: --limit-s is a whole number of seconds above 0; zero, a negative, a fraction, a word, empty and an overflow are refused, naming the value" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var d: []const u8 = "";
    try t.expectEqual(@as(u64, 1), (try parseWith(a, &.{ "--limit-s", "1" }, &d)).limit_s);
    for ([_][]const u8{ "0", "-5", "1.5", "ten", "", "99999999999999999999999" }) |bad| {
        try t.expectError(error.Usage, parseWith(a, &.{ "--limit-s", bad }, &d));
        try t.expectEqualStrings(try std.fmt.allocPrint(a, "--limit-s {s} must be a whole number of seconds above 0", .{bad}), d);
    }
}

test "--skip: each case is given to the runner as --skip=<name>, in order, after the block report; an empty one is refused, and so is any with --no-blocks" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var d: []const u8 = "";
    const r = try parseWith(a, &.{ "--skip", "a_test.test.one", "--skip", "a_test.test.two: x, y" }, &d);
    const v = try Z.runnerArgs(a, r, "/w/blocks.raw");
    const want = [_][]const u8{ "--cov-out=/w/blocks.raw", "--skip=a_test.test.one", "--skip=a_test.test.two: x, y" };
    try t.expectEqual(want.len, v.len);
    for (want, v) |w, g| try t.expectEqualStrings(w, g);
    // No skip: the block report alone.
    const plain = try Z.runnerArgs(a, try parseWith(a, &.{}, &d), "/w/b");
    try t.expectEqual(@as(usize, 1), plain.len);
    try t.expectError(error.Usage, parseWith(a, &.{ "--skip", "" }, &d));
    try t.expectEqualStrings("--skip must name a case", d);
    const nb = [_][]const u8{ "--zig", "/z", "--target", "x", "--root", "a_test.zig", "--kcov", "/k", "--normalize", "/n", "--out-lines", "o.xml", "--must-contain", "a.zig", "--limit-s", "9", "--label", "l", "--include", "a.zig", "--no-blocks" };
    try t.expectEqual(@as(usize, 0), (try Z.runnerArgs(a, try Z.parse(a, &nb, &d), "/w/b")).len);
    try t.expectError(error.Usage, Z.parse(a, &nb ++ [_][]const u8{ "--skip", "a" }, &d));
    try t.expectEqualStrings("--no-blocks takes no --skip: zig's own test runner cannot leave a case out", d);
}

test "parse: --no-blocks takes no value, and neither --runner nor --out-blocks" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var d: []const u8 = "";
    const plain = [_][]const u8{ "--zig", "/z", "--target", "x86_64-linux-musl", "--root", "a_test.zig", "--kcov", "/k", "--normalize", "/n", "--out-lines", "o.xml", "--must-contain", "a.zig", "--limit-s", "9", "--label", "l", "--include", "a.zig" };
    const r = try Z.parse(a, &plain ++ [_][]const u8{"--no-blocks"}, &d);
    try t.expect(!r.blocks);
    try t.expectEqualStrings("a.zig", r.includes[0]);
    // In the middle of the line, too.
    const mid = try Z.parse(a, plain[0..4] ++ [_][]const u8{"--no-blocks"} ++ plain[4..], &d);
    try t.expect(!mid.blocks);
    try t.expectEqualStrings("a_test.zig", mid.root);
    // Without the flag the runner and the block report are required; with it they are refused.
    try t.expectError(error.Usage, Z.parse(a, &plain, &d));
    try t.expectEqualStrings("--runner is required", d);
    try t.expectError(error.Usage, Z.parse(a, &plain ++ [_][]const u8{ "--no-blocks", "--runner", "r.zig" }, &d));
    try t.expectEqualStrings("--no-blocks takes neither --runner nor --out-blocks nor --out-counters", d);
    try t.expectError(error.Usage, Z.parse(a, &plain ++ [_][]const u8{ "--no-blocks", "--out-blocks", "b" }, &d));
    try t.expectEqualStrings("--no-blocks takes neither --runner nor --out-blocks nor --out-counters", d);
    try t.expectError(error.Usage, Z.parse(a, &plain ++ [_][]const u8{ "--no-blocks", "--out-counters", "c" }, &d));
    try t.expectEqualStrings("--no-blocks takes neither --runner nor --out-blocks nor --out-counters", d);
    try t.expectError(error.Usage, Z.parse(a, &plain ++ [_][]const u8{ "--no-blocks", "--shard", "1/2" }, &d));
    try t.expectEqualStrings("--no-blocks takes neither --shard nor --sweep-share: zig's own test runner runs every case", d);
    try t.expectError(error.Usage, Z.parse(a, &plain ++ [_][]const u8{ "--no-blocks", "--sweep-share", "2/2" }, &d));
    try t.expectEqualStrings("--no-blocks takes neither --shard nor --sweep-share: zig's own test runner runs every case", d);
    // A plain build: no LLVM flag, no counters, zig's own test runner.
    const v = try Z.zigArgv(a, r, "/w/test");
    const want = [_][]const u8{ "/z/zig", "test", "--test-no-exec", "-target", "x86_64-linux-musl", "-femit-bin=/w/test", "a_test.zig" };
    try t.expectEqual(want.len, v.len);
    for (want, v) |w, g| try t.expectEqualStrings(w, g);
}

test "zigArgv: LLVM's code generator, block counters, the coverage runner, and no run" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var d: []const u8 = "";
    const r = try parseWith(a, &.{}, &d);
    const v = try Z.zigArgv(a, r, "/w/test");
    const want = [_][]const u8{ "/z/zig", "test", "-fllvm", "-ffuzz", "--test-runner", "r.zig", "--test-no-exec", "-target", "x86_64-linux-musl", "-femit-bin=/w/test", "pkg/a_test.zig" };
    try t.expectEqual(want.len, v.len);
    for (want, v) |w, g| try t.expectEqualStrings(w, g);
}

test "--test-filter: each is given to zig, in both builds, in the order given; an empty one is refused" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var d: []const u8 = "";
    var r = try parseWith(a, &.{ "--test-filter", "a_test.", "--test-filter", "b_test." }, &d);
    const want = [_][]const u8{ "/z/zig", "test", "-fllvm", "-ffuzz", "--test-runner", "r.zig", "--test-no-exec", "-target", "x86_64-linux-musl", "--test-filter", "a_test.", "--test-filter", "b_test.", "-femit-bin=/w/test", "pkg/a_test.zig" };
    const v = try Z.zigArgv(a, r, "/w/test");
    try t.expectEqual(want.len, v.len);
    for (want, v) |w, g| try t.expectEqualStrings(w, g);
    r.blocks = false;
    const plain = [_][]const u8{ "/z/zig", "test", "--test-no-exec", "-target", "x86_64-linux-musl", "--test-filter", "a_test.", "--test-filter", "b_test.", "-femit-bin=/w/test", "pkg/a_test.zig" };
    const p = try Z.zigArgv(a, r, "/w/test");
    try t.expectEqual(plain.len, p.len);
    for (plain, p) |w, g| try t.expectEqualStrings(w, g);
    try t.expectError(error.Usage, parseWith(a, &.{ "--test-filter", "" }, &d));
    try t.expectEqualStrings("--test-filter must not be empty", d);
}

test "includeDirs: the directories of the files, once each, in order; a file with no directory is itself" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const d = try Z.includeDirs(a, &.{ "cli/src/a.zig", "cli/src/b.zig", "tools/release/binhdr.zig", "cli/src/c.zig", "top.zig", "cli/version.zig" });
    const want = [_][]const u8{ "cli/src", "tools/release", "top.zig", "cli" };
    try t.expectEqual(want.len, d.len);
    for (want, d) |w, g| try t.expectEqualStrings(w, g);
    try t.expectEqual(@as(usize, 0), (try Z.includeDirs(a, &.{})).len);
    // Forty files under one directory are one option of a few bytes, whatever the working directory is.
    var many: [40][]const u8 = undefined;
    for (&many, 0..) |*m, i| m.* = try std.fmt.allocPrint(a, "rules/kpin/file_{d}.zig", .{i});
    const one = try Z.includeDirs(a, &many);
    try t.expectEqual(@as(usize, 1), one.len);
    try t.expectEqualStrings("rules/kpin", one[0]);
}

test "normalizeArgv: the tree is mapped to repository paths and its directory forbidden in the output" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var d: []const u8 = "";
    const r = try parseWith(a, &.{}, &d);
    const v = try Z.normalizeArgv(a, r, "/w/cov.xml", "/exec/o.xml", "/exec");
    const want = [_][]const u8{ "/n", "--in", "/w/cov.xml", "--out", "/exec/o.xml", "--map", "/exec/=", "--must-contain", "pkg/a.zig", "--forbid-path", "/exec" };
    try t.expectEqual(want.len, v.len);
    for (want, v) |w, g| try t.expectEqualStrings(w, g);
}

test "isTestFunction: a test block's function, and nothing a test only calls" {
    try t.expect(Z.isTestFunction("pkg/a_test.zig", "a_test.test.the name of it"));
    try t.expect(Z.isTestFunction("pkg/a_test.zig", "a_test.test_0"));
    try t.expect(Z.isTestFunction("pkg/a_test.zig", "a_test.test_12"));
    // A helper of the test file, and a function of the code under test, are not.
    try t.expect(!Z.isTestFunction("pkg/a_test.zig", "mk"));
    try t.expect(!Z.isTestFunction("pkg/a_test.zig", "a_test.helper"));
    try t.expect(!Z.isTestFunction("pkg/a.zig", "a_test.test.x"));
    try t.expect(!Z.isTestFunction("pkg/a.zig", "a.test_data"));
    try t.expect(!Z.isTestFunction("pkg/a.zig", "a.test_"));
    try t.expect(!Z.isTestFunction("pkg/a.zig", "a.testing"));
}

const HEAD = "# sancov v1 9\n";

test "blocks: counted per source position and k, not merged: an arm that never ran is not hidden by the arm that did; sorted" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const raw = HEAD ++
        "/w/pkg/b.zig\t9\t3\t0\tf\n" ++
        "/w/pkg/a.zig\t10\t5\t0\tg\n" ++
        "/w/pkg/a.zig\t10\t5\t7\tg\n" ++ // a second block at the same position: the other arm
        "/w/pkg/a.zig\t3\t1\t0\tf\n" ++
        "/w/pkg/a.zig\t10\t9\t255\tg\n";
    const bs = try Z.blocks(a, raw, "/w", &.{ "pkg/a.zig", "pkg/b.zig" });
    try t.expectEqual(@as(usize, 5), bs.len);
    const out = try Z.render(a, bs);
    try t.expectEqualStrings("# blocks v3\npkg/a.zig\t3\t1\t0\t0\t1\npkg/a.zig\t10\t5\t0\t0\t1\npkg/a.zig\t10\t5\t1\t1\t1\npkg/a.zig\t10\t9\t0\t1\t1\npkg/b.zig\t9\t3\t0\t0\t1\n", out);
}

test "blocks: a position whose first block ran and whose second did not counts one of two, whatever the order" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const raw = HEAD ++
        "/w/pkg/a.zig\t20\t2\t3\tf\n" ++ // the first block at this position ran
        "/w/pkg/a.zig\t20\t2\t0\tf\n" ++ // the second did not: it must not be counted as run because the first was
        "/w/pkg/a.zig\t21\t2\t0\tf\n" ++
        "/w/pkg/a.zig\t21\t2\t3\tf\n" ++ // the other order
        "/w/pkg/a.zig\t22\t2\t3\tf\n" ++
        "/w/pkg/a.zig\t22\t2\t3\tf\n" ++ // both ran
        "/w/pkg/a.zig\t23\t2\t0\tf\n" ++
        "/w/pkg/a.zig\t23\t2\t0\tf\n"; // neither
    const bs = try Z.blocks(a, raw, "/w", &.{"pkg/a.zig"});
    const out = try Z.render(a, bs);
    try t.expectEqualStrings("# blocks v3\n" ++
        "pkg/a.zig\t20\t2\t0\t1\t1\npkg/a.zig\t20\t2\t1\t0\t1\n" ++
        "pkg/a.zig\t21\t2\t0\t0\t1\npkg/a.zig\t21\t2\t1\t1\t1\n" ++
        "pkg/a.zig\t22\t2\t0\t1\t1\npkg/a.zig\t22\t2\t1\t1\t1\n" ++
        "pkg/a.zig\t23\t2\t0\t0\t1\npkg/a.zig\t23\t2\t1\t0\t1\n", out);
}

test "blocks: k numbers the blocks of one function at one position in the order of the rows; each function and each position starts at 0, and the k-th blocks of the instantiations of a generic function are one row" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const raw = HEAD ++
        "/w/pkg/a.zig\t30\t4\t1\tget__anon_1\n" ++ // one instantiation of a generic function: its two blocks at 30:4
        "/w/pkg/a.zig\t31\t4\t1\tget__anon_1\n" ++ // another position of it: k starts at 0 again
        "/w/pkg/a.zig\t30\t4\t0\tget__anon_1\n" ++
        "/w/pkg/a.zig\t30\t4\t0\tget__anon_2\n" ++ // the other instantiation: its own k from 0
        "/w/pkg/a.zig\t30\t4\t9\tget__anon_2\n" ++
        "/w/pkg/b.zig\t30\t4\t0\tget__anon_1\n"; // the same position in another file
    const bs = try Z.blocks(a, raw, "/w", &.{ "pkg/a.zig", "pkg/b.zig" });
    const out = try Z.render(a, bs);
    // 30:4 k 0: the first block of each instantiation, one of them ran; k 1: the second of each, the other ran.
    try t.expectEqualStrings("# blocks v3\n" ++
        "pkg/a.zig\t30\t4\t0\t1\t2\npkg/a.zig\t30\t4\t1\t1\t2\n" ++
        "pkg/a.zig\t31\t4\t0\t1\t1\n" ++
        "pkg/b.zig\t30\t4\t0\t0\t1\n", out);
}

test "blocks: what is not the code under test is left out" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const raw = HEAD ++
        "/w/pkg/a.zig\t1\t1\t1\tf\n" ++
        "/w/pkg/a.zig\t2\t1\t0\ta.test.inside a test of the same file\n" ++ // a test function
        "/w/pkg/other.zig\t1\t1\t1\tf\n" ++ // not included
        "/w/pkgx/a.zig\t1\t1\t1\tf\n" ++ // a path that only starts like an included one
        "/elsewhere/pkg/a.zig\t1\t1\t1\tf\n" ++ // outside the tree
        "/wx/pkg/a.zig\t1\t1\t1\tf\n" ++ // outside the tree, sharing the tree's name as a prefix
        "?\t0\t0\t1\t?\n"; // no source position
    const bs = try Z.blocks(a, raw, "/w", &.{"pkg/a.zig"});
    try t.expectEqual(@as(usize, 1), bs.len);
    try t.expectEqualStrings("pkg/a.zig", bs[0].file);
    try t.expectEqual(@as(u32, 1), bs[0].line);
}

test "blocks: a run that recorded no block of an included file is refused, not read as 0 of 0" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectError(error.NoBlocks, Z.blocks(a, HEAD, "/w", &.{"pkg/a.zig"}));
    try t.expectError(error.NoBlocks, Z.blocks(a, HEAD ++ "/w/pkg/zzz.zig\t1\t1\t1\tf\n", "/w", &.{"pkg/a.zig"}));
    try t.expectError(error.NoBlocks, Z.blocks(a, HEAD ++ "?\t0\t0\t1\t?\n", "/w", &.{"pkg/a.zig"}));
    try t.expectError(error.NoBlocks, Z.blocks(a, "", "/w", &.{"pkg/a.zig"}));
}

test "blocks: a malformed report is refused" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const good = "/w/pkg/a.zig\t1\t1\t1\tf\n";
    // No header, a wrong header, too few or too many fields, a number that is not one, hits above a byte.
    for ([_][]const u8{
        good,
        "# sancov v2 1\n" ++ good,
        HEAD ++ "/w/pkg/a.zig\t1\t1\t1\n",
        HEAD ++ "/w/pkg/a.zig\t1\t1\t1\tf\textra\n",
        HEAD ++ "/w/pkg/a.zig\tx\t1\t1\tf\n",
        HEAD ++ "/w/pkg/a.zig\t1\t-1\t1\tf\n",
        HEAD ++ "/w/pkg/a.zig\t1\t1\t256\tf\n",
    }) |raw| {
        try t.expectError(error.BadRow, Z.blocks(a, raw, "/w", &.{"pkg/a.zig"}));
    }
}

/// BASE with its `--out-blocks` replaced by `--out-counters`, and `extra` after it.
fn shareWith(a: std.mem.Allocator, extra: []const []const u8, diag: *[]const u8) !Z.Args {
    var argv = std.ArrayList([]const u8).empty;
    var i: usize = 0;
    while (i < BASE.len) : (i += 2) {
        if (std.mem.eql(u8, BASE[i], "--out-blocks")) {
            try argv.appendSlice(a, &.{ "--out-counters", "o.counters" });
        } else try argv.appendSlice(a, BASE[i .. i + 2]);
    }
    try argv.appendSlice(a, extra);
    return Z.parse(a, argv.items, diag);
}

test "parseShare: k/n with 1 <= k <= n is read; any other text is not" {
    try t.expectEqual(@as(usize, 2), Z.parseShare("2/7").?.k);
    try t.expectEqual(@as(usize, 7), Z.parseShare("2/7").?.n);
    try t.expectEqual(@as(usize, 1), Z.parseShare("1/1").?.n);
    for ([_][]const u8{ "", "2", "/", "2/", "/7", "0/7", "8/7", "0/0", "-1/7", "2/7/9", "a/b" }) |text| try t.expect(Z.parseShare(text) == null);
}

test "--shard and --sweep-share: a share is given to the runner after the skips, and writes the counters of its blocks in place of the report" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var d: []const u8 = "";
    const s = try shareWith(a, &.{ "--skip", "a_test.test.one", "--shard", "2/3" }, &d);
    try t.expectEqualStrings("2/3", s.shard);
    try t.expectEqualStrings("o.counters", s.out_counters);
    try t.expectEqualStrings("", s.out_blocks);
    const v = try Z.runnerArgs(a, s, "/w/b");
    const want = [_][]const u8{ "--cov-out=/w/b", "--skip=a_test.test.one", "--shard=2/3" };
    try t.expectEqual(want.len, v.len);
    for (want, v) |w, g| try t.expectEqualStrings(w, g);
    const w2 = try Z.runnerArgs(a, try shareWith(a, &.{ "--sweep-share", "4/4" }, &d), "/w/b");
    try t.expectEqual(@as(usize, 2), w2.len);
    try t.expectEqualStrings("--sweep-share=4/4", w2[1]);
    // The zig command line is that of the whole program: the shares build one executable.
    const whole = try Z.zigArgv(a, try parseWith(a, &.{}, &d), "/w/test");
    const shared = try Z.zigArgv(a, s, "/w/test");
    try t.expectEqual(whole.len, shared.len);
    for (whole, shared) |x, y| try t.expectEqualStrings(x, y);
}

test "--shard and --sweep-share: a share that is not k/n, two kinds of share, a share with the report or the counters without a share, and both outputs are refused" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var d: []const u8 = "";
    for ([_][]const u8{ "--shard", "--sweep-share" }) |flag| {
        for ([_][]const u8{ "0/2", "3/2", "x", "" }) |bad| {
            try t.expectError(error.Usage, shareWith(a, &.{ flag, bad }, &d));
            try t.expectEqualStrings(try std.fmt.allocPrint(a, "{s} {s} is not <k>/<n> with 1 <= k <= n", .{ flag, bad }), d);
        }
        try t.expectError(error.Usage, parseWith(a, &.{ flag, "1/2" }, &d));
        try t.expectEqualStrings("a share (--shard or --sweep-share) writes --out-counters, for merge, and only a share does: the shares' block reports would merge as different programs", d);
    }
    try t.expectError(error.Usage, shareWith(a, &.{ "--shard", "1/2", "--sweep-share", "1/2" }, &d));
    try t.expectEqualStrings("--shard and --sweep-share are two ways to split one program: give one", d);
    try t.expectError(error.Usage, shareWith(a, &.{}, &d));
    try t.expectEqualStrings("a share (--shard or --sweep-share) writes --out-counters, for merge, and only a share does: the shares' block reports would merge as different programs", d);
    try t.expectError(error.Usage, shareWith(a, &.{ "--shard", "1/2", "--out-blocks", "o.blocks" }, &d));
    try t.expectEqualStrings("give one of --out-blocks and --out-counters: the report, or the counters of a share", d);
}

/// A whole run's block report: a generic function `get` of pkg/a.zig in two instantiations, whose blocks share the position 30:4, a branch of two
/// arms at 10:5, a test function and a file outside the package.
const whole_raw = HEAD ++
    "/w/pkg/a.zig\t10\t5\t4\tf\n" ++
    "/w/pkg/a.zig\t10\t5\t2\tf\n" ++
    "/w/pkg/a.zig\t30\t4\t1\tget__anon_1\n" ++
    "/w/pkg/a.zig\t30\t4\t3\tget__anon_2\n" ++
    "/w/pkg/a.zig\t31\t4\t0\tget__anon_2\n" ++
    "/w/pkg/a.zig\t40\t1\t1\ta.test.a case\n" ++
    "/elsewhere/std.zig\t7\t7\t9\tstd.f\n" ++
    "?\t0\t0\t1\t?\n" ++
    "/w/pkg/b.zig\t1\t1\t0\tg\n";

/// The same executable's rows in two shares: each ran a part of what the whole run ran (the first the arm at 10:5 and one instantiation, the second
/// the other arm and the other instantiation), in a tree at another path.
const share_one = HEAD ++
    "/one/pkg/a.zig\t10\t5\t4\tf\n" ++
    "/one/pkg/a.zig\t10\t5\t0\tf\n" ++
    "/one/pkg/a.zig\t30\t4\t1\tget__anon_1\n" ++
    "/one/pkg/a.zig\t30\t4\t0\tget__anon_2\n" ++
    "/one/pkg/a.zig\t31\t4\t0\tget__anon_2\n" ++
    "/one/pkg/a.zig\t40\t1\t1\ta.test.a case\n" ++
    "/elsewhere/std.zig\t7\t7\t9\tstd.f\n" ++
    "?\t0\t0\t1\t?\n" ++
    "/one/pkg/b.zig\t1\t1\t0\tg\n";
const share_two = HEAD ++
    "/two/pkg/a.zig\t10\t5\t1\tf\n" ++
    "/two/pkg/a.zig\t10\t5\t2\tf\n" ++
    "/two/pkg/a.zig\t30\t4\t0\tget__anon_1\n" ++
    "/two/pkg/a.zig\t30\t4\t3\tget__anon_2\n" ++
    "/two/pkg/a.zig\t31\t4\t0\tget__anon_2\n" ++
    "/two/pkg/a.zig\t40\t1\t0\ta.test.a case\n" ++
    "/elsewhere/std.zig\t7\t7\t0\tstd.f\n" ++
    "?\t0\t0\t0\t?\n" ++
    "/two/pkg/b.zig\t1\t1\t0\tg\n";

const INCLUDES = [_][]const u8{ "pkg/a.zig", "pkg/b.zig" };

test "counters: the runner's rows in repository paths, ? outside the tree, in the runner's order, after their number; a malformed report is refused" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings("# counters v1 9\n" ++
        "pkg/a.zig\t10\t5\t4\tf\npkg/a.zig\t10\t5\t0\tf\npkg/a.zig\t30\t4\t1\tget__anon_1\npkg/a.zig\t30\t4\t0\tget__anon_2\n" ++
        "pkg/a.zig\t31\t4\t0\tget__anon_2\npkg/a.zig\t40\t1\t1\ta.test.a case\n?\t7\t7\t9\tstd.f\n?\t0\t0\t1\t?\npkg/b.zig\t1\t1\t0\tg\n", try Z.counters(a, share_one, "/one"));
    try t.expectEqualStrings("# counters v1 0\n", try Z.counters(a, HEAD, "/one"));
    try t.expectError(error.BadRow, Z.counters(a, "/one/pkg/a.zig\t1\t1\t1\tf\n", "/one"));
    try t.expectError(error.BadRow, Z.counters(a, HEAD ++ "/one/pkg/a.zig\t1\t1\t1\n", "/one"));
}

test "merge: the shares of one program count what one run of it counts, block by block, where the reports merged by position would lose an instantiation" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const whole = try Z.render(a, try Z.blocks(a, whole_raw, "/w", &INCLUDES));
    var differ: Z.Differ = .{};
    const rows = try Z.merge(a, &.{ try Z.counters(a, share_one, "/one"), try Z.counters(a, share_two, "/two") }, &differ);
    try t.expectEqualStrings(whole, try Z.render(a, try Z.count(a, rows, &INCLUDES)));
    // Both arms at 10:5 and both instantiations at 30:4 ran; 31:4 and pkg/b.zig did not.
    try t.expectEqualStrings("# blocks v3\n" ++
        "pkg/a.zig\t10\t5\t0\t1\t1\npkg/a.zig\t10\t5\t1\t1\t1\n" ++
        "pkg/a.zig\t30\t4\t0\t2\t2\n" ++
        "pkg/a.zig\t31\t4\t0\t0\t1\n" ++
        "pkg/b.zig\t1\t1\t0\t0\t1\n", whole);
    // Each share's own report counts one instantiation of two at 30:4: the most any report ran, which is all a merge of reports has.
    for ([_][]const u8{ share_one, share_two }, [_][]const u8{ "/one", "/two" }) |raw, cwd| {
        const own = try Z.render(a, try Z.blocks(a, raw, cwd, &INCLUDES));
        try t.expect(std.mem.indexOf(u8, own, "pkg/a.zig\t30\t4\t0\t1\t2\n") != null);
    }
    // The count of a block is the most a share counted; three shares merge as two do.
    const three = try Z.merge(a, &.{ try Z.counters(a, share_two, "/two"), try Z.counters(a, share_one, "/one"), try Z.counters(a, HEAD ++
        "/3/pkg/a.zig\t10\t5\t0\tf\n/3/pkg/a.zig\t10\t5\t0\tf\n/3/pkg/a.zig\t30\t4\t0\tget__anon_1\n/3/pkg/a.zig\t30\t4\t0\tget__anon_2\n" ++
        "/3/pkg/a.zig\t31\t4\t0\tget__anon_2\n/3/pkg/a.zig\t40\t1\t0\ta.test.a case\n/elsewhere/std.zig\t7\t7\t0\tstd.f\n?\t0\t0\t0\t?\n/3/pkg/b.zig\t1\t1\t0\tg\n", "/3") }, &differ);
    try t.expectEqual(@as(u8, 4), three[0].hits);
    try t.expectEqual(@as(u8, 9), three[6].hits);
    try t.expectEqualStrings(whole, try Z.render(a, try Z.count(a, three, &INCLUDES)));
}

test "merge: shares that list other blocks, another number of them, or a file that is not a counters file are refused, and where is said" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const one = try Z.counters(a, share_one, "/one");
    var differ: Z.Differ = .{};
    // Another number of rows: the third share.
    try t.expectError(error.RowsDiffer, Z.merge(a, &.{ one, one, "# counters v1 1\npkg/a.zig\t10\t5\t4\tf\n" }, &differ));
    try t.expectEqual(Z.Differ{ .share = 2, .row = 0 }, differ);
    // Another row, in each field that names a block.
    for ([_][]const u8{ "pkg/c.zig\t30\t4\t1\tget__anon_1\n", "pkg/a.zig\t29\t4\t1\tget__anon_1\n", "pkg/a.zig\t30\t5\t1\tget__anon_1\n", "pkg/a.zig\t30\t4\t1\tget__anon_3\n" }) |row| {
        const other = try std.mem.replaceOwned(u8, a, one, "pkg/a.zig\t30\t4\t1\tget__anon_1\n", row);
        try t.expectError(error.RowsDiffer, Z.merge(a, &.{ one, other }, &differ));
        try t.expectEqual(Z.Differ{ .share = 1, .row = 3 }, differ);
    }
    // Not a counters file: the runner's report, a count that is not the rows', no header, a malformed row.
    for ([_][]const u8{ share_one, "# counters v1 2\npkg/a.zig\t1\t1\t1\tf\n", "# counters v1 x\n", "", "# counters v1 1\npkg/a.zig\t1\t1\n" }) |bad| {
        try t.expectError(error.BadRow, Z.merge(a, &.{ one, bad }, &differ));
        try t.expectError(error.BadRow, Z.merge(a, &.{ bad, one }, &differ));
    }
    try t.expectError(error.NoShares, Z.merge(a, &.{}, &differ));
}

test "count: rows with no block of an included file are refused, not read as 0 of 0" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectError(error.NoBlocks, Z.count(a, &.{}, &INCLUDES));
    try t.expectError(error.NoBlocks, Z.count(a, &.{.{ .file = "?", .line = 1, .column = 1, .hits = 1, .function = "f" }}, &INCLUDES));
    try t.expectError(error.NoBlocks, Z.count(a, &.{.{ .file = "pkg/a.zig", .line = 1, .column = 1, .hits = 1, .function = "a.test.x" }}, &INCLUDES));
}

test "parseMerge: the report, the included files and two shares or more; each refusal says what is missing" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var d: []const u8 = "";
    const m = try Z.parseMerge(a, &.{ "--out-blocks", "o.blocks", "s1.counters", "--include", "pkg/a.zig", "s2.counters", "--include", "pkg/b.zig" }, &d);
    try t.expectEqualStrings("o.blocks", m.out_blocks);
    try t.expectEqual(@as(usize, 2), m.includes.len);
    try t.expectEqualStrings("pkg/b.zig", m.includes[1]);
    try t.expectEqual(@as(usize, 2), m.shares.len);
    try t.expectEqualStrings("s2.counters", m.shares[1]);
    const cases = [_]struct { argv: []const []const u8, says: []const u8 }{
        .{ .argv = &.{ "--include", "pkg/a.zig", "s1", "s2" }, .says = "merge: --out-blocks is required" },
        .{ .argv = &.{ "--out-blocks", "o", "s1", "s2" }, .says = "merge: at least one --include is required: nothing else is measured" },
        .{ .argv = &.{ "--out-blocks", "o", "--include", "pkg/a.zig", "s1" }, .says = "merge: give the counters files of two shares or more" },
        .{ .argv = &.{ "--out-blocks", "o", "--bogus", "x", "s1", "s2" }, .says = "merge: unknown option --bogus" },
        .{ .argv = &.{ "s1", "s2", "--out-blocks" }, .says = "--out-blocks needs a value" },
    };
    for (cases) |c| {
        try t.expectError(error.Usage, Z.parseMerge(a, c.argv, &d));
        try t.expectEqualStrings(c.says, d);
    }
}

test "runMerge: the report of the shares is written; a file that cannot be read or written, shares of other programs and shares with no included block are refused with their reason" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(.{ .sub_path = "one.counters", .data = try Z.counters(a, share_one, "/one") });
    try tmp.dir.writeFile(.{ .sub_path = "two.counters", .data = try Z.counters(a, share_two, "/two") });
    try tmp.dir.writeFile(.{ .sub_path = "short.counters", .data = "# counters v1 1\npkg/a.zig\t10\t5\t4\tf\n" });
    try tmp.dir.writeFile(.{ .sub_path = "moved.counters", .data = try std.mem.replaceOwned(u8, a, try Z.counters(a, share_two, "/two"), "pkg/a.zig\t31\t4", "pkg/a.zig\t32\t4") });
    try tmp.dir.writeFile(.{ .sub_path = "report.raw", .data = share_one });
    var d: []const u8 = "";
    var status: u8 = 0;
    try t.expect(try Z.runMerge(a, tmp.dir, &.{ "--out-blocks", "o.blocks", "--include", "pkg/a.zig", "--include", "pkg/b.zig", "one.counters", "two.counters" }, &d, &status));
    const written = try tmp.dir.readFileAlloc(a, "o.blocks", 1 << 20);
    try t.expectEqualStrings(try Z.render(a, try Z.blocks(a, whole_raw, "/w", &INCLUDES)), written);

    const cases = [_]struct { argv: []const []const u8, status: u8, says: []const u8 }{
        .{ .argv = &.{ "--include", "pkg/a.zig", "one.counters", "two.counters" }, .status = 2, .says = "merge: --out-blocks is required" },
        .{ .argv = &.{ "--out-blocks", "o", "--include", "pkg/a.zig", "one.counters", "none.counters" }, .status = 1, .says = "merge: cannot read none.counters: FileNotFound" },
        .{ .argv = &.{ "--out-blocks", "o", "--include", "pkg/a.zig", "one.counters", "short.counters" }, .status = 1, .says = "merge: short.counters lists another number of blocks than one.counters: the shares did not build one executable" },
        .{ .argv = &.{ "--out-blocks", "o", "--include", "pkg/a.zig", "two.counters", "moved.counters" }, .status = 1, .says = "merge: row 5 of moved.counters is not row 5 of two.counters: the shares did not build one executable" },
        .{ .argv = &.{ "--out-blocks", "o", "--include", "pkg/a.zig", "one.counters", "report.raw" }, .status = 1, .says = "merge: a file given is not a share's counters file (zig_cover --out-counters)" },
        .{ .argv = &.{ "--out-blocks", "o", "--include", "pkg/zzz.zig", "one.counters", "two.counters" }, .status = 1, .says = "merge: no block of an included file was recorded by the shares" },
        .{ .argv = &.{ "--out-blocks", "no/such/dir/o", "--include", "pkg/a.zig", "one.counters", "two.counters" }, .status = 1, .says = "merge: cannot write no/such/dir/o: FileNotFound" },
    };
    for (cases) |c| {
        try t.expect(!try Z.runMerge(a, tmp.dir, c.argv, &d, &status));
        try t.expectEqual(c.status, status);
        try t.expectEqualStrings(c.says, d);
    }
}

test "outputOf: a share writes its counters, a whole run its block report; rows that are not the runner's, or no included block, are refused with their reason" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var d: []const u8 = "";
    const whole = try parseWith(a, &.{ "--include", "pkg/b.zig" }, &d);
    try t.expectEqualStrings(try Z.render(a, try Z.blocks(a, whole_raw, "/w", &INCLUDES)), (try Z.outputOf(a, whole, whole_raw, "/w", &d)).?);
    const share = try shareWith(a, &.{ "--shard", "1/2" }, &d);
    try t.expectEqualStrings(try Z.counters(a, share_one, "/one"), (try Z.outputOf(a, share, share_one, "/one", &d)).?);
    for ([_]Z.Args{ whole, share }) |r| {
        try t.expect((try Z.outputOf(a, r, "no header\n", "/w", &d)) == null);
        try t.expectEqualStrings("the runner's block report is not one", d);
    }
    try t.expect((try Z.outputOf(a, whole, HEAD, "/w", &d)) == null);
    try t.expectEqualStrings("no block of an included file was recorded: the executable was not built with block counters, or its debug information does not name the sources under /w", d);
}
