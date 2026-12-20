//! cli.zig: the command line over files held in a table: usage, the check's answer and its exit code, the side-by-side comparison with a
//! script's output, and every file, graph or data target it cannot read.

const std = @import("std");
const cli = @import("cli.zig");
const kit = @import("kit_test.zig");
const Allocator = std.mem.Allocator;
const t = std.testing;

/// Files by name; a name it does not hold is `error.FileNotFound`.
const Table = struct {
    files: []const struct { []const u8, []const u8 },

    fn read(ptr: *anyopaque, a: Allocator, path: []const u8) anyerror![]const u8 {
        const self: *const Table = @ptrCast(@alignCast(ptr));
        for (self.files) |f| {
            if (std.mem.eql(u8, f[0], path)) return a.dupe(u8, f[1]);
        }
        return error.FileNotFound;
    }

    fn io(self: *const Table) cli.Files {
        return .{ .ptr = @constCast(self), .read_fn = read };
    }
};

const Run = struct { code: u8, out: []const u8, err: []const u8 };

fn run(a: Allocator, table: *const Table, argv: []const []const u8) !Run {
    var out: std.Io.Writer.Allocating = .init(a);
    var err: std.Io.Writer.Allocating = .init(a);
    const code = cli.run(.{ .arena = a, .out = &out.writer, .err = &err.writer, .files = table.io() }, argv);
    return .{ .code = code, .out = out.written(), .err = err.written() };
}

const usage_tail = cli.usage_text;

test "usage: no command, --help, an unknown command or flag, a flag with no value or given twice, no graph, --old without --exclusions" {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const table: Table = .{ .files = &.{} };
    const help = try run(a, &table, &.{"--help"});
    try t.expectEqual(cli.exit_ok, help.code);
    try t.expectEqualStrings(cli.usage_text, help.out);
    const cases = [_]struct { []const []const u8, []const u8 }{
        .{ &.{}, "guards: no command\n" },
        .{ &.{"other"}, "guards: unknown command other\n" },
        .{ &.{ "completeness", "--nope", "x" }, "guards: unknown argument --nope\n" },
        .{ &.{ "completeness", "--graph" }, "guards: --graph needs a value\n" },
        .{ &.{ "completeness", "--graph", "g", "--graph", "h" }, "guards: --graph is given twice\n" },
        .{ &.{ "completeness", "--root", "r" }, "guards: --graph is required\n" },
        .{ &.{ "completeness", "--graph", "g", "--old", "o" }, "guards: --old and --exclusions go together\n" },
        .{ &.{ "completeness", "--graph", "g", "--exclusions", "e" }, "guards: --old and --exclusions go together\n" },
        .{ &.{ "completeness", "--graph", "g", "--want", "w" }, "guards: --want needs --old\n" },
    };
    for (cases) |c| {
        const r = try run(a, &table, c[0]);
        try t.expectEqual(cli.exit_usage, r.code);
        try t.expectEqualStrings(try std.mem.concat(a, u8, &.{ c[1], usage_tail }), r.err);
        try t.expectEqualStrings("", r.out);
    }
}

test "the green tree: one ok line, exit 0" {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const table: Table = .{ .files = &.{.{ "g.json", try kit.graphWith(a, .{}) }} };
    const r = try run(a, &table, &.{ "completeness", "--graph", "g.json" });
    try t.expectEqual(cli.exit_ok, r.code);
    try t.expectEqualStrings("ok: every target of the tree is built by //ci:all or //ci:mojo, or excluded with a reason (1 exclusions); every package is read by the lists of //ci:no_shell and //tools/scrub:scrub\n", r.out);
    try t.expectEqualStrings("", r.err);
}

test "a tree with a defect: its problem line, exit 1; the root cell and the data target given" {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const table: Table = .{ .files = &.{.{ "g.json", try kit.graphWith(a, .{ .all = "\"buildrules//lib:red\", " }) }} };
    const r = try run(a, &table, &.{ "completeness", "--graph", "g.json", "--root", "buildrules", "--data", "buildrules//ci:completeness_data" });
    try t.expectEqual(cli.exit_fail, r.code);
    try t.expectEqualStrings("buildrules//lib:red is excluded in ci/all.bzl and is built by //ci:all\n", r.out);
}

const exclusions = "# script\tline\treason\n";

