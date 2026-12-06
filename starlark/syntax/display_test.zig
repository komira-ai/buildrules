//! The tree the parser builds, seen through its display (upstream's `Display` of `AstModule.statement`): starlark-rust's grammar tests
//! that assert a display (starlark_syntax/src/syntax/grammar_tests.rs), in `Dialect.all_options`, and the precedence of the operators,
//! which the display shows by its parentheses.

const std = @import("std");
const kit = @import("testkit.zig");
const syntax = @import("starlark_syntax");

test "precedence: * and // bind tighter than +, are left-associative, and unary minus binds tightest; there is no ** operator" {
    try kit.expectParsed("1 + 2 * 3 // -4", "(1 + ((2 * 3) // -4))\n");
    try kit.expectParsed("1 | 2 ^ 3 & 4 << 5 + 6 * 7", "(1 | (2 ^ (3 & (4 << (5 + (6 * 7))))))\n");
    try kit.expectParsed("not a == b or c and d", "((not (a == b)) or (c and d))\n");
    try kit.expectParsed("a if b else c if d else e", "(a if b else (c if d else e))\n");
    try kit.expectParsed("-x.y[0]()", "-x.y[0]()\n");
    try kit.expectParsed("~-+x", "~-+x\n");
    // starlark-rust has no binary `**`: the brief's `1 + 2 * 3 ** -2 // 4` is refused at the `**`, as upstream refuses it.
    try kit.expectFailure("1 + 2 * 3 ** -2 // 4", "Parse error: unexpected symbol '**', expected new line", "**");
}

test "test_op_associativity: left-associative operators, and comparisons not associative" {
    try kit.expectParsed("1 or 2 or 3 or 4", "(((1 or 2) or 3) or 4)\n");
    try kit.expectParsed("1 and 2 and 3 and 4", "(((1 and 2) and 3) and 4)\n");
    try kit.expectParsed("1 | 2 | 3", "((1 | 2) | 3)\n");
    try kit.expectParsed("1 + 2 + 3", "((1 + 2) + 3)\n");
    try kit.expectParsed("1 * 2 * 3", "((1 * 2) * 3)\n");
    try kit.expectFailure("0 <= 1 < 2", "Parse error: unexpected symbol '<', expected end of expression (comparisons are not associative in Starlark)", "<");
}

test "test_empty: blank sources and trailing blanks" {
    try kit.expectParsed("\n", "");
    try kit.expectParsed("", "");
    try kit.expectParsed("    ", "");
    try kit.expectParsed("    \n", "");
    try kit.expectParsed("x = 1\n   ", "x = 1\n");
    try kit.expectParsed("x = 1\n   \n", "x = 1\n");
    try kit.expectParsed("# Test", "");
}

test "test_assign_op: every augmented assignment" {
    for ([_][]const u8{ "=", "+=", "-=", "*=", "/=", "//=", "%=", "&=", "|=", "^=", "<<=", ">>=" }) |op| {
        var buf: [16]u8 = undefined;
        const src = try std.fmt.bufPrint(&buf, "x {s} 1\n", .{op});
        try kit.expectParsed(src, src);
    }
}

test "test_top_level_load and test_load_alias_forms" {
    const want = "load(\"//top/level/load.bzl\", \"top-level\")\n";
    try kit.expectParsed("\nload(\"//top/level/load.bzl\", \"top-level\")\n", want);
    try kit.expectParsed("\nload(\"//top/level/load.bzl\", \"top-level\")", want);
    try kit.expectParsed("\nload(\n  \"//top/level/load.bzl\",\n  \"top-level\",\n)\n", want);
    try kit.expectParsed(want, want);
    try kit.expectRoundtrip("load(\"m.bzl\", alias = \"real\", \"plain\",)", "load(\"m.bzl\", alias = \"real\", \"plain\")\n");
    try kit.expectRoundtrip("load(\"m.bzl\", \"if\")", "load(\"m.bzl\", \"if\")\n");
}

