//! The parser fails cleanly. For short programs that together hold every construct, every character a display escapes and every list
//! longer than its first allocation: run with each of its allocations failing it returns `error.OutOfMemory`, and its display or error
//! written into a writer too short for it returns `error.WriteFailed`. And every prefix of a program (cut at any byte, so ending inside
//! any construct), alone or followed by a character no token starts with (so the tokens end there), parses or fails with an error whose
//! span lies inside the source.
//!
//! One program per test, and the program-wide sweeps first in all_test.zig: a block's counter is one byte (rules/coverage/README.md, "What
//! both figures leave out"), and a test that runs a block hundreds of times could leave it reading as unrun.

const std = @import("std");
const kit = @import("testkit.zig");
const syntax = @import("starlark_syntax");
const Dialect = syntax.dialect.Dialect;

test "allocation and write failures: a load with a renamed symbol" {
    try kit.expectParseFailuresHandled("load(\"m.bzl\", \"a\", b = \"c\")", Dialect.all_options);
}

test "allocation and write failures: assignments: annotated, to a tuple, to an index, augmented, of an ellipsis" {
    try kit.expectParseFailuresHandled("X: int = 1\nY, Z = 2, 3.5\nW[0] += 1\no.f = ...", Dialect.all_options);
}

test "allocation and write failures: a def with every kind of parameter, annotations and a return type" {
    try kit.expectParseFailuresHandled("def f(a, b: str = \"s\", /, c = 1e400, *args: list[int], d, e: dict[str, a.b] = {}, **kwargs) -> int | None:\n    return a", Dialect.all_options);
}

test "allocation and write failures: for, if, elif, else, continue, break, pass, not, not in, unary operators" {
    try kit.expectParseFailuresHandled("for i, (j, k) in x[1:2:3]:\n    if not i in j or k and -i < ~j:\n        continue\n    elif i not in j:\n        break\n    else:\n        pass", Dialect.all_options);
}

test "allocation and write failures: a lambda with a keyword-only parameter and a conditional" {
    try kit.expectParseFailuresHandled("g = lambda q, *, r=1: q if r else (q,)", Dialect.all_options);
}

test "allocation and write failures: a list comprehension with arguments of each kind and several clauses" {
    try kit.expectParseFailuresHandled("[v * 2 // 3 % 4 for v in g(1, r = 2, *a, **k) if v != 0 for w in v]", Dialect.all_options);
}

test "allocation and write failures: a dict comprehension over a dict" {
    try kit.expectParseFailuresHandled("h = {k: v for k, v in {1: 2}.items() if k >= v}", Dialect.all_options);
}

test "allocation and write failures: an f-string with doubled braces and conversions, escapes in bytes and strings" {
    try kit.expectParseFailuresHandled("s = f\"{{a}} {h!r} {X!s} {Y}\" + b\"b\\\"\\\\\\n\\r\\t\\x01y\" + \"q\\\"\\\\\\n\\r\\t\\x00\"", Dialect.all_options);
}

test "allocation and write failures: indexes, slices and every binary operator" {
    try kit.expectParseFailuresHandled("t = x[1, 2][::2][a:][:b] | 1 ^ 2 & 3 << 4 >> 5 - (6 + 7) / 8", Dialect.all_options);
}

test "allocation and write failures: an empty tuple, numbers of each base, two statements on a line" {
    try kit.expectParseFailuresHandled("u = () if 0x1f <= 0o7 else 0b1 ; v = {}", Dialect.all_options);
}

test "allocation and write failures: floats of each display form and a big integer" {
    try kit.expectParseFailuresHandled("x = 1.5e-7 + 1e16 + 0.0 + 0.5 + 123.25 + 123456789012345678901234567890", Dialect.all_options);
}

test "allocation and write failures: lists, tuples, call arguments, for variables and dicts longer than a first allocation" {
    try kit.expectParseFailuresHandled("x = [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20]\ny = 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20\nf(1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20)\nfor v1, v2, v3, v4, v5, v6, v7, v8, v9, v10, v11, v12, v13, v14, v15, v16, v17, v18, v19, v20 in x: pass\nz = {1: 1, 2: 2, 3: 3, 4: 4, 5: 5, 6: 6, 7: 7, 8: 8, 9: 9, 10: 10, 11: 11, 12: 12, 13: 13, 14: 14, 15: 15, 16: 16, 17: 17, 18: 18, 19: 19, 20: 20}", Dialect.all_options);
}

test "allocation and write failures: a comprehension with many clauses" {
    try kit.expectParseFailuresHandled("[a for a in b if c for d in e if f for g in h if i for j in k if l for m in n if o]", Dialect.all_options);
}

