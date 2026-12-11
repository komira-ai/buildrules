// SPDX-License-Identifier: Apache-2.0
//! The tests of run.zig: a page's blocks against `Spawner`, a stand-in for the runner contract that gives each spawn a scripted result
//! and keeps what it was asked to run, so every row and every path of run.zig is driven here with no process started. The files run.zig
//! writes are real, in a scratch directory of the test. os_test.zig runs the same with the kernel and the fixture runner.

const std = @import("std");
const reader = @import("page.zig");
const run = @import("run.zig");
const results = @import("results.zig");
const sandbox = @import("sandbox.zig");
const t = std.testing;

const table = [_]run.Runner{
    .{ .lang = "fixture", .run = &.{"/r/fixture"}, .check = &.{ "/r/fixture", "--check" } },
    .{ .lang = "shell", .run = &.{"/r/shell"} },
    .{ .lang = "text" },
    .{ .lang = "mojo", .run = &.{ "/r/mojo", "run", "-I", "." }, .check = &.{ "/r/mojo", "build", "-I", ".", "-o", "docblocks-check.out" }, .wrap = .mojo, .ext = "mojo" },
    // A runner docs.toml binds (bound.zig), a language it skips, and one docblocks checks itself (with the stand-in `fakeSyntax`).
    .{ .lang = "sql", .run = &.{"/r/sql"}, .binding = "demo-sql" },
    .{ .lang = "yaml", .skip = "no yaml runner is pinned yet" },
    .{ .lang = "conf", .syntax = fakeSyntax },
    // A runner of each shape of langs.zig: built and run (rust), checked then run (typescript), run or tested by its main (zig).
    .{ .lang = "rusty", .run = &.{}, .check = &.{ "/r/rustc", "--lib" }, .wrap = .rust, .ext = "rs", .mains = &.{"fn main("}, .build = &.{ "/r/rustc", "-o", "out" }, .built = "out" },
    .{ .lang = "tsy", .run = &.{"/r/node"}, .check = &.{"/r/tsc"}, .wrap = .lines, .ext = "ts", .build = &.{"/r/tsc"} },
    .{ .lang = "ziggy", .run = &.{ "/r/zig", "run" }, .check = &.{ "/r/zig", "ast-check" }, .wrap = .lines, .ext = "zig", .mains = &.{"pub fn main("}, .no_main = &.{ "/r/zig", "test" } },
};

/// A syntax check that refuses the first line holding `bad`, at the column of `bad`, and accepts any other text.
fn fakeSyntax(alloc: std.mem.Allocator, text: []const u8) std.mem.Allocator.Error!?run.Fault {
    var lines = std.mem.splitScalar(u8, text, '\n');
    var n: u32 = 0;
    while (lines.next()) |line| {
        n += 1;
        const k = std.mem.indexOf(u8, line, "bad") orelse continue;
        return .{ .line = n, .column = @intCast(k + 1), .message = try std.fmt.allocPrint(alloc, "`{s}` is bad", .{line}) };
    }
    return null;
}

/// A spawn as the spawner saw it, its paths relative to the work directory.
const Spawned = struct { argv: []const []const u8, dir: []const u8 };

const Spawner = struct {
    a: std.mem.Allocator,
    work: std.fs.Dir,
    work_path: []const u8,
    /// The result of each spawn in turn; past the end, `ran` with exit 0 and no output.
    script: []const sandbox.Result = &.{},
    /// Done to the work directory before the spawn of that number (from 0) gives its result.
    hook: ?struct { at: usize, f: *const fn (std.fs.Dir) anyerror!void } = null,
    /// Each spawn is a compile, as `compileError` does one, before the script gives its result.
    compile: bool = false,
    spawned: std.ArrayList(Spawned) = .empty,

    /// What a compiler says of the program at `path` (absolute), and of each module it imports (`from M import`, M.mojo in `dir`):
    /// the first line holding `undefined_name`, as `<path>:<line>:<column>: error: ...`, or null.
    fn compileError(s: *Spawner, path: []const u8, dir: []const u8) ?[]const u8 {
        const text = std.fs.cwd().readFileAlloc(s.a, path, 1 << 20) catch @panic("the program is not there");
        var lines = std.mem.splitScalar(u8, text, '\n');
        var n: usize = 0;
        while (lines.next()) |line| {
            n += 1;
            if (std.mem.indexOf(u8, line, "undefined_name")) |k| {
                return std.fmt.allocPrint(s.a, "{s}:{d}:{d}: error: use of unknown declaration 'undefined_name'\n", .{ path, n, k + 1 }) catch @panic("oom");
            }
            const tr = std.mem.trim(u8, line, " ");
            if (std.mem.startsWith(u8, tr, "from ")) {
                const m = tr[5 .. std.mem.indexOfAnyPos(u8, tr, 5, " .") orelse tr.len];
                if (std.mem.eql(u8, m, "std")) continue;
                const file = std.fmt.allocPrint(s.a, "{s}/{s}.mojo", .{ dir, m }) catch @panic("oom");
                if (s.compileError(file, dir)) |e| return e;
            }
        }
        return null;
    }

    fn rel(s: *Spawner, p: []const u8) []const u8 {
        if (std.mem.startsWith(u8, p, s.work_path)) return p[s.work_path.len + 1 ..];
        return p;
    }

    fn spawn(ctx: ?*anyopaque, alloc: std.mem.Allocator, spec: sandbox.Spec) std.mem.Allocator.Error!sandbox.Result {
        const s: *Spawner = @ptrCast(@alignCast(ctx.?));
        // With the allocator of the run, so that a failed allocation is a failed spawn there.
        const argv = try alloc.alloc([]const u8, spec.argv.len);
        for (spec.argv, argv) |x, *y| y.* = s.rel(x);
        std.debug.assert(spec.timeout_secs == 7);
        std.debug.assert(std.mem.eql(u8, s.rel(spec.path), "bin"));
        const n = s.spawned.items.len;
        try s.spawned.append(s.a, .{ .argv = argv, .dir = s.rel(spec.dir) });
        if (s.hook) |h| {
            if (h.at == n) h.f(s.work) catch @panic("the hook failed");
        }
        if (s.compile) {
            if (s.compileError(spec.argv[spec.argv.len - 1], spec.dir)) |e| return .{ .class = .ran, .exit = 1, .stderr = e };
        }
        if (n < s.script.len) return s.script[n];
        return .{ .class = .ran, .exit = 0 };
    }

    fn of(s: *Spawner) run.Spawner {
        return .{ .ctx = s, .spawn = spawn };
    }
};

const Ran = struct {
    arena: std.heap.ArenaAllocator,
    tmp: std.testing.TmpDir,
    spawner: Spawner,
    outcome: run.Outcome,

    fn deinit(r: *Ran) void {
        r.tmp.cleanup();
        r.arena.deinit();
    }

    fn report(r: *const Ran) results.Report {
        return r.outcome.report;
    }

    fn file(r: *Ran, path: []const u8) ![]const u8 {
        return r.tmp.dir.readFileAlloc(r.arena.allocator(), path, 1 << 20);
    }
};

const Options = struct {
    script: []const sandbox.Result = &.{},
    require: bool = false,
    hook: @FieldType(Spawner, "hook") = null,
    compile: bool = false,
    /// Made in the work directory before the run.
    before: []const []const u8 = &.{},
    links: []const run.Link = &.{},
};

