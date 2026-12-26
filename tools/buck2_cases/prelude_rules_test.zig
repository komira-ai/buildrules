//! prelude_rules.zig run on a release that holds a stand-in for Buck2 (prelude_rules_stand_in.zig, in BUCK2_STAND_IN), wrapped in a zstd
//! frame as the release is: the rules it prints written in their order, the project it runs in, and each way the program fails.

const std = @import("std");
const t = std.testing;
const Allocator = std.mem.Allocator;
const prelude_rules = @import("prelude_rules.zig");

/// `bytes` as one zstd frame of raw blocks: no content size, a window of 128 KiB, blocks of at most that.
fn frame(a: Allocator, bytes: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(a, &.{ 0x28, 0xb5, 0x2f, 0xfd, 0x00, 0x38 });
    var rest = bytes;
    while (true) {
        const n = @min(rest.len, 1 << 17);
        const last = n == rest.len;
        const header: u32 = @as(u32, @intCast(n)) << 3 | @intFromBool(last);
        try out.appendSlice(a, &.{ @truncate(header), @truncate(header >> 8), @truncate(header >> 16) });
        try out.appendSlice(a, rest[0..n]);
        rest = rest[n..];
        if (last) return out.items;
    }
}

/// A directory of the test with a release, a build file, a trust store and a prelude; `args` names them, with the work directory `work` and the
/// output `out.txt`.
const Fixture = struct {
    tmp: std.testing.TmpDir,
    root: []const u8,

    fn init(a: Allocator, release: ?[]const u8, probe: []const u8) !Fixture {
        var tmp = t.tmpDir(.{});
        errdefer tmp.cleanup();
        const program = if (release) |r| r else try std.fs.cwd().readFileAlloc(a, try std.process.getEnvVarOwned(a, "BUCK2_STAND_IN"), 1 << 30);
        try tmp.dir.writeFile(.{ .sub_path = "release.zst", .data = try frame(a, program) });
        try tmp.dir.writeFile(.{ .sub_path = "probe.star", .data = probe });
        try tmp.dir.writeFile(.{ .sub_path = "roots.pem", .data = "a trust store\n" });
        try tmp.dir.makePath("prelude");
        try tmp.dir.writeFile(.{ .sub_path = "prelude/prelude.bzl", .data = "native = struct()\n" });
        return .{ .tmp = tmp, .root = try tmp.dir.realpathAlloc(a, ".") };
    }

    fn path(x: Fixture, a: Allocator, sub: []const u8) ![]const u8 {
        return std.fs.path.join(a, &.{ x.root, sub });
    }

    fn args(x: Fixture, a: Allocator, work: []const u8) ![][]const u8 {
        return a.dupe([]const u8, &.{
            "--buck2",   try x.path(a, "release.zst"),
            "--prelude", try x.path(a, "prelude"),
            "--probe",   try x.path(a, "probe.star"),
            "--roots",   try x.path(a, "roots.pem"),
            "--work",    try x.path(a, work),
            "--out",     try x.path(a, "out.txt"),
        });
    }
};

/// The status of the program on `argv` and the line it wrote on its error stream.
fn outcome(a: Allocator, argv: []const []const u8) !struct { u8, []const u8 } {
    var err: std.Io.Writer.Allocating = .init(a);
    const status = prelude_rules.entry(a, argv, &err.writer);
    return .{ status, err.written() };
}

