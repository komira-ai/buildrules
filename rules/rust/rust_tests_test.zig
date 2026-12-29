//! rust_tests.zig: the one test command of a member's `:test` in the derived form, run as the command is run, in a scratch directory, with
//! the toolbox (rules/toolbox, passed by the test target as TOOLBOX) as the test binaries: `true`, `false`, `echo` and `cat` are tests
//! that pass or fail and write what the report and the files are read back for.

const std = @import("std");
const R = @import("rust_tests.zig");
const t = std.testing;
const Allocator = std.mem.Allocator;
const Arena = std.heap.ArenaAllocator;

/// The toolbox executable the test target passes (`env_tools`), absolute. Without it a test fails loudly.
fn toolbox(a: Allocator) ![]const u8 {
    const v = std.process.getEnvVarOwned(a, "TOOLBOX") catch {
        std.debug.print("the test target does not pass TOOLBOX (env_tools), so the programs the cases start are missing\n", .{});
        return error.TestToolMissing;
    };
    return std.fs.cwd().realpathAlloc(a, v);
}

const Result = struct { code: u8, out: []const u8, err: []const u8 };

/// A scratch directory, and the command run in it.
const Case = struct {
    arena: Arena,
    tmp: t.TmpDir,
    box: []const u8 = "",

    fn init() !Case {
        var c = Case{ .arena = Arena.init(std.heap.page_allocator), .tmp = t.tmpDir(.{}) };
        c.box = try toolbox(c.arena.allocator());
        return c;
    }

    fn deinit(c: *Case) void {
        c.tmp.cleanup();
        c.arena.deinit();
    }

    fn alloc(c: *Case) Allocator {
        return c.arena.allocator();
    }

    /// The absolute path of `name` in the directory, there or not.
    fn at(c: *Case, name: []const u8) ![]const u8 {
        return std.fs.path.join(c.alloc(), &.{ try c.tmp.dir.realpathAlloc(c.alloc(), "."), name });
    }

    fn put(c: *Case, name: []const u8, bytes: []const u8) !void {
        try c.tmp.dir.writeFile(.{ .sub_path = name, .data = bytes });
    }

    fn read(c: *Case, name: []const u8) ![]const u8 {
        return c.tmp.dir.readFileAlloc(c.alloc(), name, 1 << 20);
    }

    fn exists(c: *Case, name: []const u8) bool {
        c.tmp.dir.access(name, .{}) catch return false;
        return true;
    }

    /// `--test NAME toolbox APPLET...` for each of `tests` (a name, then the applet and its arguments), after `before`.
    fn line(c: *Case, before: []const []const u8, tests: []const []const []const u8) ![]const []const u8 {
        var all = std.ArrayList([]const u8).empty;
        try all.appendSlice(c.alloc(), before);
        for (tests) |x| {
            try all.appendSlice(c.alloc(), &.{ "--test", x[0], c.box });
            try all.appendSlice(c.alloc(), x[1..]);
        }
        return all.items;
    }

    fn run(c: *Case, argv: []const []const u8) !Result {
        var out = std.ArrayList(u8).empty;
        var err = std.ArrayList(u8).empty;
        const code = try R.run(c.alloc(), c.tmp.dir, argv, &out, &err);
        return .{ .code = code, .out = out.items, .err = err.items };
    }
};

fn expectResult(r: Result, code: u8, out: []const u8, err: []const u8) !void {
    t.expectEqualStrings(out, r.out) catch |e| {
        std.debug.print("stderr was: {s}\n", .{r.err});
        return e;
    };
    try t.expectEqualStrings(err, r.err);
    try t.expectEqual(code, r.code);
}