/// Runs `page` (named `docs/p.md`) in a fresh work directory with the spawner of `o`. The caller deinits the result.
fn runPage(page: []const u8, o: Options) !*Ran {
    const r = try t.allocator.create(Ran);
    r.arena = std.heap.ArenaAllocator.init(t.allocator);
    r.tmp = t.tmpDir(.{});
    const a = r.arena.allocator();
    for (o.before) |d| try r.tmp.dir.makePath(d);
    const work_path = try r.tmp.dir.realpathAlloc(a, ".");
    r.spawner = .{ .a = a, .work = r.tmp.dir, .work_path = work_path, .script = o.script, .hook = o.hook, .compile = o.compile };
    r.outcome = try run.run(a, r.spawner.of(), .{
        .page = "docs/p.md",
        .text = page,
        .table = &table,
        .timeout_secs = 7,
        .require = o.require,
        .work = r.tmp.dir,
        .work_path = work_path,
        .links = o.links,
    });
    return r;
}

fn done(r: *Ran) void {
    r.deinit();
    t.allocator.destroy(r);
}

fn expectRow(want: results.Row, got: results.Row) !void {
    try t.expectEqual(want.line, got.line);
    try t.expectEqualStrings(want.lang, got.lang);
    try t.expectEqual(want.class, got.class);
    try t.expectEqual(want.exit, got.exit);
    try t.expectEqual(want.signal, got.signal);
    try t.expectEqual(want.no_run, got.no_run);
    for ([_][2]?[]const u8{ .{ want.file, got.file }, .{ want.reason, got.reason }, .{ want.diff, got.diff } }) |pair| {
        if (pair[0]) |w| try t.expectEqualStrings(w, pair[1].?) else try t.expect(pair[1] == null);
    }
}

fn expectSpawned(r: *const Ran, want: []const Spawned) !void {
    try t.expectEqual(want.len, r.spawner.spawned.items.len);
    for (want, r.spawner.spawned.items) |w, g| {
        try t.expectEqualStrings(w.dir, g.dir);
        try t.expectEqual(w.argv.len, g.argv.len);
        for (w.argv, g.argv) |x, y| try t.expectEqualStrings(x, y);
    }
}

test "each block runs in a directory of its own: the runner with the path of its text, which is written outside every block directory" {
    const r = try runPage("# P\n\n```fixture\nout a\n```\n\n```shell\necho b\n```\n", .{});
    defer done(r);
    try expectSpawned(r, &.{
        .{ .argv = &.{ "/r/fixture", "text/3.fixture" }, .dir = "dirs/b3" },
        .{ .argv = &.{ "/r/shell", "text/7.shell" }, .dir = "dirs/b7" },
    });
    try t.expectEqualStrings("out a\n", try r.file("text/3.fixture"));
    try t.expectEqualStrings("echo b\n", try r.file("text/7.shell"));
    try expectRow(.{ .line = 3, .lang = "fixture", .class = .ran, .exit = 0 }, r.report().rows[0]);
    try expectRow(.{ .line = 7, .lang = "shell", .class = .ran, .exit = 0 }, r.report().rows[1]);
    try t.expectEqual(@as(usize, 0), r.report().refusals.len);
    var bin = try r.tmp.dir.openDir("bin", .{ .iterate = true });
    defer bin.close();
    var it = bin.iterate();
    try t.expect(try it.next() == null);
}

test "group_blocks_share_one_directory_in_order" {
    const r = try runPage("# P\n\n```fixture group=a\nwrite x 1\n```\n\n```fixture\nout\n```\n\n```fixture group=a\ncat x\n```\n", .{});
    defer done(r);
    try expectSpawned(r, &.{
        .{ .argv = &.{ "/r/fixture", "text/3.fixture" }, .dir = "dirs/g-a" },
        .{ .argv = &.{ "/r/fixture", "text/7.fixture" }, .dir = "dirs/b7" },
        .{ .argv = &.{ "/r/fixture", "text/11.fixture" }, .dir = "dirs/g-a" },
    });
}

test "file_block_written_not_run: the text goes to its path and only the language's check runs on it" {
    const r = try runPage("# P\n\n```fixture group=g file=conf/x.txt\nwrite ran yes\n```\n\n```shell group=g file=s.sh\necho x\n```\n\n" ++
        "```fixture group=g\ncat conf/x.txt\n```\n", .{});
    defer done(r);
    try t.expectEqualStrings("write ran yes\n", try r.file("dirs/g-g/conf/x.txt"));
    try t.expectEqualStrings("echo x\n", try r.file("dirs/g-g/s.sh"));
    try expectSpawned(r, &.{
        .{ .argv = &.{ "/r/fixture", "--check", "dirs/g-g/conf/x.txt" }, .dir = "dirs/g-g" },
        .{ .argv = &.{ "/r/fixture", "text/11.fixture" }, .dir = "dirs/g-g" },
    });
    try expectRow(.{ .line = 3, .lang = "fixture", .class = .ran, .exit = 0, .file = "conf/x.txt" }, r.report().rows[0]);
    try expectRow(.{ .line = 7, .lang = "shell", .class = .written, .file = "s.sh" }, r.report().rows[1]);
    try t.expectError(error.FileNotFound, r.tmp.dir.access("text/3.fixture", .{}));
}

test "a file block whose check fails fails, with the check's status and stderr" {
    const r = try runPage("# P\n\n```fixture file=x\nbogus\n```\n", .{ .script = &.{.{ .class = .ran, .exit = 1, .stderr = "line 1: unknown" }} });
    defer done(r);
    try expectRow(.{ .line = 3, .lang = "fixture", .class = .ran, .exit = 1, .file = "x", .diff = "exit 1, expected 0\nstderr:\nline 1: unknown\n" }, r.report().rows[0]);
}

test "exit_n_expected_nonzero_passes, and any other status fails" {
    const r = try runPage("# P\n\n```fixture exit=3\nexit 3\n```\n\n```fixture exit=3\nexit 0\n```\n\n```fixture\nexit 3\n```\n", .{ .script = &.{
        .{ .class = .ran, .exit = 3 },
        .{ .class = .ran, .exit = 0 },
        .{ .class = .ran, .exit = 3, .stderr = "why\n" },
    } });
    defer done(r);
    try expectRow(.{ .line = 3, .lang = "fixture", .class = .ran, .exit = 3 }, r.report().rows[0]);
    try expectRow(.{ .line = 7, .lang = "fixture", .class = .ran, .exit = 0, .diff = "exit 0, expected 3\n" }, r.report().rows[1]);
    try expectRow(.{ .line = 11, .lang = "fixture", .class = .ran, .exit = 3, .diff = "exit 3, expected 0\nstderr:\nwhy\n" }, r.report().rows[2]);
}

test "no_run runs the check on the text and expects exit 0, whatever exit=N says" {
    const r = try runPage("# P\n\n```fixture no_run\nout\n```\n\n```fixture no_run exit=2\nout\n```\n", .{ .script = &.{
        .{ .class = .ran, .exit = 0 },
        .{ .class = .ran, .exit = 2 },
    } });
    defer done(r);
    try expectSpawned(r, &.{
        .{ .argv = &.{ "/r/fixture", "--check", "text/3.fixture" }, .dir = "dirs/b3" },
        .{ .argv = &.{ "/r/fixture", "--check", "text/7.fixture" }, .dir = "dirs/b7" },
    });
    try expectRow(.{ .line = 3, .lang = "fixture", .class = .ran, .exit = 0, .no_run = true }, r.report().rows[0]);
    try expectRow(.{ .line = 7, .lang = "fixture", .class = .ran, .exit = 2, .no_run = true, .diff = "exit 2, expected 0\n" }, r.report().rows[1]);
}

