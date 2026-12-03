//! The golden driver (golden.zig): every vendored golden passes it, a golden edited by one character fails it, the checks upstream's
//! `lex_tokens` makes fail when they should, the diff and the report are the exact text documented, the ratchet of expected_goldens.txt
//! holds both ways. The test's data (BUCK) is the goldens at `syntax/`, `grammar/`, `def/` and `fstring/` and expected_goldens.txt, in
//! BUILDRULES_TEST_WORK. The parser's goldens are told apart by their directory, and each is run in its upstream test's dialect. That the
//! goldens are the bytes data/PINS.tsv pins is `pins_unit`'s test, with the rest of the data directory.

const std = @import("std");
const Allocator = std.mem.Allocator;
const golden = @import("golden");
const syntax = @import("starlark_syntax");
const Token = syntax.token.Token;
const Spanned = syntax.lexer.Spanned;

fn work(a: Allocator) ![]const u8 {
    return std.process.getEnvVarOwned(a, "BUILDRULES_TEST_WORK");
}

fn readWork(a: Allocator, name: []const u8) ![]const u8 {
    return std.fs.cwd().readFileAlloc(a, try std.fs.path.join(a, &.{ try work(a), name }), 1 << 24);
}

/// The vendored goldens the driver runs, as paths in the work directory (`<dir>/<name>`), sorted by directory and name: every file of
/// `def/`, `fstring/`, `grammar/` and `syntax/` but the one excluded_syntax.tsv names (`fstring/undeclared_variable`, a resolver error).
fn goldenPaths(a: Allocator) ![]const []const u8 {
    var paths: std.ArrayList([]const u8) = .empty;
    for ([_][]const u8{ "def", "fstring", "grammar", "syntax" }) |d| {
        var dir = try std.fs.cwd().openDir(try std.fs.path.join(a, &.{ try work(a), d }), .{ .iterate = true });
        defer dir.close();
        var names: std.ArrayList([]const u8) = .empty;
        var it = dir.iterate();
        while (try it.next()) |e| {
            if (!std.mem.eql(u8, e.name, "undeclared_variable.err.golden.md")) try names.append(a, try a.dupe(u8, e.name));
        }
        std.mem.sort([]const u8, names.items, {}, lessThan);
        for (names.items) |n| try paths.append(a, try std.fs.path.join(a, &.{ d, n }));
    }
    return paths.items;
}

/// Checks the golden at `path` (a path in the work directory) as the driver checks a file it is given.
fn checkPath(a: Allocator, path: []const u8) !golden.Outcome {
    return golden.checkKind(a, golden.kindOf(path), golden.nameOf(path), try readWork(a, path));
}

fn lessThan(_: void, x: []const u8, y: []const u8) bool {
    return std.mem.lessThan(u8, x, y);
}

/// A golden file of one `Tokens:` block for `program`, as upstream writes it, from the lexer's own listing.
fn tokensGolden(a: Allocator, program: []const u8) ![]const u8 {
    var out: std.Io.Writer.Allocating = .init(a);
    const tokens = (try syntax.listing.lexAll(a, program)).tokens;
    try out.writer.print("{s}Program:\n{s}\n\nTokens:\n", .{ golden.header, program });
    try syntax.listing.writeListing(a, &out.writer, program, tokens);
    return std.mem.concat(a, u8, &.{ syntax.listing.trimEnd(out.written()), "\n" });
}

test "every vendored golden passes the driver" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for (try goldenPaths(a)) |path| {
        const outcome = try checkPath(a, path);
        if (!outcome.pass) std.debug.print("{s} FAIL\n{s}", .{ path, outcome.detail });
        try std.testing.expect(outcome.pass);
    }
}

test "a golden edited by one character, at any position, fails the driver" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_][]const u8{
        "syntax/escape_newline.golden",
        "syntax/int_lit.fail.golden",
        "grammar/error_missing_else.golden",
        "def/star_star.golden",
        "fstring/invalid_conversion_missing.err.golden.md",
    }) |name| {
        const text = try readWork(a, name);
        const edited = try a.dupe(u8, text);
        for (0..text.len) |i| {
            edited[i] = if (text[i] == 'x') 'y' else 'x';
            const outcome = try golden.checkKind(a, golden.kindOf(name), golden.nameOf(name), edited);
            if (outcome.pass) std.debug.print("{s} with byte {d} edited passes\n", .{ name, i });
            try std.testing.expect(!outcome.pass);
            try std.testing.expect(outcome.detail.len > 0);
            edited[i] = text[i];
        }
    }
}

test "a changed line of a listing is shown as the golden's line and the lexer's, with the golden's line numbers" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const text = try std.mem.replaceOwned(u8, a, try readWork(a, "syntax/escape_newline.golden"), "identifier 'b'", "identifier 'c'");
    const outcome = try golden.check(a, text);
    try std.testing.expect(!outcome.pass);
    try std.testing.expectEqualStrings(
        \\  the lexer's output differs from the golden file (- golden, + lexer; golden line numbers):
        \\  -  13 | identifier 'c'  # b
        \\  +  14 | identifier 'b'  # b
        \\
    , outcome.detail);
}