test "top-level assignment, docstring and def" {
    try kit.expectParsed("\n_ASSIGNATION = 'top-level'\n", "_ASSIGNATION = \"top-level\"\n");
    try kit.expectParsed("\n\"\"\"Top-level docstring\"\"\"\n", "\"Top-level docstring\"\n");
    try kit.expectParsed("\"\"\"Top-level docstring\"\"\"\n\ndef toto():\n  pass\n", "\"Top-level docstring\"\ndef toto():\n  pass\n");
    try kit.expectParsed("def toto():\n  pass", "def toto():\n  pass\n");
    try kit.expectParsed("def toto():\n  pass\ndef titi(): return 1", "def toto():\n  pass\ndef titi():\n  return 1\n");
    try kit.expectParsed("def toto():\n  pass\n\ndef titi(): return 1", "def toto():\n  pass\ndef titi():\n  return 1\n");
    try kit.expectParsed("def t():\n\n  pass", "def t():\n  pass\n");
    try kit.expectParsed("\ndef foo():\n  bar\n\n  bar\n", "def foo():\n  bar\n  bar\n");
}

test "statements: if, elif, else, nested def, return, for, break, continue, simple statements on one line" {
    try kit.expectParsed("def d():\n  if True:\n    a\n  else:\n    b", "def d():\n  if True:\n    a\n  else:\n    b\n");
    try kit.expectParsed("if a:\n  b\nelif c:\n  d\nelse:\n  e", "if a:\n  b\nelse:\n  if c:\n    d\n  else:\n    e\n");
    try kit.expectParsed("def foo(x):\n  def bar(y): return y\n  return bar(x)", "def foo(x):\n  def bar(y):\n    return y\n  return bar(x)\n");
    try kit.expectParsed("def fn(): return 1", "def fn():\n  return 1\n");
    try kit.expectParsed("def fn(): return a()", "def fn():\n  return a()\n");
    try kit.expectParsed("def fn(): return", "def fn():\n  return\n");
    try kit.expectParsed("for x in y:\n  break\n  continue", "for x in y:\n  break\n  continue\n");
    try kit.expectParsed("f(x, *a, **b); f(x, *a, **{a:b}); f(x, *[a], **b)", "f(x, *a, **b)\nf(x, *a, **{a: b})\nf(x, *[a], **b)\n");
}

test "unary operators, tuples, bytes" {
    try kit.expectParsed("a = -1", "a = -1\n");
    try kit.expectParsed("a = +1", "a = +1\n");
    try kit.expectParsed("a = -a", "a = -a\n");
    try kit.expectParsed("a = +a", "a = +a\n");
    try kit.expectParsed("a = (-1)", "a = -1\n");
    try kit.expectParsed("a = (+1,)", "a = (+1,)\n");
    try kit.expectParsed("a = ()", "a = ()\n");
    try kit.expectParsed("x = b\"hello\"", "x = b\"hello\"\n");
    try kit.expectParsed("x = b'world'", "x = b\"world\"\n");
    try kit.expectParsed("x = b\"\"\"triple\"\"\"", "x = b\"triple\"\n");
    try kit.expectParsed("x = rb\"\\n\"", "x = b\"\\\\n\"\n");
    try kit.expectParsed("print(b\"hi\")", "print(b\"hi\")\n");
    try kit.expectParsed("x = (1, b\"\")", "x = (1, b\"\")\n");
    try kit.expectParsed("x = (b\"\", 1)", "x = (b\"\", 1)\n");
    try kit.expectParsed("x = (1, b\"\", 2)", "x = (1, b\"\", 2)\n");
}

test "optional whitespace (upstream issues 44 and 56)" {
    try kit.expectParsed("6 or()", "(6 or ())\n");
    try kit.expectParsed("6or()", "(6 or ())\n");
    try kit.expectParsed("0in[1,2,3]", "(0 in [1, 2, 3])\n");
}

test "comprehensions" {
    try kit.expectParsed("[x for x in range(12) if x % 2 == 0 if x % 3 == 0]", "[x for x in range(12) if ((x % 2) == 0) if ((x % 3) == 0)]\n");
    try kit.expectParsed("[x + 7 for x in range(12) for y in range(10)]", "[(x + 7) for x in range(12) for y in range(10)]\n");
    try kit.expectParsed("x = {k: v for k in xs if pred(k)}", "x = {k: v for k in xs if pred(k)}\n");
    try kit.expectParsed("[a for a, b in c]", "[a for (a, b) in c]\n");
}

