//! starlark-rust's grammar error goldens (starlark_syntax/src/syntax/grammar_tests), one test each, but for the dialect gates
//! (gates_unit): each program parsed in `Dialect.all_options` and its error rendered for a file named as the golden, byte for byte
//! (starlark/conformance/golden.zig). The data is the vendored goldens at `grammar/` of the work directory.

const kit = @import("testkit.zig");

test "assignment_type_annotation" {
    try kit.expectParserGolden("grammar", "assignment_type_annotation.golden");
}

test "bad_assignment" {
    try kit.expectParserGolden("grammar", "bad_assignment.golden");
}

test "error_bad_comprehension" {
    try kit.expectParserGolden("grammar", "error_bad_comprehension.golden");
}

test "error_bad_def" {
    try kit.expectParserGolden("grammar", "error_bad_def.golden");
}

test "error_bad_for" {
    try kit.expectParserGolden("grammar", "error_bad_for.golden");
}

test "error_bad_load" {
    try kit.expectParserGolden("grammar", "error_bad_load.golden");
}

test "error_call_arguments" {
    try kit.expectParserGolden("grammar", "error_call_arguments.golden");
}

test "error_chained_comparison" {
    try kit.expectParserGolden("grammar", "error_chained_comparison.golden");
}

test "error_indentation" {
    try kit.expectParserGolden("grammar", "error_indentation.golden");
}

test "error_integer_literal" {
    try kit.expectParserGolden("grammar", "error_integer_literal.golden");
}

test "error_missing_colon" {
    try kit.expectParserGolden("grammar", "error_missing_colon.golden");
}

test "error_missing_else" {
    try kit.expectParserGolden("grammar", "error_missing_else.golden");
}

test "error_missing_expression" {
    try kit.expectParserGolden("grammar", "error_missing_expression.golden");
}

test "error_non_ascii" {
    try kit.expectParserGolden("grammar", "error_non_ascii.golden");
}

test "error_precedence" {
    try kit.expectParserGolden("grammar", "error_precedence.golden");
}

test "error_rd_not_without_in" {
    try kit.expectParserGolden("grammar", "error_rd_not_without_in.golden");
}

test "error_reserved_keyword" {
    try kit.expectParserGolden("grammar", "error_reserved_keyword.golden");
}

test "error_statement_placement" {
    try kit.expectParserGolden("grammar", "error_statement_placement.golden");
}

test "error_string_escape" {
    try kit.expectParserGolden("grammar", "error_string_escape.golden");
}

test "error_string_unterminated" {
    try kit.expectParserGolden("grammar", "error_string_unterminated.golden");
}

test "error_tuple_trailing_comma" {
    try kit.expectParserGolden("grammar", "error_tuple_trailing_comma.golden");
}

test "error_unexpected_eof" {
    try kit.expectParserGolden("grammar", "error_unexpected_eof.golden");
}

test "error_unexpected_token" {
    try kit.expectParserGolden("grammar", "error_unexpected_token.golden");
}

test "error_unmatched_parens" {
    try kit.expectParserGolden("grammar", "error_unmatched_parens.golden");
}

test "list_in_index_expr" {
    try kit.expectParserGolden("grammar", "list_in_index_expr.golden");
}
