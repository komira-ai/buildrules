//! Every test file of the package in one program, for the coverage figure: coverage keeps, for a source position compiled into several test
//! programs, the most blocks that ran in any one of them, so tests that each run some arms of one function count together only in one program.
//! Each file is also a test target of its own (BUCK), one per scenario.
test {
    _ = @import("block_crc_test.zig");
    _ = @import("doc_example_test.zig");
    _ = @import("failure_paths_test.zig");
    _ = @import("fixture_roundtrip_test.zig");
    _ = @import("h64_vectors_test.zig");
    _ = @import("key_order_test.zig");
    _ = @import("malformed_test.zig");
    _ = @import("merge_test.zig");
    _ = @import("point_read_costs_test.zig");
    _ = @import("sizes_and_seeks_test.zig");
    _ = @import("sources_test.zig");
    _ = @import("unreferenced_block_test.zig");
}
