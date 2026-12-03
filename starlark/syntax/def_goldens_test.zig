//! starlark-rust's parameter goldens (starlark_syntax/src/syntax/def.rs `mod tests`), one test each, but for the four of a dialect
//! (gates_unit): the order and kinds of a `def`'s parameters, each program parsed in `Dialect.all_options` and its error rendered for
//! `test.star`, byte for byte. The data is the vendored goldens at `def/` of the work directory. The cases upstream tests by
//! `passes` (def.rs `test_params_*`) follow: parameter lists the checks must not refuse.

const kit = @import("testkit.zig");

test "args_args" {
    try kit.expectParserGolden("def", "args_args.golden");
}

test "default_after_kwargs" {
    try kit.expectParserGolden("def", "default_after_kwargs.golden");
}

test "dup_name" {
    try kit.expectParserGolden("def", "dup_name.golden");
}

test "kwargs_args" {
    try kit.expectParserGolden("def", "kwargs_args.golden");
}

test "kwargs_kwargs" {
    try kit.expectParserGolden("def", "kwargs_kwargs.golden");
}

test "normal_after_default" {
    try kit.expectParserGolden("def", "normal_after_default.golden");
}

test "pos_after_default" {
    try kit.expectParserGolden("def", "pos_after_default.golden");
}

test "positional_only_cannot_be_first" {
    try kit.expectParserGolden("def", "positional_only_cannot_be_first.golden");
}

test "slash_after_args" {
    try kit.expectParserGolden("def", "slash_after_args.golden");
}

test "slash_after_kwargs" {
    try kit.expectParserGolden("def", "slash_after_kwargs.golden");
}

test "slash_after_star" {
    try kit.expectParserGolden("def", "slash_after_star.golden");
}

test "slash_slash" {
    try kit.expectParserGolden("def", "slash_slash.golden");
}

test "star_cannot_be_last" {
    try kit.expectParserGolden("def", "star_cannot_be_last.golden");
}

test "star_star" {
    try kit.expectParserGolden("def", "star_star.golden");
}

test "star_then_args" {
    try kit.expectParserGolden("def", "star_then_args.golden");
}

test "star_then_kwargs" {
    try kit.expectParserGolden("def", "star_then_kwargs.golden");
}

test "the parameter lists def.rs passes are not refused: defaults, *args, a bare *, keyword-only after either, / last" {
    try kit.expectParsed("def test(x, y, z=1, *args, **kwargs): pass", "def test(x, y, z = 1, *args, **kwargs):\n  pass\n");
    try kit.expectParsed("def test(*args, x): pass", "def test(*args, x):\n  pass\n");
    try kit.expectParsed("def test(*args, x=1): pass", "def test(*args, x = 1):\n  pass\n");
    try kit.expectParsed("def test(*args, x, y=1): pass", "def test(*args, x, y = 1):\n  pass\n");
    try kit.expectParsed("def test(x=1, *args, y): pass", "def test(x = 1, *args, y):\n  pass\n");
    try kit.expectParsed("def test(*args, x, y=1, z): pass", "def test(*args, x, y = 1, z):\n  pass\n");
    try kit.expectParsed("def test(*, x, y=1, z): pass", "def test(*, x, y = 1, z):\n  pass\n");
    try kit.expectParsed("def test(x, /): pass", "def test(x, /):\n  pass\n");
}

test "a lambda's parameters are checked as a def's" {
    try kit.expectFailure("lambda x=1, y: 0", "positional parameter after non positional", "y");
    try kit.expectFailure("lambda x, *: 0", "`*` parameter must not be last", "*");
}

test "typed parameters and a return type: annotations are kept, and checked as type expressions" {
    try kit.expectParsed("def f(x: int, *args: str, y: list[int] = [], **kw: dict) -> None: pass", "def f(x: int, *args: str, y: list[int] = [], **kw: dict) -> None:\n  pass\n");
    try kit.expectFailure("def f(x: 1 + 2): pass", "bin op except `|` expression is not allowed in type expression", "1 + 2");
}
