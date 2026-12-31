//! prelude_actions.zig run on a release that holds a stand-in for Buck2 (prelude_actions_stand_in.zig, in BUCK2_STAND_IN), wrapped in a zstd
//! frame as the release is: the project it stages, the runs it makes for each platform and each `--fails` pattern, what it writes, and each
//! way the program fails.

const std = @import("std");
const t = std.testing;
const Allocator = std.mem.Allocator;
const prelude_actions = @import("prelude_actions.zig");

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

/// A directory of the test with a release, a trust store, a prelude and a project of four files, two of them build files, and two directories.
const Fixture = struct {
    tmp: std.testing.TmpDir,
    root: []const u8,

    fn init(a: Allocator) !Fixture {
        return initRelease(a, null);
    }

    /// The fixture whose release is `release` (the stand-in when null).
    fn initRelease(a: Allocator, release: ?[]const u8) !Fixture {
        var tmp = t.tmpDir(.{});
        errdefer tmp.cleanup();
        const program = if (release) |r| r else try std.fs.cwd().readFileAlloc(a, try std.process.getEnvVarOwned(a, "BUCK2_STAND_IN"), 1 << 30);
        try tmp.dir.writeFile(.{ .sub_path = "release.zst", .data = try frame(a, program) });
        try tmp.dir.writeFile(.{ .sub_path = "roots.pem", .data = "a trust store\n" });
        try tmp.dir.makePath("prelude");
        try tmp.dir.writeFile(.{ .sub_path = "prelude/prelude.bzl", .data = "native = struct()\n" });
        try tmp.dir.makePath("project/pkg/deep");
        try tmp.dir.writeFile(.{ .sub_path = "project/BUCK.fixture", .data = "export_file()\n" });
        try tmp.dir.writeFile(.{ .sub_path = "project/RULES.toml", .data = "build_file_name = \"BUCK\"\n" });
        try tmp.dir.writeFile(.{ .sub_path = "project/pkg/deep/data.bzl", .data = "x = 1\n" });
        try tmp.dir.writeFile(.{ .sub_path = "project/pkg/deep/BUCK.fixture", .data = "y = 2\n" });
        return .{ .tmp = tmp, .root = try tmp.dir.realpathAlloc(a, ".") };
    }

    fn path(x: Fixture, a: Allocator, sub: []const u8) ![]const u8 {
        return std.fs.path.join(a, &.{ x.root, sub });
    }

    /// The arguments: two targets, two platforms, the `--fails` patterns `fails`, the work directory `work` and the output `out.txt`.
    fn args(x: Fixture, a: Allocator, work: []const u8, fails: []const []const u8) ![][]const u8 {
        var list: std.ArrayList([]const u8) = .empty;
        try list.appendSlice(a, &.{
            "--buck2",    try x.path(a, "release.zst"),
            "--prelude",  try x.path(a, "prelude"),
            "--project",  try x.path(a, "project"),
            "--roots",    try x.path(a, "roots.pem"),
            "--work",     try x.path(a, work),
            "--out",      try x.path(a, "out.txt"),
            "--target",   "root//a:one",
            "--target",   "root//b:two",
            "--platform", "root//p:linux",
            "--platform", "root//p:mac",
        });
        for (fails) |pattern| try list.appendSlice(a, &.{ "--fails", pattern });
        return list.items;
    }
};

/// The status of the program on `argv` and the line it wrote on its error stream.
fn outcome(a: Allocator, argv: []const []const u8) !struct { u8, []const u8 } {
    var err: std.Io.Writer.Allocating = .init(a);
    const status = prelude_actions.entry(a, argv, &err.writer);
    return .{ status, err.written() };
}

/// `argv` without the pairs of `flag`.
fn without(a: Allocator, argv: []const []const u8, flag: []const u8) ![]const []const u8 {
    var list: std.ArrayList([]const u8) = .empty;
    var i: usize = 0;
    while (i < argv.len) : (i += 2) {
        if (!std.mem.eql(u8, argv[i], flag)) try list.appendSlice(a, argv[i .. i + 2]);
    }
    return list.items;
}