test "the rules Buck2 prints for the build file are written in its order after its version, the time before each taken off, from a project with the probe's cells" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var x = try Fixture.init(a, null, "RULE zeta\nnot a rule\n[2026-12-22T21:27:29.991+00:00] RULE alpha\n[no time RULE x\n[time] not a rule\n");
    defer x.tmp.cleanup();
    const status, const err = try outcome(a, try x.args(a, "work"));
    try t.expectEqualStrings("", err);
    try t.expectEqual(@as(u8, 0), status);
    try t.expectEqualStrings(
        \\# The rules Buck2 gives a build file from its prelude at the pinned commit, as it printed them for engine/check_load/testdata/rules_probe.star
        \\# (written by tools/buck2_cases/prelude_rules.zig, not kept in the repository). buck2 stand-in
        \\zeta
        \\alpha
        \\
    , try x.tmp.dir.readFileAlloc(a, "out.txt", 1 << 20));
    try t.expectEqualStrings(prelude_rules.buckconfig, try x.tmp.dir.readFileAlloc(a, "work/project/.buckconfig", 1 << 20));
    try t.expectEqualStrings("", try x.tmp.dir.readFileAlloc(a, "work/project/.buckroot", 1 << 20));
    try t.expectEqualStrings("RULE zeta\nnot a rule\n[2026-12-22T21:27:29.991+00:00] RULE alpha\n[no time RULE x\n[time] not a rule\n", try x.tmp.dir.readFileAlloc(a, "work/project/BUCK", 1 << 20));
    try t.expectEqualStrings("a trust store\n", try x.tmp.dir.readFileAlloc(a, "work/roots.pem", 1 << 20));
    try t.expectEqualStrings("native = struct()\n", try x.tmp.dir.readFileAlloc(a, "work/project/prelude/prelude.bzl", 1 << 20));
    var link: [std.fs.max_path_bytes]u8 = undefined;
    try t.expectEqualStrings(try x.path(a, "prelude"), try x.tmp.dir.readLink("work/project/prelude", &link));
    for ([_][]const u8{ "work/project/none", "work/project/toolchains", "work/home" }) |d| {
        var dir = try x.tmp.dir.openDir(d, .{});
        dir.close();
    }
    try t.expectEqual(@as(std.fs.File.Mode, 0o755), (try x.tmp.dir.statFile("work/buck2")).mode & 0o777);
}

test "Buck2 exiting with an error fails the program with everything it printed, which shows its arguments, its own home and its trust store" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var x = try Fixture.init(a, null, "RULE alpha\nexit 3\n");
    defer x.tmp.cleanup();
    const status, const err = try outcome(a, try x.args(a, "work"));
    try t.expectEqual(@as(u8, 1), status);
    const buck2 = try x.path(a, "work/buck2");
    try t.expectEqualStrings(try std.fmt.allocPrint(a,
        \\prelude_rules: `{s} --no-buckd uquery //:` failed (.{{ .Exited = 3 }}); it printed:
        \\ARGS --no-buckd uquery //:
        \\HOME {s}
        \\SSL_CERT_FILE {s}
        \\RULE alpha
        \\exit 3
        \\
        \\
    , .{ buck2, try x.path(a, "work/home"), try x.path(a, "work/roots.pem") }), err);
    try t.expectError(error.FileNotFound, x.tmp.dir.access("out.txt", .{}));
    try failsAtEveryAllocation(null, "RULE alpha\nexit 3\n", nothing, null);
}

test "Buck2 printing no RULE line fails the program with everything it printed" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var x = try Fixture.init(a, null, "print('RULE x') # not at the start of the line\n");
    defer x.tmp.cleanup();
    const status, const err = try outcome(a, try x.args(a, "work"));
    try t.expectEqual(@as(u8, 1), status);
    try t.expectEqualStrings(try std.fmt.allocPrint(a,
        \\prelude_rules: Buck2 printed no `RULE` line; it printed:
        \\ARGS --no-buckd uquery //:
        \\HOME {s}
        \\SSL_CERT_FILE {s}
        \\print('RULE x') # not at the start of the line
        \\
        \\
    , .{ try x.path(a, "work/home"), try x.path(a, "work/roots.pem") }), err);
    try failsAtEveryAllocation(null, "print('RULE x') # not at the start of the line\n", nothing, null);
}

