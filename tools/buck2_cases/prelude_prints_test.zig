//! prelude_prints.zig run on a release that holds a stand-in for Buck2 (prelude_prints_stand_in.zig, in BUCK2_STAND_IN), wrapped in a zstd
//! frame as the release is: the lines it prints written in their order, the project it stages, and each way the program fails.

const std = @import("std");
const t = std.testing;
const Allocator = std.mem.Allocator;
const prelude_prints = @import("prelude_prints.zig");
const buck2_run = @import("buck2_run.zig");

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

/// A directory of the test with a release, a trust store, a prelude and a project: the file `said.fixture` (what the stand-in prints, at
/// the project's root once copied), holding `said`, and the build file `pkg/BUCK.fixture`.
const Fixture = struct {
    tmp: std.testing.TmpDir,
    root: []const u8,

    fn init(a: Allocator, said: []const u8) !Fixture {
        var tmp = t.tmpDir(.{});
        errdefer tmp.cleanup();
        const program = try std.fs.cwd().readFileAlloc(a, try std.process.getEnvVarOwned(a, "BUCK2_STAND_IN"), 1 << 30);
        try tmp.dir.writeFile(.{ .sub_path = "release.zst", .data = try frame(a, program) });
        try tmp.dir.writeFile(.{ .sub_path = "roots.pem", .data = "a trust store\n" });
        try tmp.dir.makePath("prelude");
        try tmp.dir.writeFile(.{ .sub_path = "prelude/prelude.bzl", .data = "native = struct()\n" });
        try tmp.dir.makePath("project/pkg");
        try tmp.dir.writeFile(.{ .sub_path = "project/said.fixture", .data = said });
        try tmp.dir.writeFile(.{ .sub_path = "project/pkg/BUCK.fixture", .data = "print(\"PRINT x\")\n" });
        return .{ .tmp = tmp, .root = try tmp.dir.realpathAlloc(a, ".") };
    }

    fn path(x: Fixture, a: Allocator, sub: []const u8) ![]const u8 {
        return std.fs.path.join(a, &.{ x.root, sub });
    }

    /// The arguments, with the work directory `work`, the pattern `root//pkg:` and the output `out.txt`.
    fn args(x: Fixture, a: Allocator, work: []const u8) ![][]const u8 {
        return a.dupe([]const u8, &.{
            "--buck2",   try x.path(a, "release.zst"),
            "--prelude", try x.path(a, "prelude"),
            "--project", try x.path(a, "project"),
            "--roots",   try x.path(a, "roots.pem"),
            "--work",    try x.path(a, work),
            "--pattern", "root//pkg:",
            "--out",     try x.path(a, "out.txt"),
        });
    }
};

/// The status of the program on `argv` and the line it wrote on its error stream.
fn outcome(a: Allocator, argv: []const []const u8) !struct { u8, []const u8 } {
    var err: std.Io.Writer.Allocating = .init(a);
    const status = prelude_prints.entry(a, argv, &err.writer);
    return .{ status, err.written() };
}

test "the PRINT lines Buck2 prints are written in its order after its version, the time before each and the marker taken off, from a project that holds a copy of the project directory" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const said = "PRINT zeta \"a\\nb\"\nnot printed\n[2026-12-22T21:27:29.991+00:00] PRINT alpha\n[no time PRINT x\n[time] not printed\nPRINT \nPRINT\n";
    var x = try Fixture.init(a, said);
    defer x.tmp.cleanup();
    const status, const err = try outcome(a, try x.args(a, "work"));
    try t.expectEqualStrings("", err);
    try t.expectEqual(@as(u8, 0), status);
    try t.expectEqualStrings(
        \\# What the build files of a fixture project print as the Buck2 release at the pinned commit loads them (`uquery root//pkg:`)
        \\# (written by tools/buck2_cases/prelude_prints.zig, not kept in the repository). buck2 stand-in
        \\zeta "a\nb"
        \\alpha
        \\
        \\
    , try x.tmp.dir.readFileAlloc(a, "out.txt", 1 << 20));
    try t.expectEqualStrings(buck2_run.buckconfig, try x.tmp.dir.readFileAlloc(a, "work/project/.buckconfig", 1 << 20));
    try t.expectEqualStrings(said, try x.tmp.dir.readFileAlloc(a, "work/project/said", 1 << 20));
    try t.expectEqualStrings("print(\"PRINT x\")\n", try x.tmp.dir.readFileAlloc(a, "work/project/pkg/BUCK", 1 << 20));
    try t.expectError(error.FileNotFound, x.tmp.dir.access("work/project/pkg/BUCK.fixture", .{}));
    var link: [std.fs.max_path_bytes]u8 = undefined;
    try t.expectEqualStrings(try x.path(a, "prelude"), try x.tmp.dir.readLink("work/project/prelude", &link));
}