test "a failing test binary fails the run, and the report names that binary; the tests before and after it still run and pass" {
    var c = try Case.init();
    defer c.deinit();
    try c.put("good", "what the test printed\n");
    const good = try c.at("good");
    const missing = try c.at("missing");
    // `cat good missing` prints good on stdout, then fails with a message on stderr.
    const argv = try c.line(&.{ "--out", "test" }, &.{
        &.{ "lib-hook", "echo", "lib ran" },
        &.{ "test-usage", "cat", good, missing },
        &.{ "bin-example_hook", "true" },
    });
    try expectResult(
        try c.run(argv),
        1,
        try std.fmt.allocPrint(c.alloc(),
            \\---- test-usage ----
            \\what the test printed
            \\cat: {s}: No such file or directory
            \\passed lib-hook
            \\FAILED test-usage: exit status 1
            \\passed bin-example_hook
            \\2 passed, 1 failed
            \\
        , .{missing}),
        "rust_tests: 1 of 3 test binaries failed: test-usage\n",
    );
    // Nothing is written: a failed run leaves no directory to be taken for a passed one.
    try t.expect(!c.exists("test"));
}

test "a passing run reports every binary by name, in the order given, and writes the report and what each test wrote" {
    var c = try Case.init();
    defer c.deinit();
    const argv = try c.line(&.{ "--out", "test" }, &.{
        &.{ "lib-hook", "echo", "running 2 tests" },
        &.{ "test-cargo", "true" },
        &.{ "bin-example_hook", "echo", "-n", "no newline" },
    });
    try expectResult(try c.run(argv), 0, "", "");
    try t.expectEqualStrings(
        \\passed lib-hook
        \\passed test-cargo
        \\passed bin-example_hook
        \\3 passed, 0 failed
        \\
    , try c.read("test/report.txt"));
    try t.expectEqualStrings("running 2 tests\n", try c.read("test/lib-hook.passed"));
    try t.expectEqualStrings("", try c.read("test/test-cargo.passed"));
    try t.expectEqualStrings("no newline", try c.read("test/bin-example_hook.passed"));
}

test "every test that failed is named, a binary that cannot start among them, and the output of each failed test comes before the report" {
    var c = try Case.init();
    defer c.deinit();
    const gone = try c.at("no-such-binary");
    var argv = std.ArrayList([]const u8).empty;
    try argv.appendSlice(c.alloc(), try c.line(&.{ "--out", "test" }, &.{ &.{ "lib-a", "false" }, &.{ "test-b", "true" } }));
    try argv.appendSlice(c.alloc(), &.{ "--test", "test-c", gone });
    try expectResult(
        try c.run(argv.items),
        1,
        \\---- lib-a ----
        \\
        \\---- test-c ----
        \\
        \\FAILED lib-a: exit status 1
        \\passed test-b
        \\FAILED test-c: cannot start: FileNotFound
        \\1 passed, 2 failed
        \\
    ,
        "rust_tests: 2 of 3 test binaries failed: lib-a, test-c\n",
    );
    try t.expect(!c.exists("test"));
}

test "a test's own status is in its report line, not always 1" {
    var c = try Case.init();
    defer c.deinit();
    // `env` with an option it does not know exits 125 (rules/toolbox, procs.zig).
    const r = try c.run(try c.line(&.{ "--out", "test" }, &.{&.{ "lib-a", "env", "-z" }}));
    try t.expectEqual(@as(u8, 1), r.code);
    try t.expect(std.mem.indexOf(u8, r.out, "FAILED lib-a: exit status 125\n0 passed, 1 failed\n") != null);
}

test "the report's line for each way a test ends" {
    var ar = Arena.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    try t.expectEqualStrings("passed x\n", try R.line(a, "x", .{ .end = R.endOf(.{ .Exited = 0 }) }));
    try t.expectEqualStrings("FAILED x: exit status 101\n", try R.line(a, "x", .{ .end = R.endOf(.{ .Exited = 101 }) }));
    try t.expectEqualStrings("FAILED x: killed by signal 9\n", try R.line(a, "x", .{ .end = R.endOf(.{ .Signal = 9 }) }));
    try t.expectEqualStrings("FAILED x: ended otherwise (19)\n", try R.line(a, "x", .{ .end = R.endOf(.{ .Stopped = 19 }) }));
    try t.expectEqualStrings("FAILED x: ended otherwise (7)\n", try R.line(a, "x", .{ .end = R.endOf(.{ .Unknown = 7 }) }));
    try t.expectEqualStrings("FAILED x: cannot start: AccessDenied\n", try R.line(a, "x", .{ .end = .{ .not_started = "AccessDenied" } }));
    // Only a test that exited 0 passed.
    try t.expect(R.passed(.{ .end = .{ .exited = 0 } }));
    try t.expect(!R.passed(.{ .end = .{ .exited = 1 } }));
    try t.expect(!R.passed(.{ .end = .{ .signal = 0 } }));
}

