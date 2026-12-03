//! The `starlark` command (cli.zig): `lex` prints the listing of a file, or its error with the file's path; `parse` prints nothing for
//! a file that parses and its error otherwise, in the dialect named; both refuse usage they do not know with exit 2. The test's data
//! (BUCK) is testdata/fstring.bzl, at fstring.bzl in BUILDRULES_TEST_WORK, which is also where the tests write files.

const std = @import("std");
const Allocator = std.mem.Allocator;
const cli = @import("cli.zig");

/// The result of one `cli.run`: its exit code, stdout and stderr.
const Ran = struct { code: u8, out: []const u8, err: []const u8 };

fn run(a: Allocator, argv: []const []const u8) Ran {
    var out: std.Io.Writer.Allocating = .init(a);
    var err: std.Io.Writer.Allocating = .init(a);
    const code = cli.run(a, argv, &out.writer, &err.writer);
    return .{ .code = code, .out = out.written(), .err = err.written() };
}

/// The path of `name` in the work directory, written with `data` first when it is given.
fn file(a: Allocator, name: []const u8, data: ?[]const u8) ![]const u8 {
    const path = try std.fs.path.join(a, &.{ try std.process.getEnvVarOwned(a, "BUILDRULES_TEST_WORK"), name });
    if (data) |d| try std.fs.cwd().writeFile(.{ .sub_path = path, .data = d });
    return path;
}

test "lex prints the listing, the same in every dialect: f-strings are lexed even where the dialect refuses them" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const path = try file(a, "fstring.bzl", null);
    for ([_][]const u8{ "standard", "bzl", "buck" }) |dialect| {
        const r = run(a, &.{ "lex", "--dialect", dialect, path });
        try std.testing.expectEqualStrings(
            \\f-string start                 # f"
            \\f-string expression start '{'  # {
            \\identifier 'x'                 # x
            \\f-string expression end '}'    # }
            \\f-string end                   # "
            \\new line                       #
            \\
        , r.out);
        try std.testing.expectEqualStrings("", r.err);
        try std.testing.expectEqual(@as(u8, 0), r.code);
    }
}

test "the flags and the file may come in any order" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const path = try file(a, "escape_newline.bzl", "a \\\nb");
    const r = run(a, &.{ "lex", path, "--dialect", "bzl" });
    try std.testing.expectEqualStrings(
        \\identifier 'a'  # a
        \\identifier 'b'  # b
        \\new line        #
        \\
    , r.out);
    try std.testing.expectEqual(@as(u8, 0), r.code);
}

test "a lexer error goes to stderr with the file's path, exit 1" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const path = try file(a, "bad.bzl", "x = 1\ny = $\n");
    const r = run(a, &.{ "lex", "--dialect", "buck", path });
    try std.testing.expectEqualStrings("", r.out);
    try std.testing.expectEqualStrings(try std.fmt.allocPrint(a,
        \\error: Parse error: invalid input `$`
        \\ --> {s}:2:5
        \\  |
        \\2 | y = $
        \\  |     ^
        \\
    , .{path}), r.err);
    try std.testing.expectEqual(@as(u8, 1), r.code);
}

test "help prints the usage on stdout, exit 0" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_][]const u8{ "--help", "help" }) |arg| {
        const r = run(a, &.{arg});
        try std.testing.expectEqualStrings(cli.usage, r.out);
        try std.testing.expectEqualStrings("", r.err);
        try std.testing.expectEqual(@as(u8, 0), r.code);
    }
}

test "usage errors name what is wrong, print the usage on stderr, exit 2" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const cases = [_]struct { argv: []const []const u8, why: []const u8 }{
        .{ .argv = &.{}, .why = "no command" },
        .{ .argv = &.{"unparse"}, .why = "unknown command" },
        .{ .argv = &.{"none"}, .why = "unknown command" },
        .{ .argv = &.{ "parse", "f.bzl" }, .why = "--dialect is required" },
        .{ .argv = &.{ "lex", "f.bzl" }, .why = "--dialect is required" },
        .{ .argv = &.{ "lex", "f.bzl", "--dialect" }, .why = "--dialect needs a value" },
        .{ .argv = &.{ "lex", "--dialect", "bxl", "f.bzl" }, .why = "--dialect is standard, bzl or buck" },
        .{ .argv = &.{ "lex", "--dialect", "bzl" }, .why = "no FILE" },
        .{ .argv = &.{ "lex", "--dialect", "bzl", "a.bzl", "b.bzl" }, .why = "more than one FILE" },
        .{ .argv = &.{ "lex", "--verbose", "a.bzl" }, .why = "unknown flag" },
    };
    for (cases) |c| {
        const r = run(a, c.argv);
        try std.testing.expectEqualStrings("", r.out);
        try std.testing.expectEqualStrings(try std.fmt.allocPrint(a, "starlark: {s}\n{s}", .{ c.why, cli.usage }), r.err);
        try std.testing.expectEqual(@as(u8, 2), r.code);
    }
}