test "a line the golden lacks, or has in excess, is a + or a - line" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const text = try readWork(a, "syntax/escape_newline.golden");
    const missing = try std.mem.replaceOwned(u8, a, text, "identifier 'b'  # b\n", "");
    try std.testing.expectEqualStrings(
        \\  the lexer's output differs from the golden file (- golden, + lexer; golden line numbers):
        \\  +  13 | identifier 'b'  # b
        \\
    , (try golden.check(a, missing)).detail);
    const extra = try std.mem.concat(a, u8, &.{ text, "more\n" });
    try std.testing.expectEqualStrings(
        \\  the lexer's output differs from the golden file (- golden, + lexer; golden line numbers):
        \\  -  15 | more
        \\
    , (try golden.check(a, extra)).detail);
}

test "a file that is not a golden fails with the reason, and nothing else" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const cases = [_][2][]const u8{
        .{ "Program:\nx\n\nTokens:\n", "  the file does not start with the generated-file header of upstream's golden tests\n" },
        .{ golden.header ++ "Tokens:\nx\n", "  block 1: expected `Program:` where the text is `Tokens:`\n" },
        .{ golden.header ++ "Tokens:", "  block 1: expected `Program:` where the text is `Tokens:`\n" },
        .{ golden.header ++ "Program:\nx\n", "  block 1: a program with no `Tokens:` or `Error:` section after it\n" },
        .{ golden.header ++ "Program:\nx", "  block 1: a program with no `Tokens:` or `Error:` section after it\n" },
    };
    for (cases) |c| {
        const outcome = try golden.check(a, c[0]);
        try std.testing.expect(!outcome.pass);
        try std.testing.expectEqualStrings(c[1], outcome.detail);
    }
}

test "a Tokens block whose program fails to lex, and an Error block whose program lexes, fail" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const fails = golden.header ++ "Program:\n'abc\n\nTokens:\nstring literal \"abc\"  # 'abc\nnew line              #\n";
    const outcome = try golden.check(a, fails);
    try std.testing.expect(!outcome.pass);
    try std.testing.expect(std.mem.indexOf(u8, outcome.detail, " | Error:\n") != null);
    const lexes = golden.header ++ "Program:\nabc\n\nError:\nerror: Parse error: invalid input `abc`\n";
    try std.testing.expect(!(try golden.check(a, lexes)).pass);
    // A block that names both sections is the one whose marker comes first.
    const with_error_text = try std.mem.concat(a, u8, &.{ try tokensGolden(a, "abc"), "\nError:\nx\n" });
    try std.testing.expect(!(try golden.check(a, with_error_text)).pass);
}

test "a golden made from the lexer's own listing passes, with several Error blocks too" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try std.testing.expect((try golden.check(a, try tokensGolden(a, "def f(x):\n  return x # c\n"))).pass);
    const errors = golden.header ++
        "Program:\n$\n\nError:\nerror: Parse error: invalid input `$`\n --> x:1:1\n  |\n1 | $\n  | ^\n\n\n" ++
        "Program:\n?\n\nError:\nerror: Parse error: invalid input `?`\n --> x:1:1\n  |\n1 | ?\n  | ^\n";
    const outcome = try golden.check(a, errors);
    if (!outcome.pass) std.debug.print("{s}", .{outcome.detail});
    try std.testing.expect(outcome.pass);
}

test "a Tokens block followed by more blocks passes, and a block after it is checked" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const mixed = try mixedGolden(a, "x");
    try std.testing.expect(std.mem.indexOf(u8, mixed, "\n\nProgram:\nx $\n\nError:\nerror: Parse error: invalid input `$`\n") != null);
    const outcome = try golden.check(a, mixed);
    if (!outcome.pass) std.debug.print("{s}", .{outcome.detail});
    try std.testing.expect(outcome.pass);
    // The second block's error rendered wrong: the comparison of the whole file fails.
    const wrong = try std.mem.replaceOwned(u8, a, mixed, "`$`", "`?`");
    try std.testing.expect(!(try golden.check(a, wrong)).pass);
}

test "a program whose tokens change with \\r\\n newlines fails, as upstream's lex_tokens does" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // A raw string keeps the \r of a \r\n after a backslash: the string's value changes.
    const changed = try golden.check(a, try tokensGolden(a, "r'''a\\\nb'''"));
    try std.testing.expect(!changed.pass);
    try std.testing.expect(std.mem.startsWith(u8, changed.detail, "  block 1: with \\r\\n newlines token 1 is string literal "));
    // A one-line raw string with a backslash before its \r\n is unfinished.
    const fails = try golden.check(a, try tokensGolden(a, "r'a\\\nb'"));
    try std.testing.expect(!fails.pass);
    try std.testing.expect(std.mem.startsWith(u8, fails.detail, "  block 1: with \\r\\n newlines the program fails to lex: "));
}

