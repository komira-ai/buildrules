//! The commands of the `starlark` program (starlark.zig forwards to `run`): the Zig port of Buck2's Starlark interpreter. It has one
//! command so far, `lex`, which prints the tokens of a file as the `Tokens:` section of a lexer golden
//! (starlark/conformance/data/syntax) shows them, or the error as the `Error:` section does.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const syntax = @import("starlark_syntax");

pub const usage =
    \\usage: starlark lex --dialect standard|bzl|buck FILE
    \\
    \\lex    the tokens of FILE, one per line (`<token>  # <source text>`), as the `Tokens:` section of a
    \\       lexer golden; on a lexer error, the error with its location and the source line, on stderr
    \\
    \\--dialect is the Buck2 dialect of the file: bzl (.bzl and .bxl files), buck (BUCK and PACKAGE files),
    \\standard (JSON and TOML files). Every dialect lexes alike; the parser applies the differences.
    \\Exit codes: 0 ok, 1 a lexer error or an unreadable file, 2 usage.
    \\
;

/// Runs the command `argv` (without the program name). Everything allocated lives in `arena`.
pub fn run(arena: Allocator, argv: []const []const u8, out: *Writer, err: *Writer) u8 {
    return runOrFail(arena, argv, out, err) catch |e| {
        err.writeAll(switch (e) {
            error.OutOfMemory => "starlark: out of memory\n",
            error.WriteFailed => "starlark: cannot write the output\n",
        }) catch {};
        return 1;
    };
}

fn runOrFail(arena: Allocator, argv: []const []const u8, out: *Writer, err: *Writer) (Allocator.Error || Writer.Error)!u8 {
    if (argv.len == 0 or !std.mem.eql(u8, argv[0], "lex")) {
        if (argv.len > 0 and (std.mem.eql(u8, argv[0], "--help") or std.mem.eql(u8, argv[0], "help"))) {
            try out.writeAll(usage);
            return 0;
        }
        try err.print("starlark: {s}\n{s}", .{ if (argv.len == 0) "no command" else "unknown command", usage });
        return 2;
    }
    var dialect_name: ?[]const u8 = null;
    var file: ?[]const u8 = null;
    var i: usize = 1;
    while (i < argv.len) : (i += 1) {
        const arg = argv[i];
        if (std.mem.eql(u8, arg, "--dialect")) {
            if (i + 1 == argv.len) return usageError(err, "--dialect needs a value");
            i += 1;
            dialect_name = argv[i];
        } else if (std.mem.startsWith(u8, arg, "--")) {
            return usageError(err, "unknown flag");
        } else if (file != null) {
            return usageError(err, "more than one FILE");
        } else file = arg;
    }
    const name = dialect_name orelse return usageError(err, "--dialect is required");
    if (syntax.dialect.Dialect.byName(name) == null) return usageError(err, "--dialect is standard, bzl or buck");
    const path = file orelse return usageError(err, "no FILE");
    const src = std.fs.cwd().readFileAlloc(arena, path, 1 << 30) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        else => {
            try err.print("starlark: cannot read {s}: {s}\n", .{ path, @errorName(e) });
            return 1;
        },
    };
    if (!std.unicode.utf8ValidateSlice(src)) {
        try err.print("starlark: {s} is not UTF-8\n", .{path});
        return 1;
    }
    switch (try syntax.listing.lexAll(arena, src)) {
        .tokens => |tokens| {
            var text: Writer.Allocating = .init(arena);
            syntax.listing.writeListing(arena, &text.writer, src, tokens) catch |e| return switch (e) {
                // The listing is written to memory: it fails only when memory does.
                error.WriteFailed => error.OutOfMemory,
                else => e,
            };
            try out.print("{s}\n", .{syntax.listing.trimEnd(text.written())});
            return 0;
        },
        .failure => |f| {
            try syntax.diagnostic.render(arena, err, path, src, f.begin, f.end, try std.fmt.allocPrint(arena, "{f}", .{f}));
            try err.writeByte('\n');
            return 1;
        },
    }
}

fn usageError(err: *Writer, what: []const u8) Writer.Error!u8 {
    try err.print("starlark: {s}\n{s}", .{ what, usage });
    return 2;
}
