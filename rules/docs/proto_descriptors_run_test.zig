//! The runner of `proto_descriptors` (proto_descriptors_run.zig), run in-process through `entry` against the fixture dump binary
//! (dump_fixture.zig), built once per behaviour and handed to the test as `DUMP_<BEHAVIOUR>` (an absolute path; BUCK, `run_unit`).
//! Each case runs in a temporary directory of its own and reads back the exit status, the exact message and the exact bytes and
//! entries of the output directory.
const std = @import("std");
const run = @import("proto_descriptors_run.zig");
const fixture = @import("dump_fixture.zig");
const t = std.testing;

/// The absolute path of the fixture built as `dump_<behaviour>`.
fn dump(a: std.mem.Allocator, behaviour: []const u8) ![]const u8 {
    const upper = try std.ascii.allocUpperString(a, behaviour);
    return std.process.getEnvVarOwned(a, try std.mem.concat(a, u8, &.{ "DUMP_", upper }));
}

const Case = struct {
    arena: std.heap.ArenaAllocator,
    tmp: std.testing.TmpDir,
    root: []const u8,
    /// How many sweeps of `everyFailure` the case has run: each sweep's directories have names of their own.
    sweeps: usize = 0,

    fn init() !Case {
        var c = Case{ .arena = std.heap.ArenaAllocator.init(t.allocator), .tmp = t.tmpDir(.{ .iterate = true }), .root = "" };
        c.root = try c.tmp.dir.realpathAlloc(c.arena.allocator(), ".");
        return c;
    }

    fn deinit(c: *Case) void {
        c.tmp.cleanup();
        c.arena.deinit();
    }

    fn a(c: *Case) std.mem.Allocator {
        return c.arena.allocator();
    }

    /// `proto_descriptors_run --dump <program> --dir out`, from the case's directory.
    fn runWith(c: *Case, program: []const u8) !run.Outcome {
        return run.entry(c.a(), c.root, &.{ "--dump", program, "--dir", "out" });
    }

    /// The bytes of out/descriptors.binpb.
    fn output(c: *Case) ![]const u8 {
        return c.tmp.dir.readFileAlloc(c.a(), "out/" ++ run.out_name, 1 << 20);
    }

    /// The names under out, sorted, one a line.
    fn entries(c: *Case) ![]const u8 {
        var dir = try c.tmp.dir.openDir("out", .{ .iterate = true });
        defer dir.close();
        var got = std.ArrayList([]const u8).empty;
        var it = dir.iterate();
        while (try it.next()) |e| try got.append(c.a(), try c.a().dupe(u8, e.name));
        std.mem.sort([]const u8, got.items, {}, struct {
            fn lt(_: void, x: []const u8, y: []const u8) bool {
                return std.mem.lessThan(u8, x, y);
            }
        }.lt);
        var text = std.ArrayList(u8).empty;
        for (got.items) |n| {
            try text.appendSlice(c.a(), n);
            try text.append(c.a(), '\n');
        }
        return text.items;
    }

    fn expectFailure(c: *Case, o: run.Outcome, code: u8, comptime fmt: []const u8, args: anytype) !void {
        try t.expectEqualStrings(try std.fmt.allocPrint(c.a(), "proto_descriptors_run: " ++ fmt ++ "\n", args), o.message);
        try t.expectEqual(code, o.code);
    }
};

fn expectPassed(o: run.Outcome) !void {
    try t.expectEqualStrings("", o.message);
    try t.expectEqual(@as(u8, 0), o.code);
}

// ---- what the dump is given ---------------------------------------------------------------------------------------------------

test "rule_runs_with_empty_environment" {
    var c = try Case.init();
    defer c.deinit();
    // The test itself has an environment (the fixture's path is in it), so an empty output is the runner's doing, not the host's.
    try t.expect(std.os.environ.len > 0);
    try expectPassed(try c.runWith(try dump(c.a(), "env")));
    try t.expectEqualStrings("", try c.output());
}

test "rule_runs_in_an_empty_directory" {
    var c = try Case.init();
    defer c.deinit();
    try c.tmp.dir.writeFile(.{ .sub_path = "beside", .data = "a file of the action's directory, not of the dump's\n" });
    try expectPassed(try c.runWith(try dump(c.a(), "cwd")));
    try t.expectEqualStrings("", try c.output());
}

test "rule_passes_only_the_out_flag" {
    var c = try Case.init();
    defer c.deinit();
    try expectPassed(try c.runWith(try dump(c.a(), "args")));
    try t.expectEqualStrings("--out\ndescriptors.binpb\n", try c.output());
}

test "rule_runs_a_dump_given_by_a_relative_path_from_its_own_directory" {
    var c = try Case.init();
    defer c.deinit();
    try c.tmp.dir.makeDir("bin");
    try c.tmp.dir.symLink(try dump(c.a(), "bytes"), "bin/dump_bytes", .{});
    try expectPassed(try c.runWith("bin/dump_bytes"));
    try t.expectEqualStrings(fixture.bytes, try c.output());
}

