//! Every test of the package in one program, on which the coverage is measured (BUCK).

test {
    _ = @import("buckconfig_test.zig");
    _ = @import("build_test.zig");
    _ = @import("engine_test.zig");
    _ = @import("groups_test.zig");
    _ = @import("runner_test.zig");
    _ = @import("sandboxes_test.zig");
    _ = @import("tables_test.zig");
    _ = @import("toolbox_test.zig");
    _ = @import("verdict_test.zig");
}