fn spanned(begin: usize, token: Token, end: usize) Spanned {
    return .{ .begin = begin, .token = token, .end = end };
}

test "the tokens of every golden program have spans in order, as upstream's lex_tokens checks" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var programs: usize = 0;
    for (try goldenPaths(a)) |path| {
        if (golden.kindOf(path) != .lexer) continue;
        var rest = try readWork(a, path);
        while (std.mem.indexOf(u8, rest, "Program:\n")) |pos| {
            rest = rest[pos + "Program:\n".len ..];
            const tokens_at = std.mem.indexOf(u8, rest, "\n\nTokens:\n") orelse rest.len;
            const error_at = std.mem.indexOf(u8, rest, "\n\nError:\n") orelse rest.len;
            const program = rest[0..@min(tokens_at, error_at)];
            switch (try syntax.listing.lexAll(a, program)) {
                .failure => {},
                .tokens => |tokens| {
                    var end: usize = 0;
                    for (tokens) |t| {
                        try std.testing.expect(t.begin >= end and t.end >= t.begin);
                        end = t.end;
                    }
                },
            }
            programs += 1;
        }
    }
    try std.testing.expect(programs > 0);
}

test "with \\r\\n newlines, a different token or a different number of tokens is reported" {
    var buf: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer buf.deinit();
    const lf = [_]Spanned{ spanned(0, .{ .identifier = "a" }, 1), spanned(1, .newline, 2) };
    const same = [_]Spanned{ spanned(0, .{ .identifier = "a" }, 1), spanned(1, .newline, 3) };
    const changed = [_]Spanned{ spanned(0, .{ .identifier = "b" }, 1), spanned(1, .newline, 3) };
    const fewer = [_]Spanned{spanned(0, .{ .identifier = "a" }, 1)};
    try golden.checkCrlf(&lf, &same, 0, &buf.writer);
    try std.testing.expectEqualStrings("", buf.written());
    try golden.checkCrlf(&lf, &changed, 0, &buf.writer);
    try std.testing.expectEqualStrings("  block 1: with \\r\\n newlines token 1 is identifier 'b', not identifier 'a'\n", buf.written());
    buf.clearRetainingCapacity();
    try golden.checkCrlf(&lf, &fewer, 1, &buf.writer);
    try std.testing.expectEqualStrings("  block 2: with \\r\\n newlines the program lexes to 1 tokens, not 2\n", buf.written());
    // Into a writer with no room, each report is a write failure.
    var empty: [0]u8 = undefined;
    var none = std.Io.Writer.fixed(&empty);
    try std.testing.expectError(error.WriteFailed, golden.checkCrlf(&lf, &changed, 0, &none));
    try std.testing.expectError(error.WriteFailed, golden.checkCrlf(&lf, &fewer, 0, &none));
}

test "two tokens are the same when their kind and value are" {
    const same = [_]Token{
        .{ .comment = "c" },
        .{ .identifier = "i" },
        .{ .string = "s" },
        .{ .bytes = "b" },
        .{ .fstring_text = "t" },
        .{ .keyword = .def },
        .{ .symbol = .comma },
        .{ .fstring_start = .double },
        .{ .float = 1.5 },
        .{ .int = .{ .small = 7 } },
        .{ .int = .{ .big = "99999999999" } },
        .indent,
        .dedent,
        .newline,
        .fstring_expr_start,
        .fstring_expr_end,
        .fstring_bang,
        .fstring_end,
    };
    for (same) |t| try std.testing.expect(golden.sameToken(t, t));
    const different = [_][2]Token{
        .{ .{ .comment = "c" }, .{ .comment = "d" } },
        .{ .{ .identifier = "i" }, .{ .identifier = "j" } },
        .{ .{ .string = "s" }, .{ .string = "t" } },
        .{ .{ .bytes = "b" }, .{ .bytes = "c" } },
        .{ .{ .fstring_text = "t" }, .{ .fstring_text = "u" } },
        .{ .{ .keyword = .def }, .{ .keyword = .@"if" } },
        .{ .{ .symbol = .comma }, .{ .symbol = .colon } },
        .{ .{ .fstring_start = .double }, .{ .fstring_start = .single } },
        .{ .{ .float = 1.5 }, .{ .float = 2.5 } },
        .{ .{ .int = .{ .small = 7 } }, .{ .int = .{ .small = 8 } } },
        .{ .{ .int = .{ .small = 7 } }, .{ .int = .{ .big = "7" } } },
        .{ .{ .int = .{ .big = "7" } }, .{ .int = .{ .small = 7 } } },
        .{ .{ .int = .{ .big = "99999999999" } }, .{ .int = .{ .big = "99999999998" } } },
        .{ .indent, .dedent },
        .{ .{ .string = "s" }, .{ .bytes = "s" } },
    };
    for (different) |p| try std.testing.expect(!golden.sameToken(p[0], p[1]));
}