test "the actions Buck2 prints for each platform are written in the order of the platforms, then the Missing line of each failing package, from a project that holds a copy of the project directory, the script, and the cells of the prelude probe" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var x = try Fixture.init(a);
    defer x.tmp.cleanup();
    const status, const err = try outcome(a, try x.args(a, "work", &.{ "root//missing:", "root//other:" }));
    try t.expectEqualStrings("", err);
    try t.expectEqual(@as(u8, 0), status);
    const home = try x.path(a, "work/home");
    const roots = try x.path(a, "work/roots.pem");
    try t.expectEqualStrings(try std.fmt.allocPrint(a,
        \\# The actions Buck2 gives the targets of a project at the pinned commit, as it printed them for each target platform
        \\# (written by tools/buck2_cases/prelude_actions.zig, not kept in the repository). buck2 stand-in
        \\ARGS --no-buckd bxl root//aquery.bxl:main --target-platforms root//p:linux -- --platform root//p:linux --target root//a:one --target root//b:two
        \\HOME {[home]s}
        \\SSL_CERT_FILE {[roots]s}
        \\ARGS --no-buckd bxl root//aquery.bxl:main --target-platforms root//p:mac -- --platform root//p:mac --target root//a:one --target root//b:two
        \\HOME {[home]s}
        \\SSL_CERT_FILE {[roots]s}
        \\fails "root//missing:" "Missing parameter `name`"
        \\fails "root//other:" "Missing parameter `name`"
        \\
    , .{ .home = home, .roots = roots }), try x.tmp.dir.readFileAlloc(a, "out.txt", 1 << 20));
    try t.expectEqualStrings(prelude_actions.buckconfig, try x.tmp.dir.readFileAlloc(a, "work/project/.buckconfig", 1 << 20));
    try t.expectEqualStrings(prelude_actions.bxl, try x.tmp.dir.readFileAlloc(a, "work/project/aquery.bxl", 1 << 20));
    try t.expectEqualStrings("export_file()\n", try x.tmp.dir.readFileAlloc(a, "work/project/BUCK", 1 << 20));
    try t.expectEqualStrings("build_file_name = \"BUCK\"\n", try x.tmp.dir.readFileAlloc(a, "work/project/RULES.toml", 1 << 20));
    try t.expectEqualStrings("x = 1\n", try x.tmp.dir.readFileAlloc(a, "work/project/pkg/deep/data.bzl", 1 << 20));
    try t.expectEqualStrings("y = 2\n", try x.tmp.dir.readFileAlloc(a, "work/project/pkg/deep/BUCK", 1 << 20));
    try t.expectError(error.FileNotFound, x.tmp.dir.access("work/project/BUCK.fixture", .{}));
    try t.expectEqualStrings("", try x.tmp.dir.readFileAlloc(a, "work/project/.buckroot", 1 << 20));
    try t.expectEqualStrings("a trust store\n", try x.tmp.dir.readFileAlloc(a, "work/roots.pem", 1 << 20));
    var link: [std.fs.max_path_bytes]u8 = undefined;
    try t.expectEqualStrings(try x.path(a, "prelude"), try x.tmp.dir.readLink("work/project/prelude", &link));
    for ([_][]const u8{ "work/project/none", "work/project/toolchains", "work/home" }) |d| {
        var dir = try x.tmp.dir.openDir(d, .{});
        dir.close();
    }
}

test "the buckconfig names the execution platforms and the digest algorithm after the cells of the prelude probe" {
    try t.expectStringStartsWith(prelude_actions.buckconfig, @import("buck2_run.zig").buckconfig);
    try t.expectStringEndsWith(prelude_actions.buckconfig, "[build]\n  execution_platforms = root//platforms:execs\n[buck2]\n  digest_algorithms = SHA256\n");
}