test "each argument is required and needs a value, and an unknown argument is refused" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var x = try Fixture.init(a, "", "");
    defer x.tmp.cleanup();
    const full = try x.args(a, "work");
    var i: usize = 0;
    while (i < full.len) : (i += 2) {
        // Without the flag and its value: the flag is required.
        const without = try std.mem.concat(a, []const u8, &.{ full[0..i], full[i + 2 ..] });
        const s1, const e1 = try outcome(a, without);
        try t.expectEqual(@as(u8, 1), s1);
        try t.expectEqualStrings(try std.fmt.allocPrint(a, "prelude_rules: `{s}` is required\n", .{full[i]}), e1);
        try argvFailsAtEveryAllocation(without);
        // The flag last, with no value: it needs one.
        const bare = try std.mem.concat(a, []const u8, &.{ without, &.{full[i]} });
        const s2, const e2 = try outcome(a, bare);
        try t.expectEqual(@as(u8, 1), s2);
        try t.expectEqualStrings(try std.fmt.allocPrint(a, "prelude_rules: `{s}` needs a value\n", .{full[i]}), e2);
        try argvFailsAtEveryAllocation(bare);
    }
    const s3, const e3 = try outcome(a, &.{ "--buck", "x" });
    try t.expectEqual(@as(u8, 1), s3);
    try t.expectEqualStrings("prelude_rules: unknown argument `--buck`\n", e3);
    try argvFailsAtEveryAllocation(&.{ "--buck", "x" });
}

/// The status and error line of the program on a fixture whose release is `release` (the stand-in when null), after `prepare` ran on
/// the fixture's directory, with `--out` replaced by `out` when given, is 1 and `want` naming the path `sub` of the fixture; and with each
/// allocation refused in turn, the status is 1 (`failsAtEveryAllocation`).
fn refused(release: ?[]const u8, prepare: *const fn (std.fs.Dir) anyerror!void, out: ?[]const u8, comptime want: []const u8, sub: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var x = try Fixture.init(a, release, "RULE alpha\n");
    defer x.tmp.cleanup();
    try prepare(x.tmp.dir);
    const argv = try x.args(a, "work");
    if (out) |o| argv[11] = try x.path(a, o);
    const status, const err = try outcome(a, argv);
    try t.expectEqual(@as(u8, 1), status);
    try t.expectEqualStrings(try std.fmt.allocPrint(a, want, .{try x.path(a, sub)}), err);
    try failsAtEveryAllocation(release, "RULE alpha\n", prepare, out);
}

/// The program on a fresh fixture (as `refused` makes it, with the build file `probe`), with each allocation refused in turn: every run
/// fails with status 1, the one with none refused too. Each message of a refusal is allocated, so this runs the refusal out of memory.
fn failsAtEveryAllocation(release: ?[]const u8, probe: []const u8, prepare: *const fn (std.fs.Dir) anyerror!void, out: ?[]const u8) !void {
    var i: usize = 0;
    while (true) : (i += 1) {
        betweenRuns();
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        var x = try Fixture.init(a, release, probe);
        defer x.tmp.cleanup();
        try prepare(x.tmp.dir);
        const argv = try x.args(a, "work");
        if (out) |o| argv[11] = try x.path(a, o);
        // Every resize is refused too, so a list that grows allocates anew, and that allocation is one the sweep refuses.
        var failing = std.testing.FailingAllocator.init(a, .{ .fail_index = i, .resize_fail_index = 0 });
        var err: std.Io.Writer.Allocating = .init(a);
        try t.expectEqual(@as(u8, 1), prelude_rules.entry(failing.allocator(), argv, &err.writer));
        if (!failing.has_induced_failure) return;
    }
}

/// The program on `argv`, refused before it reads a file, with each allocation refused in turn: every run fails with status 1.
fn argvFailsAtEveryAllocation(argv: []const []const u8) !void {
    var i: usize = 0;
    while (true) : (i += 1) {
        betweenRuns();
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        // Every resize is refused too, so a list that grows allocates anew, and that allocation is one the sweep refuses.
        var failing = std.testing.FailingAllocator.init(arena.allocator(), .{ .fail_index = i, .resize_fail_index = 0 });
        var err: std.Io.Writer.Allocating = .init(arena.allocator());
        try t.expectEqual(@as(u8, 1), prelude_rules.entry(failing.allocator(), argv, &err.writer));
        if (!failing.has_induced_failure) return;
    }
}