test "every allocation failure while checking a golden, passing or failing, is returned" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const text = try readWork(a, "syntax/escape_newline.golden");
    const texts = [_][]const u8{
        text,
        try std.mem.replaceOwned(u8, a, text, "'b'", "'c'"),
        try tokensGolden(a, "r'''a\\\nb'''"),
        try tokensGolden(a, "r'a\\\nb'"),
        try readWork(a, "syntax/int_lit.fail.golden"),
        "not a golden",
        golden.header ++ "Tokens:\n",
        golden.header ++ "Program:\nx\n",
    };
    for (texts) |t| {
        var fail_index: usize = 0;
        while (true) : (fail_index += 1) {
            var inner = std.heap.ArenaAllocator.init(std.testing.allocator);
            defer inner.deinit();
            var failing = std.testing.FailingAllocator.init(inner.allocator(), .{ .fail_index = fail_index });
            if (golden.check(failing.allocator(), t)) |_| {
                try std.testing.expect(!failing.has_induced_failure);
                break;
            } else |e| try std.testing.expectEqual(error.OutOfMemory, e);
        }
    }
}

/// A golden file of `Error:` blocks for `programs` (each must fail to lex), as upstream writes it, from the lexer's own errors.
fn errorGolden(a: Allocator, programs: []const []const u8) ![]const u8 {
    var out: std.Io.Writer.Allocating = .init(a);
    try out.writer.writeAll(golden.header);
    for (programs, 0..) |program, i| {
        if (i > 0) try out.writer.writeByte('\n');
        const f = (try syntax.listing.lexAll(a, program)).failure;
        try out.writer.print("Program:\n{s}\n\nError:\n", .{program});
        try syntax.diagnostic.render(a, &out.writer, "x", program, f.begin, f.end, try std.fmt.allocPrint(a, "{f}", .{f}));
        try out.writer.writeAll("\n\n");
    }
    return std.mem.concat(a, u8, &.{ syntax.listing.trimEnd(out.written()), "\n" });
}

/// A golden of three blocks for the program `name` (which lexes): its `Tokens:` block, the `Error:` block of `name $`, and its `Tokens:`
/// block again, as the driver writes a file of several blocks.
fn mixedGolden(a: Allocator, name: []const u8) ![]const u8 {
    const listed = try tokensGolden(a, name);
    // A listing's last line, the final newline's, ends in `# ` before a later block; only the file's last line is trimmed.
    const middle = try std.mem.concat(a, u8, &.{ listed[0 .. listed.len - 1], " \n" });
    const errors = try errorGolden(a, &.{try std.mem.concat(a, u8, &.{ name, " $" })});
    return std.mem.concat(a, u8, &.{ middle, "\n", errors[golden.header.len..], "\n\n", listed[golden.header.len..] });
}

/// `text` without the line that holds `needle`.
fn dropLine(a: Allocator, text: []const u8, needle: []const u8) ![]const u8 {
    const found = std.mem.indexOf(u8, text, needle).?;
    const start = (std.mem.lastIndexOfScalar(u8, text[0..found], '\n') orelse 0) + 1;
    const end = std.mem.indexOfScalarPos(u8, text, found, '\n').? + 1;
    return std.mem.concat(a, u8, &.{ text[0..start], text[end..] });
}

test "every allocation failure while checking goldens of each length, passing or failing, is returned" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // Programs of each length up to past where the texts in memory grow: each write of `check` is, for some length, the one that grows.
    for (0..160) |k| {
        const pad = try a.alloc(u8, k);
        @memset(pad, 'a');
        const name = try std.mem.concat(a, u8, &.{ "x", pad });
        const tokens = try tokensGolden(a, name);
        const texts = [_][]const u8{
            tokens,
            try std.mem.replaceOwned(u8, a, tokens, "identifier 'x", "identifier 'y"),
            try errorGolden(a, &.{ try std.mem.concat(a, u8, &.{ name, " $" }), try std.mem.concat(a, u8, &.{ name, " ?" }) }),
            try tokensGolden(a, try std.mem.concat(a, u8, &.{ "r'''", pad, "\\\nb'''" })),
            try tokensGolden(a, try std.mem.concat(a, u8, &.{ "r'", pad, "\\\nb'" })),
            try mixedGolden(a, name),
            // A listing line the golden lacks: the diff has a `+` line alone.
            try dropLine(a, try tokensGolden(a, try std.mem.concat(a, u8, &.{ name, " z" })), "identifier 'z'"),
        };
        for (texts) |t| {
            var fail_index: usize = 0;
            while (true) : (fail_index += 1) {
                var inner = std.heap.ArenaAllocator.init(std.testing.allocator);
                defer inner.deinit();
                var failing = std.testing.FailingAllocator.init(inner.allocator(), .{ .fail_index = fail_index });
                if (golden.check(failing.allocator(), t)) |_| {
                    try std.testing.expect(!failing.has_induced_failure);
                    break;
                } else |e| try std.testing.expectEqual(error.OutOfMemory, e);
            }
        }
    }
}

