//! The tests of the `query` module, one file each for the evaluator and its functions on a small graph, the grammar, the regular
//! expressions, the output formats, the graph stored in an object store and the commands over it.

test {
    _ = @import("affected_test.zig");
    _ = @import("command_test.zig");
    _ = @import("eval_test.zig");
    _ = @import("output_test.zig");
    _ = @import("regex_test.zig");
    _ = @import("stored_graph_test.zig");
    _ = @import("syntax_test.zig");
}
