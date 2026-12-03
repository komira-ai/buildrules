//! What the tests of the lexer and the parser share: a golden file of the test's data checked by the golden driver
//! (starlark/conformance/golden.zig), a source lexed to the exact text `starlark lex` prints for it, and a source parsed to the tree
//! upstream displays or the error `starlark parse` prints.

const std = @import("std");
const syntax = @import("starlark_syntax");
const golden = @import("golden");

/// The golden file `name` (a file of the test's data, BUILDRULES_TEST_WORK/syntax) passes the golden driver; the test fails with the
/// driver's diff otherwise.
pub fn expectGolden(name: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const work = try std.process.getEnvVarOwned(a, "BUILDRULES_TEST_WORK");
    const text = try std.fs.cwd().readFileAlloc(a, try std.fs.path.join(a, &.{ work, "syntax", name }), 1 << 24);
    const outcome = try golden.check(a, text);
    if (!outcome.pass) {
        std.debug.print("{s} FAIL\n{s}", .{ name, outcome.detail });
        return error.TestUnexpectedResult;
    }
}

/// `src` lexed: the token listing with its trailing whitespace trimmed and a newline added (what `starlark lex` prints), or, when it
/// fails, the error rendered for the file name `x` and a newline.
pub fn lexed(a: std.mem.Allocator, src: []const u8) std.mem.Allocator.Error![]const u8 {
    return lexedInto(a, src) catch |e| switch (e) {
        // The text is written to memory: it fails only when memory does.
        error.WriteFailed => error.OutOfMemory,
        error.OutOfMemory => error.OutOfMemory,
    };
}

fn lexedInto(a: std.mem.Allocator, src: []const u8) (std.mem.Allocator.Error || std.Io.Writer.Error)![]const u8 {
    var out: std.Io.Writer.Allocating = .init(a);
    switch (try syntax.listing.lexAll(a, src)) {
        .tokens => |tokens| {
            try syntax.listing.writeListing(a, &out.writer, src, tokens);
            return std.mem.concat(a, u8, &.{ syntax.listing.trimEnd(out.written()), "\n" });
        },
        .failure => |f| {
            try syntax.diagnostic.render(a, &out.writer, "x", src, f.begin, f.end, try std.fmt.allocPrint(a, "{f}", .{f}));
            try out.writer.writeByte('\n');
            return out.written();
        },
    }
}

/// `src` lexes to exactly `want` (see `lexed`).
pub fn expectLexed(src: []const u8, want: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    try std.testing.expectEqualStrings(want, try lexed(arena.allocator(), src));
}

/// The tokens of `src` (which must lex), for tests that look at values rather than text.
pub fn tokensOf(a: std.mem.Allocator, src: []const u8) ![]const syntax.lexer.Spanned {
    return switch (try syntax.listing.lexAll(a, src)) {
        .tokens => |t| t,
        .failure => error.TestUnexpectedResult,
    };
}

/// Lexing `src` and writing its listing or error fails cleanly: run once with each of its allocations failing, it returns
/// `error.OutOfMemory`; written into a writer with room for each shorter length of its text, it returns `error.WriteFailed`.
pub fn expectFailuresHandled(src: []const u8) !void {
    try expectAllocationFailuresHandled(src);
    try expectWriteFailuresHandled(src);
}

/// Lexing `src` and writing its listing or error, run once with each of its allocations failing, returns `error.OutOfMemory`.
pub fn expectAllocationFailuresHandled(src: []const u8) !void {
    var fail_index: usize = 0;
    while (true) : (fail_index += 1) {
        var inner = std.heap.ArenaAllocator.init(std.testing.allocator);
        defer inner.deinit();
        var failing = std.testing.FailingAllocator.init(inner.allocator(), .{ .fail_index = fail_index });
        if (lexed(failing.allocator(), src)) |_| {
            try std.testing.expect(!failing.has_induced_failure);
            break;
        } else |e| try std.testing.expectEqual(error.OutOfMemory, e);
    }
}

/// `src`'s listing or error, written into a writer with room for each shorter length of its text, returns `error.WriteFailed`.
pub fn expectWriteFailuresHandled(src: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const full = try lexed(a, src);
    // A listing is written untrimmed, so at least as long; a rendered error is `full` without its newline.
    const shorter = if ((try syntax.listing.lexAll(a, src)) == .failure) full.len - 1 else full.len;
    const buf = try a.alloc(u8, full.len);
    for (0..shorter) |n| {
        var w = std.Io.Writer.fixed(buf[0..n]);
        const result = switch (try syntax.listing.lexAll(a, src)) {
            .tokens => |tokens| syntax.listing.writeListing(a, &w, src, tokens),
            .failure => |f| syntax.diagnostic.render(a, &w, "x", src, f.begin, f.end, try std.fmt.allocPrint(a, "{f}", .{f})),
        };
        try std.testing.expectError(error.WriteFailed, result);
    }
}

/// The parser's golden `file` in the directory `dir` of the test's data (`grammar`, `def` or `fstring`, at
/// BUILDRULES_TEST_WORK/<dir>) passes the golden driver; the test fails with the driver's diff otherwise.
pub fn expectParserGolden(dir: []const u8, file: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const work = try std.process.getEnvVarOwned(a, "BUILDRULES_TEST_WORK");
    const path = try std.fs.path.join(a, &.{ work, dir, file });
    const text = try std.fs.cwd().readFileAlloc(a, path, 1 << 24);
    const outcome = try golden.checkKind(a, golden.kindOf(path), golden.nameOf(path), text);
    if (!outcome.pass) {
        std.debug.print("{s}/{s} FAIL\n{s}", .{ dir, file, outcome.detail });
        return error.TestUnexpectedResult;
    }
}