/// The result of one `golden.run`: its exit code, stdout and stderr.
const Ran = struct { code: u8, out: []const u8, err: []const u8 };

fn run(a: Allocator, argv: []const []const u8) Ran {
    var out: std.Io.Writer.Allocating = .init(a);
    var err: std.Io.Writer.Allocating = .init(a);
    const code = golden.run(a, argv, &out.writer, &err.writer);
    return .{ .code = code, .out = out.written(), .err = err.written() };
}

/// A new directory `name` in the work directory, with `files` (name, text) in it; its path.
fn scratch(a: Allocator, name: []const u8, files: []const [2][]const u8) ![]const u8 {
    const dir = try std.fs.path.join(a, &.{ try work(a), name });
    try std.fs.cwd().makePath(dir);
    for (files) |f| try std.fs.cwd().writeFile(.{ .sub_path = try std.fs.path.join(a, &.{ dir, f[0] }), .data = f[1] });
    return dir;
}

fn at(a: Allocator, dir: []const u8, name: []const u8) []const u8 {
    return std.fs.path.join(a, &.{ dir, name }) catch unreachable;
}

test "the vendored goldens all pass and are all listed: goldens N/N, exit 0, and --out holds the report" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const w = try work(a);
    const paths = try goldenPaths(a);
    var argv: std.ArrayList([]const u8) = .empty;
    const report = at(a, try scratch(a, "run_all", &.{}), "report.txt");
    try argv.appendSlice(a, &.{ "--expected", at(a, w, "expected_goldens.txt"), "--out", report });
    var want: std.Io.Writer.Allocating = .init(a);
    for (paths) |path| {
        try argv.append(a, at(a, w, path));
        try want.writer.print("{s} PASS\n", .{std.fs.path.basename(path)});
    }
    try want.writer.print("goldens {d}/{d}\n", .{ paths.len, paths.len });
    const r = run(a, argv.items);
    try std.testing.expectEqualStrings(want.written(), r.out);
    try std.testing.expectEqualStrings(try std.fmt.allocPrint(a, "goldens {d}/{d}\n", .{ paths.len, paths.len }), r.err);
    try std.testing.expectEqual(@as(u8, 0), r.code);
    try std.testing.expectEqualStrings(want.written(), try std.fs.cwd().readFileAlloc(a, report, 1 << 20));
}

test "the ratchet: a passing golden not listed, a listed golden that fails, and a listed name not given are each an error" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const good = try readWork(a, "syntax/escape_newline.golden");
    const bad = try std.mem.replaceOwned(u8, a, good, "'b'", "'c'");
    const dir = try scratch(a, "ratchet", &.{
        .{ "good.golden", good },
        .{ "bad.golden", bad },
        .{ "none.txt", "# nothing passes yet\n\n" },
        .{ "both.txt", " good.golden\r\nbad.golden\nghost.golden\n" },
        .{ "good.txt", "good.golden\n" },
    });
    const listed_none = at(a, dir, "none.txt");
    var r = run(a, &.{ "--expected", listed_none, at(a, dir, "good.golden") });
    try std.testing.expectEqual(@as(u8, 1), r.code);
    try std.testing.expectEqualStrings("good.golden PASS\ngoldens 1/1\n", r.out);
    try std.testing.expectEqualStrings(try std.fmt.allocPrint(a, "golden: good.golden passes and is not in {s}: add it\ngoldens 1/1\n", .{listed_none}), r.err);

    const listed_both = at(a, dir, "both.txt");
    r = run(a, &.{ "--expected", listed_both, at(a, dir, "good.golden"), at(a, dir, "bad.golden") });
    try std.testing.expectEqual(@as(u8, 1), r.code);
    try std.testing.expectEqualStrings(
        \\good.golden PASS
        \\bad.golden FAIL
        \\  the lexer's output differs from the golden file (- golden, + lexer; golden line numbers):
        \\  -  13 | identifier 'c'  # b
        \\  +  14 | identifier 'b'  # b
        \\goldens 1/2
        \\
    , r.out);
    try std.testing.expectEqualStrings(try std.fmt.allocPrint(a,
        \\golden: bad.golden is in {0s} and fails
        \\golden: {0s} names ghost.golden, which is not among the golden files given
        \\goldens 1/2
        \\
    , .{listed_both}), r.err);

    r = run(a, &.{ "--expected", listed_none, at(a, dir, "bad.golden") });
    try std.testing.expectEqual(@as(u8, 0), r.code);
    try std.testing.expectEqualStrings("goldens 0/1\n", r.err);

    r = run(a, &.{ at(a, dir, "good.golden"), "--expected", at(a, dir, "good.txt") });
    try std.testing.expectEqual(@as(u8, 0), r.code);
}