test "Buck2 exiting with an error fails the program with everything it printed, which shows its arguments, its own home and its trust store" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var x = try Fixture.init(a, "PRINT alpha\nexit 3\n");
    defer x.tmp.cleanup();
    const status, const err = try outcome(a, try x.args(a, "work"));
    try t.expectEqual(@as(u8, 1), status);
    try t.expectEqualStrings(try std.fmt.allocPrint(a,
        \\prelude_prints: `{s} --no-buckd uquery root//pkg:` failed (.{{ .Exited = 3 }}); it printed:
        \\ARGS --no-buckd uquery root//pkg:
        \\HOME {s}
        \\SSL_CERT_FILE {s}
        \\PRINT alpha
        \\exit 3
        \\
        \\
    , .{ try x.path(a, "work/buck2"), try x.path(a, "work/home"), try x.path(a, "work/roots.pem") }), err);
    try t.expectError(error.FileNotFound, x.tmp.dir.access("out.txt", .{}));
    try failsAtEveryAllocation("PRINT alpha\nexit 3\n", nothing, null);
}

test "Buck2 printing no PRINT line fails the program with everything it printed" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var x = try Fixture.init(a, "print('PRINT x') # not at the start of the line\n");
    defer x.tmp.cleanup();
    const status, const err = try outcome(a, try x.args(a, "work"));
    try t.expectEqual(@as(u8, 1), status);
    try t.expectEqualStrings(try std.fmt.allocPrint(a,
        \\prelude_prints: Buck2 printed no `PRINT` line; it printed:
        \\ARGS --no-buckd uquery root//pkg:
        \\HOME {s}
        \\SSL_CERT_FILE {s}
        \\print('PRINT x') # not at the start of the line
        \\
        \\
    , .{ try x.path(a, "work/home"), try x.path(a, "work/roots.pem") }), err);
    try failsAtEveryAllocation("print('PRINT x') # not at the start of the line\n", nothing, null);
}

test "each argument is required and needs a value, and an unknown argument is refused" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var x = try Fixture.init(a, "");
    defer x.tmp.cleanup();
    const full = try x.args(a, "work");
    var i: usize = 0;
    while (i < full.len) : (i += 2) {
        // Without the flag and its value: the flag is required.
        const without = try std.mem.concat(a, []const u8, &.{ full[0..i], full[i + 2 ..] });
        const s1, const e1 = try outcome(a, without);
        try t.expectEqual(@as(u8, 1), s1);
        try t.expectEqualStrings(try std.fmt.allocPrint(a, "prelude_prints: `{s}` is required\n", .{full[i]}), e1);
        try argvFailsAtEveryAllocation(without);
        // The flag last, with no value: it needs one.
        const bare = try std.mem.concat(a, []const u8, &.{ without, &.{full[i]} });
        const s2, const e2 = try outcome(a, bare);
        try t.expectEqual(@as(u8, 1), s2);
        try t.expectEqualStrings(try std.fmt.allocPrint(a, "prelude_prints: `{s}` needs a value\n", .{full[i]}), e2);
        try argvFailsAtEveryAllocation(bare);
    }
    const s3, const e3 = try outcome(a, &.{ "--patterns", "x" });
    try t.expectEqual(@as(u8, 1), s3);
    try t.expectEqualStrings("prelude_prints: unknown argument `--patterns`\n", e3);
    try argvFailsAtEveryAllocation(&.{ "--patterns", "x" });
}