test "ignore records its reason and a language that is only shown is shown; neither runs" {
    const r = try runPage("# P\n\n```fixture ignore (needs a cloud account)\nout\n```\n\n```text\nhello\n```\n\n```text ignore (only a picture of it)\nx\n```\n", .{});
    defer done(r);
    try expectSpawned(r, &.{});
    try expectRow(.{ .line = 3, .lang = "fixture", .class = .ignored, .reason = "needs a cloud account" }, r.report().rows[0]);
    try expectRow(.{ .line = 7, .lang = "text", .class = .shown }, r.report().rows[1]);
    try expectRow(.{ .line = 11, .lang = "text", .class = .ignored, .reason = "only a picture of it" }, r.report().rows[2]);
}

test "require_blocks_with_only_text_fences_fails, as does one whose blocks are only checked, ignored or written; a block that ran is enough" {
    const pages = [_][]const u8{
        "# P\n\n```text\nhello\n```\n",
        "# P\n\n```fixture no_run\nout\n```\n\n```fixture ignore (not on this machine)\nout\n```\n\n```shell file=a.sh\nx\n```\n",
    };
    for (pages) |text| {
        const r = try runPage(text, .{ .require = true });
        defer done(r);
        try t.expectEqual(@as(usize, 1), r.report().refusals.len);
        const f = r.report().refusals[0];
        try t.expectEqualStrings("docs/p.md", f.file);
        try t.expectEqual(@as(u32, 1), f.line);
        try t.expectEqualStrings("blocks-none", f.code);
    }
    const ran = try runPage("# P\n\n```text\nhello\n```\n\n```fixture\nexit 1\n```\n", .{ .require = true, .script = &.{.{ .class = .ran, .exit = 1 }} });
    defer done(ran);
    try t.expectEqual(@as(usize, 0), ran.report().refusals.len);
    const free = try runPage("# P\n\n```text\nhello\n```\n", .{});
    defer done(free);
    try t.expectEqual(@as(usize, 0), free.report().refusals.len);
}

test "stdout and stderr are each compared with their output fence; a stream without a fence is not compared" {
    const page = "# P\n\n```fixture\nout\n```\n\n```output\nhello\n```\n\n```fixture\nerr\n```\n\n```output stderr\nwarn\n```\n\n" ++
        "```fixture\nout\n```\n\n```output\nhello\n```\n\n```output stderr\n```\n\n```fixture exit=1\nout\n```\n\n```output stderr\nbad\n```\n";
    const r = try runPage(page, .{ .script = &.{
        .{ .class = .ran, .exit = 0, .stdout = "hello\n", .stderr = "ignored, no fence\n" },
        .{ .class = .ran, .exit = 0, .stdout = "not compared\n", .stderr = "warm\n" },
        .{ .class = .ran, .exit = 0, .stdout = "hello", .stderr = "x\n" },
        .{ .class = .ran, .exit = 2, .stderr = "bad\n" },
    } });
    defer done(r);
    try expectRow(.{ .line = 3, .lang = "fixture", .class = .ran, .exit = 0 }, r.report().rows[0]);
    try expectRow(.{ .line = 11, .lang = "fixture", .class = .ran, .exit = 0, .diff = "output stderr differs\ndocs/p.md:16: the first line that differs\n" ++
        "-warn\n+warm\nthe whole output, 5 bytes:\nwarm\n" }, r.report().rows[1]);
    try expectRow(.{ .line = 19, .lang = "fixture", .class = .ran, .exit = 0, .diff = "output differs\ndocs/p.md:24: the first line that differs\n" ++
        "-hello\n+hello (no newline at the end)\nthe whole output, 5 bytes:\nhello\n" ++
        "output stderr differs\ndocs/p.md:28: the first line that differs\n- (the fence ends here)\n+x\nthe whole output, 2 bytes:\nx\n" }, r.report().rows[2]);
    // A failed status with an stderr fence: the fence shows stderr, so it is not printed again.
    try expectRow(.{ .line = 30, .lang = "fixture", .class = .ran, .exit = 2, .diff = "exit 2, expected 1\n" }, r.report().rows[3]);
}

test "class_for_each_of_six_results: each class but ran is a failure that says what happened" {
    const page = "# P\n\n```fixture\nhang\n```\n\n```fixture\nflood\n```\n\n```fixture\nsignal 15\n```\n\n```fixture\nsignal 9\n```\n\n" ++
        "```fixture\nout\n```\n\n```fixture\nout\n```\n";
    const r = try runPage(page, .{ .script = &.{
        .{ .class = .hang, .stdout = "partial\n" },
        .{ .class = .@"output-too-big" },
        .{ .class = .signal, .signal = 15 },
        .{ .class = .oom },
        .{ .class = .refused, .refused = "exec: ENOENT" },
        .{ .class = .ran, .exit = 0 },
    } });
    defer done(r);
    const rows = r.report().rows;
    try expectRow(.{ .line = 3, .lang = "fixture", .class = .hang, .diff = "hang: ran past timeout_secs 7 and was killed; a hang has no exit status" }, rows[0]);
    try expectRow(.{ .line = 7, .lang = "fixture", .class = .@"output-too-big", .diff = "output-too-big: printed more than 1048576 bytes, stdout and stderr together, and was killed" }, rows[1]);
    try expectRow(.{ .line = 11, .lang = "fixture", .class = .signal, .signal = 15, .diff = "signal: killed by signal 15" }, rows[2]);
    try expectRow(.{ .line = 15, .lang = "fixture", .class = .oom, .diff = "oom: killed by a SIGKILL docblocks did not send, as the kernel's out-of-memory killer sends one" }, rows[3]);
    try expectRow(.{ .line = 19, .lang = "fixture", .class = .refused, .reason = "exec: ENOENT", .diff = "refused: the runner of `fixture` did not start: exec: ENOENT" }, rows[4]);
    try expectRow(.{ .line = 23, .lang = "fixture", .class = .ran, .exit = 0 }, rows[5]);
    try t.expectEqual(@as(u8, 1), results.exitCode(r.report()));
}

test "a page with a refused fence runs nothing and makes nothing: its report is the refusals" {
    const r = try runPage("# P\n\n```fixture exit=300\nout\n```\n\n```fixture\nout\n```\n", .{});
    defer done(r);
    try expectSpawned(r, &.{});
    try t.expectEqual(@as(usize, 0), r.report().rows.len);
    try t.expectEqualStrings("fence-exit-bad", r.report().refusals[0].code);
    try t.expectError(error.FileNotFound, r.tmp.dir.access("dirs", .{}));
}

test "a work directory that is not empty stops the run" {
    const r = try runPage("# P\n\n```fixture\nout\n```\n", .{ .before = &.{"text"} });
    defer done(r);
    try t.expectEqualStrings("cannot make text in the work directory: PathAlreadyExists", r.outcome.unwritable);
}

test "each link of the input is made before a block runs: bin/NAME for a tool, lang/NAME for an interpreter" {
    const r = try runPage("# P\n\n```fixture\nout\n```\n", .{ .links = &.{
        .{ .path = "bin/keycheck", .target = "/tools/keycheck" },
        .{ .path = "lang/python3", .target = "/tools/python3.12" },
    } });
    defer done(r);
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    try t.expectEqualStrings("/tools/keycheck", try r.tmp.dir.readLink("bin/keycheck", &buf));
    try t.expectEqualStrings("/tools/python3.12", try r.tmp.dir.readLink("lang/python3", &buf));
    try expectRow(.{ .line = 3, .lang = "fixture", .class = .ran, .exit = 0 }, r.report().rows[0]);
}