// ---- what the rule keeps --------------------------------------------------------------------------------------------------------

test "rule_output_is_exactly_what_dump_wrote" {
    var c = try Case.init();
    defer c.deinit();
    try expectPassed(try c.runWith(try dump(c.a(), "bytes")));
    try t.expectEqualStrings(fixture.bytes, try c.output());
    try t.expectEqualStrings("descriptors.binpb\n", try c.entries());
}

test "rule_keeps_a_descriptor_set_of_no_bytes" {
    var c = try Case.init();
    defer c.deinit();
    try expectPassed(try c.runWith(try dump(c.a(), "empty")));
    try t.expectEqualStrings("", try c.output());
    try t.expectEqualStrings("descriptors.binpb\n", try c.entries());
}

test "rule_accepts_an_empty_directory_made_before_it" {
    var c = try Case.init();
    defer c.deinit();
    try c.tmp.dir.makeDir("out");
    try expectPassed(try c.runWith(try dump(c.a(), "bytes")));
    try t.expectEqualStrings(fixture.bytes, try c.output());
}

// ---- what the dump can get wrong ----------------------------------------------------------------------------------------------

test "rule_fails_when_dump_exits_nonzero" {
    var c = try Case.init();
    defer c.deinit();
    const p = try dump(c.a(), "exit3");
    try c.expectFailure(try c.runWith(p), 1, "`{s}` exited with status 3", .{p});
}

test "rule_fails_when_dump_is_killed" {
    var c = try Case.init();
    defer c.deinit();
    const p = try dump(c.a(), "kill");
    try c.expectFailure(try c.runWith(p), 1, "`{s}` did not exit: Signal 9", .{p});
}

test "rule_fails_when_output_missing" {
    var c = try Case.init();
    defer c.deinit();
    const p = try dump(c.a(), "none");
    try c.expectFailure(try c.runWith(p), 1, "`{s}` exited 0 and wrote no descriptors.binpb: FileNotFound", .{p});
}

test "rule_fails_when_output_is_a_directory" {
    var c = try Case.init();
    defer c.deinit();
    const p = try dump(c.a(), "outdir");
    try c.expectFailure(try c.runWith(p), 1, "`{s}` wrote descriptors.binpb as something other than a regular file", .{p});
}

test "rule_fails_when_output_is_a_symbolic_link" {
    var c = try Case.init();
    defer c.deinit();
    const p = try dump(c.a(), "outlink");
    try c.expectFailure(try c.runWith(p), 1, "`{s}` wrote descriptors.binpb as something other than a regular file", .{p});
}

test "rule_fails_when_dump_leaves_other_files" {
    var c = try Case.init();
    defer c.deinit();
    const p = try dump(c.a(), "extra");
    try c.expectFailure(try c.runWith(p), 1, "`{s}` left files beside descriptors.binpb: stray.txt, tmp", .{p});
}

test "rule_fails_when_dump_removes_its_directory" {
    var c = try Case.init();
    defer c.deinit();
    const p = try dump(c.a(), "rmdir");
    try c.expectFailure(try c.runWith(p), 1, "`{s}` removed the directory it ran in", .{p});
}

test "rule_fails_when_dump_is_not_there" {
    var c = try Case.init();
    defer c.deinit();
    try c.expectFailure(try c.runWith("no-such-dump"), 1, "cannot run `no-such-dump`: FileNotFound", .{});
    // Nothing ran, so nothing was written.
    try t.expectEqualStrings("", try c.entries());
}

test "rule_fails_when_dump_is_not_executable" {
    var c = try Case.init();
    defer c.deinit();
    try c.tmp.dir.writeFile(.{ .sub_path = "dump.txt", .data = "not a program\n" });
    try c.expectFailure(try c.runWith("dump.txt"), 1, "cannot run `dump.txt`: AccessDenied", .{});
}

// ---- the directory the dump runs in ---------------------------------------------------------------------------------------------

test "rule_refuses_a_directory_that_is_not_empty" {
    var c = try Case.init();
    defer c.deinit();
    try c.tmp.dir.makePath("out/sub");
    try c.tmp.dir.writeFile(.{ .sub_path = "out/a", .data = "" });
    try c.expectFailure(try c.runWith(try dump(c.a(), "bytes")), 2, "the directory `out` is not empty: a, sub", .{});
    // The dump did not run: what was there is all there is.
    try t.expectEqualStrings("a\nsub\n", try c.entries());
}

test "rule_refuses_a_directory_it_cannot_make" {
    var c = try Case.init();
    defer c.deinit();
    const o = try run.entry(c.a(), c.root, &.{ "--dump", try dump(c.a(), "bytes"), "--dir", "missing/out" });
    try c.expectFailure(o, 2, "cannot make the directory `missing/out`: FileNotFound", .{});
}