fn nothing(_: std.fs.Dir) !void {}
fn notZstd(d: std.fs.Dir) !void {
    try d.writeFile(.{ .sub_path = "release.zst", .data = "not zstd" });
}
fn noRelease(d: std.fs.Dir) !void {
    try d.deleteFile("release.zst");
}
fn noPrelude(d: std.fs.Dir) !void {
    try d.deleteTree("prelude");
}
fn workIsAFile(d: std.fs.Dir) !void {
    try d.writeFile(.{ .sub_path = "work", .data = "" });
}
fn buildFileIsADirectory(d: std.fs.Dir) !void {
    try d.makePath("work/project/BUCK");
}
fn preludeIsThere(d: std.fs.Dir) !void {
    try d.makePath("work/project/prelude");
}

test "a missing release, a release that is not zstd and a release that is not a program are each refused, naming it" {
    try refused(null, noRelease, null, "prelude_rules: cannot read {s}: FileNotFound\n", "release.zst");
    try refused(null, notZstd, null, "prelude_rules: cannot decompress {s}: BadMagic\n", "release.zst");
    try refused("not a program\n", nothing, null, "prelude_rules: cannot run `{s} --version`: InvalidExe\n", "work/buck2");
}

test "a work path that is a file, a build file that cannot be written, a missing prelude, a prelude already linked and an output that cannot be written are each refused, naming the path" {
    try refused(null, workIsAFile, null, "prelude_rules: cannot make the directory {s}: NotDir\n", "work/home");
    try refused(null, buildFileIsADirectory, null, "prelude_rules: cannot write {s}: IsDir\n", "work/project/BUCK");
    try refused(null, noPrelude, null, "prelude_rules: cannot find the prelude {s}: FileNotFound\n", "prelude");
    try refused(null, preludeIsThere, null, "prelude_rules: cannot link {s}: PathAlreadyExists\n", "work/project/prelude");
    try refused(null, nothing, "missing/out.txt", "prelude_rules: cannot write {s}: FileNotFound\n", "missing/out.txt");
}

test "the line of a failure that cannot be written is dropped, and the program still fails" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var err: std.Io.Writer = .fixed(&.{});
    try t.expectEqual(@as(u8, 1), prelude_rules.entry(arena.allocator(), &.{"--unknown"}, &err));
}

test "each allocation refused in turn fails the program, and with none refused it writes the rules" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var x = try Fixture.init(a, null, "RULE alpha\n");
    defer x.tmp.cleanup();
    var i: usize = 0;
    while (true) : (i += 1) {
        betweenRuns();
        var run_arena = std.heap.ArenaAllocator.init(t.allocator);
        defer run_arena.deinit();
        const argv = try x.args(run_arena.allocator(), try std.fmt.allocPrint(run_arena.allocator(), "work{d}", .{i}));
        // Every resize is refused too, so a list that grows allocates anew, and that allocation is one the sweep refuses.
        var failing = std.testing.FailingAllocator.init(run_arena.allocator(), .{ .fail_index = i, .resize_fail_index = 0 });
        var err: std.Io.Writer.Allocating = .init(run_arena.allocator());
        const status = prelude_rules.entry(failing.allocator(), argv, &err.writer);
        if (!failing.has_induced_failure) {
            try t.expectEqualStrings("", err.written());
            try t.expectEqual(@as(u8, 0), status);
            break;
        }
        try t.expectEqual(@as(u8, 1), status);
    }
    try t.expectStringEndsWith(try x.tmp.dir.readFileAlloc(a, "out.txt", 1 << 20), "buck2 stand-in\nalpha\n");
}