const twice_linked = [_]run.Link{ .{ .path = "bin/x", .target = "/a" }, .{ .path = "bin/x", .target = "/b" } };

test "a link that cannot be made stops the run before any block runs, as does a lang directory already there" {
    const r = try runPage("# P\n\n```fixture\nout\n```\n", .{ .links = &twice_linked });
    defer done(r);
    try t.expectEqualStrings("cannot link bin/x to /b in the work directory: PathAlreadyExists", r.outcome.unwritable);
    try t.expectEqual(@as(usize, 0), r.spawner.spawned.items.len);
    const lang = try runPage("# P\n\n```fixture\nout\n```\n", .{ .before = &.{"lang"} });
    defer done(lang);
    try t.expectEqualStrings("cannot make lang in the work directory: PathAlreadyExists", lang.outcome.unwritable);
}

fn fileAtB7(work: std.fs.Dir) anyerror!void {
    try work.writeFile(.{ .sub_path = "dirs/b7", .data = "" });
}

fn dirAtText7(work: std.fs.Dir) anyerror!void {
    try work.makePath("text/7.fixture");
}

test "a block directory or file that cannot be made is that block's row refused, and the next block runs" {
    const r = try runPage("# P\n\n```fixture\nout\n```\n\n```fixture\nout\n```\n\n```fixture\nout\n```\n", .{ .hook = .{ .at = 0, .f = fileAtB7 } });
    defer done(r);
    try t.expectEqual(results.Class.refused, r.report().rows[1].class);
    try expectPrefix("cannot make its directory: ", r.report().rows[1].reason.?);
    try expectPrefix("refused: cannot make its directory: ", r.report().rows[1].diff.?);
    try expectRow(.{ .line = 11, .lang = "fixture", .class = .ran, .exit = 0 }, r.report().rows[2]);

    const text = try runPage("# P\n\n```fixture\nout\n```\n\n```fixture\nout\n```\n", .{ .hook = .{ .at = 0, .f = dirAtText7 } });
    defer done(text);
    try expectPrefix("cannot write its text: ", text.report().rows[1].reason.?);

    const files = try runPage("# P\n\n```shell group=g file=a\nx\n```\n\n```shell group=g file=a/b\ny\n```\n\n```shell group=g file=c/d\nz\n```\n\n" ++
        "```shell group=g file=c\nw\n```\n", .{});
    defer done(files);
    try expectPrefix("cannot make the directory of its file: ", files.report().rows[1].reason.?);
    try t.expectEqual(results.Class.written, files.report().rows[2].class);
    try expectPrefix("cannot write its file: ", files.report().rows[3].reason.?);
}

fn expectPrefix(prefix: []const u8, got: []const u8) !void {
    if (!std.mem.startsWith(u8, got, prefix)) {
        std.debug.print("expected `{s}` to start with `{s}`\n", .{ got, prefix });
        return error.TestExpectedPrefix;
    }
}

test "a language the table does not have is only shown" {
    const r = run.findRunner(&table, "cobol");
    try t.expectEqualStrings("cobol", r.lang);
    try t.expect(r.run == null and r.check == null);
    try t.expect(run.findRunner(&table, "shell").run != null);
}

test "a language with a check and no runner is only shown, so a no_run block of it is refused, never shown unchecked" {
    const odd = [_]run.Runner{.{ .lang = "odd", .check = &.{"/c"} }};
    const l = try run.langs(t.allocator, &odd);
    defer t.allocator.free(l);
    try t.expect(!l[0].runs and !l[0].no_run);
}

const Case = struct {
    page: []const u8,
    script: []const sandbox.Result = &.{},
    hook: @FieldType(Spawner, "hook") = null,
    require: bool = false,
    links: []const run.Link = &.{},
};

test "every allocation failing is OutOfMemory, for every kind of row" {
    const cases = [_]Case{
        .{
            .page = "# P\n\n```fixture group=a file=f\nout\n```\n\n```fixture group=a\nout\n```\n\n```output\nx\n```\n\n```fixture no_run\nout\n```\n\n" ++
                "```text\nt\n```\n\n```fixture ignore (not here)\nout\n```\n",
            .script = &.{ .{ .class = .ran, .exit = 0 }, .{ .class = .ran, .exit = 1, .stdout = "y\n", .stderr = "e" } },
            .require = true,
        },
        .{
            .page = "# P\n\n```fixture\nhang\n```\n\n```fixture\nflood\n```\n\n```fixture\nsignal 15\n```\n\n```fixture\nsignal 9\n```\n\n" ++
                "```fixture\nout\n```\n\n```fixture\nout\n```\n\n```output stderr\nx\n```\n",
            .script = &.{
                .{ .class = .hang },
                .{ .class = .@"output-too-big" },
                .{ .class = .signal, .signal = 15 },
                .{ .class = .oom },
                .{ .class = .refused, .refused = "exec: ENOENT" },
                .{ .class = .ran, .exit = 0, .stderr = "y\n" },
            },
        },
        .{ .page = "# P\n\n```fixture\nout\n```\n\n```fixture\nout\n```\n\n```fixture\nout\n```\n", .hook = .{ .at = 0, .f = fileAtB7 } },
        .{ .page = "# P\n\n```fixture\nout\n```\n\n```fixture\nout\n```\n", .hook = .{ .at = 0, .f = dirAtText7 } },
        .{ .page = "# P\n\n```shell group=g file=a\nx\n```\n\n```shell group=g file=a/b\ny\n```\n\n```shell group=g file=c/d\nz\n```\n\n" ++
            "```shell group=g file=c\nw\n```\n" },
        .{ .page = "# P\n\n```text\nt\n```\n", .require = true },
        // A file= block whose check fails, so its row allocates its diff.
        .{ .page = "# P\n\n```fixture file=f\nout\n```\n", .script = &.{.{ .class = .ran, .exit = 1, .stderr = "e" }} },
        // A link that cannot be made, so the outcome allocates why.
        .{ .page = "# P\n\n```fixture\nout\n```\n", .links = &twice_linked },
        // Mojo: a module with a hidden line written to a group's file, a block of the group that fails, a no_run block.
        .{
            .page = "# P\n\n<!-- mojo-hidden x -->\n```mojo module group=g file=m.mojo\ndef f():\n```\n\n```mojo group=g\nf()\n```\n\n```mojo no_run\ny\n```\n",
            .script = &.{ .{ .class = .ran, .exit = 1, .stdout = "o\n", .stderr = "e\n" }, .{ .class = .ran, .exit = 0 } },
        },
        // Built and run, wrapped; a build that fails with stdout; one that passes; a file= block of a wrapped language; no_run.
        .{
            .page = "# P\n\n```rusty\nlet x = 1;\n```\n\n```rusty\nfn main() {}\n```\n\n```rusty file=h.rs\npub fn f() {}\n```\n\n```rusty no_run\nx\n```\n",
            .script = &.{ .{ .class = .ran, .exit = 0 }, .{ .class = .ran, .exit = 0 }, .{ .class = .ran, .exit = 1, .stdout = "o", .stderr = "e" }, .{ .class = .ran, .exit = 0 } },
        },
        // Checked then run; run as tests for want of a main, and run for its main.
        .{ .page = "# P\n\n```tsy\nlet x = 1;\n```\n\n```ziggy\ntest {}\n```\n\n```ziggy\npub fn main() void {}\n```\n" },
    };
    for (cases) |c| {
        var n: usize = 0;
        while (true) : (n += 1) {
            var arena = std.heap.ArenaAllocator.init(t.allocator);
            defer arena.deinit();
            var tmp = t.tmpDir(.{});
            defer tmp.cleanup();
            const a = arena.allocator();
            const work_path = try tmp.dir.realpathAlloc(a, ".");
            var spawner: Spawner = .{ .a = a, .work = tmp.dir, .work_path = work_path, .script = c.script, .hook = c.hook };
            var failing = t.FailingAllocator.init(a, .{ .fail_index = n });
            const in: run.Input = .{ .page = "p.md", .text = c.page, .table = &table, .timeout_secs = 7, .require = c.require, .work = tmp.dir, .work_path = work_path, .links = c.links };
            if (run.run(failing.allocator(), spawner.of(), in)) |_| break else |e| try t.expectEqual(error.OutOfMemory, e);
        }
    }
}