test "rule_refuses_a_directory_that_is_a_file" {
    var c = try Case.init();
    defer c.deinit();
    try c.tmp.dir.writeFile(.{ .sub_path = "out", .data = "" });
    try c.expectFailure(try c.runWith(try dump(c.a(), "bytes")), 2, "cannot open the directory `out`: NotDir", .{});
}

// ---- the command line -----------------------------------------------------------------------------------------------------------

test "bad usage is refused by name and nothing is made" {
    var c = try Case.init();
    defer c.deinit();
    const cases = [_]struct { args: []const []const u8, why: []const u8 }{
        .{ .args = &.{}, .why = "`--dump` is required" },
        .{ .args = &.{ "--dump", "d" }, .why = "`--dir` is required" },
        .{ .args = &.{ "--dir", "out" }, .why = "`--dump` is required" },
        .{ .args = &.{"--dump"}, .why = "`--dump` has no value" },
        .{ .args = &.{ "--dump", "d", "--dir" }, .why = "`--dir` has no value" },
        .{ .args = &.{ "--dump", "d", "--dump", "e", "--dir", "out" }, .why = "`--dump` is given twice" },
        .{ .args = &.{ "--dump", "", "--dir", "out" }, .why = "`--dump` is empty" },
        .{ .args = &.{ "--dump", "d", "--dir", "" }, .why = "`--dir` is empty" },
        .{ .args = &.{ "--out", "x" }, .why = "unknown argument `--out`" },
        .{ .args = &.{ "--dump=d", "--dir=out" }, .why = "unknown argument `--dump=d`" },
    };
    for (cases) |k| {
        const o = try run.entry(c.a(), c.root, k.args);
        try t.expectEqualStrings(try std.mem.concat(c.a(), u8, &.{ "proto_descriptors_run: ", k.why, "\nusage: proto_descriptors_run --dump PROGRAM --dir DIR\n" }), o.message);
        try t.expectEqual(@as(u8, 2), o.code);
    }
    try t.expectError(error.FileNotFound, c.tmp.dir.access("out", .{}));
}

// ---- out of memory --------------------------------------------------------------------------------------------------------------

/// Runs `args` (with `{dir}` in place of a directory name no other run of the case used) with the n-th allocation failing, for n = 0, 1, ... until
/// one run allocates fewer times: every run that met a failure ended with error.OutOfMemory, and the last one gives `code`.
fn everyFailure(c: *Case, args: []const []const u8, code: u8) !void {
    c.sweeps += 1;
    var n: usize = 0;
    while (true) : (n += 1) {
        var backing = std.heap.ArenaAllocator.init(t.allocator);
        defer backing.deinit();
        var failing = std.testing.FailingAllocator.init(backing.allocator(), .{ .fail_index = n });
        const dir = try std.fmt.allocPrint(c.a(), "oom{d}.{d}", .{ c.sweeps, n });
        var given = std.ArrayList([]const u8).empty;
        for (args) |x| try given.append(c.a(), try std.mem.replaceOwned(u8, c.a(), x, "{dir}", dir));
        const got = run.entry(failing.allocator(), c.root, given.items);
        if (failing.has_induced_failure) {
            try t.expectError(error.OutOfMemory, got);
        } else {
            try t.expectEqual(code, (try got).code);
            return;
        }
    }
}

test "every allocation that fails ends the run with OutOfMemory" {
    var c = try Case.init();
    defer c.deinit();
    try everyFailure(&c, &.{ "--dump", try dump(c.a(), "bytes"), "--dir", "{dir}" }, 0);
    try everyFailure(&c, &.{ "--dump", try dump(c.a(), "extra"), "--dir", "{dir}" }, 1);
    try everyFailure(&c, &.{ "--dump", try dump(c.a(), "outdir"), "--dir", "{dir}" }, 1);
    try everyFailure(&c, &.{ "--dump", try dump(c.a(), "none"), "--dir", "{dir}" }, 1);
    try everyFailure(&c, &.{ "--dump", try dump(c.a(), "exit3"), "--dir", "{dir}" }, 1);
    try everyFailure(&c, &.{ "--dump", try dump(c.a(), "kill"), "--dir", "{dir}" }, 1);
    try everyFailure(&c, &.{ "--dump", try dump(c.a(), "rmdir"), "--dir", "{dir}" }, 1);
    try everyFailure(&c, &.{ "--dump", "no-such-dump", "--dir", "{dir}" }, 1);
    try everyFailure(&c, &.{ "--dump", "d", "--dir", "missing/{dir}" }, 2);
    try c.tmp.dir.writeFile(.{ .sub_path = "file", .data = "" });
    try everyFailure(&c, &.{ "--dump", "d", "--dir", "file" }, 2);
    try c.tmp.dir.makePath("full/x");
    try everyFailure(&c, &.{ "--dump", "d", "--dir", "full" }, 2);
    for ([_][]const []const u8{
        &.{},
        &.{ "--dump", "d" },
        &.{"--dump"},
        &.{ "--dump", "d", "--dump", "e" },
        &.{ "--dump", "" },
        &.{"--x"},
    }) |args| try everyFailure(&c, args, 2);
}