test "a file that cannot be read, or is not UTF-8, is an error, exit 1" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const missing = try file(a, "missing.bzl", null);
    var r = run(a, &.{ "lex", "--dialect", "bzl", missing });
    try std.testing.expectEqualStrings(try std.fmt.allocPrint(a, "starlark: cannot read {s}: FileNotFound\n", .{missing}), r.err);
    try std.testing.expectEqual(@as(u8, 1), r.code);
    const latin1 = try file(a, "latin1.bzl", "x = '\xe9'\n");
    r = run(a, &.{ "lex", "--dialect", "bzl", latin1 });
    try std.testing.expectEqualStrings(try std.fmt.allocPrint(a, "starlark: {s} is not UTF-8\n", .{latin1}), r.err);
    try std.testing.expectEqualStrings("", r.out);
    try std.testing.expectEqual(@as(u8, 1), r.code);
}

test "out of memory anywhere is reported, exit 1" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const good = try file(a, "oom_good.bzl", "def f(x):\n    return x\n");
    const bad = try file(a, "oom_bad.bzl", "x = $\n");
    for ([_][]const u8{ good, bad }) |path| {
        var fail_index: usize = 0;
        while (true) : (fail_index += 1) {
            var inner = std.heap.ArenaAllocator.init(std.testing.allocator);
            defer inner.deinit();
            var failing = std.testing.FailingAllocator.init(inner.allocator(), .{ .fail_index = fail_index });
            var out: std.Io.Writer.Allocating = .init(a);
            var err: std.Io.Writer.Allocating = .init(a);
            const code = cli.run(failing.allocator(), &.{ "lex", "--dialect", "bzl", path }, &out.writer, &err.writer);
            if (!failing.has_induced_failure) break;
            try std.testing.expectEqual(@as(u8, 1), code);
            try std.testing.expectEqualStrings("starlark: out of memory\n", err.written());
        }
    }
}

test "output that cannot be written is an error, exit 1" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const good = try file(a, "short_good.bzl", "x = 1\n");
    const bad = try file(a, "short_bad.bzl", "x = $\n");
    var buf: [1024]u8 = undefined;
    var err_buf: [1024]u8 = undefined;
    const listing_len = run(a, &.{ "lex", "--dialect", "bzl", good }).out.len;
    for (0..listing_len) |n| {
        var out = std.Io.Writer.fixed(buf[0..n]);
        var err = std.Io.Writer.fixed(&err_buf);
        try std.testing.expectEqual(@as(u8, 1), cli.run(a, &.{ "lex", "--dialect", "bzl", good }, &out, &err));
        try std.testing.expectEqualStrings("starlark: cannot write the output\n", err.buffered());
    }
    for (0..cli.usage.len) |n| {
        var out = std.Io.Writer.fixed(buf[0..n]);
        var err = std.Io.Writer.fixed(&err_buf);
        try std.testing.expectEqual(@as(u8, 1), cli.run(a, &.{"--help"}, &out, &err));
        try std.testing.expectEqualStrings("starlark: cannot write the output\n", err.buffered());
    }
    // Errors with no room on stderr to say them.
    const latin1 = try file(a, "short_latin1.bzl", "'\xe9'");
    const cases = [_][]const []const u8{
        &.{"unparse"},
        &.{ "lex", "--dialect", "bzl" },
        &.{ "lex", "--dialect", "bzl", try file(a, "short_missing.bzl", null) },
        &.{ "lex", "--dialect", "bzl", latin1 },
    };
    for (cases) |argv| {
        var out = std.Io.Writer.fixed(&buf);
        var err = std.Io.Writer.fixed(err_buf[0..0]);
        try std.testing.expectEqual(@as(u8, 1), cli.run(a, argv, &out, &err));
        try std.testing.expectEqualStrings("", out.buffered());
    }
    const error_len = run(a, &.{ "lex", "--dialect", "bzl", bad }).err.len;
    for (0..error_len) |n| {
        var out = std.Io.Writer.fixed(&buf);
        var err = std.Io.Writer.fixed(err_buf[0..n]);
        try std.testing.expectEqual(@as(u8, 1), cli.run(a, &.{ "lex", "--dialect", "bzl", bad }, &out, &err));
    }
}

