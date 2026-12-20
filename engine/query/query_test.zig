//! The tests of the `query` module, one file each for the evaluator and its functions on a small graph, the
//! evaluator over a configured graph, the output formats, the graph stored in an object store and the commands over it.

test {
    _ = @import("affected_test.zig");
    _ = @import("command_test.zig");
    _ = @import("configured_test.zig");
    _ = @import("eval_test.zig");
    _ = @import("json_graph_test.zig");
    _ = @import("output_test.zig");
    _ = @import("stored_graph_test.zig");
    _ = @import("write_graph_test.zig");
}
