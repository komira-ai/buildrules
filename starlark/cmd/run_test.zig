//! `starlark run` (cli.zig) and what it predeclares (harness.zig): a file evaluated, `print` on stdout, an error rendered on stderr with
//! exit 1; `--module-dir` for `load`, `--max-steps` and `--max-memory`; `fibonacci` everywhere, `catch`, `matches` and `_freeze` in
//! asserts.star. The test writes its files in BUILDRULES_TEST_WORK, where BUCK puts testdata/lib.star at modules/lib.star.

const std = @import("std");
const Allocator = std.mem.Allocator;
const t = std.testing;
const cli = @import("cli.zig");

const Ran = struct { code: u8, out: []const u8, err: []const u8 };

fn run(a: Allocator, argv: []const []const u8) Ran {
    var out: std.Io.Writer.Allocating = .init(a);
    var err: std.Io.Writer.Allocating = .init(a);
    const code = cli.run(a, argv, &out.writer, &err.writer);
    return .{ .code = code, .out = out.written(), .err = err.written() };
}

/// The path of `name` in the work directory, written with `data`.
fn file(a: Allocator, name: []const u8, data: []const u8) ![]const u8 {
    const path = try std.fs.path.join(a, &.{ try std.process.getEnvVarOwned(a, "BUILDRULES_TEST_WORK"), name });
    if (std.fs.path.dirname(path)) |d| try std.fs.cwd().makePath(d);
    try std.fs.cwd().writeFile(.{ .sub_path = path, .data = data });
    return path;
}

test "run evaluates the file: print writes stdout, exit 0" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const path = try file(a, "ok.bzl", "def f(x):\n    return x * 2\nprint(f(21), fibonacci[:4])\n");
    const r = run(a, &.{ "run", "--dialect", "bzl", path });
    try t.expectEqualStrings("42 [0, 1, 1, 2]\n", r.out);
    try t.expectEqualStrings("", r.err);
    try t.expectEqual(@as(u8, 0), r.code);
}

test "run: an error is rendered on stderr with the file's path and the line, exit 1" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const path = try file(a, "bad.bzl", "x = 1\ny = x // 0\n");
    const r = run(a, &.{ "run", "--dialect", "bzl", path });
    try t.expectEqualStrings(try std.fmt.allocPrint(a,
        \\error: floored division by zero
        \\ --> {s}:2:5
        \\  |
        \\2 | y = x // 0
        \\  |     ^^^^^^
        \\
    , .{path}), r.err);
    try t.expectEqual(@as(u8, 1), r.code);
}

test "run --module-dir: load reads DIR/NAME, and asserts.star gets catch, matches and _freeze" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const dir = try std.fs.path.join(a, &.{ try std.process.getEnvVarOwned(a, "BUILDRULES_TEST_WORK"), "modules" });
    _ = try file(a, "modules/asserts.star",
        \\def check():
        \\    if catch(lambda: 1 // 0) != "floored division by zero":
        \\        fail("catch")
        \\    if catch(lambda: 1) != None:
        \\        fail("catch None")
        \\    if not matches("a.c$", "x\nabc"):
        \\        fail("matches")
        \\    if matches("^b", "abc"):
        \\        fail("matches anchored")
        \\    x = [1]
        \\    _freeze(x)
        \\    if catch(lambda: x.append(2)) != "cannot append to frozen list":
        \\        fail("freeze")
        \\asserts = struct(check = check)
    );
    const main = try file(a, "main.bzl", "load('asserts.star', 'asserts')\nload('lib.star', 'value')\nasserts.check()\nprint(value)\n");
    const r = run(a, &.{ "run", "--dialect", "bzl", "--module-dir", dir, main });
    try t.expectEqualStrings("", r.err);
    try t.expectEqualStrings("5\n", r.out);
    try t.expectEqual(@as(u8, 0), r.code);

    const missing = try file(a, "missing.bzl", "load('nope.star', 'x')\n");
    const r2 = run(a, &.{ "run", "--dialect", "bzl", "--module-dir", dir, missing });
    try t.expect(std.mem.startsWith(u8, r2.err, "error: cannot load nope.star: file nope.star not found\n"));
    try t.expectEqual(@as(u8, 1), r2.code);
    const r3 = run(a, &.{ "run", "--dialect", "bzl", missing });
    try t.expect(std.mem.startsWith(u8, r3.err, "error: cannot load nope.star: this evaluation loads no modules\n"));
}

