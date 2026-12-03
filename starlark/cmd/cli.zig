//! The commands of the `starlark` program (starlark.zig forwards to `run`): the Zig port of Buck2's Starlark interpreter. `run` evaluates
//! a file as the conformance runner expects (starlark/conformance/README.md, "The interpreter contract"): exit 0 when it evaluates, else
//! its error on stderr and exit 1. `lex` prints
//! the tokens of a file as the `Tokens:` section of a lexer golden (starlark/conformance/data/syntax) shows them, or the error as the
//! `Error:` section does; `parse` prints nothing for a file that parses, or its error as the `Error:` section of a grammar golden
//! (starlark/conformance/data/grammar) shows it.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const syntax = @import("starlark_syntax");
const eval = @import("starlark_eval");
const harness = @import("harness.zig");

pub const usage =
    \\usage: starlark lex|parse --dialect standard|bzl|buck FILE
    \\       starlark run --dialect standard|bzl|buck [--module-dir DIR] [--max-steps N] [--max-memory BYTES] FILE
    \\
    \\run    evaluates FILE as a module; on an error, the error with its location and the source line, on
    \\       stderr. A load("NAME", ...) reads DIR/NAME (no load without --module-dir). --max-steps stops the
    \\       evaluation after N statements, loop iterations and calls, --max-memory when it holds BYTES bytes.
    \\       Predeclares what the conformance scripts' harness does (fibonacci; catch, matches, _freeze for
    \\       asserts.star)
    \\lex    the tokens of FILE, one per line (`<token>  # <source text>`), as the `Tokens:` section of a
    \\       lexer golden; on a lexer error, the error with its location and the source line, on stderr
    \\parse  nothing when FILE parses in the dialect; else its first error, with its location and the source
    \\       line, on stderr, as the `Error:` section of a grammar golden
    \\
    \\--dialect is the Buck2 dialect of the file: bzl (.bzl and .bxl files), buck (BUCK and PACKAGE files),
    \\standard (JSON and TOML files). Every dialect lexes alike; the parser applies the differences.
    \\Exit codes: 0 ok, 1 a lexer, parse or evaluation error or an unreadable file, 2 usage.
    \\
;

/// The commands, and `none` for a missing or unknown one.
const Command = enum { lex, parse, run, none };

fn commandOf(argv: []const []const u8) Command {
    if (argv.len == 0) return .none;
    if (std.mem.eql(u8, argv[0], "lex")) return .lex;
    if (std.mem.eql(u8, argv[0], "parse")) return .parse;
    if (std.mem.eql(u8, argv[0], "run")) return .run;
    return .none;
}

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
    const command = commandOf(argv);
    if (command == .none) {
        if (argv.len > 0 and (std.mem.eql(u8, argv[0], "--help") or std.mem.eql(u8, argv[0], "help"))) {
            try out.writeAll(usage);
            return 0;
        }
        try err.print("starlark: {s}\n{s}", .{ if (argv.len == 0) "no command" else "unknown command", usage });
        return 2;
    }
    var dialect_name: ?[]const u8 = null;
    var file: ?[]const u8 = null;
    var module_dir: ?[]const u8 = null;
    var limits: eval.interp.Limits = .{};
    var i: usize = 1;
    while (i < argv.len) : (i += 1) {
        const arg = argv[i];
        if (flagOf(command, arg)) |flag| {
            if (i + 1 == argv.len) {
                try err.print("starlark: {s} needs a value\n{s}", .{ arg, usage });
                return 2;
            }
            i += 1;
            const v = argv[i];
            switch (flag) {
                .dialect => dialect_name = v,
                .module_dir => module_dir = v,
                .max_steps => limits.max_steps = std.fmt.parseInt(u64, v, 10) catch return usageError(err, "--max-steps is a number"),
                .max_memory => limits.max_bytes = std.fmt.parseInt(usize, v, 10) catch return usageError(err, "--max-memory is a number"),
            }
        } else if (std.mem.startsWith(u8, arg, "--")) {
            return usageError(err, "unknown flag");
        } else if (file != null) {
            return usageError(err, "more than one FILE");
        } else file = arg;
    }
    const name = dialect_name orelse return usageError(err, "--dialect is required");
    const dialect = syntax.dialect.Dialect.byName(name) orelse return usageError(err, "--dialect is standard, bzl or buck");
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
    if (command == .parse) return parse(arena, src, dialect, path, err);
    if (command == .run) return runFile(arena, src, dialect, path, module_dir, limits, out, err);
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

/// `parse`: nothing for a file that parses, exit 0; its error on `err`, exit 1.
fn parse(arena: Allocator, src: []const u8, dialect: syntax.dialect.Dialect, path: []const u8, err: *Writer) (Allocator.Error || Writer.Error)!u8 {
    switch (try syntax.parser.parse(arena, src, dialect)) {
        .module => return 0,
        .failure => |f| {
            try syntax.diagnostic.render(arena, err, path, src, f.begin, f.end, f.message);
            try err.writeByte('\n');
            return 1;
        },
    }
}

const Flag = enum { dialect, module_dir, max_steps, max_memory };

/// The flag `arg` names for `command`, if any: `--dialect` for every command, the others for `run` only.
fn flagOf(command: Command, arg: []const u8) ?Flag {
    if (std.mem.eql(u8, arg, "--dialect")) return .dialect;
    if (command != .run) return null;
    if (std.mem.eql(u8, arg, "--module-dir")) return .module_dir;
    if (std.mem.eql(u8, arg, "--max-steps")) return .max_steps;
    if (std.mem.eql(u8, arg, "--max-memory")) return .max_memory;
    return null;
}

/// The modules of `--module-dir`: `load("NAME")` reads DIR/NAME. A file that cannot be read, for any reason but memory, is reported as
/// no such module: the minimal loader names no other cause. Public for its tests (run_test.zig).
pub const DirLoader = struct {
    dir: []const u8,

    pub fn find(ctx: *anyopaque, arena: Allocator, name: []const u8) Allocator.Error!?eval.module.Source {
        const self: *DirLoader = @ptrCast(@alignCast(ctx));
        const path = try std.fs.path.join(arena, &.{ self.dir, name });
        const text = std.fs.cwd().readFileAlloc(arena, path, 1 << 30) catch |e| return switch (e) {
            error.OutOfMemory => error.OutOfMemory,
            else => null,
        };
        const predeclared = if (std.mem.eql(u8, name, "asserts.star")) try harness.forAsserts(arena) else eval.builtins.universe;
        return .{ .path = path, .text = text, .predeclared = predeclared };
    }
};

/// `run`: evaluates the module `src`; its error on `err`, exit 1.
fn runFile(arena: Allocator, src: []const u8, dialect: syntax.dialect.Dialect, path: []const u8, module_dir: ?[]const u8, limits: eval.interp.Limits, out: *Writer, err: *Writer) (Allocator.Error || Writer.Error)!u8 {
    var dir_loader: DirLoader = .{ .dir = module_dir orelse "" };
    var session: eval.module.Session = undefined;
    session.init(arena, .{
        .dialect = dialect,
        .limits = limits,
        .loader = if (module_dir != null) .{ .ctx = &dir_loader, .find = DirLoader.find } else null,
        .out = out,
    });
    defer session.deinit();
    _ = session.run(.{ .path = path, .text = src, .predeclared = try harness.forFiles(arena) }) catch |e| {
        try session.render(err, e);
        return 1;
    };
    return 0;
}

fn usageError(err: *Writer, what: []const u8) Writer.Error!u8 {
    try err.print("starlark: {s}\n{s}", .{ what, usage });
    return 2;
}