test "side by side: the same lines are no difference, whatever they say" {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const table: Table = .{ .files = &.{
        .{ "g.json", try kit.graphWith(a, .{ .all = "\"buildrules//lib:red\", " }) },
        .{ "old.txt", "buildrules//lib:red is excluded in ci/all.bzl and is built by //ci:all\n" },
        .{ "ex.tsv", exclusions },
    } };
    const r = try run(a, &table, &.{ "completeness", "--graph", "g.json", "--old", "old.txt", "--exclusions", "ex.tsv" });
    try t.expectEqual(cli.exit_ok, r.code);
    try t.expectEqualStrings("same: the BXL script and the query give the same 1 problem line(s) for completeness\n", r.out);
}

test "side by side: a line only one side gives fails, named; an accepted one does not" {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const table: Table = .{ .files = &.{
        .{ "g.json", try kit.graphWith(a, .{}) },
        .{ "old.txt", "a line the query does not give\n" },
        .{ "ex.tsv", exclusions },
        .{ "accepting.tsv", "completeness\ta line the query does not give\tthe reason\n" },
    } };
    const r = try run(a, &table, &.{ "completeness", "--graph", "g.json", "--old", "old.txt", "--exclusions", "ex.tsv" });
    try t.expectEqual(cli.exit_fail, r.code);
    try t.expectEqualStrings("only the BXL script gives: a line the query does not give\ncompleteness: 1 difference(s)\n", r.out);
    const ok = try run(a, &table, &.{ "completeness", "--graph", "g.json", "--old", "old.txt", "--exclusions", "accepting.tsv" });
    try t.expectEqual(cli.exit_ok, ok.code);
    try t.expectEqualStrings("same: the BXL script and the query give the same 0 problem line(s) for completeness\n", ok.out);
}

test "side by side on a fixture: lines both give that the file does not list, or that it lists and neither gives, fail; its own lines pass" {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const red = "buildrules//lib:red is excluded in ci/all.bzl and is built by //ci:all\n";
    const table: Table = .{ .files = &.{
        .{ "g.json", try kit.graphWith(a, .{ .all = "\"buildrules//lib:red\", " }) },
        .{ "old.txt", red },
        .{ "ex.tsv", exclusions },
        .{ "want.txt", red },
        .{ "other.txt", "a line neither gives\n" },
    } };
    const ok = try run(a, &table, &.{ "completeness", "--graph", "g.json", "--old", "old.txt", "--exclusions", "ex.tsv", "--want", "want.txt" });
    try t.expectEqual(cli.exit_ok, ok.code);
    const r = try run(a, &table, &.{ "completeness", "--graph", "g.json", "--old", "old.txt", "--exclusions", "ex.tsv", "--want", "other.txt" });
    try t.expectEqual(cli.exit_fail, r.code);
    try t.expectEqualStrings(
        "other.txt: the query does not give: a line neither gives\n" ++
            "other.txt: the query gives, and the file does not list: buildrules//lib:red is excluded in ci/all.bzl and is built by //ci:all\n" ++
            "completeness: 2 difference(s)\n",
        r.out,
    );
    const missing = try run(a, &table, &.{ "completeness", "--graph", "g.json", "--old", "old.txt", "--exclusions", "ex.tsv", "--want", "none.txt" });
    try t.expectEqual(cli.exit_fail, missing.code);
    try t.expectEqualStrings("guards: cannot read none.txt: FileNotFound\n", missing.err);
}

test "a file it cannot read, a graph or data target it cannot read, and a bad exclusions file fail with exit 1, naming them" {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const table: Table = .{ .files = &.{
        .{ "g.json", try kit.graphWith(a, .{}) },
        .{ "bad.json", "[]" },
        .{ "old.txt", "" },
        .{ "ex.tsv", exclusions },
        .{ "bad.tsv", "only one field\n" },
    } };
    const cases = [_]struct { []const []const u8, []const u8 }{
        .{ &.{ "completeness", "--graph", "none.json" }, "guards: cannot read none.json: FileNotFound\n" },
        .{ &.{ "completeness", "--graph", "bad.json" }, "guards: bad.json: the query output is not an object of targets\n" },
        .{ &.{ "completeness", "--graph", "g.json", "--data", "//ci:all" }, "guards: the data target //ci:all has no attribute `values`\n" },
        .{ &.{ "completeness", "--graph", "g.json", "--old", "none.txt", "--exclusions", "ex.tsv" }, "guards: cannot read none.txt: FileNotFound\n" },
        .{ &.{ "completeness", "--graph", "g.json", "--old", "old.txt", "--exclusions", "none.tsv" }, "guards: cannot read none.tsv: FileNotFound\n" },
        .{ &.{ "completeness", "--graph", "g.json", "--old", "old.txt", "--exclusions", "bad.tsv" }, "guards: bad.tsv: row 1: not a script, a line and a reason separated by tabs\n" },
    };
    for (cases) |c| {
        const r = try run(a, &table, c[0]);
        try t.expectEqual(cli.exit_fail, r.code);
        try t.expectEqualStrings(c[1], r.err);
    }
}

