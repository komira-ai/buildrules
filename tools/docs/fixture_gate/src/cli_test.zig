//! cli.zig: the flag grammar and each usage refusal (exit 2, the usage printed), a --readme that cannot be read and a --work that
//! cannot be made, relative paths taken from the directory given, a tree that passes (exit 0, nothing printed) and one that does not
//! (exit 1, a fault a line), and every allocation failing.

const std = @import("std");
const cli = @import("cli.zig");
const t = std.testing;
const Allocator = std.mem.Allocator;

const no_tools = "| tool | what it does | where it lives |\n|---|---|---|\n";

/// A directory with a fixture tree `tree` (an empty `langs/`) and `README.md`, where the gate runs.
const Dir = struct {
    tmp: std.testing.TmpDir,
    cwd: []const u8,

    fn init(a: Allocator) !Dir {
        var tmp = std.testing.tmpDir(.{});
        try tmp.dir.makePath("tree/langs");
        try tmp.dir.writeFile(.{ .sub_path = "README.md", .data = no_tools });
        return .{ .tmp = tmp, .cwd = try tmp.dir.realpathAlloc(a, ".") };
    }

    fn run(d: *Dir, a: Allocator, args: []const []const u8, languages: []const []const u8) !cli.Outcome {
        const argv = try std.mem.concat(a, []const u8, &.{ &.{"fixture_gate"}, args });
        return cli.run(a, d.cwd, argv, &.{}, languages);
    }
};

/// The flags of a run that passes, with --work `work` (no family is checked, so docblocks and the runner, `none`, never run).
fn good(work: []const u8) [10][]const u8 {
    return .{ "--fixtures", "tree", "--docblocks", "none", "--runner", "none", "--work", work, "--readme", "README.md" };
}

fn expectUsage(d: *Dir, why: []const u8, args: []const []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const got = try d.run(arena.allocator(), args, &.{});
    try t.expectEqual(@as(u8, 2), got.code);
    const want = try std.fmt.allocPrint(arena.allocator(), "fixture_gate: {s}\n{s}", .{ why, cli.USAGE });
    try t.expectEqualStrings(want, got.stdout);
}

test "each usage refusal is exit 2 with why and the usage" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var d = try Dir.init(arena.allocator());
    defer d.tmp.cleanup();
    const g = good("w");
    try expectUsage(&d, "--fixtures is required", &.{});
    try expectUsage(&d, "unknown flag --help", &.{"--help"});
    try expectUsage(&d, "--fixtures needs a value", &.{"--fixtures"});
    try expectUsage(&d, "--fixtures needs a value", &.{ "--fixtures", "" });
    try expectUsage(&d, "--fixtures is given twice", &.{ "--fixtures", "a", "--fixtures", "b" });
    try expectUsage(&d, "--readme is required", g[0..8]);
    try expectUsage(&d, "--tool x is not NAME=PROGRAM", &.{ "--tool", "x" });
    try expectUsage(&d, "--tool =p is not NAME=PROGRAM", &.{ "--tool", "=p" });
    try expectUsage(&d, "--tool x= is not NAME=PROGRAM", &.{ "--tool", "x=" });
    try expectUsage(&d, "--tool x is given twice", &.{ "--tool", "x=/a", "--tool", "x=/b" });
    try expectUsage(&d, "cannot read --readme: FileNotFound", &.{ "--fixtures", "tree", "--docblocks", "none", "--runner", "none", "--work", "w", "--readme", "NOPE.md" });
    try d.tmp.dir.makeDir("there");
    const there = try std.mem.concat(arena.allocator(), []const u8, &.{ &good("there"), &.{ "--tool", "x=y" } });
    try expectUsage(&d, "cannot make --work: PathAlreadyExists", there);
}

test "a tree that passes is exit 0 and nothing printed; one with faults is exit 1 and a fault a line" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var d = try Dir.init(a);
    defer d.tmp.cleanup();
    const pass = try d.run(a, &good("w1"), &.{});
    try t.expectEqual(@as(u8, 0), pass.code);
    try t.expectEqualStrings("", pass.stdout);
    // --work is made, relative to the directory given.
    try d.tmp.dir.access("w1", .{});
    const fail = try d.run(a, &good(try std.fs.path.join(a, &.{ d.cwd, "w2" })), &.{"zig"});
    try t.expectEqual(@as(u8, 1), fail.code);
    try t.expectEqualStrings(
        \\language zig: no pass fixture: langs/zig/pass/expect.txt is not there
        \\language zig: no pass fixture: langs/zig/pass/page.md is not there
        \\language zig: no run_error fixture: langs/zig/run_error/expect.txt is not there
        \\language zig: no run_error fixture: langs/zig/run_error/page.md is not there
        \\language zig: no syntax_error fixture: langs/zig/syntax_error/expect.txt is not there
        \\language zig: no syntax_error fixture: langs/zig/syntax_error/page.md is not there
        \\
    , fail.stdout);
}

test "run fails cleanly on every allocation that fails" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var d = try Dir.init(a);
    defer d.tmp.cleanup();
    const refused = [_][]const []const u8{ &.{"--x"}, &.{ "--tool", "x" }, &.{ "--tool", "x=/a", "--tool", "x=/b" }, &.{"--fixtures"} };
    var n: usize = 0;
    var runs: usize = 0;
    while (true) : (n += 1) {
        var each = std.heap.ArenaAllocator.init(t.allocator);
        defer each.deinit();
        var failing = std.testing.FailingAllocator.init(each.allocator(), .{ .fail_index = n });
        const f = failing.allocator();
        runs += 1;
        const work = try std.fmt.allocPrint(a, "oom{d}", .{runs});
        const args = try std.mem.concat(a, []const u8, &.{ &.{"fixture_gate"}, &good(work), &.{ "--tool", "t=none" } });
        var all_done = true;
        for (refused) |r| {
            const argv = try std.mem.concat(a, []const u8, &.{ &.{"fixture_gate"}, r });
            if (cli.run(f, d.cwd, argv, &.{}, &.{})) |_| {} else |e| {
                try t.expectEqual(error.OutOfMemory, e);
                all_done = false;
            }
        }
        if (cli.run(f, d.cwd, args, &.{}, &.{"zig"})) |_| {} else |e| {
            try t.expectEqual(error.OutOfMemory, e);
            all_done = false;
        }
        if (all_done) break;
    }
}