test "Buck2 exiting with an error for a platform fails the program with everything it printed, which shows its arguments" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var x = try Fixture.init(a);
    defer x.tmp.cleanup();
    const argv = try x.args(a, "work", &.{});
    argv[17] = "bad";
    argv[19] = "bad";
    const status, const err = try outcome(a, argv);
    try t.expectEqual(@as(u8, 1), status);
    try t.expectEqualStrings(try std.fmt.allocPrint(a,
        \\prelude_actions: `{[buck2]s} --no-buckd bxl root//aquery.bxl:main --target-platforms bad -- --platform bad --target root//a:one --target root//b:two` failed (.{{ .Exited = 3 }}); it printed:
        \\ARGS --no-buckd bxl root//aquery.bxl:main --target-platforms bad -- --platform bad --target root//a:one --target root//b:two
        \\HOME {[home]s}
        \\SSL_CERT_FILE {[roots]s}
        \\
        \\
    , .{ .buck2 = try x.path(a, "work/buck2"), .home = try x.path(a, "work/home"), .roots = try x.path(a, "work/roots.pem") }), err);
    try t.expectError(error.FileNotFound, x.tmp.dir.access("out.txt", .{}));
}

test "a --fails pattern that loads, a package whose failure has no Missing line, and a Missing line on the output are each handled as Buck2 printed them" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var x = try Fixture.init(a);
    defer x.tmp.cleanup();
    const loads_status, const loads = try outcome(a, try x.args(a, "loads", &.{"fine:"}));
    try t.expectEqual(@as(u8, 1), loads_status);
    try t.expectEqualStrings("prelude_actions: `uquery fine:` succeeded; the package must fail to load\n", loads);
    const silent_status, const silent = try outcome(a, try x.args(a, "silent", &.{"silent:"}));
    try t.expectEqual(@as(u8, 1), silent_status);
    try t.expectEqualStrings("prelude_actions: `uquery silent:` printed no line with `Missing`; it printed:\nsomething else\n\n", silent);
    const out_status, const out_err = try outcome(a, try x.args(a, "output", &.{"stdout:"}));
    try t.expectEqual(@as(u8, 0), out_status);
    try t.expectEqualStrings("", out_err);
    try t.expectStringEndsWith(try x.tmp.dir.readFileAlloc(a, "out.txt", 1 << 20), "fails \"stdout:\" \"Missing in the output\"\n");
}

test "each argument is required and needs a value, a --fails without a value is refused, and an unknown argument is refused" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var x = try Fixture.init(a);
    defer x.tmp.cleanup();
    const full = try x.args(a, "work", &.{});
    const flags = [_][]const u8{ "--buck2", "--prelude", "--project", "--roots", "--work", "--out", "--target", "--platform" };
    for (flags) |flag| {
        const dropped = try without(a, full, flag);
        const s1, const e1 = try outcome(a, dropped);
        try t.expectEqual(@as(u8, 1), s1);
        try t.expectEqualStrings(try std.fmt.allocPrint(a, "prelude_actions: `{s}` is required\n", .{flag}), e1);
        try argvFailsAtEveryAllocation(dropped);
        const bare = try std.mem.concat(a, []const u8, &.{ dropped, &.{flag} });
        const s2, const e2 = try outcome(a, bare);
        try t.expectEqual(@as(u8, 1), s2);
        try t.expectEqualStrings(try std.fmt.allocPrint(a, "prelude_actions: `{s}` needs a value\n", .{flag}), e2);
        try argvFailsAtEveryAllocation(bare);
    }
    const s3, const e3 = try outcome(a, try std.mem.concat(a, []const u8, &.{ full, &.{"--fails"} }));
    try t.expectEqual(@as(u8, 1), s3);
    try t.expectEqualStrings("prelude_actions: `--fails` needs a value\n", e3);
    const s4, const e4 = try outcome(a, &.{ "--buck", "x" });
    try t.expectEqual(@as(u8, 1), s4);
    try t.expectEqualStrings("prelude_actions: unknown argument `--buck`\n", e4);
    try argvFailsAtEveryAllocation(&.{ "--buck", "x" });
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
        try t.expectEqual(@as(u8, 1), prelude_actions.entry(failing.allocator(), argv, &err.writer));
        if (!failing.has_induced_failure) return;
    }
}

fn nothing(_: std.fs.Dir) !void {}
fn noProject(d: std.fs.Dir) !void {
    try d.deleteTree("project");
}
fn projectHoldsALink(d: std.fs.Dir) !void {
    try d.symLink("BUCK", "project/link", .{});
}
fn workIsAFile(d: std.fs.Dir) !void {
    try d.writeFile(.{ .sub_path = "work", .data = "" });
}
fn directoryIsAFile(d: std.fs.Dir) !void {
    try d.makePath("work/project");
    try d.writeFile(.{ .sub_path = "work/project/pkg", .data = "" });
}
fn fileIsADirectory(d: std.fs.Dir) !void {
    try d.makePath("work/project/BUCK");
}