test "lambda" {
    try kit.expectParsed("(lambda y: x == 1)(1)", "(lambda y: (x == 1))(1)\n");
    try kit.expectParsed("(lambda x: x or 1)(1)", "(lambda x: (x or 1))(1)\n");
    try kit.expectParsed("f = lambda x, y: x * y", "f = (lambda x, y: (x * y))\n");
    try kit.expectParsed("lambda x: True", "(lambda x: True)\n");
    try kit.expectParsed("lambda: True", "(lambda : True)\n");
    try kit.expectParsed("f(lambda x, y=1, *args, **kwargs: x + y + z)", "f((lambda x, y = 1, *args, **kwargs: ((x + y) + z)))\n");
    try kit.expectParsed("[x for x in [1, 2] if (lambda : 3 if True else 4)]", "[x for x in [1, 2] if (lambda : (3 if True else 4))]\n");
}

test "type annotations on assignments, index with a tuple, not in" {
    try kit.expectParsed("x: int = 1", "x : int = 1\n");
    try kit.expectParsed("x.y: int = 1", "x.y : int = 1\n");
    try kit.expectParsed("x[1]: int = 1", "x[1] : int = 1\n");
    try kit.expectParsed("x[1, 2]", "x[1, 2]\n");
    try kit.expectParsed("x not in y", "(x not in y)\n");
    try kit.expectParsed("not x in y", "(not (x in y))\n");
    try kit.expectParsed("f(x.y, x[0], g(x), x if y else z, x not in y)", "f(x.y, x[0], g(x), (x if y else z), (x not in y))\n");
}

test "slices, f-strings, string escapes, receivers and floats display as upstream's" {
    try kit.expectRoundtrip("x = a[:2]", "x = a[:2]\n");
    try kit.expectRoundtrip("x = a[1:]", "x = a[1:]\n");
    try kit.expectRoundtrip("x = a[1:2:3]", "x = a[1:2:3]\n");
    try kit.expectRoundtrip("a[1:2]", "a[1:2]\n");
    try kit.expectRoundtrip("a[::]", "a[:]\n");
    try kit.expectRoundtrip("f\"a{x}b\"", "\"a{}b\".format(x)\n");
    try kit.expectRoundtrip("x = \"\\x001\"", "x = \"\\x001\"\n");
    try kit.expectRoundtrip("x = f\"\\x001{y}\"", "x = \"\\x001{}\".format(y)\n");
    try kit.expectRoundtrip("load(\"m\", symbol = \"\\x001\")", "load(\"m\", symbol = \"\\x001\")\n");
    try kit.expectRoundtrip("(1).imag", "(1).imag\n");
    try kit.expectRoundtrip("(1).field = value", "(1).field = value\n");
    try kit.expectRoundtrip("(-x).field = value", "(-x).field = value\n");
    try kit.expectRoundtrip("(+x)[0] = value", "(+x)[0] = value\n");
    try kit.expectRoundtrip("(~x).field += value", "(~x).field += value\n");
    try kit.expectRoundtrip("(-x).field", "(-x).field\n");
    try kit.expectRoundtrip("(+f)()", "(+f)()\n");
    try kit.expectRoundtrip("(~x)[i]", "(~x)[i]\n");
    try kit.expectRoundtrip("(-x)[i, j]", "(-x)[i, j]\n");
    try kit.expectRoundtrip("(-x)[a:b:c]", "(-x)[a:b:c]\n");
    try kit.expectRoundtrip("1.0", "1.0\n");
    try kit.expectRoundtrip("1e400", "1e400\n");
    try kit.expectRoundtrip("-1e400", "-1e400\n");
}