/// The status and error line of the program on a fixture after `prepare` ran on the fixture's directory, with `--out` replaced by `out`
/// when given, is 1 and `want` naming the path `sub` of the fixture; and with each allocation refused in turn, the status is 1
/// (`failsAtEveryAllocation`).
fn refused(prepare: *const fn (std.fs.Dir) anyerror!void, out: ?[]const u8, comptime want: []const u8, sub: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var x = try Fixture.init(a, "PRINT alpha\n");
    defer x.tmp.cleanup();
    try prepare(x.tmp.dir);
    const argv = try x.args(a, "work");
    if (out) |o| argv[13] = try x.path(a, o);
    const status, const err = try outcome(a, argv);
    try t.expectEqual(@as(u8, 1), status);
    try t.expectEqualStrings(try std.fmt.allocPrint(a, want, .{try x.path(a, sub)}), err);
    try failsAtEveryAllocation("PRINT alpha\n", prepare, out);
}

/// The program on a fresh fixture (as `refused` makes it, printing `said`), with each allocation refused in turn: every run fails with
/// status 1, the one with none refused too. Each message of a refusal is allocated, so this runs the refusal out of memory.
fn failsAtEveryAllocation(said: []const u8, prepare: *const fn (std.fs.Dir) anyerror!void, out: ?[]const u8) !void {
    var i: usize = 0;
    while (true) : (i += 1) {
        betweenRuns();
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        var x = try Fixture.init(a, said);
        defer x.tmp.cleanup();
        try prepare(x.tmp.dir);
        const argv = try x.args(a, "work");
        if (out) |o| argv[13] = try x.path(a, o);
        // Every resize is refused too, so a list that grows allocates anew, and that allocation is one the sweep refuses.
        var failing = std.testing.FailingAllocator.init(a, .{ .fail_index = i, .resize_fail_index = 0 });
        var err: std.Io.Writer.Allocating = .init(a);
        try t.expectEqual(@as(u8, 1), prelude_prints.entry(failing.allocator(), argv, &err.writer));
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
        try t.expectEqual(@as(u8, 1), prelude_prints.entry(failing.allocator(), argv, &err.writer));
        if (!failing.has_induced_failure) return;
    }
}

fn nothing(_: std.fs.Dir) !void {}
fn noProject(d: std.fs.Dir) !void {
    try d.deleteTree("project");
}
fn noPrelude(d: std.fs.Dir) !void {
    try d.deleteTree("prelude");
}

test "a missing project, a missing prelude and an output that cannot be written are each refused, naming the path, at every allocation" {
    try refused(noProject, null, "prelude_prints: cannot read the project {s}: FileNotFound\n", "project");
    try refused(noPrelude, null, "prelude_prints: cannot find the prelude {s}: FileNotFound\n", "prelude");
    try refused(nothing, "missing/out.txt", "prelude_prints: cannot write {s}: FileNotFound\n", "missing/out.txt");
}

test "the line of a failure that cannot be written is dropped, and the program still fails" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var err: std.Io.Writer = .fixed(&.{});
    try t.expectEqual(@as(u8, 1), prelude_prints.entry(arena.allocator(), &.{"--unknown"}, &err));
}

test "each allocation refused in turn fails the program, and with none refused it writes the lines" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var x = try Fixture.init(a, "PRINT alpha\nPRINT beta\n");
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
        const status = prelude_prints.entry(failing.allocator(), argv, &err.writer);
        if (!failing.has_induced_failure) {
            try t.expectEqualStrings("", err.written());
            try t.expectEqual(@as(u8, 0), status);
            break;
        }
        try t.expectEqual(@as(u8, 1), status);
    }
    try t.expectStringEndsWith(try x.tmp.dir.readFileAlloc(a, "out.txt", 1 << 20), "buck2 stand-in\nalpha\nbeta\n");
}

/// The coverage runner's step between the runs of a sweep (rules/coverage/README.md, `saturateCounters`): its counters are one byte each,
/// and a block that runs once in each of the many runs must not count round to zero. Nothing under zig's own test runner.
fn betweenRuns() void {
    const root = @import("root");
    if (@hasDecl(root, "saturateCounters")) root.saturateCounters();
}