/// The status of the program on a fresh fixture after `prepare` ran on its directory, with `--out` replaced by `out` when given: 1 and
/// an error line that starts with `want` formatted with the path `sub` of the fixture.
fn refused(prepare: *const fn (std.fs.Dir) anyerror!void, out: ?[]const u8, comptime want: []const u8, sub: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var x = try Fixture.init(a);
    defer x.tmp.cleanup();
    try prepare(x.tmp.dir);
    const argv = try x.args(a, "work", &.{});
    if (out) |o| argv[11] = try x.path(a, o);
    const status, const err = try outcome(a, argv);
    try t.expectEqual(@as(u8, 1), status);
    try t.expectStringStartsWith(err, try std.fmt.allocPrint(a, want, .{try x.path(a, sub)}));
}

test "a missing project, a project that holds a link, a work path that is a file, a directory the project has as a file, a file it has as a directory and an output that cannot be written are each refused, naming the path" {
    try refused(noProject, null, "prelude_actions: cannot read the project {s}: FileNotFound\n", "project");
    try refused(projectHoldsALink, null, "prelude_actions: cannot copy link of the project {s}: a sym_link is neither a file nor a directory\n", "project");
    try refused(workIsAFile, null, "prelude_actions: cannot make the directory {s}: NotDir\n", "work/project");
    try refused(directoryIsAFile, null, "prelude_actions: cannot copy pkg into {s}: ", "work/project");
    try refused(fileIsADirectory, null, "prelude_actions: cannot copy BUCK.fixture into {s}: ", "work/project");
    try refused(nothing, "missing/out.txt", "prelude_actions: cannot write {s}: FileNotFound\n", "missing/out.txt");
}

test "the line of a failure that cannot be written is dropped, and the program still fails" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var err: std.Io.Writer = .fixed(&.{});
    try t.expectEqual(@as(u8, 1), prelude_actions.entry(arena.allocator(), &.{"--unknown"}, &err));
}

test "each allocation refused in turn fails the program, and with none refused it writes the actions" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var x = try Fixture.init(a);
    defer x.tmp.cleanup();
    var i: usize = 0;
    while (true) : (i += 1) {
        betweenRuns();
        var run_arena = std.heap.ArenaAllocator.init(t.allocator);
        defer run_arena.deinit();
        const argv = try x.args(run_arena.allocator(), try std.fmt.allocPrint(run_arena.allocator(), "work{d}", .{i}), &.{"root//missing:"});
        // Every resize is refused too, so a list that grows allocates anew, and that allocation is one the sweep refuses.
        var failing = std.testing.FailingAllocator.init(run_arena.allocator(), .{ .fail_index = i, .resize_fail_index = 0 });
        var err: std.Io.Writer.Allocating = .init(run_arena.allocator());
        const status = prelude_actions.entry(failing.allocator(), argv, &err.writer);
        if (!failing.has_induced_failure) {
            try t.expectEqualStrings("", err.written());
            try t.expectEqual(@as(u8, 0), status);
            break;
        }
        try t.expectEqual(@as(u8, 1), status);
    }
    try t.expectStringEndsWith(try x.tmp.dir.readFileAlloc(a, "out.txt", 1 << 20), "fails \"root//missing:\" \"Missing parameter `name`\"\n");
}

fn notZstd(d: std.fs.Dir) !void {
    try d.writeFile(.{ .sub_path = "release.zst", .data = "not zstd" });
}
fn noRelease(d: std.fs.Dir) !void {
    try d.deleteFile("release.zst");
}
fn noRoots(d: std.fs.Dir) !void {
    try d.deleteFile("roots.pem");
}
fn noPrelude(d: std.fs.Dir) !void {
    try d.deleteTree("prelude");
}
fn preludeIsThere(d: std.fs.Dir) !void {
    try d.makePath("work/project/prelude");
}
fn scriptIsADirectory(d: std.fs.Dir) !void {
    try d.makePath("work/project/aquery.bxl");
}