test "statement spans: each top-level statement starts at its line, an if chain spans to its last else" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src = "def fn(a):\n  fail(a)\n\nfn(1)\n\nfail(2)\n";
    const m = (try syntax.parser.parse(a, src, syntax.dialect.Dialect.all_options)).module;
    const xs = m.node.statements;
    try std.testing.expectEqual(@as(usize, 3), xs.len);
    try std.testing.expectEqualStrings("fn(1)", src[xs[1].span.begin..xs[1].span.end]);
    try std.testing.expectEqualStrings("fail(2)", src[xs[2].span.begin..xs[2].span.end]);
    try std.testing.expectEqual(@as(usize, 0), xs[0].span.begin);
    const chain = "if True:\n  a\nelif False:\n  b\nelse:\n  c\n";
    const c = (try syntax.parser.parse(a, chain, syntax.dialect.Dialect.all_options)).module;
    try std.testing.expectEqualStrings("if True:\n  a\nelif False:\n  b\nelse:\n  c", std.mem.trimRight(u8, chain[c.span.begin..c.span.end], "\n"));
}

test "escapes in a displayed string, bytes and f-string: quotes, backslashes, control characters, braces" {
    try kit.expectRoundtrip("x = 'a\"b\\\\c\\n\\r\\t'", "x = \"a\\\"b\\\\c\\n\\r\\t\"\n");
    try kit.expectRoundtrip("x = b'a\"b\\\\c\\n\\r\\t\\x01\\xff~'", "x = b\"a\\\"b\\\\c\\n\\r\\t\\x01\\xff~\"\n");
    try kit.expectParsed("f'{{a}} {b!r} {c!s}'", "\"{{a}} {!r} {}\".format(b, c)\n");
    try kit.expectParsed("x = 123456789012345678901234567890", "x = 123456789012345678901234567890\n");
}

test "if and if-else at the top level are refused where top-level statements are off, and allowed in a def" {
    var d = syntax.dialect.Dialect.all_options;
    d.enable_top_level_stmt = false;
    try kit.expectParsedIn("if a:\n  pass\nelse:\n  pass", d,
        \\error: `if` cannot be used outside `def` in this dialect
        \\ --> x:1:1
        \\  |
        \\1 | / if a:
        \\2 | |   pass
        \\3 | | else:
        \\4 | |   pass
        \\  | |______^
        \\
    );
    try kit.expectParsedIn("def f():\n  if a:\n    pass\n  else:\n    pass", d, "def f():\n  if a:\n    pass\n  else:\n    pass\n");
}

test "assignments upstream refuses (grammar_tests.rs test_assignment_regressions_are_rejected), and a tuple or list augmented" {
    try kit.expectFailure("x, y\n", "Parse error: unexpected new line, expected assignment operator", "\n");
    try kit.expectFailure("x,\n", "unparenthesized tuple with trailing comma", "x,");
    try kit.expectFailure("x: int y\n", "Parse error: unexpected identifier 'y', expected assignment operator", "y");
    try kit.expectFailure("x: int\n", "Parse error: unexpected new line, expected assignment operator", "\n");
    try kit.expectFailure("x: int += 1\n", "type annotations not allowed on augmented assignments", "int");
    try kit.expectFailure("a, b += 1", "left-hand-side of modifying assignment cannot be a list or tuple", "a, b");
    // A parenthesized expression keeps the span of what is inside the parentheses, as upstream's does.
    try kit.expectFailure("(a, b) += 1", "left-hand-side of modifying assignment cannot be a list or tuple", "a, b");
    try kit.expectParsed("(a,) = x", "(a,) = x\n");
}

test "an error inside a call argument that starts with a name, and the first of two noted errors" {
    try kit.expectFailure("f(x + )", "Parse error: unexpected symbol ')', expected expression", ")");
    try kit.expectFailure("f(x if y)", "Parse error: unexpected symbol ')', expected keyword 'else'", ")");
    try kit.expectFailure("f(a = )", "Parse error: unexpected symbol ')', expected expression", ")");
    try kit.expectFailure("f(x = 1, 2)\nf(y = 1, 3)", "positional argument after non positional", "2");
}

test "an f-string conversion that is a name but not s or r" {
    try kit.expectFailure("f'{x!a}'", "invalid f-string conversion specifier, expected 's' or 'r'", "!a");
}