fn noProbe(d: std.fs.Dir) !void {
    try d.deleteFile("probe.star");
}
fn releaseFileIsADirectory(d: std.fs.Dir) !void {
    try d.makePath("work/buck2");
}
fn buckconfigIsADirectory(d: std.fs.Dir) !void {
    try d.makePath("work/project/.buckconfig");
}
fn buckrootIsADirectory(d: std.fs.Dir) !void {
    try d.makePath("work/project/.buckroot");
}
fn trustStoreCopyIsADirectory(d: std.fs.Dir) !void {
    try d.makePath("work/roots.pem");
}

test "a missing build file is refused, naming it, at every allocation" {
    try refused(null, noProbe, null, "prelude_rules: cannot read {s}: FileNotFound\n", "probe.star");
}

test "an unpacked release, a .buckconfig, a .buckroot and a trust store copy that cannot be written are each refused, naming the path, at every allocation" {
    try refused(null, releaseFileIsADirectory, null, "prelude_rules: cannot write {s}: IsDir\n", "work/buck2");
    try refused(null, buckconfigIsADirectory, null, "prelude_rules: cannot write {s}: IsDir\n", "work/project/.buckconfig");
    try refused(null, buckrootIsADirectory, null, "prelude_rules: cannot write {s}: IsDir\n", "work/project/.buckroot");
    try refused(null, trustStoreCopyIsADirectory, null, "prelude_rules: cannot write {s}: IsDir\n", "work/roots.pem");
}

fn noRoots(d: std.fs.Dir) !void {
    try d.deleteFile("roots.pem");
}

test "a missing trust store is refused, naming it, at every allocation" {
    try refused(null, noRoots, null, "prelude_rules: cannot read {s}: FileNotFound\n", "roots.pem");
}

test "a rule named by an empty name and a rule after a time are both listed, in the order printed" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var x = try Fixture.init(a, null, "RULE \n[t] RULE b\nRULE\n");
    defer x.tmp.cleanup();
    const status, const err = try outcome(a, try x.args(a, "work"));
    try t.expectEqualStrings("", err);
    try t.expectEqual(@as(u8, 0), status);
    try t.expectStringEndsWith(try x.tmp.dir.readFileAlloc(a, "out.txt", 1 << 20), "buck2 stand-in\n\nb\n");
}

test "a project staged with no extra file holds its cells and a link to the prelude, runs Buck2 whatever its status, and is refused at every allocation" {
    const buck2_run = @import("buck2_run.zig");
    var i: usize = 0;
    while (true) : (i += 1) {
        betweenRuns();
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        var x = try Fixture.init(a, null, "");
        defer x.tmp.cleanup();
        // Every resize is refused too, so a list that grows allocates anew, and that allocation is one the sweep refuses.
        var failing = std.testing.FailingAllocator.init(a, .{ .fail_index = i, .resize_fail_index = 0 });
        var f: buck2_run.Failure = .{};
        const in: buck2_run.Inputs = .{
            .buck2 = try x.path(a, "release.zst"),
            .prelude = try x.path(a, "prelude"),
            .roots = try x.path(a, "roots.pem"),
            .work = try x.path(a, "work"),
        };
        if (buck2_run.stage(failing.allocator(), &f, in, prelude_rules.buckconfig, &.{})) |staged| {
            try t.expect(!failing.has_induced_failure);
            var s = staged;
            try t.expectEqualStrings("buck2 stand-in", s.version);
            try t.expectEqualStrings(try x.path(a, "work/project"), s.project);
            const r = try s.run(a, &f, &.{"--version"});
            try t.expectEqualStrings("buck2 stand-in\n", r.stdout);
            try t.expectEqual(std.process.Child.Term{ .Exited = 0 }, r.term);
            try t.expectError(error.FileNotFound, x.tmp.dir.access("work/project/BUCK", .{}));
            break;
        } else |_| try t.expect(failing.has_induced_failure);
    }
}

/// The coverage runner's step between the runs of a sweep (rules/coverage/README.md, `saturateCounters`): its counters are one byte each,
/// and a block that runs once in each of the many runs must not count round to zero. Nothing under zig's own test runner.
fn betweenRuns() void {
    const root = @import("root");
    if (@hasDecl(root, "saturateCounters")) root.saturateCounters();
}