test "a directory that cannot be made, or a file in it that cannot be written, is status 1 with the reason, though every test passed" {
    var c = try Case.init();
    defer c.deinit();
    // --out names a path below a file.
    try c.put("file", "");
    try expectResult(try c.run(try c.line(&.{ "--out", "file/test" }, &.{&.{ "lib-a", "true" }})), 1, "", "rust_tests: cannot make file/test: NotDir\n");
    // A directory where a test's file goes.
    try c.tmp.dir.makePath("test/lib-a.passed");
    try expectResult(try c.run(try c.line(&.{ "--out", "test" }, &.{&.{ "lib-a", "true" }})), 1, "", "rust_tests: cannot write test/lib-a.passed: IsDir\n");
}

test "the command line: --out once with a value, at least one test, each named once by a file name and given a command; anything else is status 2 with the usage" {
    var c = try Case.init();
    defer c.deinit();
    const cases = [_]struct { []const []const u8, []const u8 }{
        .{ &.{ "--test", "a", "/bin/x" }, "--out is required" },
        .{ &.{"--out"}, "--out needs a value" },
        .{ &.{ "--out", "d", "--out", "e", "--test", "a", "/bin/x" }, "--out given twice" },
        .{ &.{ "--out", "d" }, "no --test: there is no test to run" },
        .{ &.{ "--out", "d", "--test" }, "--test needs a name" },
        .{ &.{ "--out", "d", "--test", "a" }, "--test a has no command" },
        .{ &.{ "--out", "d", "--test", "a", "--test", "b", "/bin/x" }, "--test a has no command" },
        .{ &.{ "--out", "d", "--test", "a", "/bin/x", "--test", "a", "/bin/y" }, "--test a given twice" },
        .{ &.{ "--out", "d", "--test", "", "/bin/x" }, "--test : a test's name is a file name (not empty, no `/`, not `.` or `..`)" },
        .{ &.{ "--out", "d", "--test", "lib/a", "/bin/x" }, "--test lib/a: a test's name is a file name (not empty, no `/`, not `.` or `..`)" },
        .{ &.{ "--out", "d", "--test", ".", "/bin/x" }, "--test .: a test's name is a file name (not empty, no `/`, not `.` or `..`)" },
        .{ &.{ "--out", "d", "--test", "..", "/bin/x" }, "--test ..: a test's name is a file name (not empty, no `/`, not `.` or `..`)" },
        .{ &.{ "--outdir", "d" }, "unknown argument --outdir" },
    };
    for (cases) |x| try expectResult(try c.run(x[0]), 2, "", try std.fmt.allocPrint(c.alloc(), "rust_tests: {s}\n{s}", .{ x[1], R.usage }));
    try t.expect(!c.exists("d"));
    // A command runs to the next `--test`, its own `--` and options included, `--out` among them.
    var ar = Arena.init(t.allocator);
    defer ar.deinit();
    const args = (try R.parseArgs(ar.allocator(), &.{ "--out", "d", "--test", "a", "check", "run", "--out", "x", "--", "/bin/a", "--test", "b", "/bin/b" })).args;
    try t.expectEqualStrings("d", args.out);
    try t.expectEqual(@as(usize, 2), args.tests.len);
    try t.expectEqualStrings("a", args.tests[0].name);
    try t.expectEqual(@as(usize, 6), args.tests[0].argv.len);
    try t.expectEqualStrings("--out", args.tests[0].argv[2]);
    try t.expectEqualStrings("/bin/a", args.tests[0].argv[5]);
    try t.expectEqualStrings("b", args.tests[1].name);
    try t.expectEqual(@as(usize, 1), args.tests[1].argv.len);
    // `--out` after a test is that test's: the command line then has none.
    try expectResult(try c.run(&.{ "--test", "a", "/bin/a", "--out", "d" }), 2, "", try std.fmt.allocPrint(c.alloc(), "rust_tests: --out is required\n{s}", .{R.usage}));
}