// ---- Mojo ------------------------------------------------------------------------------------------------------------------------------

/// The header of the program of the block at `line` of docs/p.md.
fn header(comptime line: []const u8) []const u8 {
    return "# Generated by docblocks from docs/p.md, the block at line " ++ line ++ ". Do not edit: line n is page line n.\n";
}

test "mojoRunner: the compiler runs a block, and builds it to a file in its directory to check it" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const r = try run.mojoRunner(arena.allocator(), "/p/mojo");
    try t.expectEqualStrings("mojo", r.lang);
    const want_run = [_][]const u8{ "/p/mojo", "run", "-I", "." };
    const want_check = [_][]const u8{ "/p/mojo", "build", "-I", ".", "-o", "docblocks-check.out" };
    try t.expectEqual(want_run.len, r.run.?.len);
    for (want_run, r.run.?) |w, g| try t.expectEqualStrings(w, g);
    try t.expectEqual(want_check.len, r.check.?.len);
    for (want_check, r.check.?) |w, g| try t.expectEqualStrings(w, g);
    try t.expect(r.wrap == .mojo);
    try t.expectEqualStrings("mojo", r.ext.?);
    var failing = t.FailingAllocator.init(arena.allocator(), .{ .fail_index = 1 });
    try t.expectError(error.OutOfMemory, run.mojoRunner(failing.allocator(), "/p/mojo"));
}

test "mojo_wrapper_wraps_in_main: the compiler runs the block's program, text/b<line>.mojo, each line on its page line in main" {
    const r = try runPage("# P\n\n```mojo\nvar x = 1\nprint(x)\n```\n", .{});
    defer done(r);
    try expectSpawned(r, &.{.{ .argv = &.{ "/r/mojo", "run", "-I", ".", "text/b3.mojo" }, .dir = "dirs/b3" }});
    try t.expectEqualStrings(comptime header("3") ++ "\ndef main() raises:\n    var x = 1\n    print(x)\n", try r.file("text/b3.mojo"));
    try expectRow(.{ .line = 3, .lang = "mojo", .class = .ran, .exit = 0 }, r.report().rows[0]);
}

test "mojo_module_is_whole_program: the block's lines as they are, on their page lines, with no main around them" {
    const r = try runPage("# P\n\n```mojo module\ndef main():\n    print(1)\n```\n", .{});
    defer done(r);
    try t.expectEqualStrings(comptime header("3") ++ "\n\ndef main():\n    print(1)\n", try r.file("text/b3.mojo"));
    try expectRow(.{ .line = 3, .lang = "mojo", .class = .ran, .exit = 0 }, r.report().rows[0]);
}

test "hidden_lines_run_but_are_not_in_raw_twin_text_changes: the program holds them on their lines; the page and what it shows do not change" {
    const text = "# P\n\n<!-- mojo-hidden\nfrom std.testing import assert_equal\n-->\n```mojo\nvar x = 1\n```\n<!-- mojo-hidden assert_equal(x, 1) -->\n";
    var copy: [text.len]u8 = undefined;
    @memcpy(&copy, text);
    const r = try runPage(&copy, .{});
    defer done(r);
    try t.expectEqualStrings(comptime header("6") ++ "\ndef main() raises:\n    from std.testing import assert_equal\n\n\n    var x = 1\n\n    assert_equal(x, 1)\n", try r.file("text/b6.mojo"));
    // The page is the bytes it was, its comments in it: the raw page shows them, and GitHub hides them.
    try t.expectEqualStrings(text, &copy);
    // The block the page shows is its own line alone.
    const read = try reader.read(r.arena.allocator(), "docs/p.md", text, &.{.{ .name = "mojo", .runs = true, .no_run = true }});
    try t.expectEqualStrings("var x = 1\n", try reader.text(r.arena.allocator(), read.blocks[0].body));
}

test "error_on_line_41_reports_page_line_41: the compiler's error on line 41 of the program is page line 41" {
    const page_text = "# P\n\n" ++ "prose\n" ** 32 ++ "\n<!-- mojo-hidden\nfrom std.testing import assert_equal\n-->\n```mojo\nvar x = 1\n" ++
        "assert_equal(undefined_name, x)\n```\n";
    const r = try runPage(page_text, .{ .compile = true });
    defer done(r);
    try expectRow(.{ .line = 39, .lang = "mojo", .class = .ran, .exit = 1, .diff = "exit 1, expected 0\nstderr:\n" ++
        "docs/p.md:41:18: error: use of unknown declaration 'undefined_name'\n" }, r.report().rows[0]);
}

test "mojo_no_run_compile_only: no_run builds the program and runs nothing; a compile error names its page line" {
    const r = try runPage("# P\n\n```mojo no_run\nraise Error(\"never\")\n```\n", .{ .require = true });
    defer done(r);
    try expectSpawned(r, &.{.{ .argv = &.{ "/r/mojo", "build", "-I", ".", "-o", "docblocks-check.out", "text/b3.mojo" }, .dir = "dirs/b3" }});
    try expectRow(.{ .line = 3, .lang = "mojo", .class = .ran, .exit = 0, .no_run = true }, r.report().rows[0]);
    // Nothing ran, so the page of a run section is blocks-none.
    try t.expectEqualStrings("blocks-none", r.report().refusals[0].code);
    const bad = try runPage("# P\n\n```mojo no_run\nundefined_name\n```\n", .{ .compile = true });
    defer done(bad);
    try expectRow(.{ .line = 3, .lang = "mojo", .class = .ran, .exit = 1, .no_run = true, .diff = "exit 1, expected 0\nstderr:\n" ++
        "docs/p.md:4:5: error: use of unknown declaration 'undefined_name'\n" }, bad.report().rows[0]);
}