/// `src` parsed in `dialect`: the tree as upstream displays it (`AstModule.statement.to_string()`), or, when it fails, the error
/// rendered for the file name `x` and a newline (what `starlark parse` prints).
pub fn parsed(a: std.mem.Allocator, src: []const u8, dialect: syntax.dialect.Dialect) std.mem.Allocator.Error![]const u8 {
    var out: std.Io.Writer.Allocating = .init(a);
    writeParsed(a, &out.writer, src, dialect) catch |e| switch (e) {
        // The text is written to memory: it fails only when memory does.
        error.WriteFailed, error.OutOfMemory => return error.OutOfMemory,
    };
    return out.written();
}

fn writeParsed(a: std.mem.Allocator, w: *std.Io.Writer, src: []const u8, dialect: syntax.dialect.Dialect) (std.mem.Allocator.Error || std.Io.Writer.Error)!void {
    return writeResult(a, w, src, try syntax.parser.parse(a, src, dialect));
}

fn writeResult(a: std.mem.Allocator, w: *std.Io.Writer, src: []const u8, result: syntax.parser.Parsed) (std.mem.Allocator.Error || std.Io.Writer.Error)!void {
    switch (result) {
        .module => |m| try w.print("{f}", .{m}),
        .failure => |f| {
            try syntax.diagnostic.render(a, w, "x", src, f.begin, f.end, f.message);
            try w.writeByte('\n');
        },
    }
}

/// `src` parses in `Dialect.all_options` (the dialect of upstream's grammar tests) and displays as exactly `want`.
pub fn expectParsed(src: []const u8, want: []const u8) !void {
    try expectParsedIn(src, syntax.dialect.Dialect.all_options, want);
}

/// `src` parses in `dialect` to exactly `want`: its display, or its rendered error (see `parsed`).
pub fn expectParsedIn(src: []const u8, dialect: syntax.dialect.Dialect, want: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    try std.testing.expectEqualStrings(want, try parsed(arena.allocator(), src, dialect));
}

/// grammar_tests.rs `assert_display_roundtrip`: `src` displays as `want`, and `want` displays as itself.
pub fn expectRoundtrip(src: []const u8, want: []const u8) !void {
    try expectParsed(src, want);
    try expectParsed(want, want);
}

/// The error message of `src` parsed in `Dialect.all_options`, and the source text of the span it points at.
pub fn expectFailure(src: []const u8, message: []const u8, at: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    switch (try syntax.parser.parse(arena.allocator(), src, syntax.dialect.Dialect.all_options)) {
        .module => return error.TestUnexpectedResult,
        .failure => |f| {
            try std.testing.expectEqualStrings(message, f.message);
            try std.testing.expectEqualStrings(at, src[f.begin..f.end]);
        },
    }
}

/// Parsing `src` in `dialect` and writing its display or error, run once with each of its allocations failing, returns
/// `error.OutOfMemory`; written into a writer with room for each shorter length of its text, it returns `error.WriteFailed`.
pub fn expectParseFailuresHandled(src: []const u8, dialect: syntax.dialect.Dialect) !void {
    try expectParseAllocationFailuresHandled(src, dialect);
    try expectParseWriteFailuresHandled(src, dialect);
}

/// Parsing `src` in `dialect` and writing its display or error, run once with each of its allocations failing, returns
/// `error.OutOfMemory`: once with resizes in place working, once with every resize failing too (a list in an arena grows in place, so
/// only then is each growth an allocation that can fail).
pub fn expectParseAllocationFailuresHandled(src: []const u8, dialect: syntax.dialect.Dialect) !void {
    for ([_]usize{ std.math.maxInt(usize), 0 }) |resize_fail_index| {
        try expectParseAllocationFailuresWith(src, dialect, resize_fail_index);
    }
}

fn expectParseAllocationFailuresWith(src: []const u8, dialect: syntax.dialect.Dialect, resize_fail_index: usize) !void {
    var fail_index: usize = 0;
    while (true) : (fail_index += 1) {
        var inner = std.heap.ArenaAllocator.init(std.testing.allocator);
        defer inner.deinit();
        var failing = std.testing.FailingAllocator.init(inner.allocator(), .{ .fail_index = fail_index, .resize_fail_index = resize_fail_index });
        if (parsed(failing.allocator(), src, dialect)) |_| {
            try std.testing.expect(!failing.has_induced_failure);
            break;
        } else |e| try std.testing.expectEqual(error.OutOfMemory, e);
    }
}

/// `src`'s display or error, written into a writer with room for each shorter length of its text, returns `error.WriteFailed`.
pub fn expectParseWriteFailuresHandled(src: []const u8, dialect: syntax.dialect.Dialect) !void {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const full = try parsed(a, src, dialect);
    const buf = try a.alloc(u8, full.len);
    const result = try syntax.parser.parse(a, src, dialect);
    for (0..full.len) |n| {
        var w = std.Io.Writer.fixed(buf[0..n]);
        try std.testing.expectError(error.WriteFailed, writeResult(a, &w, src, result));
    }
}
