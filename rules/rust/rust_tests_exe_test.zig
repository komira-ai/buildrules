//! The built rust_tests executable (rust_tests_main.zig), started as a process the way the `rust_test` action of `:test` starts it, in a
//! scratch directory, with the toolbox (rules/toolbox) as the test binaries. Each case asserts the process's status, its stdout and stderr, and
//! what it wrote in DIR. The test target passes both programs (`env_tools`: RUST_TESTS and TOOLBOX). What `run` does for every input is tested
//! in rust_tests_test.zig; these cases hold the entry point to it: the arguments it forwards, the working directory DIR is made in, and the
//! status and output it passes back.

const std = @import("std");
const t = std.testing;
const Allocator = std.mem.Allocator;

/// The absolute path of the program the test target passes in `name`. Without it a test fails loudly.
fn tool(a: Allocator, name: []const u8) ![]const u8 {
    const v = std.process.getEnvVarOwned(a, name) catch {
        std.debug.print("the test target does not pass {s} (env_tools)\n", .{name});
        return error.TestToolMissing;
    };
    return std.fs.cwd().realpathAlloc(a, v);
}

const Run = struct { term: std.process.Child.Term, out: []const u8, err: []const u8 };

/// A scratch directory, the two programs, and rust_tests started in the directory.
const Case = struct {
    arena: std.heap.ArenaAllocator,
    tmp: t.TmpDir,
    exe: []const u8 = "",
    box: []const u8 = "",

    fn init() !Case {
        var c = Case{ .arena = std.heap.ArenaAllocator.init(std.heap.page_allocator), .tmp = t.tmpDir(.{}) };
        c.exe = try tool(c.arena.allocator(), "RUST_TESTS");
        c.box = try tool(c.arena.allocator(), "TOOLBOX");
        return c;
    }

    fn deinit(c: *Case) void {
        c.tmp.cleanup();
        c.arena.deinit();
    }

    /// rust_tests with `args`, each `@` replaced by the toolbox, its working directory the scratch directory.
    fn run(c: *Case, args: []const []const u8) !Run {
        const a = c.arena.allocator();
        const argv = try a.alloc([]const u8, args.len + 1);
        argv[0] = c.exe;
        for (args, argv[1..]) |x, *d| d.* = if (std.mem.eql(u8, x, "@")) c.box else x;
        const r = try std.process.Child.run(.{ .allocator = a, .argv = argv, .cwd_dir = c.tmp.dir, .max_output_bytes = 1 << 20 });
        return .{ .term = r.term, .out = r.stdout, .err = r.stderr };
    }

    fn read(c: *Case, name: []const u8) ![]const u8 {
        return c.tmp.dir.readFileAlloc(c.arena.allocator(), name, 1 << 20);
    }

    fn exists(c: *Case, name: []const u8) bool {
        c.tmp.dir.access(name, .{}) catch return false;
        return true;
    }
};

test "the executable, given passing tests, exits 0, says nothing, and writes the report and each test's output in DIR under its working directory" {
    var c = try Case.init();
    defer c.deinit();
    const r = try c.run(&.{ "--out", "test", "--test", "lib-a", "@", "echo", "lib ran", "--test", "test-b", "@", "true" });
    try t.expectEqual(std.process.Child.Term{ .Exited = 0 }, r.term);
    try t.expectEqualStrings("", r.out);
    try t.expectEqualStrings("", r.err);
    try t.expectEqualStrings("passed lib-a\npassed test-b\n2 passed, 0 failed\n", try c.read("test/report.txt"));
    try t.expectEqualStrings("lib ran\n", try c.read("test/lib-a.passed"));
    try t.expectEqualStrings("", try c.read("test/test-b.passed"));
}

test "the executable, given a failing test, exits 1, prints the failed test's output and the report, names it on stderr, and writes no DIR" {
    var c = try Case.init();
    defer c.deinit();
    const r = try c.run(&.{ "--out", "test", "--test", "lib-a", "@", "true", "--test", "test-b", "@", "echo", "b ran", "--test", "test-c", "@", "false" });
    try t.expectEqual(std.process.Child.Term{ .Exited = 1 }, r.term);
    try t.expectEqualStrings(
        \\---- test-c ----
        \\
        \\passed lib-a
        \\passed test-b
        \\FAILED test-c: exit status 1
        \\2 passed, 1 failed
        \\
    , r.out);
    try t.expectEqualStrings("rust_tests: 1 of 3 test binaries failed: test-c\n", r.err);
    try t.expect(!c.exists("test"));
}

test "the executable, given no arguments, exits 2 with the reason and the usage on stderr, and starts nothing" {
    var c = try Case.init();
    defer c.deinit();
    const r = try c.run(&.{});
    try t.expectEqual(std.process.Child.Term{ .Exited = 2 }, r.term);
    try t.expectEqualStrings("", r.out);
    try t.expectEqualStrings("rust_tests: --out is required\nusage: rust_tests --out DIR (--test NAME COMMAND...)...\n", r.err);
}