/// What the program does on a fresh fixture (release `release`, the stand-in when null) after `prepare` ran on its directory, with `--out`
/// replaced by `out` when given, the `--fails` patterns `fails`, and the platforms replaced by `bad` when `bad_platform`: it exits with 1
/// and an error line that starts with `want` with <path> replaced by the path `sub` of the fixture; and with each allocation refused in turn it
/// exits with 1 too, so every allocation of the refusal's own path is run out of memory.
fn refusedEverywhere(release: ?[]const u8, prepare: *const fn (std.fs.Dir) anyerror!void, out: ?[]const u8, fails: []const []const u8, bad_platform: bool, want: []const u8, sub: []const u8) !void {
    var i: usize = 0;
    while (true) : (i += 1) {
        betweenRuns();
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        var x = try Fixture.initRelease(a, release);
        defer x.tmp.cleanup();
        try prepare(x.tmp.dir);
        const argv = try x.args(a, "work", fails);
        if (out) |o| argv[11] = try x.path(a, o);
        if (bad_platform) {
            argv[17] = "bad";
            argv[19] = "bad";
        }
        if (i == 0) {
            const status, const err = try outcome(a, argv);
            try t.expectEqual(@as(u8, 1), status);
            try t.expectStringStartsWith(err, try std.mem.replaceOwned(u8, a, want, "<path>", try x.path(a, sub)));
        }
        // Every resize is refused too, so a list that grows allocates anew, and that allocation is one the sweep refuses.
        var failing = std.testing.FailingAllocator.init(a, .{ .fail_index = i, .resize_fail_index = 0 });
        var err: std.Io.Writer.Allocating = .init(a);
        try t.expectEqual(@as(u8, 1), prelude_actions.entry(failing.allocator(), argv, &err.writer));
        if (!failing.has_induced_failure) return;
    }
}

test "a missing or damaged release, a missing trust store, a missing prelude, a prelude already linked and a script path that is a directory are each refused, naming the path, at every allocation" {
    try refusedEverywhere(null, noRelease, null, &.{}, false, "prelude_actions: cannot read <path>: FileNotFound\n", "release.zst");
    try refusedEverywhere(null, noRoots, null, &.{}, false, "prelude_actions: cannot read <path>: FileNotFound\n", "roots.pem");
    try refusedEverywhere(null, notZstd, null, &.{}, false, "prelude_actions: cannot decompress <path>: BadMagic\n", "release.zst");
    try refusedEverywhere("not a program\n", nothing, null, &.{}, false, "prelude_actions: cannot run `<path> --version`: InvalidExe\n", "work/buck2");
    try refusedEverywhere("#!/bin/false\n", nothing, null, &.{}, false, "prelude_actions: `<path> --version` failed (.{ .Exited = 1 }); it printed:\n", "work/buck2");
    try refusedEverywhere(null, noPrelude, null, &.{}, false, "prelude_actions: cannot find the prelude <path>: FileNotFound\n", "prelude");
    try refusedEverywhere(null, preludeIsThere, null, &.{}, false, "prelude_actions: cannot link <path>: PathAlreadyExists\n", "work/project/prelude");
    try refusedEverywhere(null, scriptIsADirectory, null, &.{}, false, "prelude_actions: cannot write <path>: IsDir\n", "work/project/aquery.bxl");
}

test "a failing run for a platform, a --fails pattern that loads, a failure without a Missing line and an output that cannot be written are each refused at every allocation" {
    try refusedEverywhere(null, nothing, null, &.{}, true, "prelude_actions: `<path> --no-buckd bxl ", "work/buck2");
    try refusedEverywhere(null, nothing, null, &.{"fine:"}, false, "prelude_actions: `uquery fine:` succeeded; the package must fail to load\n", "");
    try refusedEverywhere(null, nothing, null, &.{"silent:"}, false, "prelude_actions: `uquery silent:` printed no line with `Missing`; it printed:\n", "");
    try refusedEverywhere(null, nothing, "missing/out.txt", &.{"root//missing:"}, false, "prelude_actions: cannot write <path>: FileNotFound\n", "missing/out.txt");
    try refusedEverywhere(null, noProject, null, &.{}, false, "prelude_actions: cannot read the project <path>: FileNotFound\n", "project");
    try refusedEverywhere(null, projectHoldsALink, null, &.{}, false, "prelude_actions: cannot copy link of the project <path>: a sym_link is neither a file nor a directory\n", "project");
    try refusedEverywhere(null, workIsAFile, null, &.{}, false, "prelude_actions: cannot make the directory <path>: NotDir\n", "work/project");
    try refusedEverywhere(null, directoryIsAFile, null, &.{}, false, "prelude_actions: cannot copy pkg into <path>: ", "work/project");
    try refusedEverywhere(null, fileIsADirectory, null, &.{}, false, "prelude_actions: cannot copy BUCK.fixture into <path>: ", "work/project");
}