/// Runs `argv` over `table` with each allocation failing in turn: a run whose allocation failed ends in exit 1 and `guards: out of memory`,
/// and the first run that needs no more gives what a run with no failure gives.
fn expectOomThen(a: Allocator, table: *const Table, argv: []const []const u8) !void {
    const want = try run(a, table, argv);
    var i: usize = 0;
    while (true) : (i += 1) {
        var inner: std.heap.ArenaAllocator = .init(t.allocator);
        defer inner.deinit();
        var failing = t.FailingAllocator.init(inner.allocator(), .{ .fail_index = i, .resize_fail_index = 0 });
        var out: std.Io.Writer.Allocating = .init(a);
        var err: std.Io.Writer.Allocating = .init(a);
        const code = cli.run(.{ .arena = failing.allocator(), .out = &out.writer, .err = &err.writer, .files = table.io() }, argv);
        if (!failing.has_induced_failure) {
            try t.expectEqual(want.code, code);
            try t.expectEqualStrings(want.out, out.written());
            try t.expectEqualStrings(want.err, err.written());
            return;
        }
        try t.expectEqual(cli.exit_fail, code);
        try t.expectEqualStrings("guards: out of memory\n", err.written());
    }
}

test "each allocation failing in turn ends in 'out of memory' and exit 1, on every path, until the run needs no more" {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const table: Table = .{ .files = &.{
        .{ "green.json", try kit.graphWith(a, .{}) },
        .{ "red.json", try kit.graphWith(a, .{ .all = "\"buildrules//lib:red\", " }) },
        .{ "bad.json", "{" },
        .{ "old.txt", "x\n" },
        .{ "ex.tsv", "completeness\tstale\tr\n" },
        .{ "bad.tsv", "completeness\n" },
        .{ "want.txt", "y\n" },
    } };
    const runs = [_][]const []const u8{
        &.{ "completeness", "--graph", "green.json" },
        &.{ "completeness", "--graph", "red.json" },
        &.{ "completeness", "--graph", "red.json", "--old", "old.txt", "--exclusions", "ex.tsv", "--want", "want.txt" },
        &.{ "completeness", "--graph", "green.json", "--old", "old.txt", "--exclusions", "bad.tsv" },
        &.{ "completeness", "--graph", "green.json", "--data", "//ci:missing" },
        &.{ "completeness", "--graph", "bad.json" },
    };
    for (runs) |argv| try expectOomThen(a, &table, argv);
}

test "a stream that cannot be written to ends the run with exit 1, or with its usage code; nothing else is lost" {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const red = "buildrules//lib:red is excluded in ci/all.bzl and is built by //ci:all\n";
    const table: Table = .{ .files = &.{
        .{ "g.json", try kit.graphWith(a, .{}) },
        .{ "red.json", try kit.graphWith(a, .{ .all = "\"buildrules//lib:red\", " }) },
        .{ "old.txt", red },
        .{ "other.txt", "x\n" },
        .{ "ex.tsv", exclusions },
    } };
    var full: [0]u8 = undefined;
    var shut: std.Io.Writer = .fixed(&full);
    var open: std.Io.Writer.Allocating = .init(a);
    const closed_out = [_][]const []const u8{
        &.{ "completeness", "--graph", "g.json" },
        &.{"--help"},
        &.{ "completeness", "--graph", "red.json" },
        &.{ "completeness", "--graph", "red.json", "--old", "other.txt", "--exclusions", "ex.tsv" },
        &.{ "completeness", "--graph", "red.json", "--old", "old.txt", "--exclusions", "ex.tsv" },
    };
    for (closed_out) |argv| try t.expectEqual(cli.exit_fail, cli.run(.{ .arena = a, .out = &shut, .err = &open.writer, .files = table.io() }, argv));
    try t.expectEqualStrings("", open.written());
    try t.expectEqual(cli.exit_usage, cli.run(.{ .arena = a, .out = &open.writer, .err = &shut, .files = table.io() }, &.{"nope"}));
    try t.expectEqual(cli.exit_fail, cli.run(.{ .arena = a, .out = &open.writer, .err = &shut, .files = table.io() }, &.{ "completeness", "--graph", "none.json" }));
    try t.expectEqualStrings("", open.written());
}

test "the files of the working directory: a path that is not there is FileNotFound" {
    try t.expectError(error.FileNotFound, cli.cwd_files.read(t.allocator, "tools/guards/no such file"));
}
