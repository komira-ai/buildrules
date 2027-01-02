//! Every test of the package that runs in a test program, in one program: the coverage is measured on it.
test {
    _ = @import("abi_test.zig");
    _ = @import("graph_key_equals_gather_test.zig");
    _ = @import("key_test.zig");
    _ = @import("overlay_test.zig");
    _ = @import("plan_test.zig");
    _ = @import("run_test.zig");
    _ = @import("tree_test.zig");
}
