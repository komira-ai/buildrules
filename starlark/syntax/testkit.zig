//! What the lexer's tests share: a golden file of the test's data checked by the golden driver (starlark/conformance/golden.zig), and
//! a source lexed to the exact text `starlark lex` prints for it.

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