test "two_blocks_one_group_share_a_file: a module written to a file of the group, imported by the next block, its errors at page lines" {
    const head = "# P\n\n```mojo module group=g file=greet.mojo\ndef hello():\n";
    const tail = "```\n\n```mojo group=g\nfrom greet import hello\nhello()\n```\n";
    const r = try runPage(head ++ "    print(\"hi\")\n" ++ tail, .{ .compile = true });
    defer done(r);
    // The file is the module's program, not checked on its own; the block that imports it runs in the group's directory.
    try t.expectEqualStrings(comptime header("3") ++ "\n\ndef hello():\n    print(\"hi\")\n", try r.file("dirs/g-g/greet.mojo"));
    try expectSpawned(r, &.{.{ .argv = &.{ "/r/mojo", "run", "-I", ".", "text/b8.mojo" }, .dir = "dirs/g-g" }});
    try t.expectEqualStrings(comptime header("8") ++ "\n" ** 6 ++ "def main() raises:\n    from greet import hello\n    hello()\n", try r.file("text/b8.mojo"));
    try expectRow(.{ .line = 3, .lang = "mojo", .class = .written, .file = "greet.mojo" }, r.report().rows[0]);
    try expectRow(.{ .line = 8, .lang = "mojo", .class = .ran, .exit = 0 }, r.report().rows[1]);
    // An error in the file names the page line of the module's block.
    const bad = try runPage(head ++ "    print(undefined_name)\n" ++ tail, .{ .compile = true });
    defer done(bad);
    try expectRow(.{ .line = 8, .lang = "mojo", .class = .ran, .exit = 1, .diff = "exit 1, expected 0\nstderr:\n" ++
        "docs/p.md:5:11: error: use of unknown declaration 'undefined_name'\n" }, bad.report().rows[1]);
}

// ---- Rust, Zig and TypeScript ------------------------------------------------------------------------------------------------------

/// The header of the file of the block at `line` of docs/p.md (program.zig).
fn slashHeader(comptime line: []const u8) []const u8 {
    return "// Generated by docblocks from docs/p.md, the block at line " ++ line ++ ". Do not edit: line n is page line n.\n";
}

test "build then built: the build runs on the text, then the program it wrote in the block's directory runs with no argument" {
    const r = try runPage("# P\n\n```rusty\nlet x = 1;\n```\n\n```output\nhi\n```\n", .{ .script = &.{
        .{ .class = .ran, .exit = 0, .stderr = "warning: unused\n" },
        .{ .class = .ran, .exit = 0, .stdout = "hi\n" },
    } });
    defer done(r);
    try expectSpawned(r, &.{
        .{ .argv = &.{ "/r/rustc", "-o", "out", "text/b3.rs" }, .dir = "dirs/b3" },
        .{ .argv = &.{"dirs/b3/out"}, .dir = "dirs/b3" },
    });
    // A block that declares no main is wrapped in one: `fn main() {` on the fence's line, `}` after its last line.
    try t.expectEqualStrings(comptime slashHeader("3") ++ "\nfn main() {\nlet x = 1;\n}\n", try r.file("text/b3.rs"));
    // What the build printed is not the block's output: the output fence is held to the program's.
    try expectRow(.{ .line = 3, .lang = "rusty", .class = .ran, .exit = 0 }, r.report().rows[0]);
}

test "a build that fails is the block's row, its diff after `build: ` with what it printed, and the program does not run" {
    const r = try runPage("# P\n\n```rusty\nlet x = ;\n```\n\n```rusty\nloop {}\n```\n\n```tsy\nlet x: number = \"a\";\n```\n", .{ .require = true, .script = &.{
        .{ .class = .ran, .exit = 1, .stderr = "error: expected expression\n" },
        .{ .class = .hang },
        .{ .class = .ran, .exit = 2, .stdout = "b11.ts(12,5): error TS2322" },
    } });
    defer done(r);
    try expectSpawned(r, &.{
        .{ .argv = &.{ "/r/rustc", "-o", "out", "text/b3.rs" }, .dir = "dirs/b3" },
        .{ .argv = &.{ "/r/rustc", "-o", "out", "text/b7.rs" }, .dir = "dirs/b7" },
        .{ .argv = &.{ "/r/tsc", "text/b11.ts" }, .dir = "dirs/b11" },
    });
    try expectRow(.{ .line = 3, .lang = "rusty", .class = .ran, .exit = 1, .diff = "build: exit 1, expected 0\nstderr:\nerror: expected expression\n" }, r.report().rows[0]);
    try expectRow(.{ .line = 7, .lang = "rusty", .class = .hang, .diff = "build: hang: ran past timeout_secs 7 and was killed; a hang has no exit status" }, r.report().rows[1]);
    // A check's stdout is in its diff: tsc says what it refused there.
    try expectRow(.{ .line = 11, .lang = "tsy", .class = .ran, .exit = 2, .diff = "build: exit 2, expected 0\nstdout:\nb11.ts(12,5): error TS2322\n" }, r.report().rows[2]);
    // The blocks were to run: the page is not blocks-none.
    try t.expectEqual(@as(usize, 0), r.report().refusals.len);
}

test "what a Rust, Zig or TypeScript block's compiler prints names its file relative to the work directory, not where that is" {
    // The compile of the fake spawner says `<absolute path>:<line>:<column>: error: ...` of the file it is given.
    const r = try runPage("# P\n\n```rusty\nlet x = undefined_name;\n```\n\n```tsy file=t.ts\nundefined_name;\n```\n", .{ .compile = true });
    defer done(r);
    try expectRow(.{
        .line = 3,
        .lang = "rusty",
        .class = .ran,
        .exit = 1,
        .diff = "build: exit 1, expected 0\nstderr:\ntext/b3.rs:4:9: error: use of unknown declaration 'undefined_name'\n",
    }, r.report().rows[0]);
    try expectRow(.{
        .line = 7,
        .lang = "tsy",
        .class = .ran,
        .exit = 1,
        .file = "t.ts",
        .diff = "exit 1, expected 0\nstderr:\ndirs/b7/t.ts:1:1: error: use of unknown declaration 'undefined_name'\n",
    }, r.report().rows[1]);
}

test "a Rust block that declares its main, or says module, is not wrapped; no_run checks the wrapped text; a file= block is its text" {
    const r = try runPage("# P\n\n```rusty\nfn main() {}\n```\n\n```rusty module\nlet x = 1;\n```\n\n```rusty no_run\nlet y = 2;\n```\n\n" ++
        "```rusty file=h.rs\npub fn f() {}\n```\n", .{});
    defer done(r);
    try t.expectEqualStrings(comptime slashHeader("3") ++ "\n\nfn main() {}\n", try r.file("text/b3.rs"));
    try t.expectEqualStrings(comptime slashHeader("7") ++ "\n" ** 6 ++ "let x = 1;\n", try r.file("text/b7.rs"));
    try t.expectEqualStrings(comptime slashHeader("11") ++ "\n" ** 9 ++ "fn main() {\nlet y = 2;\n}\n", try r.file("text/b11.rs"));
    try t.expectEqualStrings("pub fn f() {}\n", try r.file("dirs/b15/h.rs"));
    try expectSpawned(r, &.{
        .{ .argv = &.{ "/r/rustc", "-o", "out", "text/b3.rs" }, .dir = "dirs/b3" },
        .{ .argv = &.{"dirs/b3/out"}, .dir = "dirs/b3" },
        .{ .argv = &.{ "/r/rustc", "-o", "out", "text/b7.rs" }, .dir = "dirs/b7" },
        .{ .argv = &.{"dirs/b7/out"}, .dir = "dirs/b7" },
        .{ .argv = &.{ "/r/rustc", "--lib", "text/b11.rs" }, .dir = "dirs/b11" },
        .{ .argv = &.{ "/r/rustc", "--lib", "dirs/b15/h.rs" }, .dir = "dirs/b15" },
    });
    try expectRow(.{ .line = 11, .lang = "rusty", .class = .ran, .exit = 0, .no_run = true }, r.report().rows[2]);
    try expectRow(.{ .line = 15, .lang = "rusty", .class = .ran, .exit = 0, .file = "h.rs" }, r.report().rows[3]);
}