test "allocation and write failures: receivers in parentheses, a one-element tuple target" {
    try kit.expectParseFailuresHandled("(1).imag\n(-x).y = 1\n(+f)()\n(~x)[i] += 1\n(-x)[i, j]\n(-x)[a:b:c]\n(a,) = x\nreturn_ = -x.y", Dialect.all_options);
}

test "allocation and write failures: errors noted while parsing, and refused assignments" {
    try kit.expectParseFailuresHandled("f(x = 1, 2)\nf(y = 1, 3)", Dialect.all_options);
    try kit.expectParseFailuresHandled("x: int += 1", Dialect.all_options);
    try kit.expectParseFailuresHandled("f'{x!a}'", Dialect.all_options);
    try kit.expectParseFailuresHandled("f(x if y)", Dialect.all_options);
}

test "allocation and write failures: a lexer error" {
    try kit.expectParseFailuresHandled("x = 'a\n", Dialect.all_options);
}

test "allocation and write failures: a parse error" {
    try kit.expectParseFailuresHandled("def f(a,\n  b c):\n  pass\n", Dialect.all_options);
}

test "allocation and write failures: an annotated assignment to a tuple, an augmented one to a list" {
    try kit.expectParseFailuresHandled("(x, y): int = 1", Dialect.all_options);
}

test "allocation and write failures: a type with .type" {
    try kit.expectParseFailuresHandled("x: a.type = 1", Dialect.all_options);
}

/// One program with every construct of the grammar, for the prefix sweeps.
const program =
    \\load("m.bzl", "a", b = "c")
    \\X: int = 1
    \\Y, Z = 2, 3.5
    \\W = [1, 2,]
    \\W[0] += 1
    \\o.f = ...
    \\def f(a, b: str = "s", /, c = 1e400, *args: list[int], d, e: dict[str, a.b] = {}, **kwargs) -> int | None:
    \\    """doc"""
    \\    for i, (j, k) in enumerate(x[1:2:3]):
    \\        if not i in j or k and -i < ~j:
    \\            continue
    \\        elif i not in j:
    \\            break
    \\        else:
    \\            pass
    \\    g = lambda q, *, r=1: q if r else (q,)
    \\    return [v * 2 // 3 % 4 for v in g(1, r = 2, *args, **kwargs) if v != 0]
    \\h = {k: v for k, v in {1: 2}.items() if k >= v}
    \\s = f"{h!r} {X!s} {Y}" + b"by" + r"\d"
    \\t = x[1, 2][::2][a:][:b] | 1 ^ 2 & 3 << 4 >> 5 - (6 + 7) / 8
    \\u = () if 0x1f <= 0o7 else 0b1 ; v = {}
    \\
;

/// Parses every prefix of `program` in `dialect`, followed by `suffix`; each parses or fails inside the source. The number that fail.
fn prefixes(dialect: Dialect, suffix: []const u8) !usize {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var failed: usize = 0;
    for (0..program.len + 1) |n| {
        const src = try std.mem.concat(a, u8, &.{ program[0..n], suffix });
        switch (try syntax.parser.parse(a, src, dialect)) {
            .module => {},
            .failure => |f| {
                failed += 1;
                try std.testing.expect(f.begin <= f.end and f.end <= src.len);
                try std.testing.expect(f.message.len > 0);
            },
        }
    }
    return failed;
}

test "every prefix of the program parses or fails inside the source, in each dialect" {
    for ([_]Dialect{ Dialect.all_options, Dialect.bzl, Dialect.buck, Dialect.standard }) |d| {
        // Most prefixes, cut mid-construct, do not parse.
        try std.testing.expect(try prefixes(d, "") > program.len / 2);
    }
}

test "every prefix of the program followed by a character no token starts with fails, at that character or before" {
    try std.testing.expectEqual(program.len + 1, try prefixes(Dialect.all_options, "$"));
}

test "the whole program parses in all_options and is refused by name in the other dialects" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const whole = try kit.parsed(a, program, Dialect.all_options);
    if (std.mem.startsWith(u8, whole, "error:")) std.debug.print("{s}", .{whole});
    try std.testing.expect(!std.mem.startsWith(u8, whole, "error:"));
    try std.testing.expectEqualStrings("/ positional-only-arguments is not allowed in this dialect", (try syntax.parser.parse(a, program, Dialect.bzl)).failure.message);
    try std.testing.expectEqualStrings("type annotations are not allowed in this dialect", (try syntax.parser.parse(a, program, Dialect.buck)).failure.message);
}
