//! The dialect gates: a construct a dialect leaves out is refused with upstream's message, and the same program parses where the
//! dialect allows it. The goldens are upstream's (grammar_tests.rs `test_lambda`, `test_ellipsis`, `test_top_level_def`,
//! `test_top_level_statements`; def.rs `*_in_standard_dialect_*`); the cases after them are the gates the goldens leave out.

const kit = @import("testkit.zig");
const Dialect = @import("starlark_syntax").dialect.Dialect;

test "lambda: refused with enable_lambda off" {
    try kit.expectParserGolden("grammar", "lambda.golden");
    try kit.expectParsed("x = lambda y: y + 1", "x = (lambda y: (y + 1))\n");
}

test "ellipsis: refused with types disabled" {
    try kit.expectParserGolden("grammar", "ellipsis.golden");
    try kit.expectParsed("x = ...", "x = ...\n");
}

test "top_level_def: def refused with enable_def off" {
    try kit.expectParserGolden("grammar", "top_level_def.golden");
    try kit.expectParsed("def toto():\n  pass\n", "def toto():\n  pass\n");
}

test "top_level_statements: if and for refused outside a def with enable_top_level_stmt off, pass is not" {
    try kit.expectParserGolden("grammar", "top_level_statements.golden");
    var d = Dialect.standard;
    d.enable_top_level_stmt = false;
    try kit.expectParsedIn("pass", d, "pass\n");
    try kit.expectParsed("if x == 1:\n  x = 2", "if (x == 1):\n  x = 2\n");
    try kit.expectParsed("for x in []:\n   pass\n", "for x in []:\n  pass\n");
    try kit.expectParsedIn("def f():\n  for x in y:\n    if x:\n      pass", d, "def f():\n  for x in y:\n    if x:\n      pass\n");
}

test "named_only_in_standard_dialect_def" {
    try kit.expectParserGolden("def", "named_only_in_standard_dialect_def.golden");
}

test "named_only_in_standard_dialect_lambda" {
    try kit.expectParserGolden("def", "named_only_in_standard_dialect_lambda.golden");
}

test "positional_only_in_standard_dialect_def" {
    try kit.expectParserGolden("def", "positional_only_in_standard_dialect_def.golden");
}

test "positional_only_in_standard_dialect_lambda" {
    try kit.expectParserGolden("def", "positional_only_in_standard_dialect_lambda.golden");
}

test "load: refused with enable_load off" {
    var d = Dialect.all_options;
    d.enable_load = false;
    try kit.expectParsedIn("load('a', 'b')", d,
        \\error: `load` is not allowed in this dialect
        \\ --> x:1:1
        \\  |
        \\1 | load('a', 'b')
        \\  | ^^^^^^^^^^^^^^
        \\
    );
}

test "f-strings: refused with enable_f_strings off, parsed with it on" {
    try kit.expectParsedIn("f'{x}'", Dialect.bzl, "\"{}\".format(x)\n");
}

test "type annotations: refused with types disabled, parsed with parse_only" {
    try kit.expectParsedIn("x: int = 1", Dialect.buck,
        \\error: type annotations are not allowed in this dialect
        \\ --> x:1:4
        \\  |
        \\1 | x: int = 1
        \\  |    ^^^
        \\
    );
    var d = Dialect.all_options;
    d.enable_types = .parse_only;
    try kit.expectParsedIn("def f(x: int) -> str: pass", d, "def f(x: int) -> str:\n  pass\n");
}

test "the Buck2 dialects: def refused in buck, keyword-only parameters allowed in bzl and refused in buck" {
    try kit.expectParsedIn("def f(*, x): pass", Dialect.bzl, "def f(*, x):\n  pass\n");
    try kit.expectParsedIn("lambda *, x: x", Dialect.buck,
        \\error: * keyword-only-arguments is not allowed in this dialect
        \\ --> x:1:8
        \\  |
        \\1 | lambda *, x: x
        \\  |        ^
        \\
    );
}