test "usage errors exit 2 with the usage, and an unreadable file or report exits 1" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const dir = try scratch(a, "usage", &.{ .{ "list.txt", "" }, .{ "g.golden", try readWork(a, "syntax/escape_newline.golden") } });
    const usage_cases = [_]struct { argv: []const []const u8, why: []const u8 }{
        .{ .argv = &.{}, .why = "--expected is required" },
        .{ .argv = &.{"x.golden"}, .why = "--expected is required" },
        .{ .argv = &.{"--expected"}, .why = "--expected needs a value" },
        .{ .argv = &.{ "--expected", "list.txt", "--out" }, .why = "--out needs a value" },
        .{ .argv = &.{ "--expected", "list.txt" }, .why = "no golden file given" },
        .{ .argv = &.{ "--expected", "list.txt", "--verbose", "x.golden" }, .why = "unknown flag --verbose" },
    };
    for (usage_cases) |c| {
        const r = run(a, c.argv);
        try std.testing.expectEqual(@as(u8, 2), r.code);
        try std.testing.expectEqualStrings("", r.out);
        try std.testing.expectEqualStrings(try std.fmt.allocPrint(a, "golden: {s}\n{s}", .{ c.why, golden.usage }), r.err);
    }
    const missing = at(a, dir, "missing.txt");
    var r = run(a, &.{ "--expected", missing, at(a, dir, "g.golden") });
    try std.testing.expectEqual(@as(u8, 1), r.code);
    try std.testing.expectEqualStrings(try std.fmt.allocPrint(a, "golden: cannot read {s}: FileNotFound\n", .{missing}), r.err);

    const list = at(a, dir, "list.txt");
    r = run(a, &.{ "--expected", list, missing });
    try std.testing.expectEqual(@as(u8, 1), r.code);
    try std.testing.expectEqualStrings(try std.fmt.allocPrint(a, "golden: cannot read {s}: FileNotFound\n", .{missing}), r.err);

    const nowhere = at(a, dir, "no/such/dir/report.txt");
    r = run(a, &.{ "--expected", list, "--out", nowhere, at(a, dir, "g.golden") });
    try std.testing.expectEqual(@as(u8, 1), r.code);
    try std.testing.expectEqualStrings(try std.fmt.allocPrint(a, "golden: g.golden passes and is not in {s}: add it\ngoldens 1/1\ngolden: cannot write {s}: FileNotFound\n", .{ list, nowhere }), r.err);
}

test "out of memory anywhere in the command is reported, exit 1" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const text = try readWork(a, "syntax/escape_newline.golden");
    const bad = try std.mem.replaceOwned(u8, a, text, "'b'", "'c'");
    // File names of each length: each write of the report and the problems is, for some length, the one that grows them.
    for (0..80) |k| {
        const pad = try a.alloc(u8, k);
        @memset(pad, 'g');
        const good_name = try std.mem.concat(a, u8, &.{ pad, "good.golden" });
        const bad_name = try std.mem.concat(a, u8, &.{ pad, "bad.golden" });
        const dir = try scratch(a, try std.fmt.allocPrint(a, "oom{d}", .{k}), &.{
            .{ good_name, text },
            .{ bad_name, bad },
            .{ "good.txt", try std.mem.concat(a, u8, &.{ good_name, "\n" }) },
            .{ "bad.txt", try std.mem.concat(a, u8, &.{ bad_name, "\nghost.golden\n" }) },
        });
        const argvs = [_][]const []const u8{
            &.{ "--expected", at(a, dir, "good.txt"), at(a, dir, good_name) },
            &.{ "--expected", at(a, dir, "bad.txt"), at(a, dir, good_name), at(a, dir, bad_name) },
        };
        for (argvs) |argv| {
            var fail_index: usize = 0;
            while (true) : (fail_index += 1) {
                var inner = std.heap.ArenaAllocator.init(std.testing.allocator);
                defer inner.deinit();
                var failing = std.testing.FailingAllocator.init(inner.allocator(), .{ .fail_index = fail_index });
                var err: std.Io.Writer.Allocating = .init(a);
                var out: std.Io.Writer.Allocating = .init(a);
                const code = golden.run(failing.allocator(), argv, &out.writer, &err.writer);
                if (!failing.has_induced_failure) break;
                try std.testing.expectEqual(@as(u8, 1), code);
                try std.testing.expectEqualStrings("golden: out of memory\n", err.written());
            }
        }
    }
}

