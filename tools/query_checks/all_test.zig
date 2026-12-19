//! Every test file of the package in one program, for the coverage figure: coverage keeps, for a source position compiled into several test
//! programs, the most blocks that ran in any one of them, so tests that each run some arms of one function count together only in one program.
//! Each file is also a test target of its own (BUCK), one per scenario.
test {
    _ = @import("blackbox_candidate_test.zig");
    _ = @import("cli_test.zig");
    _ = @import("mojo_versions_test.zig");
    _ = @import("nodes_test.zig");
    _ = @import("side_by_side_test.zig");
}