test "parse prints nothing for a file that parses, exit 0" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const path = try file(a, "good.bzl", "load(':a.bzl', 'b')\n\ndef f(x, *, y = 1):\n    return [b(z) for z in x if z != y]\n");
    for ([_][]const u8{ "bzl", "standard" }) |dialect| {
        const r = run(a, &.{ "parse", "--dialect", dialect, path });
        try std.testing.expectEqualStrings("", r.out);
        try std.testing.expectEqualStrings(if (std.mem.eql(u8, dialect, "bzl")) "" else try std.fmt.allocPrint(a,
            \\error: * keyword-only-arguments is not allowed in this dialect
            \\ --> {s}:3:10
            \\  |
            \\3 | def f(x, *, y = 1):
            \\  |          ^
            \\
        , .{path}), r.err);
        try std.testing.expectEqual(@as(u8, if (std.mem.eql(u8, dialect, "bzl")) 0 else 1), r.code);
    }
}

test "parse prints the error as a grammar golden's Error: section, with the file's path, on stderr, exit 1" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const path = try file(a, "bad_parse.bzl", "x = 1\n_ = a not b\n");
    const r = run(a, &.{ "parse", "--dialect", "bzl", path });
    try std.testing.expectEqualStrings("", r.out);
    try std.testing.expectEqualStrings(try std.fmt.allocPrint(a,
        \\error: Parse error: unexpected identifier 'b', expected 'in' after 'not'
        \\ --> {s}:2:11
        \\  |
        \\2 | _ = a not b
        \\  |           ^
        \\
    , .{path}), r.err);
    try std.testing.expectEqual(@as(u8, 1), r.code);
    // A def in a BUCK file: the buck dialect refuses it.
    const buck = try file(a, "BUCK", "def f():\n    pass");
    const b = run(a, &.{ "parse", "--dialect", "buck", buck });
    try std.testing.expectEqualStrings(try std.fmt.allocPrint(a,
        \\error: `def` is not allowed in this dialect
        \\ --> {s}:1:1
        \\  |
        \\1 | / def f():
        \\2 | |     pass
        \\  | |________^
        \\
    , .{buck}), b.err);
    try std.testing.expectEqual(@as(u8, 1), b.code);
}

test "parse: out of memory anywhere is reported, exit 1" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const good = try file(a, "parse_oom_good.bzl", "def f(x):\n    return x\n");
    const bad = try file(a, "parse_oom_bad.bzl", "def f(x):\n    return x +\n");
    for ([_][]const u8{ good, bad }) |path| {
        var fail_index: usize = 0;
        while (true) : (fail_index += 1) {
            var inner = std.heap.ArenaAllocator.init(std.testing.allocator);
            defer inner.deinit();
            var failing = std.testing.FailingAllocator.init(inner.allocator(), .{ .fail_index = fail_index });
            var out: std.Io.Writer.Allocating = .init(a);
            var err: std.Io.Writer.Allocating = .init(a);
            const code = cli.run(failing.allocator(), &.{ "parse", "--dialect", "bzl", path }, &out.writer, &err.writer);
            if (!failing.has_induced_failure) break;
            try std.testing.expectEqual(@as(u8, 1), code);
            try std.testing.expectEqualStrings("starlark: out of memory\n", err.written());
        }
    }
}

test "parse: an error with no room on stderr to say it is still exit 1" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const bad = try file(a, "parse_short_bad.bzl", "def f(x):\n    return x +\n");
    var buf: [1024]u8 = undefined;
    const error_len = run(a, &.{ "parse", "--dialect", "bzl", bad }).err.len;
    for (0..error_len) |n| {
        var out = std.Io.Writer.fixed(&buf);
        var err = std.Io.Writer.fixed(buf[0..n]);
        try std.testing.expectEqual(@as(u8, 1), cli.run(a, &.{ "parse", "--dialect", "bzl", bad }, &out, &err));
    }
}
