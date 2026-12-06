//! starlark-rust's f-string error goldens (starlark/src/tests/fstring/golden), one test each: the program of upstream's test
//! (golden.zig `fstring_cases`) parsed, and resolved when it parses, and its error rendered for `assert.bzl`, byte for byte
//! (`undeclared_variable` is the resolver's error, the others the parser's). The data is the vendored goldens at `fstring/` of the work
//! directory.

const kit = @import("testkit.zig");

test "escape" {
    try kit.expectParserGolden("fstring", "escape.err.golden.md");
}

test "invalid_conversion_missing" {
    try kit.expectParserGolden("fstring", "invalid_conversion_missing.err.golden.md");
}

test "invalid_conversion_non_identifier" {
    try kit.expectParserGolden("fstring", "invalid_conversion_non_identifier.err.golden.md");
}

test "invalid_expression" {
    try kit.expectParserGolden("fstring", "invalid_expression.err.golden.md");
}

test "invalid_expression_multiline" {
    try kit.expectParserGolden("fstring", "invalid_expression_multiline.err.golden.md");
}

test "invalid_expression_raw" {
    try kit.expectParserGolden("fstring", "invalid_expression_raw.err.golden.md");
}

test "invalid_expression_triple_quotes" {
    try kit.expectParserGolden("fstring", "invalid_expression_triple_quotes.err.golden.md");
}

test "invalid_format" {
    try kit.expectParserGolden("fstring", "invalid_format.err.golden.md");
}

test "not_enabled" {
    try kit.expectParserGolden("fstring", "not_enabled.err.golden.md");
}

test "undeclared_variable" {
    try kit.expectParserGolden("fstring", "undeclared_variable.err.golden.md");
}
