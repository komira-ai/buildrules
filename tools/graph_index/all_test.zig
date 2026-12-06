//! Every test file of the package in one program, for the coverage figure: coverage keeps, for a source position compiled into several test
//! programs, the most blocks that ran in any one of them, so tests that each run some arms of one function count together only in one program.
//! Each file is also a test target of its own (BUCK), one per scenario.
test {
    _ = @import("common_test.zig");
    _ = @import("driver_args_test.zig");
    _ = @import("driver_oom_test.zig");
    _ = @import("driver_refusals_test.zig");
    _ = @import("driver_test.zig");
    _ = @import("indexer_args_test.zig");
    _ = @import("indexer_oom_test.zig");
    _ = @import("indexer_test.zig");
    _ = @import("key_test.zig");
    _ = @import("kgfi_test.zig");
    _ = @import("scan_c_test.zig");
    _ = @import("scan_mojo_test.zig");
    _ = @import("scan_rust_test.zig");
    _ = @import("scan_test.zig");
    _ = @import("scan_zig_test.zig");
    _ = @import("spawn_test.zig");
    _ = @import("symbol_id_test.zig");
    _ = @import("syms_test.zig");
}