test "every allocation that fails is an out-of-memory error: of a passing run, a failing one, a wrong command line and a directory that cannot be written" {
    var c = try Case.init();
    defer c.deinit();
    const pass = try c.line(&.{ "--out", "test" }, &.{ &.{ "lib-a", "echo", "a" }, &.{ "test-b", "true" } });
    try t.checkAllAllocationFailures(t.allocator, runUnder, .{ c.tmp.dir, pass });
    const fail = try c.line(&.{ "--out", "test" }, &.{ &.{ "lib-a", "false" }, &.{ "test-b", "true" } });
    try t.checkAllAllocationFailures(t.allocator, runUnder, .{ c.tmp.dir, fail });
    const usage = [_][]const u8{ "--test", "a" };
    try t.checkAllAllocationFailures(t.allocator, runUnder, .{ c.tmp.dir, @as([]const []const u8, &usage) });
    // A directory that cannot be made, and a file that cannot be written.
    try c.put("file", "");
    try t.checkAllAllocationFailures(t.allocator, runUnder, .{ c.tmp.dir, try c.line(&.{ "--out", "file/test" }, &.{&.{ "lib-a", "true" }}) });
    try c.tmp.dir.makePath("blocked/lib-a.passed");
    try t.checkAllAllocationFailures(t.allocator, runUnder, .{ c.tmp.dir, try c.line(&.{ "--out", "blocked" }, &.{&.{ "lib-a", "true" }}) });
}

/// The command under `gpa` (a failing allocator), every allocation it makes freed after: the command holds its memory to the end of the
/// process, as an arena would, so the check of allocation failures must not see it as leaked.
fn runUnder(gpa: Allocator, dir: std.fs.Dir, argv: []const []const u8) !void {
    var owning = Owning{ .child = gpa };
    defer owning.deinit();
    var out = std.ArrayList(u8).empty;
    var err = std.ArrayList(u8).empty;
    _ = try R.run(owning.allocator(), dir, argv, &out, &err);
}

/// An allocator that records every allocation it passes to `child` and frees them all in `deinit`: each allocation still reaches
/// `child`, so a failing allocator fails each in turn, which an arena (one buffer for many) would not.
const Owning = struct {
    child: Allocator,
    held: std.ArrayList(Held) = .empty,

    const Held = struct { ptr: [*]u8, len: usize, alignment: std.mem.Alignment };

    fn allocator(s: *Owning) Allocator {
        return .{ .ptr = s, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    }

    fn of(ctx: *anyopaque) *Owning {
        return @ptrCast(@alignCast(ctx));
    }

    fn alloc(ctx: *anyopaque, len: usize, alignment: std.mem.Alignment, ra: usize) ?[*]u8 {
        const s = of(ctx);
        const p = s.child.rawAlloc(len, alignment, ra) orelse return null;
        s.held.append(std.heap.page_allocator, .{ .ptr = p, .len = len, .alignment = alignment }) catch @panic("out of memory for the record");
        return p;
    }

    fn resize(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ra: usize) bool {
        const s = of(ctx);
        if (!s.child.rawResize(memory, alignment, new_len, ra)) return false;
        for (s.held.items) |*h| {
            if (h.ptr == memory.ptr) h.len = new_len;
        }
        return true;
    }

    fn remap(_: *anyopaque, _: []u8, _: std.mem.Alignment, _: usize, _: usize) ?[*]u8 {
        return null;
    }

    fn free(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, ra: usize) void {
        const s = of(ctx);
        for (s.held.items, 0..) |h, i| {
            if (h.ptr == memory.ptr) {
                s.child.rawFree(memory, alignment, ra);
                _ = s.held.swapRemove(i);
                return;
            }
        }
    }

    fn deinit(s: *Owning) void {
        for (s.held.items) |h| s.child.rawFree(h.ptr[0..h.len], h.alignment, @returnAddress());
        s.held.deinit(std.heap.page_allocator);
    }
};