test "a block that declares no main runs with no_main, one that does with run; no_run is the check; none is wrapped" {
    const r = try runPage("# P\n\n```ziggy\ntest \"t\" {}\n```\n\n```ziggy\npub fn main() void {}\n```\n\n```ziggy no_run\nconst x = 1;\n```\n", .{});
    defer done(r);
    try expectSpawned(r, &.{
        .{ .argv = &.{ "/r/zig", "test", "text/b3.zig" }, .dir = "dirs/b3" },
        .{ .argv = &.{ "/r/zig", "run", "text/b7.zig" }, .dir = "dirs/b7" },
        .{ .argv = &.{ "/r/zig", "ast-check", "text/b11.zig" }, .dir = "dirs/b11" },
    });
    try t.expectEqualStrings(comptime slashHeader("3") ++ "\n\ntest \"t\" {}\n", try r.file("text/b3.zig"));
    try t.expectEqualStrings(comptime slashHeader("7") ++ "\n" ** 6 ++ "pub fn main() void {}\n", try r.file("text/b7.zig"));
}

test "build then run: a checked block runs with the path of its text, after the check passed" {
    const r = try runPage("# P\n\n```tsy\nconsole.log(1);\n```\n\n```output\n1\n```\n", .{ .script = &.{
        .{ .class = .ran, .exit = 0 },
        .{ .class = .ran, .exit = 0, .stdout = "1\n" },
    } });
    defer done(r);
    try expectSpawned(r, &.{
        .{ .argv = &.{ "/r/tsc", "text/b3.ts" }, .dir = "dirs/b3" },
        .{ .argv = &.{ "/r/node", "text/b3.ts" }, .dir = "dirs/b3" },
    });
    try t.expectEqualStrings(comptime slashHeader("3") ++ "\n\nconsole.log(1);\n", try r.file("text/b3.ts"));
    try expectRow(.{ .line = 3, .lang = "tsy", .class = .ran, .exit = 0 }, r.report().rows[0]);
}

// ---- Runners docs.toml binds, languages it skips, and checks docblocks does itself ------------------------------------------------------

test "runner_gets_file_and_dir_args: a bound runner runs as RUNNER FILE DIR, the paths of the block's text and of its directory" {
    const r = try runPage("# P\n\n```sql\nselect 1;\n```\n\n```sql group=g\nselect 2;\n```\n\n```sql group=g\nselect 3;\n```\n", .{});
    defer done(r);
    try expectSpawned(r, &.{
        .{ .argv = &.{ "/r/sql", "text/3.sql", "dirs/b3" }, .dir = "dirs/b3" },
        .{ .argv = &.{ "/r/sql", "text/7.sql", "dirs/g-g" }, .dir = "dirs/g-g" },
        .{ .argv = &.{ "/r/sql", "text/11.sql", "dirs/g-g" }, .dir = "dirs/g-g" },
    });
    try t.expectEqualStrings("select 1;\n", try r.file("text/3.sql"));
}

test "bound_runner_pass and bound_runner_fail: exit 0 and the output fences passes; any other status fails with the runner's stderr" {
    const page = "# P\n\n```sql\nselect 1;\n```\n\n```output\n1\n```\n\n```sql\nselect x;\n```\n\n```sql exit=1\nselect x;\n```\n";
    const r = try runPage(page, .{ .script = &.{
        .{ .class = .ran, .exit = 0, .stdout = "1\n" },
        .{ .class = .ran, .exit = 1, .stderr = "no column x" },
        .{ .class = .ran, .exit = 1, .stderr = "no column x\n" },
    } });
    defer done(r);
    try expectRow(.{ .line = 3, .lang = "sql", .class = .ran, .exit = 0 }, r.report().rows[0]);
    try expectRow(.{ .line = 11, .lang = "sql", .class = .ran, .exit = 1, .diff = "exit 1, expected 0\nstderr:\nno column x\n" }, r.report().rows[1]);
    try expectRow(.{ .line = 15, .lang = "sql", .class = .ran, .exit = 1 }, r.report().rows[2]);
    try t.expectEqual(@as(usize, 0), r.report().refusals.len);
}

test "bound_runner_absent, not_executable and over_limit: the row is refused and the page fails with runner-failed at the block" {
    const page = "# P\n\n```sql\na\n```\n\n```sql\nb\n```\n\n```sql\nc\n```\n\n```sql\nd\n```\n\n```sql\ne\n```\n\n```sql\nf\n```\n";
    const r = try runPage(page, .{
        .script = &.{
            .{ .class = .refused, .refused = "exec: ENOENT" },
            .{ .class = .refused, .refused = "exec: EACCES" },
            .{ .class = .hang, .stdout = "partial\n" },
            .{ .class = .@"output-too-big" },
            // A signal or the out-of-memory killer ends the block, not the runner: those are rows of their own, as for any runner.
            .{ .class = .signal, .signal = 15 },
            .{ .class = .oom },
        },
    });
    defer done(r);
    const rows = r.report().rows;
    const whys = [_][]const u8{
        "exec: ENOENT",
        "exec: EACCES",
        "hang: ran past timeout_secs 7 and was killed",
        "output-too-big: printed more than 1048576 bytes, stdout and stderr together, and was killed",
    };
    const lines = [_]u32{ 3, 7, 11, 15 };
    for (whys, lines, rows[0..4]) |why, line, row| {
        const what = try std.fmt.allocPrint(r.arena.allocator(), "the runner `demo-sql` of `sql` failed: {s}", .{why});
        try expectRow(.{ .line = line, .lang = "sql", .class = .refused, .reason = why, .diff = try std.fmt.allocPrint(r.arena.allocator(), "refused: {s}", .{what}) }, row);
    }
    try expectRow(.{ .line = 19, .lang = "sql", .class = .signal, .signal = 15, .diff = "signal: killed by signal 15" }, rows[4]);
    try t.expectEqual(results.Class.oom, rows[5].class);
    const refusals = r.report().refusals;
    try t.expectEqual(@as(usize, 4), refusals.len);
    for (refusals, lines, whys) |x, line, why| {
        try t.expectEqualStrings("docs/p.md", x.file);
        try t.expectEqual(line, x.line);
        try t.expectEqualStrings("runner-failed", x.code);
        try t.expectEqualStrings(try std.fmt.allocPrint(r.arena.allocator(), "the runner `demo-sql` of `sql` failed: {s}", .{why}), x.message);
    }
    try t.expectEqual(@as(u8, 1), results.exitCode(r.report()));
}

test "a bound runner cannot check without running: its no_run is refused, and a file= block of it is written, not run" {
    const refused = try runPage("# P\n\n```sql no_run\nselect 1;\n```\n", .{});
    defer done(refused);
    try t.expectEqualStrings("fence-no-run-unsupported", refused.report().refusals[0].code);
    const written = try runPage("# P\n\n```sql group=g file=schema.sql\ncreate table t (x int);\n```\n\n```sql group=g\nselect 1;\n```\n", .{});
    defer done(written);
    try expectRow(.{ .line = 3, .lang = "sql", .class = .written, .file = "schema.sql" }, written.report().rows[0]);
    try t.expectEqualStrings("create table t (x int);\n", try written.file("dirs/g-g/schema.sql"));
    try expectSpawned(written, &.{.{ .argv = &.{ "/r/sql", "text/7.sql", "dirs/g-g" }, .dir = "dirs/g-g" }});
}

