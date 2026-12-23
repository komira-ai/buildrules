//! `check-load` (command.zig) over corpus_test.zig's fixture: the report it writes, its exit codes, and each usage error and refusal by
//! its exact words.

const std = @import("std");
const tree = @import("tree");
const command = @import("command.zig");
const rule = @import("rule");
const fx = @import("corpus_test.zig");
const corpus = @import("corpus.zig");
const t = std.testing;

const Run = struct { code: u8, out: []const u8, err: []const u8 };

/// `check-load argv` over the fixture's repository, the external cell's tree given as `--cell-dir` would give it when `with_cell`.
fn run(a: std.mem.Allocator, f: *fx.Fixture, with_cell: bool, argv: []const []const u8) Run {
    var out: std.Io.Writer.Allocating = .init(a);
    var err: std.Io.Writer.Allocating = .init(a);
    const code = command.run(.{ .gpa = t.allocator, .out = &out.writer, .err = &err.writer, .tree = f.repo.tree(), .cell_tree = if (with_cell) f.ext.tree() else null }, argv);
    return .{ .code = code, .out = out.written(), .err = err.written() };
}

const ext_files = [_][2][]const u8{
    .{ "a.bzl", "def _impl(ctx):\n    return []\n\nthing = rule(impl = _impl, attrs = {})\n" },
    .{ "b.bzl", "x = (\n" },
};

/// The `stubs` line the report writes for the stubs of the code.
fn stubsLine(a: std.mem.Allocator) ![]const u8 {
    var out: std.Io.Writer.Allocating = .init(a);
    try out.writer.print("stubs {d}:", .{rule.stubs.all.len});
    for (rule.stubs.all) |n| try out.writer.print(" {s}", .{n});
    return out.written();
}

test "check_load command: one line per file, then the count loaded, the stubs and the rules; exit 1 when a file failed" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: fx.Fixture = undefined;
    try f.init(a, &.{}, &ext_files, "");
    const r = run(a, &f, true, &.{ "--cell", "ext" });
    try t.expectEqual(command.exit_fail, r.code);
    const want = try std.fmt.allocPrint(a, "ext//a.bzl: ok\next//b.bzl:2:1: Parse error: unexpected new line, expected expression\nloaded 1/2\n{s}\nrules 1: thing\n", .{try stubsLine(a)});
    try t.expectEqualStrings(want, r.out);
    try t.expectEqualStrings("", r.err);
}

test "check_load command: exit 0 when every file loads, for a cell of the repository with no --cell-dir" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: fx.Fixture = undefined;
    try f.init(a, &.{.{ "lib/x.bzl", "X = 1\n" }}, &.{}, "");
    const r = run(a, &f, false, &.{ "--cell", "lib" });
    try t.expectEqual(command.exit_ok, r.code);
    try t.expect(std.mem.startsWith(u8, r.out, "lib//x.bzl: ok\nloaded 1/1\nstubs "));
    try t.expect(std.mem.endsWith(u8, r.out, "\nrules 0:\n"));
}

test "check_load command: a usage error names itself, prints the usage, and exits 2" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: fx.Fixture = undefined;
    try f.init(a, &.{}, &.{}, "");
    const cases = [_]struct { []const []const u8, []const u8 }{
        .{ &.{}, "give the cell: --cell CELL" },
        .{ &.{"--cell"}, "--cell needs a value" },
        .{ &.{ "--cell", "a", "--cell", "b" }, "--cell given twice" },
        .{ &.{"--json"}, "unknown argument --json" },
    };
    for (cases) |c| {
        const r = run(a, &f, false, c[0]);
        try t.expectEqual(command.exit_usage, r.code);
        const want = try std.fmt.allocPrint(a, "buildrules: check-load: {s}\n{s}", .{ c[1], command.usage_text });
        try t.expectEqualStrings(want, r.err);
        try t.expectEqualStrings("", r.out);
    }
}

test "check_load command: RULES.toml missing or refused, a cell it does not have, and --cell-dir for a cell that is not external, exit 1" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: fx.Fixture = undefined;
    try f.init(a, &.{}, &ext_files, "");
    var r = run(a, &f, true, &.{ "--cell", "lib" });
    try t.expectEqual(command.exit_fail, r.code);
    try t.expectEqualStrings("buildrules: check-load: --cell-dir is given, but `lib` is not an external cell of RULES.toml\n", r.err);
    r = run(a, &f, false, &.{ "--cell", "nope" });
    try t.expectEqualStrings("buildrules: check-load: no cell `nope` in RULES.toml\n", r.err);

    var empty = try tree.MemTree.init(a);
    var out: std.Io.Writer.Allocating = .init(a);
    var err: std.Io.Writer.Allocating = .init(a);
    try t.expectEqual(command.exit_fail, command.run(.{ .gpa = t.allocator, .out = &out.writer, .err = &err.writer, .tree = empty.tree() }, &.{ "--cell", "root" }));
    try t.expect(std.mem.startsWith(u8, err.written(), "buildrules: check-load: cannot read RULES.toml: "));

    var bad = try tree.MemTree.init(a);
    try bad.addFile("RULES.toml", "[cells\n");
    err.clearRetainingCapacity();
    try t.expectEqual(command.exit_fail, command.run(.{ .gpa = t.allocator, .out = &out.writer, .err = &err.writer, .tree = bad.tree() }, &.{ "--cell", "root" }));
    try t.expect(std.mem.startsWith(u8, err.written(), "buildrules: check-load: RULES.toml:1"));

    var no_root = try tree.MemTree.init(a);
    try no_root.addFile("RULES.toml", "[cells]\nlib = \"lib\"\n");
    err.clearRetainingCapacity();
    try t.expectEqual(command.exit_fail, command.run(.{ .gpa = t.allocator, .out = &out.writer, .err = &err.writer, .tree = no_root.tree() }, &.{ "--cell", "lib" }));
    try t.expect(std.mem.startsWith(u8, err.written(), "buildrules: check-load: "));
}