test "the harness's builtins refuse bad arguments, and catch lets the limits through" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const dir = try std.fs.path.join(a, &.{ try std.process.getEnvVarOwned(a, "BUILDRULES_TEST_WORK"), "harness" });
    _ = try file(a, "harness/asserts.star",
        \\def check():
        \\    for f, want in [
        \\        (lambda: matches(1, "a"), "matches: got int and string, want two strings"),
        \\        (lambda: matches("a", None), "matches: got string and NoneType, want two strings"),
        \\        (lambda: matches("(?i)a", "a"), "matches: the pattern \"(?i)a\" is outside the subset the conformance runner matches (at offset 0)"),
        \\        (lambda: catch(), "catch: missing argument"),
        \\        (lambda: _freeze(), "freeze: missing argument"),
        \\        (lambda: matches("a"), "matches: missing argument"),
        \\    ]:
        \\        got = catch(f)
        \\        if got != want:
        \\            fail("got", got, "want", want)
        \\def spin():
        \\    catch(lambda: [None for i in range(1000000)])
        \\asserts = struct(check = check, spin = spin)
    );
    const ok = try file(a, "harness_ok.bzl", "load('asserts.star', 'asserts')\nasserts.check()\n");
    var r = run(a, &.{ "run", "--dialect", "bzl", "--module-dir", dir, ok });
    try t.expectEqualStrings("", r.err);
    try t.expectEqual(@as(u8, 0), r.code);
    const spin = try file(a, "harness_spin.bzl", "load('asserts.star', 'asserts')\nasserts.spin()\n");
    r = run(a, &.{ "run", "--dialect", "bzl", "--module-dir", dir, "--max-steps", "1000", spin });
    try t.expectEqualStrings("error: evaluation stopped: the step limit (1000) was exceeded\n", r.err);
    try t.expectEqual(@as(u8, 1), r.code);
}

test "run --max-steps and --max-memory stop the evaluation with an error of their own" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const path = try file(a, "loop.bzl", "x = []\nfor i in range(1000000):\n    x.append([i])\n");
    var r = run(a, &.{ "run", "--dialect", "bzl", "--max-steps", "100", path });
    try t.expectEqualStrings("error: evaluation stopped: the step limit (100) was exceeded\n", r.err);
    try t.expectEqual(@as(u8, 1), r.code);
    r = run(a, &.{ "run", "--max-memory", "100000", "--dialect", "bzl", path });
    try t.expectEqualStrings("error: evaluation stopped: the memory limit (100000 bytes) was exceeded\n", r.err);
    try t.expectEqual(@as(u8, 1), r.code);
}

test "run's usage errors: its flags need values and numbers, and the other commands do not take them" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const cases = [_]struct { argv: []const []const u8, why: []const u8 }{
        .{ .argv = &.{ "run", "--dialect", "bzl", "--max-steps", "many", "f.bzl" }, .why = "--max-steps is a number" },
        .{ .argv = &.{ "run", "--dialect", "bzl", "--max-memory", "-1", "f.bzl" }, .why = "--max-memory is a number" },
        .{ .argv = &.{ "run", "--dialect", "bzl", "f.bzl", "--module-dir" }, .why = "--module-dir needs a value" },
        .{ .argv = &.{ "lex", "--dialect", "bzl", "--max-steps", "1", "f.bzl" }, .why = "unknown flag" },
        .{ .argv = &.{ "parse", "--dialect", "bzl", "--module-dir", "d", "f.bzl" }, .why = "unknown flag" },
        .{ .argv = &.{ "run", "--dialect", "bzl" }, .why = "no FILE" },
    };
    for (cases) |c| {
        const r = run(a, c.argv);
        try t.expectEqualStrings(try std.fmt.allocPrint(a, "starlark: {s}\n{s}", .{ c.why, cli.usage }), r.err);
        try t.expectEqual(@as(u8, 2), r.code);
    }
}

test "run: out of memory anywhere is reported, exit 1" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const dir = try std.fs.path.join(a, &.{ try std.process.getEnvVarOwned(a, "BUILDRULES_TEST_WORK"), "oom" });
    _ = try file(a, "oom/asserts.star", "asserts = 1\n");
    const path = try file(a, "oom.bzl", "load('asserts.star', 'asserts')\nprint([asserts])\n");
    var fail_index: usize = 0;
    while (true) : (fail_index += 1) {
        var inner = std.heap.ArenaAllocator.init(t.allocator);
        defer inner.deinit();
        var failing = std.testing.FailingAllocator.init(inner.allocator(), .{ .fail_index = fail_index });
        var out: std.Io.Writer.Allocating = .init(a);
        var err: std.Io.Writer.Allocating = .init(a);
        const code = cli.run(failing.allocator(), &.{ "run", "--dialect", "bzl", "--module-dir", dir, path }, &out.writer, &err.writer);
        if (!failing.has_induced_failure) {
            try t.expectEqualStrings("[1]\n", out.written());
            break;
        }
        try t.expectEqual(@as(u8, 1), code);
        const said = err.written();
        try t.expect(std.mem.eql(u8, said, "starlark: out of memory\n") or std.mem.eql(u8, said, "error: out of memory\n"));
    }
}

