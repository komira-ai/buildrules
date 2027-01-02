//! graph_diff_command: `buildrules graph diff` as the program runs it, over a directory store in a temporary directory that holds two spaces, `buck2`
//! and `engine`, which differ in the kind of one target. What it prints with no page and with a page that lists the difference, leaves it, or lists
//! another; each usage error (exit 2), and each failure (exit 1) with its message: a store that does not open, a page that does not read, a space
//! with no head, a page whose row is malformed. The exit code is the same when neither stream can be written. An allocator that refuses each
//! allocation in turn gives a failure whose message names it, and leaks nothing.
const std = @import("std");
const Allocator = std.mem.Allocator;
const gc = @import("graph_cmd.zig");
const gt = @import("graph_tables.zig");
const os = @import("object_store.zig");
const K = @import("graph_diff_testkit.zig");
const t = std.testing;

const against_targets = [_]gt.Target{
    .{ .label = "r//a:lib", .kind = "zig_library", .deps = &.{}, .srcs = &.{} },
    .{ .label = "r//a:util", .kind = "zig_library", .deps = &.{}, .srcs = &.{} },
};

const engine_targets = [_]gt.Target{
    .{ .label = "r//a:lib", .kind = "zig_test", .deps = &.{}, .srcs = &.{} },
    .{ .label = "r//a:util", .kind = "zig_library", .deps = &.{}, .srcs = &.{} },
};

const difference = "| targets | `r//a:lib` | kind | `zig_library` | `zig_test` |";
const summary = "targets 2, edges 0, files 0, differences 1 ";

const Cmd = struct {
    tmp: std.testing.TmpDir,
    out: std.Io.Writer.Allocating,
    err: std.Io.Writer.Allocating,

    fn init() !Cmd {
        var tmp = std.testing.tmpDir(.{});
        errdefer tmp.cleanup();
        var store = try tmp.dir.makeOpenPath("store", .{});
        defer store.close();
        var ds = os.DirStore.init(t.allocator, store);
        try K.write(t.allocator, ds.store(), "buck2", .{ .targets = &against_targets });
        try K.write(t.allocator, ds.store(), "engine", .{ .targets = &engine_targets });
        return .{ .tmp = tmp, .out = .init(t.allocator), .err = .init(t.allocator) };
    }

    fn deinit(c: *Cmd) void {
        c.out.deinit();
        c.err.deinit();
        c.tmp.cleanup();
    }

    fn io(c: *Cmd, gpa: Allocator) gc.Io {
        return .{ .gpa = gpa, .dir = c.tmp.dir, .out = &c.out.writer, .err = &c.err.writer };
    }

    /// Runs the command line; clears what earlier runs printed. Then runs it once more with standard output and standard error that fail every
    /// write: the exit code is the same (a line that cannot be written changes nothing).
    fn run(c: *Cmd, argv: []const []const u8) u8 {
        c.out.clearRetainingCapacity();
        c.err.clearRetainingCapacity();
        const code = gc.run(c.io(t.allocator), argv);
        var failing: std.Io.Writer = .failing;
        var replay = c.io(t.allocator);
        replay.out = &failing;
        replay.err = &failing;
        const again = gc.run(replay, argv);
        if (again != code) std.debug.panic("exit {d} with failing streams, {d} without", .{ again, code });
        return code;
    }

    fn put(c: *Cmd, path: []const u8, data: []const u8) !void {
        try c.tmp.dir.writeFile(.{ .sub_path = path, .data = data });
    }
};

fn diffArgs(extra: []const []const u8) ![]const []const u8 {
    const head = [_][]const u8{ "diff", "--store", "store", "--space", "engine", "--against", "buck2" };
    return std.mem.concat(t.allocator, []const u8, &.{ &head, extra });
}

test "graph_diff_command: one difference, unlisted, is exit 1 with the line and the counts" {
    var c = try Cmd.init();
    defer c.deinit();
    const argv = try diffArgs(&.{});
    defer t.allocator.free(argv);
    try t.expectEqual(gc.exit_fail, c.run(argv));
    try t.expectEqualStrings("unlisted: " ++ difference ++ "\n" ++ summary ++ "(listed 0, unlisted 1, stale 0)\n", c.out.written());
    try t.expectEqualStrings("", c.err.written());
}

test "graph_diff_command: the page lists the difference: exit 0; a page with another row leaves it unlisted and the row stale" {
    var c = try Cmd.init();
    defer c.deinit();
    const argv = try diffArgs(&.{ "--listed", "page.md" });
    defer t.allocator.free(argv);
    try c.put("page.md", "| table | node | field | against | space | cause |\n|---|---|---|---|---|---|\n" ++ difference ++ " the engine's rule is a test |\n");
    try t.expectEqual(gc.exit_ok, c.run(argv));
    try t.expectEqualStrings("listed: " ++ difference ++ "\n" ++ summary ++ "(listed 1, unlisted 0, stale 0)\n", c.out.written());
    try t.expectEqualStrings("", c.err.written());
    const other = "| targets | `r//a:util` | kind | `zig_library` | `zig_test` |";
    try c.put("page.md", "|---|\n" ++ other ++ " another |\n");
    try t.expectEqual(gc.exit_fail, c.run(argv));
    try t.expectEqualStrings("unlisted: " ++ difference ++ "\nstale: " ++ other ++ " another |\n" ++ summary ++ "(listed 0, unlisted 1, stale 1)\n", c.out.written());
}