test "check_load command: streams that refuse every write change no exit code" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: fx.Fixture = undefined;
    try f.init(a, &.{.{ "lib/x.bzl", "X = 1\n" }}, &.{}, "");
    var buf: [0]u8 = undefined;
    var full: std.Io.Writer = .fixed(&buf);
    var err: std.Io.Writer.Allocating = .init(a);
    try t.expectEqual(command.exit_fail, command.run(.{ .gpa = t.allocator, .out = &full, .err = &err.writer, .tree = f.repo.tree() }, &.{ "--cell", "lib" }));
    try t.expectEqual(command.exit_usage, command.run(.{ .gpa = t.allocator, .out = &full, .err = &full, .tree = f.repo.tree() }, &.{}));
}

test "check_load command: each allocation refused in turn ends with `out of memory` and exit 1, or the report" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: fx.Fixture = undefined;
    try f.init(a, &.{.{ "lib/x.bzl", "X = 1\n" }}, &.{}, "");
    var i: usize = 0;
    while (true) : (i += 1) {
        var failing = std.testing.FailingAllocator.init(t.allocator, .{ .fail_index = i });
        var out: std.Io.Writer.Allocating = .init(a);
        var err: std.Io.Writer.Allocating = .init(a);
        const code = command.run(.{ .gpa = failing.allocator(), .out = &out.writer, .err = &err.writer, .tree = f.repo.tree() }, &.{ "--cell", "lib" });
        if (!failing.has_induced_failure) {
            try t.expectEqual(command.exit_ok, code);
            break;
        }
        try t.expectEqual(command.exit_fail, code);
        if (out.written().len == 0) try t.expectEqualStrings("buildrules: check-load: out of memory\n", err.written());
    }
}

test "check_load command: a failure with no place is named by its file, and a writer that runs out fails the report at every length" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const files = [_]corpus.File{
        .{ .file = "c//ok.bzl" },
        .{ .file = "c//x.bzl", .failure = .{ .message = "boom", .place = "c//x.bzl:3:1" } },
        .{ .file = "c//y.bzl", .failure = .{ .message = "gone", .place = "" } },
    };
    // `write` reads the files and the rules of a report, not its session.
    const report: corpus.Report = .{ .files = &files, .rules = &.{ "a_rule", "b_rule" }, .modules = undefined };
    const want = try std.fmt.allocPrint(a, "c//ok.bzl: ok\nc//x.bzl:3:1: boom\nc//y.bzl: gone\nloaded 1/3\n{s}\nrules 2: a_rule b_rule\n", .{try stubsLine(a)});
    var all: std.Io.Writer.Allocating = .init(a);
    try command.write(&all.writer, &report);
    try t.expectEqualStrings(want, all.written());
    for (0..want.len) |n| {
        const buf = try a.alloc(u8, n);
        var w: std.Io.Writer = .fixed(buf);
        try t.expectError(error.WriteFailed, command.write(&w, &report));
    }
}

test "check_load command: each allocation refused in turn, with --cell-dir, ends with `out of memory` and exit 1, or the report" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: fx.Fixture = undefined;
    try f.init(a, &.{}, &ext_files, "");
    var i: usize = 0;
    while (true) : (i += 1) {
        var failing = std.testing.FailingAllocator.init(t.allocator, .{ .fail_index = i });
        var out: std.Io.Writer.Allocating = .init(a);
        var err: std.Io.Writer.Allocating = .init(a);
        const code = command.run(.{ .gpa = failing.allocator(), .out = &out.writer, .err = &err.writer, .tree = f.repo.tree(), .cell_tree = f.ext.tree() }, &.{ "--cell", "ext" });
        try t.expectEqual(command.exit_fail, code);
        if (!failing.has_induced_failure) {
            try t.expect(std.mem.startsWith(u8, out.written(), "ext//a.bzl: ok\next//b.bzl:2:1: "));
            break;
        }
        if (out.written().len == 0) try t.expectEqualStrings("buildrules: check-load: out of memory\n", err.written());
    }
}
