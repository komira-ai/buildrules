//! cli.zig: the verbs, the flag grammar and its refusals, the report a verb writes, and an allocation that fails on every path.

const std = @import("std");
const cli = @import("cli.zig");
const report = @import("report.zig");
const t = std.testing;

const usage_text = "usage: docblocks manifest\n" ++
    "       docblocks links\n" ++
    "       docblocks run\n" ++
    "       docblocks selftest-refuse --report FILE\n" ++
    "       docblocks selftest-pass --report FILE\n";

const selftest_report = "{\"refusals\":[{\"file\":\"tools/docs/docblocks/selftest.md\",\"line\":1,\"code\":\"selftest\"," ++
    "\"message\":\"the refusal selftest-refuse writes\"}]}\n";
const selftest_line = "tools/docs/docblocks/selftest.md:1:selftest: the refusal selftest-refuse writes\n";

const prog: []const []const u8 = &.{"docblocks"};
const selftest: []const []const u8 = &.{"selftest-refuse"};

/// `docblocks <args>` in `dir`; the outcome's bytes live in `arena`.
fn run(arena: *std.heap.ArenaAllocator, dir: std.fs.Dir, args: []const []const u8) !cli.Outcome {
    const a = arena.allocator();
    const argv = try std.mem.concat(a, []const u8, &.{ prog, args });
    return cli.run(a, dir, argv);
}

fn read(arena: *std.heap.ArenaAllocator, dir: std.fs.Dir, path: []const u8) ![]u8 {
    return dir.readFileAlloc(arena.allocator(), path, 1 << 16);
}

fn absent(dir: std.fs.Dir, path: []const u8) !void {
    try t.expectError(error.FileNotFound, dir.access(path, .{}));
}

/// `args` refused with exit 2, the reason `why` and the usage after it, and no report written.
fn refused(args: []const []const u8, why: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const got = try run(&arena, tmp.dir, args);
    try t.expectEqual(@as(u8, 2), got.code);
    try t.expectEqualStrings(try std.mem.concat(arena.allocator(), u8, &.{ "docblocks: ", why, "\n", usage_text }), got.stdout);
    try absent(tmp.dir, "r.json");
}

test "flags_unknown_refused_exit_2" {
    // An unknown flag is refused, not skipped: with it ignored, this run would write the report and exit 1.
    try refused(&.{ "selftest-refuse", "--report", "r.json", "--bogus", "x" }, "unknown flag --bogus");
    try refused(&.{ "selftest-refuse", "--bogus=x", "--report=r.json" }, "unknown flag --bogus");
    // A name without the two dashes is no flag of the verb either.
    try refused(&.{ "selftest-refuse", "report", "r.json" }, "unknown flag report");
}

test "flags: a missing value, a flag given twice, a required flag left out or empty" {
    try refused(&.{ "selftest-refuse", "--report" }, "--report needs a value");
    try refused(&.{ "selftest-refuse", "--report", "r.json", "--report", "s.json" }, "--report given twice");
    try refused(&.{"selftest-refuse"}, "--report is required");
    try refused(&.{ "selftest-refuse", "--report=" }, "--report is required");
}

test "verbs: none, an unknown one, and the three not implemented yet" {
    try refused(&.{}, "no verb");
    try refused(&.{"publish"}, "unknown verb publish");
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    for ([_][]const u8{ "manifest", "links", "run" }) |verb| {
        const got = try run(&arena, tmp.dir, &.{verb});
        try t.expectEqual(@as(u8, 2), got.code);
        try t.expectEqualStrings(try std.fmt.allocPrint(arena.allocator(), "docblocks: {s} is not implemented\n", .{verb}), got.stdout);
    }
}

test "selftest-refuse writes the exact report bytes and exits 1, with either flag spelling" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    for ([_][]const []const u8{ &.{ "--report", "r.json" }, &.{"--report=r.json"} }) |flag| {
        tmp.dir.deleteFile("r.json") catch {};
        const got = try run(&arena, tmp.dir, try std.mem.concat(arena.allocator(), []const u8, &.{ selftest, flag }));
        try t.expectEqual(@as(u8, 1), got.code);
        try t.expectEqualStrings(selftest_line, got.stdout);
        try t.expectEqualStrings(selftest_report, try read(&arena, tmp.dir, "r.json"));
    }
}