test "run: output or errors that cannot be written are an error, exit 1" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const printing = try file(a, "printing.bzl", "print('hello')\n");
    var empty: [0]u8 = .{};
    var big: [4096]u8 = undefined;
    var out = std.Io.Writer.fixed(&empty);
    var err = std.Io.Writer.fixed(&big);
    try t.expectEqual(@as(u8, 1), cli.run(a, &.{ "run", "--dialect", "bzl", printing }, &out, &err));
    try t.expectEqualStrings(try std.fmt.allocPrint(a,
        \\error: print: cannot write the output
        \\ --> {s}:1:1
        \\  |
        \\1 | print('hello')
        \\  | ^^^^^^^^^^^^^^
        \\
    , .{printing}), err.buffered());
    const bad = try file(a, "unwritable.bzl", "1 // 0\n");
    const error_len = run(a, &.{ "run", "--dialect", "bzl", bad }).err.len;
    for (0..error_len) |n| {
        var o = std.Io.Writer.fixed(&big);
        var e = std.Io.Writer.fixed(big[0..n]);
        try t.expectEqual(@as(u8, 1), cli.run(a, &.{ "run", "--dialect", "bzl", bad }, &o, &e));
    }
}

test "run --module-dir: FILE is at the top of DIR's tree, each module is read once, a buck FILE loads .bzl files, and a cycle is refused" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const dir = try std.fs.path.join(a, &.{ try std.process.getEnvVarOwned(a, "BUILDRULES_TEST_WORK"), "tree" });
    _ = try file(a, "tree/defs/rules.bzl", "load(':common.bzl', 'n')\nprint('rules')\ndef double():\n    return n * 2\n");
    _ = try file(a, "tree/defs/common.bzl", "n = 21\n");
    _ = try file(a, "tree/a.bzl", "load('//:b.bzl', 'b')\na = 1\n");
    _ = try file(a, "tree/b.bzl", "load('a.bzl', 'a')\nb = 1\n");
    const buck = try file(a, "BUCK", "load('//defs:rules.bzl', 'double')\nload('defs/rules.bzl', two = 'double')\nprint(double(), two())\n");
    var r = run(a, &.{ "run", "--dialect", "buck", "--module-dir", dir, buck });
    try t.expectEqualStrings("", r.err);
    try t.expectEqualStrings("rules\n42 42\n", r.out);
    try t.expectEqual(@as(u8, 0), r.code);
    const cyclic = try file(a, "cyclic.bzl", "load(':a.bzl', 'a')\n");
    r = run(a, &.{ "run", "--dialect", "bzl", "--module-dir", dir, cyclic });
    try t.expect(std.mem.startsWith(u8, r.err, "error: load cycle: a.bzl -> b.bzl -> a.bzl\n --> b.bzl:1:1\n"));
    try t.expectEqual(@as(u8, 1), r.code);
}

test "the module directory's loader: a file's text, the harness for asserts.star, nothing for a missing file or another cell, and each allocation failing" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const dir = try std.fs.path.join(a, &.{ try std.process.getEnvVarOwned(a, "BUILDRULES_TEST_WORK"), "loader" });
    _ = try file(a, "loader/asserts.star", "x = 1\n");
    _ = try file(a, "loader/sub/lib.star", "value = 5\n");
    var loader: cli.DirLoader = .{ .dir = dir };
    const lib = (try cli.DirLoader.read(&loader, a, .{ .path = "sub/lib.star" })).?;
    try t.expectEqualStrings("value = 5\n", lib.text);
    try t.expect(lib.predeclared == null);
    const asserts = (try cli.DirLoader.read(&loader, a, .{ .path = "asserts.star" })).?;
    try t.expectEqualStrings("x = 1\n", asserts.text);
    try t.expect(asserts.predeclared.?.find("catch") != null);
    try t.expect((try cli.DirLoader.read(&loader, a, .{ .path = "missing.star" })) == null);
    try t.expect((try cli.DirLoader.read(&loader, a, .{ .cell = "other", .path = "asserts.star" })) == null);
    var k: usize = 0;
    while (true) : (k += 1) {
        var failing = std.testing.FailingAllocator.init(a, .{ .fail_index = k });
        const found = cli.DirLoader.read(&loader, failing.allocator(), .{ .path = "asserts.star" });
        if (!failing.has_induced_failure) {
            try t.expect((try found) != null);
            break;
        }
        try t.expectError(error.OutOfMemory, found);
    }
}