test "a report that cannot be written is an error, exit 1" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const dir = try scratch(a, "short", &.{ .{ "list.txt", "g.golden\n" }, .{ "g.golden", try readWork(a, "syntax/escape_newline.golden") } });
    const argv = [_][]const u8{ "--expected", at(a, dir, "list.txt"), at(a, dir, "g.golden") };
    const report = "g.golden PASS\ngoldens 1/1\n";
    var buf: [64]u8 = undefined;
    var err_buf: [4096]u8 = undefined;
    // stdout too short for the report, then stderr too short for its summary.
    for (0..report.len) |n| {
        var out = std.Io.Writer.fixed(buf[0..n]);
        var err = std.Io.Writer.fixed(&err_buf);
        try std.testing.expectEqual(@as(u8, 1), golden.run(a, &argv, &out, &err));
        try std.testing.expectEqualStrings("golden: cannot write the report\n", err.buffered());
    }
    for (0.."goldens 1/1\n".len) |n| {
        var out = std.Io.Writer.fixed(&buf);
        var err = std.Io.Writer.fixed(err_buf[0..n]);
        try std.testing.expectEqual(@as(u8, 1), golden.run(a, &argv, &out, &err));
    }
    // A report that cannot be written to its file, with stderr too short for each part of what it says.
    const nowhere = at(a, dir, "no/such/dir/report.txt");
    const out_argv = [_][]const u8{ "--expected", at(a, dir, "list.txt"), "--out", nowhere, at(a, dir, "g.golden") };
    const said = blk: {
        var out = std.Io.Writer.fixed(&buf);
        var err = std.Io.Writer.fixed(&err_buf);
        try std.testing.expectEqual(@as(u8, 1), golden.run(a, &out_argv, &out, &err));
        break :blk err.end;
    };
    for (0..said) |n| {
        var out = std.Io.Writer.fixed(&buf);
        var err = std.Io.Writer.fixed(err_buf[0..n]);
        try std.testing.expectEqual(@as(u8, 1), golden.run(a, &out_argv, &out, &err));
    }
    // A usage error, a ratchet problem and an unreadable file, with no room on stderr to say so.
    const unlisted = [_][]const u8{ "--expected", at(a, dir, "g.golden"), at(a, dir, "g.golden") };
    const unreadable = [_][]const u8{ "--expected", at(a, dir, "missing.txt"), at(a, dir, "g.golden") };
    for ([_][]const []const u8{ &.{}, &.{"--expected"}, &.{ "--expected", "x", "--bad" }, &.{ "--expected", "x" }, &unlisted, &unreadable }) |v| {
        var out = std.Io.Writer.fixed(&buf);
        var err = std.Io.Writer.fixed(err_buf[0..0]);
        try std.testing.expectEqual(@as(u8, 1), golden.run(a, v, &out, &err));
    }
}

test "a golden's kind is its directory's name, any other directory a lexer golden; its name drops .golden or .err.golden.md" {
    try std.testing.expectEqual(golden.Kind.grammar, golden.kindOf("a/b/grammar/x.golden"));
    try std.testing.expectEqual(golden.Kind.def, golden.kindOf("def/x.golden"));
    try std.testing.expectEqual(golden.Kind.fstring, golden.kindOf("fstring/x.err.golden.md"));
    try std.testing.expectEqual(golden.Kind.lexer, golden.kindOf("syntax/x.golden"));
    try std.testing.expectEqual(golden.Kind.lexer, golden.kindOf("x.golden"));
    try std.testing.expectEqual(golden.Kind.lexer, golden.kindOf("grammar"));
    try std.testing.expectEqualStrings("lambda", golden.nameOf("grammar/lambda.golden"));
    try std.testing.expectEqualStrings("escape", golden.nameOf("fstring/escape.err.golden.md"));
    try std.testing.expectEqualStrings("int_lit.fail", golden.nameOf("int_lit.fail.golden"));
    try std.testing.expectEqualStrings("notes.txt", golden.nameOf("a/notes.txt"));
}

test "each parser golden's dialect: all options, but for the gates its upstream test turns off" {
    const Dialect = syntax.dialect.Dialect;
    try std.testing.expectEqualDeep(Dialect.all_options, golden.grammarDialect("error_bad_def"));
    var d = Dialect.all_options;
    d.enable_types = .disable;
    try std.testing.expectEqualDeep(d, golden.grammarDialect("ellipsis"));
    d = Dialect.all_options;
    d.enable_lambda = false;
    try std.testing.expectEqualDeep(d, golden.grammarDialect("lambda"));
    d = Dialect.all_options;
    d.enable_def = false;
    try std.testing.expectEqualDeep(d, golden.grammarDialect("top_level_def"));
    d = Dialect.all_options;
    d.enable_top_level_stmt = false;
    try std.testing.expectEqualDeep(d, golden.grammarDialect("top_level_statements"));
    try std.testing.expectEqualDeep(Dialect.standard, golden.defDialect("named_only_in_standard_dialect_def"));
    try std.testing.expectEqualDeep(Dialect.all_options, golden.defDialect("star_star"));
    for (golden.fstring_cases) |c| {
        const want = if (std.mem.eql(u8, c.name, "not_enabled")) Dialect.standard else Dialect.all_options;
        try std.testing.expectEqualDeep(want, c.dialect);
    }
}