test "a --fails without a value is refused at every allocation" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var x = try Fixture.init(a);
    defer x.tmp.cleanup();
    try argvFailsAtEveryAllocation(try std.mem.concat(a, []const u8, &.{ try x.args(a, "work", &.{}), &.{"--fails"} }));
}

test "the time Buck2 puts before a line is taken off only when the line starts with a bracket and holds the closing bracket and a blank" {
    const without_time = @import("buck2_run.zig").withoutTime;
    try t.expectEqualStrings("RULE a", without_time("[2026-12-22T21:27:29.991+00:00] RULE a"));
    try t.expectEqualStrings("RULE a", without_time("RULE a"));
    try t.expectEqualStrings("[no end", without_time("[no end"));
    try t.expectEqualStrings("", without_time(""));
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

test "an unpacked release, a .buckconfig, a .buckroot and a trust store copy that cannot be written are each refused, naming the path, at every allocation" {
    try refusedEverywhere(null, releaseFileIsADirectory, null, &.{}, false, "prelude_actions: cannot write <path>: IsDir\n", "work/buck2");
    try refusedEverywhere(null, buckconfigIsADirectory, null, &.{}, false, "prelude_actions: cannot write <path>: IsDir\n", "work/project/.buckconfig");
    try refusedEverywhere(null, buckrootIsADirectory, null, &.{}, false, "prelude_actions: cannot write <path>: IsDir\n", "work/project/.buckroot");
    try refusedEverywhere(null, trustStoreCopyIsADirectory, null, &.{}, false, "prelude_actions: cannot write <path>: IsDir\n", "work/roots.pem");
}

fn emptyProject(d: std.fs.Dir) !void {
    try d.deleteTree("project");
    try d.makePath("project");
}

test "a project directory that holds nothing is copied as nothing, and the actions are still written" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var x = try Fixture.init(a);
    defer x.tmp.cleanup();
    try emptyProject(x.tmp.dir);
    const status, const err = try outcome(a, try x.args(a, "work", &.{}));
    try t.expectEqualStrings("", err);
    try t.expectEqual(@as(u8, 0), status);
    try t.expectError(error.FileNotFound, x.tmp.dir.access("work/project/BUCK", .{}));
    try t.expectEqualStrings(prelude_actions.bxl, try x.tmp.dir.readFileAlloc(a, "work/project/aquery.bxl", 1 << 20));
}

test "a Missing line on the output and one on the error stream are written, each as a JSON string, at every allocation" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var x = try Fixture.init(a);
    defer x.tmp.cleanup();
    var i: usize = 0;
    while (true) : (i += 1) {
        betweenRuns();
        var run_arena = std.heap.ArenaAllocator.init(t.allocator);
        defer run_arena.deinit();
        const argv = try x.args(run_arena.allocator(), try std.fmt.allocPrint(run_arena.allocator(), "both{d}", .{i}), &.{ "stdout:", "root//missing:" });
        // Every resize is refused too, so a list that grows allocates anew, and that allocation is one the sweep refuses.
        var failing = std.testing.FailingAllocator.init(run_arena.allocator(), .{ .fail_index = i, .resize_fail_index = 0 });
        var err: std.Io.Writer.Allocating = .init(run_arena.allocator());
        const status = prelude_actions.entry(failing.allocator(), argv, &err.writer);
        if (!failing.has_induced_failure) {
            try t.expectEqual(@as(u8, 0), status);
            break;
        }
        try t.expectEqual(@as(u8, 1), status);
    }
    try t.expectStringEndsWith(try x.tmp.dir.readFileAlloc(a, "out.txt", 1 << 20), "fails \"stdout:\" \"Missing in the output\"\nfails \"root//missing:\" \"Missing parameter `name`\"\n");
}