test "graph_diff_command: the usage lists it, and each usage error is exit 2 with its message and the usage" {
    var c = try Cmd.init();
    defer c.deinit();
    try t.expectEqual(gc.exit_ok, c.run(&.{"--help"}));
    try t.expect(std.mem.indexOf(u8, c.out.written(), "buildrules graph diff --store DIR --space SPACE --against SPACE [--listed FILE]\n") != null);
    const cases = [_]struct { []const []const u8, []const u8 }{
        .{ &.{"diff"}, "--store is required" },
        .{ &.{ "diff", "--store", "store" }, "--space is required" },
        .{ &.{ "diff", "--store", "store", "--space", "engine" }, "--against is required" },
        .{ &.{ "diff", "--store" }, "--store needs a value" },
        .{ &.{ "diff", "--bogus", "x" }, "unknown flag --bogus" },
        .{ &.{ "diff", "--store", "a", "--store", "b" }, "--store is given twice" },
        .{ &.{ "diff", "--store", "store", "--space", "bad/name", "--against", "buck2" }, "--space bad/name is not a name" },
        .{ &.{ "diff", "--store", "store", "--space", "engine", "--against", "bad/name" }, "--against bad/name is not a name" },
        .{ &.{ "diff", "--store", "store", "--space", "engine", "--against", "engine" }, "--space and --against name one space, engine" },
    };
    for (cases) |case| {
        try t.expectEqual(gc.exit_usage, c.run(case[0]));
        try t.expectEqualStrings("", c.out.written());
        const want = try std.fmt.allocPrint(t.allocator, "buildrules: graph: {s}\n{s}", .{ case[1], gc.usage_text });
        defer t.allocator.free(want);
        try t.expectEqualStrings(want, c.err.written());
    }
}

fn expectFail(c: *Cmd, extra: []const []const u8, says: []const u8) !void {
    const argv = try diffArgs(extra);
    defer t.allocator.free(argv);
    try t.expectEqual(gc.exit_fail, c.run(argv));
    try t.expectEqualStrings("", c.out.written());
    try t.expectEqualStrings(says, c.err.written());
}

test "graph_diff_command: a store that does not open, a page that does not read and a space with no head are named" {
    var c = try Cmd.init();
    defer c.deinit();
    const missing_store = [_][]const u8{ "diff", "--store", "nope", "--space", "engine", "--against", "buck2" };
    try t.expectEqual(gc.exit_fail, c.run(&missing_store));
    try t.expectEqualStrings("buildrules: graph: cannot open nope: FileNotFound\n", c.err.written());
    try expectFail(&c, &.{ "--listed", "missing.md" }, "buildrules: graph: cannot read missing.md: FileNotFound\n");
    try c.put("page.md", "|---|\n");
    const missing_store_page = [_][]const u8{ "diff", "--store", "nope", "--space", "engine", "--against", "buck2", "--listed", "page.md" };
    try t.expectEqual(gc.exit_fail, c.run(&missing_store_page));
    try t.expectEqualStrings("buildrules: graph: cannot open nope: FileNotFound\n", c.err.written());
    const no_head = [_][]const u8{ "diff", "--store", "store", "--space", "engine", "--against", "nope" };
    try t.expectEqual(gc.exit_fail, c.run(&no_head));
    try t.expectEqualStrings("buildrules: graph: cannot read the graph of space nope: NotFound\n", c.err.written());
    try c.put("page.md", "|---|\n| targets | `a` | row | absent |\n");
    try expectFail(&c, &.{ "--listed", "page.md" }, "buildrules: graph: page.md:2: a row has 6 cells, and this one has 4\n");
}

test "graph_diff_command: an allocation that is refused, in turn, is a failure that names it, and nothing leaks" {
    var c = try Cmd.init();
    defer c.deinit();
    try c.put("page.md", "|---|\n" ++ difference ++ " why |\n");
    const argv = try diffArgs(&.{ "--listed", "page.md" });
    defer t.allocator.free(argv);
    var named_it = false;
    var i: usize = 0;
    while (true) : (i += 1) {
        var fa = std.testing.FailingAllocator.init(t.allocator, .{ .fail_index = i });
        c.out.clearRetainingCapacity();
        c.err.clearRetainingCapacity();
        const code = gc.run(c.io(fa.allocator()), argv);
        if (!fa.has_induced_failure) {
            try t.expectEqual(gc.exit_ok, code);
            break;
        }
        try t.expectEqual(gc.exit_fail, code);
        try t.expect(std.mem.startsWith(u8, c.err.written(), "buildrules: graph: "));
        if (std.mem.eql(u8, c.err.written(), "buildrules: graph: OutOfMemory\n")) named_it = true;
    }
    try t.expect(named_it);
}