test "a def golden without its program and error line, and an f-string golden with no program, are malformed" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const no_error = golden.header ++ "Program:\ndef f(): pass\n";
    const no_program = golden.header ++ "Error: x\n";
    for ([_][]const u8{ no_error, no_program }) |t| {
        const outcome = try golden.checkKind(a, .def, "dup_name", t);
        try std.testing.expect(!outcome.pass);
        try std.testing.expectEqualStrings("  expected `Program:`, the program, and `Error: ` on the line of the error\n", outcome.detail);
    }
    const unknown = try golden.checkKind(a, .fstring, "nothing_here", golden.header ++ "error: x\n");
    try std.testing.expect(!unknown.pass);
    try std.testing.expectEqualStrings("  nothing_here: no program for this golden in fstring_cases\n", unknown.detail);
    const headless = try golden.checkKind(a, .grammar, "lambda", "Program:\nx\n");
    try std.testing.expect(!headless.pass);
    try std.testing.expectEqualStrings("  the file does not start with the generated-file header of upstream's golden tests\n", headless.detail);
}

test "a parser golden whose program parses fails, the diff saying so" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const parses = golden.header ++ "Program:\nx = 1\n\nError:\nerror: something\n";
    const outcome = try golden.checkKind(a, .grammar, "error_bad_def", parses);
    try std.testing.expect(!outcome.pass);
    try std.testing.expect(std.mem.indexOf(u8, outcome.detail, "(the program parses, with no error)") != null);
    const def_parses = golden.header ++ "Program:\ndef f(): pass\n\nError: error: something\n";
    const def_outcome = try golden.checkKind(a, .def, "dup_name", def_parses);
    try std.testing.expect(!def_outcome.pass);
    try std.testing.expect(std.mem.indexOf(u8, def_outcome.detail, "(the program parses, with no error)") != null);
}

/// Checking `text` as a golden of `kind` named `name`, with each of its allocations failing in turn, returns `error.OutOfMemory`.
fn expectKindAllocationFailures(kind: golden.Kind, name: []const u8, text: []const u8) !void {
    var fail_index: usize = 0;
    while (true) : (fail_index += 1) {
        var inner = std.heap.ArenaAllocator.init(std.testing.allocator);
        defer inner.deinit();
        var failing = std.testing.FailingAllocator.init(inner.allocator(), .{ .fail_index = fail_index });
        if (golden.checkKind(failing.allocator(), kind, name, text)) |_| {
            try std.testing.expect(!failing.has_induced_failure);
            break;
        } else |e| try std.testing.expectEqual(error.OutOfMemory, e);
    }
}

test "every allocation failure while checking a grammar golden, passing, failing or malformed, is returned" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const text = try readWork(a, "grammar/error_call_arguments.golden");
    try expectKindAllocationFailures(.grammar, "error_call_arguments", text);
    try expectKindAllocationFailures(.grammar, "error_call_arguments", try std.mem.replaceOwned(u8, a, text, "error:", "errors:"));
    try expectKindAllocationFailures(.grammar, "lambda", "Program:\nx\n");
    try expectKindAllocationFailures(.grammar, "lambda", golden.header ++ "Error:\n");
}

test "every allocation failure while checking a def golden, passing, failing or malformed, is returned" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const text = try readWork(a, "def/dup_name.golden");
    try expectKindAllocationFailures(.def, "dup_name", text);
    try expectKindAllocationFailures(.def, "dup_name", try std.mem.replaceOwned(u8, a, text, "error:", "errors:"));
    try expectKindAllocationFailures(.def, "dup_name", golden.header ++ "Program:\ndef f(): pass\n\nError: error: x\n");
    try expectKindAllocationFailures(.def, "dup_name", golden.header ++ "Program:\ndef f(): pass\n");
}

test "every allocation failure while checking an f-string golden, passing, failing or with no program, is returned" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const text = try readWork(a, "fstring/escape.err.golden.md");
    try expectKindAllocationFailures(.fstring, "escape", text);
    try expectKindAllocationFailures(.fstring, "escape", try std.mem.replaceOwned(u8, a, text, "error:", "errors:"));
    try expectKindAllocationFailures(.fstring, "nothing_here", golden.header ++ "error: x\n");
}

test "every allocation failure while checking grammar goldens of each length is returned" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // Programs of each length up to past where the texts in memory grow: each write of the check is, for some length, the one that grows.
    for (0..160) |k| {
        const pad = try a.alloc(u8, k);
        @memset(pad, 'a');
        const fails = try std.mem.concat(a, u8, &.{ golden.header, "Program:\nx", pad, " +\n\nError:\nerror: x\n\n\nProgram:\ny\n\nError:\nerror: y\n" });
        try expectKindAllocationFailures(.grammar, "error_unexpected_eof", fails);
    }
}