/// The program on the fixture's arguments with `more` after them, with each allocation refused in turn (and every resize, so a list that
/// grows allocates anew), each run in a work directory of its own named `work` and the run's number: every run that hits a refused
/// allocation fails with status 1, and the one that hits none writes `out.txt`, which is returned.
fn writesAtEveryAllocation(a: Allocator, x: Fixture, work: []const u8, more: []const []const u8) ![]const u8 {
    var i: usize = 0;
    while (true) : (i += 1) {
        betweenRuns();
        var run_arena = std.heap.ArenaAllocator.init(t.allocator);
        defer run_arena.deinit();
        const ra = run_arena.allocator();
        const argv = try std.mem.concat(ra, []const u8, &.{ try x.args(ra, try std.fmt.allocPrint(ra, "{s}{d}", .{ work, i }), &.{}), more });
        var failing = std.testing.FailingAllocator.init(ra, .{ .fail_index = i, .resize_fail_index = 0 });
        var err: std.Io.Writer.Allocating = .init(ra);
        const status = prelude_actions.entry(failing.allocator(), argv, &err.writer);
        if (!failing.has_induced_failure) {
            try t.expectEqualStrings("", err.written());
            try t.expectEqual(@as(u8, 0), status);
            return x.tmp.dir.readFileAlloc(a, "out.txt", 1 << 20);
        }
        try t.expectEqual(@as(u8, 1), status);
    }
}

test "eight platforms, and six --fails patterns, each written in the order given, at every allocation" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var x = try Fixture.init(a);
    defer x.tmp.cleanup();
    // The fixture's two platforms and six more: the listing of the eighth is the ninth part of the output, after the header.
    const platforms = try writesAtEveryAllocation(a, x, "platforms", &.{ "--platform", "p3", "--platform", "p4", "--platform", "p5", "--platform", "p6", "--platform", "p7", "--platform", "p8" });
    var listed: usize = 0;
    var it = std.mem.splitScalar(u8, platforms, '\n');
    while (it.next()) |line| {
        if (std.mem.startsWith(u8, line, "ARGS ")) listed += 1;
    }
    try t.expectEqual(@as(usize, 8), listed);
    try t.expect(std.mem.indexOf(u8, platforms, "\nARGS --no-buckd bxl root//aquery.bxl:main --target-platforms p7 -- --platform p7 --target root//a:one --target root//b:two\n") != null);
    try t.expect(std.mem.indexOf(u8, platforms, "\nARGS --no-buckd bxl root//aquery.bxl:main --target-platforms p8 -- --platform p8 --target root//a:one --target root//b:two\n") != null);
    try t.expect(std.mem.indexOf(u8, platforms, "fails ") == null);
    // Two platforms and six patterns: the line of the sixth is the ninth part.
    const patterns = try writesAtEveryAllocation(a, x, "patterns", &.{ "--fails", "//one:", "--fails", "//two:", "--fails", "stdout:", "--fails", "//four:", "--fails", "//five:", "--fails", "//six:" });
    try t.expectStringEndsWith(patterns,
        \\fails "//one:" "Missing parameter `name`"
        \\fails "//two:" "Missing parameter `name`"
        \\fails "stdout:" "Missing in the output"
        \\fails "//four:" "Missing parameter `name`"
        \\fails "//five:" "Missing parameter `name`"
        \\fails "//six:" "Missing parameter `name`"
        \\
    );
}

/// The coverage runner's step between the runs of a sweep (rules/coverage/README.md, `saturateCounters`): its counters are one byte each,
/// and a block that runs once in each of the many runs must not count round to zero. Nothing under zig's own test runner.
fn betweenRuns() void {
    const root = @import("root");
    if (@hasDecl(root, "saturateCounters")) root.saturateCounters();
}

