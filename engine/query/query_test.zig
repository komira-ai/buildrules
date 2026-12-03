//! The tests of the `query` module, one file each for the evaluator and its functions on a small graph, the grammar, the regular
//! expressions and the output formats.

test {
    _ = @import("eval_test.zig");
    _ = @import("output_test.zig");
    _ = @import("regex_test.zig");
    _ = @import("syntax_test.zig");
}
