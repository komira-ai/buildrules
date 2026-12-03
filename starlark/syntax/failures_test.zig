//! Running out of memory, or out of room in the writer, at any point: every program of every vendored golden, lexed with each of its
//! allocations failing and listed (or its error rendered) into a writer with room for each shorter length of its text, returns
//! `error.OutOfMemory` or `error.WriteFailed` and leaks nothing; so do programs at the edges of the lexer (the end of the input inside
//! a construct, big integers, an indented first line) and literals whose value grows past each length; and every token text and error
//! message, written into each shorter writer, returns `error.WriteFailed`.

const std = @import("std");
const kit = @import("testkit.zig");
const syntax = @import("starlark_syntax");

test "every program of every golden fails cleanly on each allocation and write failure" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const work = try std.process.getEnvVarOwned(a, "BUILDRULES_TEST_WORK");
    var dir = try std.fs.cwd().openDir(try std.fs.path.join(a, &.{ work, "syntax" }), .{ .iterate = true });
    defer dir.close();
    var programs: usize = 0;
    var it = dir.iterate();
    while (try it.next()) |entry| {
        const text = try dir.readFileAlloc(a, entry.name, 1 << 24);
        var rest = text;
        while (std.mem.indexOf(u8, rest, "Program:\n")) |at| {
            rest = rest[at + "Program:\n".len ..];
            const tokens_at = std.mem.indexOf(u8, rest, "\n\nTokens:\n") orelse rest.len;
            const error_at = std.mem.indexOf(u8, rest, "\n\nError:\n") orelse rest.len;
            const program = rest[0..@min(tokens_at, error_at)];
            kit.expectFailuresHandled(program) catch |e| {
                std.debug.print("{s}: the program {s}\n", .{ entry.name, program });
                return e;
            };
            programs += 1;
        }
    }
    try std.testing.expect(programs > 0);
}

test "programs at the edges of the lexer fail cleanly on each allocation and write failure" {
    const programs = [_][]const u8{
        "  x\n",
        "\tx\n",
        "x\n#\ny",
        "#",
        "#\r\n",
        "0xfffffffffffffffffffff 0b11111111111111111111111111111111111111111111111111111111111111111111 0o777777777777777777777777",
        "f'{",
        "f'}",
        "f'a{{",
        "a.",
        "1e",
        "1e+",
        "'\\1",
        "'\\x4",
        "'\\u12",
        "0x1f",
        "0b1",
        "0o7",
        "1.5",
        "1e5",
        ".5",
        "abc",
        "#a",
        "x\t",
        "'a\\\nb'",
    };
    for (programs) |p| kit.expectFailuresHandled(p) catch |e| {
        std.debug.print("the program {s}\n", .{p});
        return e;
    };
}

test "an allocation failure where a literal's value grows, at any length, is returned" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // Each piece after a run of plain characters: some length of the run makes that piece the append that grows the value.
    const pieces = [_][3][]const u8{
        .{ "'", "\\n'", "" },
        .{ "'", "\\u00e9'", "" },
        .{ "'", "\\d'", "" },
        .{ "b'", "\\x41'", "" },
        .{ "r'", "\\n'", "" },
        .{ "r'", "\\''", "" },
        .{ "'''", "\nb'''", "" },
        .{ "f'", "{{'", "" },
        .{ "f'", "}}'", "" },
        .{ "f'", "\\t'", "" },
        .{ "fr'", "\\n'", "" },
        .{ "fr'", "\\''", "" },
        .{ "fr'", "\\", "" },
        .{ "f'''", "'b'''", "" },
        .{ "f'''", "\nb'''", "" },
        .{ "", "", "9999999999999999999999" },
    };
    for (pieces) |piece| {
        for (0..200) |k| {
            const run = try a.alloc(u8, k);
            @memset(run, if (piece[2].len > 0) '9' else 'a');
            const src = try std.mem.concat(a, u8, &.{ piece[0], run, piece[1], piece[2] });
            kit.expectAllocationFailuresHandled(src) catch |e| {
                std.debug.print("the program {s}\n", .{src});
                return e;
            };
        }
    }
}

test "every error message fails cleanly in a writer too short for it" {
    const texts = [_][]const u8{ "", "$", "\\x4", "await", "00" };
    var buf: [256]u8 = undefined;
    for (std.enums.values(syntax.lexer.ErrorKind)) |kind| {
        for (texts) |text| {
            const f: syntax.lexer.Failure = .{ .kind = kind, .text = text, .begin = 0, .end = 0 };
            var full = std.Io.Writer.fixed(&buf);
            try f.format(&full);
            for (0..full.end) |n| {
                var w = std.Io.Writer.fixed(buf[0..n]);
                try std.testing.expectError(error.WriteFailed, f.format(&w));
            }
        }
    }
}

test "every token text fails cleanly in a writer too short for it" {
    const tokens = [_]syntax.token.Token{
        .indent,
        .dedent,
        .newline,
        .{ .comment = "c" },
        .{ .identifier = "i" },
        .{ .keyword = .def },
        .{ .symbol = .comma },
        .{ .int = .{ .small = 7 } },
        .{ .int = .{ .big = "4294967296" } },
        .{ .float = std.math.inf(f64) },
        .{ .float = 0.000125 },
        .{ .float = 12500.0 },
        .{ .float = 1.25 },
        .{ .string = "\x00\t\r\n\\\"\x01\u{e9}" },
        .{ .bytes = "b" },
        .{ .fstring_start = .double },
        .{ .fstring_text = "t\n" },
        .fstring_expr_start,
        .fstring_expr_end,
        .fstring_bang,
        .fstring_end,
    };
    var buf: [256]u8 = undefined;
    for (tokens) |t| {
        var full = std.Io.Writer.fixed(&buf);
        try t.format(&full);
        for (0..full.end) |n| {
            var w = std.Io.Writer.fixed(buf[0..n]);
            try std.testing.expectError(error.WriteFailed, t.format(&w));
        }
    }
}