test "a --buckconfig puts its text before the execution platforms and the digest algorithm in the staged project, in place of the cells of the prelude probe, at every allocation" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var x = try Fixture.init(a);
    defer x.tmp.cleanup();
    try x.tmp.dir.writeFile(.{ .sub_path = "cells.txt", .data = "[cells]\n  root = .\n  config = config\n" });
    const with = try std.mem.concat(a, []const u8, &.{ try x.args(a, "work", &.{}), &.{ "--buckconfig", try x.path(a, "cells.txt") } });
    const status, const err = try outcome(a, with);
    try t.expectEqualStrings("", err);
    try t.expectEqual(@as(u8, 0), status);
    try t.expectEqualStrings("[cells]\n  root = .\n  config = config\n" ++ prelude_actions.build_config, try x.tmp.dir.readFileAlloc(a, "work/project/.buckconfig", 1 << 20));
    try t.expectStringEndsWith(prelude_actions.buckconfig, prelude_actions.build_config);
    var i: usize = 0;
    while (true) : (i += 1) {
        betweenRuns();
        var run_arena = std.heap.ArenaAllocator.init(t.allocator);
        defer run_arena.deinit();
        const ra = run_arena.allocator();
        const argv = try std.mem.concat(ra, []const u8, &.{ try x.args(ra, try std.fmt.allocPrint(ra, "work{d}", .{i}), &.{}), &.{ "--buckconfig", try x.path(ra, "cells.txt") } });
        var failing = std.testing.FailingAllocator.init(ra, .{ .fail_index = i, .resize_fail_index = 0 });
        var e: std.Io.Writer.Allocating = .init(ra);
        const s = prelude_actions.entry(failing.allocator(), argv, &e.writer);
        if (!failing.has_induced_failure) {
            try t.expectEqual(@as(u8, 0), s);
            break;
        }
        try t.expectEqual(@as(u8, 1), s);
    }
}

test "a --buckconfig whose last line has no newline gets one before the execution platforms, and an empty one adds nothing" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var x = try Fixture.init(a);
    defer x.tmp.cleanup();
    try x.tmp.dir.writeFile(.{ .sub_path = "unended.txt", .data = "[cells]\n  root = ." });
    try x.tmp.dir.writeFile(.{ .sub_path = "empty.txt", .data = "" });
    const cases = [_][3][]const u8{
        .{ "unended.txt", "work", "[cells]\n  root = .\n" },
        .{ "empty.txt", "work2", "" },
    };
    for (cases) |c| {
        const argv = try std.mem.concat(a, []const u8, &.{ try x.args(a, c[1], &.{}), &.{ "--buckconfig", try x.path(a, c[0]) } });
        const status, const err = try outcome(a, argv);
        try t.expectEqualStrings("", err);
        try t.expectEqual(@as(u8, 0), status);
        const staged = try x.tmp.dir.readFileAlloc(a, try std.fmt.allocPrint(a, "{s}/project/.buckconfig", .{c[1]}), 1 << 20);
        try t.expectEqualStrings(try std.mem.concat(a, u8, &.{ c[2], prelude_actions.build_config }), staged);
    }
}

test "a --buckconfig that cannot be read is refused, naming the path, at every allocation, and a --buckconfig without a value is refused" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var x = try Fixture.init(a);
    defer x.tmp.cleanup();
    const missing = try x.path(a, "no-such-buckconfig");
    const argv = try std.mem.concat(a, []const u8, &.{ try x.args(a, "work", &.{}), &.{ "--buckconfig", missing } });
    const status, const err = try outcome(a, argv);
    try t.expectEqual(@as(u8, 1), status);
    try t.expectEqualStrings(try std.fmt.allocPrint(a, "prelude_actions: cannot read the buckconfig {s}: FileNotFound\n", .{missing}), err);
    try t.expectError(error.FileNotFound, x.tmp.dir.access("work/project", .{}));
    try argvFailsAtEveryAllocation(argv);
    const bare = try std.mem.concat(a, []const u8, &.{ try x.args(a, "work", &.{}), &.{"--buckconfig"} });
    const s2, const e2 = try outcome(a, bare);
    try t.expectEqual(@as(u8, 1), s2);
    try t.expectEqualStrings("prelude_actions: `--buckconfig` needs a value\n", e2);
}