test "selftest_pass_writes_an_empty_report_and_exits_0" {
    // The defect: a verb that exits 0 without writing the report a rule declared as its output, or writes a report with a refusal in it.
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    for ([_][]const []const u8{ &.{ "selftest-pass", "--report", "p.json" }, &.{ "selftest-pass", "--report=p.json" } }) |args| {
        tmp.dir.deleteFile("p.json") catch {};
        const got = try run(&arena, tmp.dir, args);
        try t.expectEqual(@as(u8, 0), got.code);
        try t.expectEqualStrings("", got.stdout);
        try t.expectEqualStrings("{\"refusals\":[]}\n", try read(&arena, tmp.dir, "p.json"));
    }
}

test "selftest-pass: the flag grammar's refusals, and an unwritable report is exit 2" {
    try refused(&.{"selftest-pass"}, "--report is required");
    try refused(&.{ "selftest-pass", "--report", "r.json", "--bogus", "x" }, "unknown flag --bogus");
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const got = try run(&arena, tmp.dir, &.{ "selftest-pass", "--report", "missing/p.json" });
    try t.expectEqual(@as(u8, 2), got.code);
    try t.expectEqualStrings("docblocks: cannot write missing/p.json: FileNotFound\n", got.stdout);
}

test "writeReport: no refusal is exit 0 and an empty report; an absolute path, text that is not UTF-8 or an unwritable file is exit 2 and no report" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();

    var none = [_]report.Refusal{};
    const empty = try cli.writeReport(a, tmp.dir, "r.json", &none);
    try t.expectEqual(@as(u8, 0), empty.code);
    try t.expectEqualStrings("", empty.stdout);
    try t.expectEqualStrings("{\"refusals\":[]}\n", try read(&arena, tmp.dir, "r.json"));

    var abs = [_]report.Refusal{.{ .file = "/abs/repo/docs/a.md", .line = 1, .code = "c", .message = "m" }};
    const leaked = try cli.writeReport(a, tmp.dir, "abs.json", &abs);
    try t.expectEqual(@as(u8, 2), leaked.code);
    try t.expectEqualStrings("docblocks: a refusal names its file by an absolute path; a report names files relative to the repository\n", leaked.stdout);
    try absent(tmp.dir, "abs.json");

    var bad = [_]report.Refusal{.{ .file = "docs/a.md", .line = 1, .code = "c", .message = "\xff" }};
    const not_utf8 = try cli.writeReport(a, tmp.dir, "bad.json", &bad);
    try t.expectEqual(@as(u8, 2), not_utf8.code);
    try t.expectEqualStrings("docblocks: a refusal holds text that is not UTF-8; a report is JSON, which is UTF-8\n", not_utf8.stdout);
    try absent(tmp.dir, "bad.json");

    var one = [_]report.Refusal{cli.selftest_refusal};
    const unwritable = try cli.writeReport(a, tmp.dir, "missing/r.json", &one);
    try t.expectEqual(@as(u8, 2), unwritable.code);
    try t.expectEqualStrings("docblocks: cannot write missing/r.json: FileNotFound\n", unwritable.stdout);
}

/// Runs `args` with the n-th allocation failing, for every n until the run succeeds: each failure is returned as
/// `error.OutOfMemory`, never a crash or a different outcome.
fn everyAllocationFails(args: []const []const u8) !void {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var n: usize = 0;
    while (true) : (n += 1) {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        const argv = try std.mem.concat(arena.allocator(), []const u8, &.{ prog, args });
        var failing = std.testing.FailingAllocator.init(arena.allocator(), .{ .fail_index = n });
        if (cli.run(failing.allocator(), tmp.dir, argv)) |_| {
            return;
        } else |e| {
            try t.expectEqual(error.OutOfMemory, e);
        }
    }
}

test "every allocation that fails is returned as OutOfMemory" {
    try everyAllocationFails(&.{});
    try everyAllocationFails(&.{"publish"});
    try everyAllocationFails(&.{"manifest"});
    try everyAllocationFails(&.{ "selftest-refuse", "--report", "r.json" });
    try everyAllocationFails(&.{ "selftest-refuse", "--report" });
    try everyAllocationFails(&.{ "selftest-refuse", "--bogus", "x" });
    try everyAllocationFails(&.{ "selftest-refuse", "--report", "r.json", "--report", "s.json" });
    try everyAllocationFails(&.{"selftest-refuse"});
    try everyAllocationFails(&.{ "selftest-refuse", "--report", "missing/r.json" });
    try everyAllocationFails(&.{ "selftest-pass", "--report", "p.json" });
    try everyAllocationFails(&.{"selftest-pass"});
}