test "skip_reason_shown_in_report: no block of a skipped language runs, whatever it says, and each row holds the reason" {
    const r = try runPage("# P\n\n```yaml\na: 1\n```\n\n```output\nnot compared\n```\n\n```yaml no_run group=g file=x.yaml\nb: 2\n```\n\n" ++
        "```yaml group=g ignore (an ignore reason wins)\nc: 3\n```\n", .{ .require = true });
    defer done(r);
    try expectSpawned(r, &.{});
    const reason = "no yaml runner is pinned yet";
    try expectRow(.{ .line = 3, .lang = "yaml", .class = .skipped, .reason = reason }, r.report().rows[0]);
    try expectRow(.{ .line = 11, .lang = "yaml", .class = .skipped, .reason = reason }, r.report().rows[1]);
    try expectRow(.{ .line = 15, .lang = "yaml", .class = .ignored, .reason = "an ignore reason wins" }, r.report().rows[2]);
    try t.expectError(error.FileNotFound, r.tmp.dir.access("dirs/g-g", .{}));
    // A skipped block did not run: a page of a `blocks = "run"` section that holds only those is blocks-none.
    try t.expectEqualStrings("blocks-none", r.report().refusals[0].code);
}

test "a language docblocks checks itself: nothing runs, the row is checked, and a fault names its page line and column" {
    const r = try runPage("# P\n\n```conf\nok\n```\n\n```conf\nok\nis bad\n```\n\n- in a list:\n\n  ```conf\n  bad\n  ```\n", .{});
    defer done(r);
    try expectSpawned(r, &.{});
    try expectRow(.{ .line = 3, .lang = "conf", .class = .checked }, r.report().rows[0]);
    try expectRow(.{ .line = 7, .lang = "conf", .class = .checked, .diff = "conf syntax error at docs/p.md:9, column 4: `is bad` is bad\n" }, r.report().rows[1]);
    try expectRow(.{ .line = 14, .lang = "conf", .class = .checked, .diff = "conf syntax error at docs/p.md:15, column 1: `bad` is bad\n" }, r.report().rows[2]);
    try t.expectError(error.FileNotFound, r.tmp.dir.access("text/3.conf", .{}));
}

test "a checked block prints nothing: an empty output fence passes and one that holds a line differs" {
    const r = try runPage("# P\n\n```conf\nok\n```\n\n```output\n```\n\n```conf\nok\n```\n\n```output\nhi\n```\n\n```output stderr\n```\n\n" ++
        "```conf\nbad\n```\n\n```output stderr\nwarn\n```\n", .{});
    defer done(r);
    try expectRow(.{ .line = 3, .lang = "conf", .class = .checked }, r.report().rows[0]);
    const row = r.report().rows[1];
    try t.expect(std.mem.startsWith(u8, row.diff.?, "output differs: a block docblocks checks itself prints nothing\n"));
    const third = r.report().rows[2].diff.?;
    try t.expect(std.mem.startsWith(u8, third, "conf syntax error at docs/p.md:22, column 1: `bad` is bad\noutput stderr differs: a block docblocks checks itself prints nothing\n"));
}

test "a checked file= block is written to its path and checked there; it does not count as run, and a path it cannot make is refused" {
    const r = try runPage("# P\n\n```conf group=g file=etc/a.conf\nbad\n```\n\n```conf group=g file=etc\nok\n```\n", .{ .require = true });
    defer done(r);
    try expectRow(.{ .line = 3, .lang = "conf", .class = .checked, .file = "etc/a.conf", .diff = "conf syntax error at docs/p.md:4, column 1: `bad` is bad\n" }, r.report().rows[0]);
    try t.expectEqualStrings("bad\n", try r.file("dirs/g-g/etc/a.conf"));
    try expectPrefix("cannot write its file: ", r.report().rows[1].reason.?);
    try t.expectEqualStrings("blocks-none", r.report().refusals[0].code);
    // A checked block that is not written to a file counts as run.
    const ran = try runPage("# P\n\n```conf\nok\n```\n", .{ .require = true });
    defer done(ran);
    try t.expectEqual(@as(usize, 0), ran.report().refusals.len);
    // Its directory cannot be made (a file is there), nor the directory of its file (a file is there too).
    const nodir = try runPage("# P\n\n```fixture\nout\n```\n\n```conf file=a.conf\nok\n```\n", .{ .hook = .{ .at = 0, .f = fileAtB7 } });
    defer done(nodir);
    try expectPrefix("cannot make its directory: ", nodir.report().rows[1].reason.?);
    const nofile = try runPage("# P\n\n```conf group=g file=a\nok\n```\n\n```conf group=g file=a/b.conf\nok\n```\n", .{});
    defer done(nofile);
    try expectPrefix("cannot make the directory of its file: ", nofile.report().rows[1].reason.?);
}

test "the languages of the fence reader: a skipped language takes no_run, a checked one does not, and both run" {
    const l = try run.langs(t.allocator, &table);
    defer t.allocator.free(l);
    try t.expect(l[4].runs and !l[4].no_run); // sql: bound, no check
    try t.expect(l[5].runs and l[5].no_run); // yaml: skipped
    try t.expect(l[6].runs and !l[6].no_run); // conf: checked
}

test "every allocation failing is OutOfMemory, for the rows of bound, skipped and checked languages" {
    const cases = [_]Case{
        .{
            .page = "# P\n\n```sql\na\n```\n\n```sql\nb\n```\n\n```sql\nc\n```\n\n```sql\nd\n```\n\n```sql\ne\n```\n\n```yaml\nf\n```\n",
            .script = &.{
                .{ .class = .ran, .exit = 1, .stderr = "e" },
                .{ .class = .refused, .refused = "exec: ENOENT" },
                .{ .class = .hang },
                .{ .class = .@"output-too-big" },
                .{ .class = .signal, .signal = 15 },
            },
        },
        .{
            .page = "# P\n\n```conf\nok\n```\n\n```output\nx\n```\n\n```output stderr\ny\n```\n\n```conf group=g file=a/b.conf\nbad\n```\n\n" ++
                "```conf group=g file=a/b.conf/c\nok\n```\n\n```conf group=g file=a\nok\n```\n",
            .require = true,
        },
        .{ .page = "# P\n\n```fixture\nout\n```\n\n```conf file=a.conf\nok\n```\n", .hook = .{ .at = 0, .f = fileAtB7 } },
    };
    for (cases) |c| {
        var n: usize = 0;
        while (true) : (n += 1) {
            var arena = std.heap.ArenaAllocator.init(t.allocator);
            defer arena.deinit();
            var tmp = t.tmpDir(.{});
            defer tmp.cleanup();
            const a = arena.allocator();
            const work_path = try tmp.dir.realpathAlloc(a, ".");
            var spawner: Spawner = .{ .a = a, .work = tmp.dir, .work_path = work_path, .script = c.script, .hook = c.hook };
            var failing = t.FailingAllocator.init(a, .{ .fail_index = n });
            const in: run.Input = .{ .page = "p.md", .text = c.page, .table = &table, .timeout_secs = 7, .require = c.require, .work = tmp.dir, .work_path = work_path };
            if (run.run(failing.allocator(), spawner.of(), in)) |_| break else |e| try t.expectEqual(error.OutOfMemory, e);
        }
    }
}
